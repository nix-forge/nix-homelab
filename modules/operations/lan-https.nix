{
  config,
  options,
  lib,
  ...
}:
let
  cfg = config.homelab.operations.lanHttps;
  inherit (lib)
    mkEnableOption
    mkIf
    mkOption
    types
    ;
  siteNames = builtins.attrNames cfg.sites;
  siteHost = name: "${name}.${cfg.domain}";
  gated = lib.filterAttrs (_: site: site.sso.enable) cfg.sites;
  # nginx separates address and port with a colon.
  listener = address: if lib.hasInfix ":" address then "[${address}]" else address;
  listeners = map listener cfg.listenAddresses;
  siteCIDRs = site: if site.allowedCIDRs == null then cfg.allowedCIDRs else site.allowedCIDRs;
  authelia = import ../lib/authelia.nix lib {
    inherit (cfg) domain;
    portalUrl = "https://${siteHost cfg.sso.portal}";
    inherit (cfg.sso) port;
    sites = lib.mapAttrs' (name: site: lib.nameValuePair (siteHost name) site.sso) gated;
  };
  gate = import ../../lib/nginx-sso-gate.nix { authority = authelia.address; };
  runtimePath = import ../lib/runtime-path.nix lib;
  defaultBodySize = "20m";
  # Every name served here, including the sign-on page.
  servedNames = siteNames ++ lib.optional cfg.sso.enable cfg.sso.portal;
  nginxVersion = config.services.nginx.package.version;
  certificate = config.security.acme.certs.${cfg.certificateHost};
  certificateNames = [ (certificate.domain or cfg.certificateHost) ] ++ certificate.extraDomainNames;
  coversSite =
    name:
    builtins.elem (siteHost name) certificateNames || builtins.elem "*.${cfg.domain}" certificateNames;
  decimal =
    value:
    builtins.foldl' (number: digit: number * 10 + lib.toInt digit) 0 (lib.stringToCharacters value);
  ipv4Octets =
    address:
    if builtins.match "[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}" address == null then
      null
    else
      map decimal (lib.splitString "." address);
  literalIPv4 =
    address:
    let
      octets = ipv4Octets address;
    in
    octets != null
    && lib.all (octet: octet <= 255) octets
    && lib.concatMapStringsSep "." toString octets == address;
  literalIPv6 =
    address:
    let
      halves = lib.splitString "::" address;
      groups = value: if value == "" then [ ] else lib.splitString ":" value;
      validGroups = values: lib.all (value: builtins.match "[0-9A-Fa-f]{1,4}" value != null) values;
      expanded = lib.splitString ":" address;
      compressed = lib.concatMap groups halves;
    in
    if lib.length halves == 1 then
      lib.length expanded == 8 && validGroups expanded
    else
      lib.length halves == 2 && lib.length compressed < 8 && validGroups compressed;
  literalAddress = address: literalIPv4 address || literalIPv6 address;
  unspecified =
    address:
    address == "0.0.0.0"
    ||
      lib.hasInfix ":" address
      && lib.all (segment: segment == "" || builtins.match "0+" segment != null) (
        lib.splitString ":" address
      );
  literalCIDR =
    cidr:
    let
      parts = builtins.match "([0-9A-Fa-f:.]+)/([0-9]{1,3})" cidr;
      address = if parts == null then "" else builtins.elemAt parts 0;
      prefix = if parts == null then 0 else decimal (builtins.elemAt parts 1);
    in
    parts != null
    && literalAddress address
    # Broad ranges such as 0.0.0.0/1 would admit the public internet in halves.
    && prefix >= (if lib.hasInfix ":" address then 7 else 8)
    && prefix <= (if lib.hasInfix ":" address then 128 else 32);
  # Backends use literal addresses so DNS cannot redirect a trusted name.
  # IPv6 backends and self-signed HTTPS backends stay on loopback.
  privateUpstream =
    url:
    let
      loopback = builtins.match "(http|https)://[[]::1[]]:([0-9]{1,5})" url;
      loopbackPort = if loopback == null then 0 else decimal (builtins.elemAt loopback 1);
      tls = lib.hasPrefix "https://" url;
      parts = builtins.match "${if tls then "https" else "http"}://([0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}):([0-9]{1,5})" url;
      address = if parts == null then "" else builtins.elemAt parts 0;
      octets = ipv4Octets address;
      port = if parts == null then 0 else decimal (builtins.elemAt parts 1);
    in
    (loopback != null && loopbackPort > 0 && loopbackPort <= 65535)
    || (
      parts != null
      && literalIPv4 address
      && port > 0
      && port <= 65535
      && (!tls || address == "127.0.0.1")
      && (
        builtins.elem (builtins.head octets) [
          10
          127
        ]
        || (builtins.elemAt octets 0 == 192 && builtins.elemAt octets 1 == 168)
        || (builtins.elemAt octets 0 == 169 && builtins.elemAt octets 1 == 254)
        || (builtins.elemAt octets 0 == 172 && lib.elem (builtins.elemAt octets 1) (lib.range 16 31))
      )
    );

  # The headers are complete, so nginx's optional recommended set stays off;
  # otherwise a host that enables it globally would send each one twice.
  proxyTo = site: {
    proxyPass = site.upstream;
    proxyWebsockets = true;
    recommendedProxySettings = false;
    extraConfig = ''
      proxy_cookie_flags ~.* secure;
      proxy_set_header Host ${if site.upstreamHostHeader then "$proxy_host" else "$host"};
      proxy_set_header X-Real-IP $remote_addr;
      proxy_set_header X-Forwarded-For $remote_addr;
      proxy_set_header X-Forwarded-Proto $scheme;
      proxy_set_header X-Forwarded-Host $host;
      ${gate.clearIdentityHeaders}
      ${lib.optionalString (cfg.sso.enable && site.upstream != authelia.address) gate.withholdSession}
      ${lib.optionalString (lib.hasPrefix "https://" site.upstream) "proxy_ssl_verify off;"}
    '';
  };
  # An application that answered in place of the sign-on service would admit
  # everyone to every protected site.
  onSignOnPort = lib.filterAttrs (
    _: site:
    builtins.match "https?://(localhost|127\\.[0-9.]+|\\[::1]):${toString cfg.sso.port}(/.*)?" site.upstream
    != null
  ) cfg.sites;
  badUpstreams = lib.filterAttrs (_: site: !privateUpstream site.upstream) cfg.sites;
  badListeners = lib.filter (
    address: !literalAddress address || unspecified address
  ) cfg.listenAddresses;
  # The CIDR check itself refuses ranges wide enough to admit the Internet.
  badClients = lib.filter (cidr: !literalCIDR cidr) (
    lib.unique (cfg.allowedCIDRs ++ lib.concatMap siteCIDRs (builtins.attrValues cfg.sites))
  );
  virtualHost = name: site: {
    onlySSL = true;
    useACMEHost = cfg.certificateHost;
    listenAddresses = listeners;
    extraConfig = ''
      ${lib.concatMapStringsSep "\n" (cidr: "allow ${cidr};") (siteCIDRs site)}
      deny all;
      access_log off;
      client_max_body_size ${site.maxBodySize};
      # Searches and imports can take minutes before the first byte.
      proxy_read_timeout ${if site.streaming then "3600s" else "600s"};
      proxy_send_timeout 600s;
      ${lib.optionalString site.streaming "send_timeout 600s;\nproxy_buffering off;"}
      ${lib.optionalString (site.maxBodySize != defaultBodySize) "proxy_request_buffering off;"}
      ${lib.optionalString (site.readyFile != null) "if (!-f ${site.readyFile}) { return 503; }"}
      add_header X-Content-Type-Options nosniff always;
      add_header Strict-Transport-Security "max-age=31536000" always;
      ${lib.optionalString site.sso.enable gate.server}
    '';
    locations = {
      "/" = proxyTo site;
    }
    // lib.optionalAttrs site.sso.enable (
      gate.locations (siteHost name)
      // lib.concatMapAttrs (path: _: gate.bypass path (proxyTo site)) (
        lib.genAttrs site.sso.bypassPaths (_: null)
      )
    );
  };
in
{
  options.homelab.operations.lanHttps = {
    enable = mkEnableOption "LAN-only HTTPS for private applications";
    sso = {
      enable = mkEnableOption ''
        a shared Authelia sign-on page. Sites opt in individually, and every
        request to a protected site is refused while Authelia is unavailable
      '';
      portal = mkOption {
        type = types.strMatching "[a-z0-9][a-z0-9-]*";
        default = "auth";
        description = "Site label of the sign-on page.";
      };
      port = mkOption {
        type = types.port;
        default = 9091;
        description = "Loopback port of the sign-on service.";
      };
      adminSubjects = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "group:admins" ];
        description = ''
          Authelia subjects that may open administration tools such as Sonarr or
          Scrutiny. Empty admits everyone who can sign in.
        '';
      };
      usersFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Runtime Authelia YAML user database with Argon2id password hashes and groups. Restart the service after changing it.";
      };
      jwtSecretFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Runtime file containing the identity-validation secret.";
      };
      sessionSecretFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Runtime file containing the session secret.";
      };
      storageEncryptionKeyFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Runtime file containing the storage encryption key. Keep it with recovery material; enrolled second factors cannot be read without it.";
      };
    };
    domain = mkOption {
      type = types.strMatching "[a-z0-9][a-z0-9.-]+";
      description = "Host-owned DNS domain for the declared application names.";
    };
    certificateHost = mkOption {
      type = types.strMatching "[a-z0-9][a-z0-9.-]+";
      description = "Host-owned ACME certificate whose names cover every enabled site.";
    };
    listenAddresses = mkOption {
      type = types.listOf types.str;
      default = [ "127.0.0.1" ];
      description = "Literal IP addresses for HTTPS listeners. The host must also restrict its firewall.";
    };
    allowedCIDRs = mkOption {
      type = types.listOf types.str;
      default = [ "127.0.0.0/8" ];
      description = "Literal client CIDRs permitted at nginx, independent of host firewall policy.";
    };
    sites = mkOption {
      default = { };
      description = "Named HTTPS sites. Each backend retains its own authentication and loopback or private listener.";
      type = types.attrsOf (
        types.submodule {
          options = {
            upstream = mkOption {
              type = types.str;
              description = "Literal private IPv4 HTTP upstream, or IPv4/IPv6 loopback HTTP(S) upstream; no URI path.";
            };
            streaming = mkOption {
              type = types.bool;
              default = false;
              description = "Disable response buffering and permit long media streams.";
            };
            upstreamHostHeader = mkOption {
              type = types.bool;
              default = false;
              description = "Send the upstream host as Host for backends that validate their local listener, while preserving the public name in X-Forwarded-Host.";
            };
            allowedCIDRs = mkOption {
              type = types.nullOr (types.listOf types.str);
              default = null;
              description = "Site-specific client CIDRs, or null to inherit the LAN HTTPS policy.";
            };
            maxBodySize = mkOption {
              type = types.strMatching "[0-9]+[kmg]?";
              default = defaultBodySize;
              description = "Largest accepted upload. Sites that change it stream uploads to the application instead of spooling them to the proxy's disk.";
            };
            readyFile = mkOption {
              type = types.nullOr (types.strMatching "/[A-Za-z0-9_./-]+");
              default = null;
              description = "Answer 503 until this file exists. Keeps an application unreachable until its first account is set up.";
            };
            sso = {
              enable = mkEnableOption "the shared sign-on page in front of this site, in addition to its client CIDRs";
              policy = mkOption {
                type = types.enum [
                  "one_factor"
                  "two_factor"
                ];
                default = "two_factor";
                description = "Required authentication strength.";
              };
              subjects = mkOption {
                type = types.listOf types.str;
                default = [ ];
                example = [ "group:admins" ];
                description = "Authelia subjects admitted to this site. Empty admits any signed-in user.";
              };
              bypassPaths = mkOption {
                type = types.listOf (types.strMatching "/[A-Za-z0-9._~-]+(/[A-Za-z0-9._~-]+)*");
                default = [ ];
                example = [ "/api" ];
                description = "Path prefixes that skip the sign-on page. List only paths the application authenticates itself, because servers can disagree about unusual paths.";
              };
            };
          };
        }
      );
    };
  };

  config = mkIf cfg.enable (
    lib.mkMerge [
      # Device hosts import this module without the operations inventory.
      (lib.optionalAttrs (options.homelab.operations ? state) {
        homelab.operations.state.authelia = mkIf (cfg.sso.enable && config.homelab.operations.enable) {
          paths = [ authelia.stateDir ];
          units = [ "${authelia.unit}.service" ];
        };
      })
      {
        assertions = [
          {
            assertion = !(lib.attrByPath [ "homelab" "operations" "access" "enable" ] false config);
            message = "LAN HTTPS and Authelia access cannot own port 443 on the same host.";
          }
          {
            assertion = siteNames != [ ];
            message = "homelab.operations.lanHttps has nothing to serve. Set publishApps = true, or declare a site under lanHttps.sites.";
          }
          {
            assertion = lib.all (name: builtins.match "[a-z0-9][a-z0-9-]*" name != null) siteNames;
            message = "Names in homelab.operations.lanHttps.sites may contain lowercase letters, digits and hyphens.";
          }
          {
            assertion = cfg.listenAddresses != [ ] && cfg.allowedCIDRs != [ ];
            message = "Set homelab.operations.lanHttps.listenAddresses to this host's private address and allowedCIDRs to the client networks.";
          }
          {
            assertion =
              builtins.hasAttr cfg.certificateHost config.security.acme.certs && lib.all coversSite servedNames;
            message = "ACME certificate ${cfg.certificateHost} must exist and cover: ${
              lib.concatMapStringsSep ", " siteHost servedNames
            }. A wildcard for *.${cfg.domain} covers all of them.";
          }
          {
            assertion = badUpstreams == { };
            message = "LAN HTTPS upstreams must be literal private IPv4 HTTP or IPv4/IPv6 loopback HTTP(S) endpoints with valid ports, such as http://127.0.0.1:8080. Correct: ${
              lib.concatStringsSep ", " (
                lib.mapAttrsToList (name: site: "sites.${name}.upstream (${site.upstream})") badUpstreams
              )
            }.";
          }
          {
            assertion = badListeners == [ ];
            message = "homelab.operations.lanHttps.listenAddresses needs literal addresses of this host, not wildcards or names. Correct: ${lib.concatStringsSep ", " badListeners}.";
          }
          {
            assertion = badClients == [ ];
            message = "LAN HTTPS client networks must be literal private ranges such as 192.168.1.0/24. Correct these allowedCIDRs: ${lib.concatStringsSep ", " badClients}.";
          }
          {
            assertion = cfg.sso.enable || gated == { };
            message = "These sites ask for the sign-on page, but homelab.operations.lanHttps.sso.enable is false: ${lib.concatStringsSep ", " (builtins.attrNames gated)}.";
          }
          {
            assertion = !cfg.sso.enable || onSignOnPort == { };
            message = "These sites use port ${toString cfg.sso.port} of the sign-on service: ${lib.concatStringsSep ", " (builtins.attrNames onSignOnPort)}. Set homelab.operations.lanHttps.sso.port to a free port, or move the applications.";
          }
          {
            assertion = !cfg.sso.enable || (gated != { } && !(builtins.elem cfg.sso.portal siteNames));
            message = "LAN HTTPS single sign-on needs at least one site with sso.enable and a portal label that no site uses.";
          }
        ]
        ++ lib.optionals cfg.sso.enable (
          map
            (name: {
              assertion = cfg.sso.${name} != null && runtimePath cfg.sso.${name};
              message = "homelab.operations.lanHttps.sso.${name} must be an absolute runtime path outside the Nix store.";
            })
            [
              "usersFile"
              "jwtSecretFile"
              "sessionSecretFile"
              "storageEncryptionKeyFile"
            ]
        );
        warnings =
          lib.optional
            (
              lib.versionOlder nginxVersion "1.30.9"
              || (lib.versionAtLeast nginxVersion "1.31" && lib.versionOlder nginxVersion "1.31.11")
            )
            "homelab: nginx ${nginxVersion} has known memory errors that a client can trigger (CVE-2026-137663). Update Nixpkgs to nginx 1.30.9 or 1.31.11.";
        services.authelia.instances.homelab = mkIf cfg.sso.enable {
          enable = true;
          secrets = { inherit (cfg.sso) jwtSecretFile sessionSecretFile storageEncryptionKeyFile; };
          inherit (authelia) settings;
        };
        systemd.services = mkIf cfg.sso.enable {
          ${authelia.unit}.serviceConfig.LoadCredential = [ "users:${toString cfg.sso.usersFile}" ];
        };
        services.nginx = {
          enable = true;
          recommendedTlsSettings = true;
          appendHttpConfig = mkIf cfg.sso.enable gate.sessionFilter;
          virtualHosts = {
            _homelab-reject-unknown = {
              default = true;
              rejectSSL = true;
              listen = map (addr: {
                inherit addr;
                port = 443;
                ssl = true;
              }) listeners;
            };
          }
          // lib.mapAttrs' (name: site: lib.nameValuePair (siteHost name) (virtualHost name site)) cfg.sites
          // lib.optionalAttrs cfg.sso.enable {
            ${siteHost cfg.sso.portal} = virtualHost cfg.sso.portal {
              upstream = authelia.address;
              # A client admitted to any protected site must reach the sign-on page.
              allowedCIDRs = lib.unique (lib.concatMap siteCIDRs (builtins.attrValues gated));
              streaming = false;
              upstreamHostHeader = false;
              maxBodySize = "64k";
              readyFile = null;
              sso.enable = false;
            };
          };
        };
      }
    ]
  );
}
