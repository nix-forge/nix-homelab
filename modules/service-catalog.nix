# One record per application. Recovery, monitoring, storage, readiness, HTTPS
# sites and the dashboard read these records, so a fact is declared once.
#
# Records for bundled applications come from ./catalog. A host or another module
# can register its own service by defining `homelab.catalog.<name>`.
{
  config,
  options,
  lib,
  ...
}:
let
  inherit (lib) mkDefault mkOption types;
  known = (import ./catalog.nix).all;
  helpers = import ./lib/catalog-facts.nix { inherit config options lib; };
  lan = config.homelab.operations.lanHttps;
  appEnabled =
    name:
    if known.${name}.class == "core" then
      config.homelab.apps.${name}.enable
    else
      config.homelab.optional.apps.${name}.enable;
  # Every fact is a default, so a host can replace one without restating others.
  # Readiness checks accumulate instead.
  defaults = lib.mapAttrs (
    name: value:
    if name == "checks" then value else (lib.mapAttrsRecursive (_: mkDefault) { inherit value; }).value
  );
  hasWeb = static: facts: static ? sso || facts ? web;
  record =
    name: static:
    let
      facts = (static.facts or (_: { })) helpers;
      gate = static.sso or { };
    in
    {
      enable = mkDefault (appEnabled name);
      title = mkDefault static.title;
      description = mkDefault static.description;
      group = mkDefault static.group;
      icon = mkDefault static.icon;
      firewalled = mkDefault (static.firewalled or false);
    }
    // lib.optionalAttrs (static ? widget) {
      widget = {
        type = mkDefault static.widget.type;
        secrets = mkDefault (static.widget.secrets or [ ]);
        settings = mkDefault (static.widget.settings or { });
      };
    }
    // defaults (removeAttrs facts [ "web" ])
    // lib.optionalAttrs (hasWeb static facts) {
      web = defaults (facts.web or { }) // {
        gate = mkDefault (gate.gate or "possible");
        gateReason = mkDefault (gate.reason or null);
        clientPaths = mkDefault (gate.clientPaths or [ ]);
        authentication = mkDefault (facts.web.authentication or "app");
      };
    };
  unitName = types.strMatching "[A-Za-z0-9_@.:-]+";
  runtimeDirectory = types.strMatching "/[A-Za-z0-9_./-]+";
  siteLabel = types.strMatching "[a-z0-9][a-z0-9-]*";
  clientPath = types.strMatching "/[A-Za-z0-9._~-]+(/[A-Za-z0-9._~-]+)*";

  endpointType = types.submodule (
    { config, ... }: {
      options = {
        url = mkOption {
          type = types.str;
          description = "Credential-free address of the application as seen from this host.";
        };
        address = mkOption {
          type = types.str;
          readOnly = true;
          default = lib.head (builtins.match "https?://([[][^]]*[]]|[^:/]+).*" config.url);
          defaultText = lib.literalMD "the host part of `url`";
          description = "Host name or IP address in `url`, for settings that take it apart from the port. It differs between an application in the VPN and one outside it.";
        };
        healthUrl = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "Separate health address. Null probes `url`.";
        };
        conditions = mkOption {
          type = types.nullOr (types.listOf types.str);
          default = null;
          description = "Gatus conditions. Null keeps the endpoint default.";
        };
        monitor = mkOption {
          type = types.bool;
          default = true;
          description = "Probe this endpoint when monitoring is enabled.";
        };
        description = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "What the probe establishes. Null uses the service description.";
        };
      };
    }
  );

  webType =
    service:
    types.submodule (
      { config, options, ... }: {
        options = {
          withheld = mkOption {
            type = types.bool;
            internal = true;
            readOnly = true;
            default =
              lan.enable
              && lan.publishApps
              && service.config.enable
              && options.expose.highestPrio >= (lib.mkOptionDefault null).priority
              && !config.expose;
            description = "Whether publishing was requested but refused for lack of a login.";
          };
          readyFile = mkOption {
            type = types.nullOr (types.strMatching "/[A-Za-z0-9_./-]+");
            default = null;
            description = "Keep the site unavailable until this file exists.";
          };
          site = mkOption {
            type = siteLabel;
            default = service.name;
            description = "Host label below the LAN HTTPS domain.";
          };
          upstream = mkOption {
            type = types.str;
            default =
              if service.config.endpoint != null then
                service.config.endpoint.url
              else
                throw "homelab.catalog.${service.name}.web needs an address. Set homelab.catalog.${service.name}.endpoint.url or web.upstream.";
            defaultText = lib.literalExpression "endpoint.url";
            description = "Private origin the HTTPS proxy forwards to, without a path.";
          };
          streaming = mkOption {
            type = types.bool;
            default = false;
            description = "Disable response buffering and permit long media streams.";
          };
          upstreamHostHeader = mkOption {
            type = types.bool;
            default = false;
            description = "Send the upstream address as Host for applications that validate their local listener.";
          };
          maxBodySize = mkOption {
            type = types.strMatching "[0-9]+[kmg]?";
            default = "20m";
            description = "Largest accepted upload.";
          };
          allowAnonymous = mkOption {
            type = types.bool;
            default = false;
            description = "Publish the application although it has no login. Everyone in its `allowedCIDRs` can then use it and see what it holds.";
          };
          authentication = mkOption {
            type = types.enum [
              "app"
              "setup"
              "none"
            ];
            description = ''
              Whether the application asks for its own login as configured.
              `app` does. `setup` does, but whoever opens a new installation first
              creates the administrator. `none` lets everyone in, so the
              application may only be published behind single sign-on.
            '';
          };
          audience = mkOption {
            type = types.enum [
              "household"
              "administrators"
            ];
            default =
              if
                builtins.elem service.config.group [
                  "Automation"
                  "Infrastructure"
                ]
              then
                "administrators"
              else
                "household";
            defaultText = lib.literalMD "administrators for the Automation and Infrastructure sections";
            description = "Whom the sign-on page admits. Administrators are the people `lanHttps.sso.adminSubjects` names.";
          };
          gate = mkOption {
            type = types.enum [
              "recommended"
              "possible"
              "unsuitable"
            ];
            default = "possible";
            description = "How well a sign-on page in front of the whole site suits this application. Recommended sites are gated by default once LAN HTTPS single sign-on is enabled.";
          };
          gateReason = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = "Why a sign-on page breaks this application.";
          };
          clientPaths = mkOption {
            type = types.listOf clientPath;
            default = [ ];
            description = "Paths that phone, desktop or API clients use with the application's own credentials.";
          };
          expose = mkOption {
            type = types.bool;
            default =
              lan.enable
              && lan.publishApps
              && service.config.enable
              && (config.authentication != "none" || config.sso.enable || config.allowAnonymous);
            defaultText = lib.literalMD "enabled applications with a login when `homelab.operations.lanHttps.publishApps` is set";
            description = "Publish this application as a private HTTPS site.";
          };
          allowedCIDRs = mkOption {
            type = types.nullOr (types.listOf types.str);
            default = null;
            description = "Client networks for this site, or null for the LAN HTTPS policy.";
          };
          sso = {
            enable = mkOption {
              type = types.bool;
              default = lan.enable && lan.sso.enable && config.gate == "recommended";
              defaultText = lib.literalMD "true for applications whose `gate` is recommended when LAN HTTPS single sign-on is enabled";
              description = "Require the shared sign-on page before any request reaches the application.";
            };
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
              default = if config.audience == "administrators" then lan.sso.adminSubjects else [ ];
              defaultText = lib.literalMD "`lanHttps.sso.adminSubjects` for administration tools, otherwise everyone";
              example = [ "group:admins" ];
              description = "Authelia subjects admitted to this site. Empty admits any signed-in user.";
            };
            allowClientPaths = mkOption {
              type = types.bool;
              default = false;
              description = "Let `clientPaths` skip the sign-on page. The application's own authentication is then the only check on those paths.";
            };
          };
          publicUrl = mkOption {
            type = types.nullOr types.str;
            readOnly = true;
            default =
              if lan.enable && lan.sites ? ${config.site} then "https://${config.site}.${lan.domain}" else null;
            defaultText = lib.literalMD "the HTTPS address when a site exists, otherwise null";
            description = "Browser address when published.";
          };
        };
      }
    );

  serviceType = types.submodule (
    { name, config, ... }: {
      options = {
        enable = mkOption {
          type = types.bool;
          default = false;
          description = "Include this service in generated operations, sites and dashboard. Bundled applications follow their `homelab.apps` or `homelab.optional.apps` switch.";
        };
        title = mkOption {
          type = types.str;
          default = lib.concatMapStringsSep " " lib.toSentenceCase (lib.splitString "-" name);
          defaultText = lib.literalMD "the attribute name with capitals";
          description = "Name shown to people.";
        };
        description = mkOption {
          type = types.str;
          default = "";
          description = "What a member of the household would use this for.";
        };
        group = mkOption {
          type = types.str;
          default = "Services";
          description = "Dashboard section.";
        };
        icon = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "Dashboard icon name.";
        };
        firewalled = mkOption {
          type = types.bool;
          default = false;
          description = "Whether the service listens on every interface, so that only the host firewall keeps it private.";
        };
        units = mkOption {
          type = types.listOf unitName;
          default = [ name ];
          defaultText = lib.literalExpression "[ name ]";
          description = "Services that make up the application, main unit first and without the `.service` suffix.";
        };
        writers = mkOption {
          type = types.listOf unitName;
          default = [ ];
          description = "Further services and timers, with suffix, to stop while state is copied.";
        };
        state = mkOption {
          type = types.listOf runtimeDirectory;
          default = [ ];
          description = "Persistent directories to include in recovery copies.";
        };
        databases = mkOption {
          type = types.listOf (types.strMatching "[A-Za-z0-9_-]+");
          default = [ ];
          description = "PostgreSQL databases on this host that hold the application's data. Recovery copies export each one.";
        };
        endpoint = mkOption {
          type = types.nullOr endpointType;
          default = null;
          description = "Address used for health checks, or null.";
        };
        web = mkOption {
          type = types.nullOr (webType {
            inherit name config;
          });
          default = null;
          description = "Browser interface and its publication policy, or null for services without one.";
        };
        widget = mkOption {
          default = null;
          description = "Homepage widget that can show live numbers on the service's card, or null.";
          type = types.nullOr (
            types.submodule {
              options = {
                type = mkOption {
                  type = types.str;
                  description = "Homepage widget type.";
                };
                secrets = mkOption {
                  type = types.listOf types.str;
                  default = [ ];
                  description = "Widget fields that need a credential file. A widget without any is shown automatically.";
                };
                settings = mkOption {
                  type = types.attrsOf types.anything;
                  default = { };
                  description = "Public widget settings.";
                };
              };
            }
          );
        };
        checks = mkOption {
          default = [ ];
          description = "Readiness conditions that apply while the service is enabled.";
          type = types.listOf (
            types.submodule {
              options = {
                assertion = mkOption {
                  type = types.bool;
                  description = "Whether the condition is satisfied.";
                };
                message = mkOption {
                  type = types.str;
                  description = "What the host still has to declare.";
                };
              };
            }
          );
        };
      };
    }
  );

  active = lib.filterAttrs (_: service: service.enable) config.homelab.catalog;
  withWeb = lib.filterAttrs (_: service: service.web != null) active;
  published = lib.filterAttrs (_: service: service.web.expose) withWeb;
  # A site belongs to a service by its label, or by forwarding to the same
  # origin under another name. Hand-declared sites follow the same rules.
  bySite = lib.mapAttrs' (
    key: service: lib.nameValuePair service.web.site (service // { inherit key; })
  ) withWeb;
  # Some applications listen on every address, so this host's own network
  # address with their port leads to them as well.
  # Every loopback address with their port leads to a local listener as well.
  loopback = address: address == "[::1]" || lib.hasPrefix "127." address;
  reaches =
    service: upstream:
    let
      parts = builtins.match "https?://(.*):([0-9]+)" upstream;
      own = builtins.match "https?://(.*):([0-9]+)" service.web.upstream;
    in
    service.web.upstream == upstream
    || (
      parts != null
      && own != null
      && lib.last parts == lib.last own
      && loopback (lib.head own)
      && (
        loopback (lib.head parts)
        || (service.firewalled && builtins.elem (lib.head parts) lan.listenAddresses)
      )
    );
  owner =
    name: upstream:
    bySite.${name} or (lib.findFirst (service: reaches service upstream) null (
      lib.mapAttrsToList (key: service: service // { inherit key; }) withWeb
    ));
  ownedSites = lib.filter (entry: entry.service != null) (
    lib.mapAttrsToList (name: site: {
      inherit name site;
      service = owner name site.upstream;
    }) (lib.optionalAttrs lan.enable lan.sites)
  );
  shared =
    attribute:
    lib.filterAttrs (_: names: lib.length names > 1) (
      lib.mapAttrs (_: map (service: service.title)) (
        lib.groupBy (service: service.web.${attribute}) (lib.attrValues withWeb)
      )
    );
  # Conditions sit on the fields: a condition on the whole module would need
  # the site's label before the module system can supply it.
  siteDefaults =
    name: site:
    let
      service = owner name site.upstream;
      inherit (service) web;
    in
    {
      upstream = lib.mkIf (bySite ? ${name}) (mkDefault bySite.${name}.web.upstream);
    }
    // lib.mapAttrs (_: lib.mkIf (service != null)) {
      streaming = mkDefault web.streaming;
      upstreamHostHeader = mkDefault web.upstreamHostHeader;
      maxBodySize = mkDefault web.maxBodySize;
      allowedCIDRs = mkDefault web.allowedCIDRs;
      readyFile = mkDefault web.readyFile;
      sso = {
        enable = mkDefault web.sso.enable;
        policy = mkDefault web.sso.policy;
        subjects = mkDefault web.sso.subjects;
        bypassPaths = mkDefault (lib.optionals web.sso.allowClientPaths web.clientPaths);
      };
    };
  describe = names: lib.concatStringsSep ", " names;
in
{
  options.homelab = {
    catalog = mkOption {
      type = types.attrsOf serviceType;
      default = { };
      description = ''
        One record per application. Bundled applications fill their record in, and
        a host may override any field or register a service of its own. Recovery,
        monitoring, HTTPS sites and the dashboard are generated from it.
      '';
    };
    operations.lanHttps = {
      publishApps = lib.mkEnableOption ''
        a private HTTPS site for every enabled application with a browser interface.
        Applications without a login of their own are published only behind single sign-on
      '';
      # Extends the site type of the HTTPS module, which is also exported alone.
      sites = mkOption {
        type = types.attrsOf (
          types.submodule ({ name, config, ... }: { config = siteDefaults name config; })
        );
      };
    };
  };

  config = {
    homelab.catalog = lib.mapAttrs record known;
    homelab.operations.lanHttps.sites = lib.mkIf lan.enable (
      lib.mapAttrs' (_: service: lib.nameValuePair service.web.site { }) published
    );
    assertions =
      lib.concatMap (
        {
          name,
          site,
          service,
        }:
        [
          {
            assertion = service.web.authentication != "none" || site.sso.enable || service.web.allowAnonymous;
            message = "The site ${name} would let every permitted client use ${service.title}, which has no login of its own as configured. Set homelab.catalog.${service.key}.web.sso.enable = true, or configure its login and set homelab.catalog.${service.key}.web.authentication = \"app\". To accept this on purpose, set homelab.catalog.${service.key}.web.allowAnonymous = true.";
          }
          {
            assertion = service.web.authentication == "app" || site.sso.bypassPaths == [ ];
            message = "The site ${name} lets some paths of ${service.title} skip the sign-on page, but ${
              if service.web.authentication == "none" then
                "the application has no login of its own. Remove allowClientPaths or bypassPaths."
              else
                "whoever reaches those paths first can create its administrator. Finish the setup behind the page, then set homelab.catalog.${service.key}.web.authentication = \"app\"."
            }";
          }
          {
            assertion = !(site.sso.enable && service.web.gate == "unsuitable");
            message = "A sign-on page does not work in front of ${service.title} (site ${name}). ${
              if service.web.gateReason == null then "Disable its sso.enable." else service.web.gateReason
            }";
          }
        ]
      ) ownedSites
      ++ lib.mapAttrsToList (site: names: {
        assertion = false;
        message = "${lib.concatStringsSep " and " names} use the same site label ${site}. Give one of them another homelab.catalog.<name>.web.site.";
      }) (shared "site")
      ++ lib.mapAttrsToList (address: names: {
        assertion = false;
        message = "${lib.concatStringsSep " and " names} would both listen on ${address}. Change the port in the settings of one of them. If they do not listen there, correct homelab.catalog.<name>.web.upstream.";
      }) (shared "upstream");
    warnings =
      let
        withheld = lib.filterAttrs (_: service: service.web.withheld) withWeb;
        unclaimed = lib.unique (
          map (entry: entry.service.title) (
            lib.filter (
              entry:
              entry.service.web.authentication == "setup"
              && entry.site.readyFile == null
              && !entry.site.sso.enable
            ) ownedSites
          )
        );
        exposed = lib.filterAttrs (_: service: service.firewalled) active;
      in
      lib.optional (!config.networking.firewall.enable && exposed != { })
        "homelab: the host firewall is off, and ${
          describe (lib.mapAttrsToList (_: service: service.title) exposed)
        } listen on every interface. Anyone who can reach this host can reach them directly."
      ++
        lib.optional (unclaimed != [ ])
          "homelab: whoever opens a new installation of ${describe unclaimed} first becomes its administrator. Finish the setup yourself before others use the address, then set homelab.catalog.<name>.web.authentication = \"app\"."
      ++
        lib.optional (withheld != { })
          "homelab: ${
            describe (lib.mapAttrsToList (_: service: service.title) withheld)
          } stay unpublished because no login is declared for them. Enable homelab.operations.lanHttps.sso to publish them behind a sign-on page. For Sonarr, Radarr, Lidarr, Prowlarr and Bazarr, homelab.integrations.automatic also sets a login. If you already require one for every address in the application, set homelab.catalog.<name>.web.authentication = \"app\".";
  };
}
