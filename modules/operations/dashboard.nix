{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    mkDefault
    mkEnableOption
    mkIf
    mkOption
    types
    ;
  ops = config.homelab.operations;
  cfg = ops.dashboard;
  lan = ops.lanHttps;
  siteHost = "${cfg.siteName}.${lan.domain}";
  publicUrl = "https://${siteHost}";
  localSites = lib.filterAttrs (name: _: name != cfg.siteName) lan.sites;
  # Services keyed by their site label, whether the site was generated or a host
  # declared it by hand.
  services = lib.mapAttrs' (
    name: service: lib.nameValuePair service.web.site (service // { key = name; })
  ) (lib.filterAttrs (_: service: service.enable && service.web != null) config.homelab.catalog);
  displayName =
    name:
    lib.concatMapStringsSep " " lib.toSentenceCase (
      lib.filter (word: word != "") (lib.splitString "-" (lib.replaceStrings [ "_" ] [ "-" ] name))
    );
  isLoopbackCIDR = cidr: lib.hasPrefix "127." cidr || lib.hasPrefix "::1/" cidr;
  clientCIDRs = builtins.filter (cidr: !(isLoopbackCIDR cidr)) lan.allowedCIDRs;
  isRestricted =
    site:
    site.allowedCIDRs != null && !(lib.all (cidr: builtins.elem cidr site.allowedCIDRs) clientCIDRs);
  serverOnlyGroup = "This server only";
  restrictedGroup = "Restricted";
  localCatalog = lib.mapAttrs (
    name: site:
    let
      # Only a site narrower than the rest of the LAN is worth marking.
      restricted = isRestricted site;
      serverOnly = restricted && lib.all isLoopbackCIDR site.allowedCIDRs;
      service = services.${name} or null;
    in
    {
      url = mkDefault "https://${name}.${lan.domain}";
      upstream = mkDefault site.upstream;
      group = mkDefault (
        if serverOnly then
          serverOnlyGroup
        else if restricted then
          restrictedGroup
        else if service != null then
          service.group
        else
          "Services"
      );
      description = mkDefault (
        if serverOnly then
          "Opens only on this server"
        else if restricted then
          "Opens from selected devices"
        else if service != null && service.description != "" then
          service.description
        else
          "Open ${displayName name}"
      );
    }
    // lib.optionalAttrs (service != null) {
      title = mkDefault service.title;
      icon = mkDefault service.icon;
      service = mkDefault service.key;
      # The status card already links to the monitor.
      visible = mkDefault (!(statusEnabled && service.key == "gatus"));
    }
  ) localSites;
  # Without LAN HTTPS, link to the Authelia gateway where it serves a backend,
  # and to the private endpoint otherwise.
  endpointCatalog = lib.mapAttrs (
    name: endpoint:
    let
      service = config.homelab.catalog.${name} or null;
      gateway = ops.access.enable && ops.access.backends ? ${name};
    in
    {
      upstream = mkDefault endpoint.url;
      url = mkDefault (if gateway then "https://${name}.${ops.access.domain}" else endpoint.url);
      description = mkDefault (
        if service != null && service.description != "" then service.description else endpoint.description
      );
    }
    // lib.optionalAttrs (service != null) {
      title = mkDefault service.title;
      group = mkDefault service.group;
      icon = mkDefault service.icon;
      service = mkDefault name;
    }
  ) (lib.filterAttrs (_: endpoint: endpoint.enable) ops.endpoints);

  # Widgets run in Homepage's server process against the private endpoint. A
  # widget appears once every credential it needs has a runtime file.
  integrationKey =
    name:
    let
      declared = config.homelab.integration.services.${name} or null;
      client = config.homelab.integrations.downloadClients.${name} or { };
      file =
        if name == "qbittorrent" then
          config.homelab.apps.qbittorrent.apiKeyFile
        else if declared != null then
          declared.apiKeyFile
        else
          client.apiKeyFile or null;
    in
    lib.optionalAttrs (
      cfg.widgets.reuseIntegrationKeys && config.homelab.integration.enable && file != null
    ) { key = file; };
  credentialsFor =
    name:
    lib.getAttrs config.homelab.catalog.${name}.widget.secrets (
      integrationKey name // (cfg.widgets.credentials.${name} or { })
    );
  widgetReady =
    name:
    let
      service = config.homelab.catalog.${name};
    in
    service.widget != null
    && service.endpoint != null
    && lib.all (
      field: (integrationKey name // (cfg.widgets.credentials.${name} or { })) ? ${field}
    ) service.widget.secrets;
  widgetVariable =
    name: field: lib.toUpper (lib.replaceStrings [ "-" "." ] [ "_" "_" ] "${name}_${field}");
  widgetNames = lib.unique (
    lib.filter (name: name != null && config.homelab.catalog ? ${name} && widgetReady name) (
      map (entry: entry.service) (lib.attrValues visible)
    )
  );
  widgetFiles = lib.concatMapAttrs (
    name: _: lib.mapAttrs' (field: lib.nameValuePair (widgetVariable name field)) (credentialsFor name)
  ) (lib.genAttrs widgetNames (_: null));
  widgetFor =
    name:
    let
      service = config.homelab.catalog.${name};
    in
    service.widget.settings
    // {
      inherit (service.widget) type;
      inherit (service.endpoint) url;
      hideErrors = true;
    }
    // lib.mapAttrs (field: _: "{{HOMEPAGE_FILE_${widgetVariable name field}}}") (credentialsFor name);
  widgetDirectory = "/run/homelab-dashboard-widgets";
  # Homepage pastes file contents into quoted YAML without trimming. Strip the
  # final newline and refuse characters that could change the document.
  stageWidgetCredentials = pkgs.writeShellApplication {
    name = "homelab-stage-widget-credentials";
    runtimeInputs = [ pkgs.coreutils ];
    text = builtins.readFile ./scripts/stage-widget-credentials.sh;
  };
  bundledIcons = pkgs.callPackage ./dashboard-icons.nix { };
  # Accepts the names Homepage does, with or without a file extension.
  iconFor =
    icon:
    let
      name = lib.removeSuffix ".webp" (lib.removeSuffix ".svg" (lib.removeSuffix ".png" icon));
    in
    if cfg.localIcons then bundledIcons.paths.${name} or icon else icon;
  visible = lib.filterAttrs (_: entry: entry.visible) cfg.catalog;
  namesWhere = predicate: lib.attrNames (lib.filterAttrs predicate cfg.catalog);
  unaddressed = namesWhere (_: entry: entry.url == null);
  plainLinks = namesWhere (
    _: entry: entry.url != null && builtins.match "https://[^/@?#]+(/[^?#]*)?" entry.url == null
  );
  unreachableCards = namesWhere (
    name: entry:
    entry.visible && !entry.allowRestricted && localSites ? ${name} && isRestricted localSites.${name}
  );
  groupNames = lib.unique (map (entry: entry.group) (lib.attrValues visible));
  groups =
    builtins.filter (name: builtins.elem name groupNames) cfg.groupOrder
    ++ builtins.filter (name: !(builtins.elem name cfg.groupOrder)) groupNames;
  cards =
    group:
    lib.mapAttrsToList (_: entry: {
      ${entry.title} = {
        href = entry.url;
        inherit (entry) description;
      }
      // lib.optionalAttrs (entry.icon != null) { icon = iconFor entry.icon; }
      // lib.optionalAttrs (cfg.statusLights && entry.upstream != null) {
        siteMonitor = entry.upstream;
        statusStyle = "dot";
      }
      // lib.optionalAttrs (entry.service != null && builtins.elem entry.service widgetNames) {
        widget = widgetFor entry.service;
      };
    }) (lib.filterAttrs (_: entry: entry.group == group) visible);
  localAddress =
    address:
    if address == "0.0.0.0" || address == "" then
      "127.0.0.1"
    else if address == "::" then
      "[::1]"
    else if lib.hasInfix ":" address && !lib.hasPrefix "[" address then
      "[${address}]"
    else
      address;
  homepageAddress = localAddress (
    config.systemd.services.homepage-dashboard.environment.HOSTNAME or "127.0.0.1"
  );
  gatusUrl = "http://${
    localAddress (config.services.gatus.settings.web.address or "127.0.0.1")
  }:${toString config.services.gatus.settings.web.port}";
  gatusLabel =
    if lan.enable then
      lib.findFirst (name: lan.sites.${name}.upstream == gatusUrl) null (builtins.attrNames lan.sites)
    else
      null;
  gatusSite = if gatusLabel == null then null else "https://${gatusLabel}.${lan.domain}";
  inherit (import ../../lib/nginx-sso-gate.nix { authority = ""; })
    clearIdentityHeaders
    withholdSession
    ;
  statusEnabled = cfg.statusWidget && config.services.gatus.enable;
  summaryEnabled = cfg.summaryCard && ops.monitoring.enable && ops.monitoring.health.enable;
  # Plain-language answers first, detailed probes second.
  serverCards =
    lib.optional summaryEnabled {
      Server = {
        description = "Backups, storage and anything that needs attention";
        icon = iconFor "mdi-shield-check-outline";
        widget = {
          type = "customapi";
          url = "http://127.0.0.1:${toString ops.monitoring.health.port}/summary";
          refreshInterval = 60000;
          hideErrors = true;
          mappings =
            map
              (field: {
                inherit field;
                label = lib.toSentenceCase field;
              })
              [
                "status"
                "backup"
                "storage"
                "attention"
              ];
        };
      };
    }
    ++ lib.optional statusEnabled {
      Gatus = {
        description = "Service health and HTTPS checks";
        icon = iconFor "gatus";
        widget = {
          type = "gatus";
          url = gatusUrl;
        };
      }
      // lib.optionalAttrs (gatusSite != null) { href = gatusSite; };
    };
  # The calendar borrows the widgets of the library managers on their cards.
  calendarSources = lib.concatMap (
    entry:
    lib.optional
      (
        builtins.elem entry.service widgetNames
        && builtins.elem config.homelab.catalog.${entry.service}.widget.type [
          "sonarr"
          "radarr"
          "lidarr"
        ]
      )
      {
        inherit (config.homelab.catalog.${entry.service}.widget) type;
        service_group = entry.group;
        service_name = entry.title;
      }
  ) (lib.filter (entry: entry.service != null) (lib.attrValues visible));
  calendarEnabled = cfg.calendar && calendarSources != [ ];
  calendarGroup = "Coming soon";
  calendarCards = [
    {
      Calendar = {
        widget = {
          type = "calendar";
          view = "agenda";
          maxEvents = 8;
          integrations = calendarSources;
        };
      };
    }
  ];
  # Tabs keep administration out of the way. They are not access control:
  # everyone who can sign in to the dashboard can open every tab.
  isAdminGroup = group: builtins.elem group cfg.tabs.adminGroups;
  tabsEnabled = cfg.tabs.enable && lib.any isAdminGroup groups && !(lib.all isAdminGroup groups);
  tabFor =
    group:
    lib.optionalAttrs tabsEnabled {
      tab = if isAdminGroup group then cfg.tabs.adminTitle else cfg.tabs.householdTitle;
    };
  tlsEntries = lib.filterAttrs (
    _: entry: entry.monitor && entry.url != null && lib.hasPrefix "https://" entry.url
  ) cfg.catalog;
  probe = name: entry: {
    inherit name;
    group = "HTTPS";
    inherit (entry) url;
    interval = cfg.monitorInterval;
    client = {
      timeout = cfg.monitorTimeout;
    }
    // lib.optionalAttrs (lan.enable && (lan.sites.${name}.sso.enable or false)) {
      # Stop at the sign-on redirect instead of probing the sign-on page.
      ignore-redirect = true;
    };
    alerts = map (type: { inherit type; }) config.homelab.operations.monitoring.alerts;
    conditions = [
      # A 403 can be nginx's client-CIDR denial, so it cannot establish a
      # usable browser route from this monitor's position.
      "[STATUS] == any(200, 301, 302, 303, 307, 308, 401)"
      "[CERTIFICATE_EXPIRATION] > ${cfg.certificateWarning}"
    ];
  };
in
{
  options.homelab.operations.dashboard = {
    enable = mkEnableOption "a private Homepage directory generated from declared sites";
    siteName = mkOption {
      type = types.strMatching "[a-z0-9][a-z0-9-]*";
      default = "dashboard";
      description = "LAN HTTPS site name for Homepage when exposeViaLanHttps is enabled.";
    };
    exposeViaLanHttps = mkEnableOption "a private HTTPS Homepage route with a rate-limited password login";
    upstream = mkOption {
      type = types.str;
      default = "http://${homepageAddress}:${toString config.services.homepage-dashboard.listenPort}";
      description = "Homepage loopback URL used by the private HTTPS proxy.";
    };
    authEnvironmentFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Runtime EnvironmentFile containing HOMEPAGE_AUTH_SECRET and HOMEPAGE_AUTH_PASSWORD. Required for HTTPS exposure unless the site uses the shared sign-on page.";
    };
    sso.enable = mkOption {
      type = types.bool;
      default = lan.enable && lan.sso.enable && cfg.authEnvironmentFile == null;
      defaultText = lib.literalMD "true when LAN HTTPS single sign-on is enabled and no dashboard password is configured";
      description = "Protect the dashboard with the shared sign-on page instead of its own password.";
    };
    tabs = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Separate everyday applications from administration. Tabs only tidy the page; they do not restrict access.";
      };
      householdTitle = mkOption {
        type = types.str;
        default = "Home";
        description = "Tab for everyday applications.";
      };
      adminTitle = mkOption {
        type = types.str;
        default = "Admin";
        description = "Tab for administration.";
      };
      adminGroups = mkOption {
        type = types.listOf types.str;
        default = [
          "Automation"
          "Infrastructure"
          serverOnlyGroup
          restrictedGroup
        ];
        description = "Sections shown on the administration tab.";
      };
    };
    statusLights = mkOption {
      type = types.bool;
      default = true;
      description = "Show a light on each card for whether its private address answers. Gatus remains the source for alerts.";
    };
    summaryCard = mkOption {
      type = types.bool;
      default = true;
      description = "Show backup age, free storage and open problems in plain language when operational health is enabled.";
    };
    calendar = mkOption {
      type = types.bool;
      default = true;
      description = "Show upcoming releases when a Sonarr, Radarr or Lidarr widget is available.";
    };
    localIcons = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Serve the logos of catalog applications and common devices from this
        host. Browsers load any other named icon from the jsDelivr content
        network, which learns that someone opened the dashboard. Give an
        address or a path as the icon to avoid that.
      '';
    };
    widgets = {
      reuseIntegrationKeys = mkEnableOption ''
        live numbers on cards using the API keys already declared for application
        integration. Those keys can administer the applications, and Homepage's
        process holds them. Widgets only read, and the HTTPS site refuses other
        requests through them
      '';
      credentials = mkOption {
        type = types.attrsOf (types.attrsOf (types.strMatching "/[A-Za-z0-9_./-]+"));
        default = { };
        example = {
          immich.key = "/run/secrets/homepage-immich";
        };
        description = "Runtime credential files per service and widget field. Prefer read-only or limited accounts where the application offers them.";
      };
    };
    title = mkOption {
      type = types.str;
      default = "Homelab";
      description = "Homepage browser title.";
    };
    catalog = mkOption {
      default = { };
      description = "Browser-facing entries. LAN HTTPS sites are discovered automatically; add external hosts and optional presentation overrides here.";
      type = types.attrsOf (
        types.submodule (
          { name, ... }: {
            options = {
              url = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Browser-facing URL, generated for local HTTPS sites or supplied for external hosts.";
              };
              title = mkOption {
                type = types.str;
                default = displayName name;
                description = "Card title.";
              };
              description = mkOption {
                type = types.str;
                default = "Open ${name}";
                description = "Card subtitle. A LAN HTTPS site that admits fewer devices than the rest says so.";
              };
              group = mkOption {
                type = types.str;
                default = "Homelab";
                description = "Homepage section containing this card.";
              };
              icon = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Homepage icon name, an address, or a path that Homepage serves.";
              };
              service = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Service catalog record that supplies this card's widget.";
              };
              upstream = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Private address for the card's status light.";
              };
              visible = mkOption {
                type = types.bool;
                default = true;
                description = "Show this entry in Homepage. Monitoring can remain enabled when hidden.";
              };
              allowRestricted = mkOption {
                type = types.bool;
                default = false;
                description = "Explicitly show a link that does not admit every dashboard client CIDR. The card will be inaccessible to some viewers.";
              };
              monitor = mkOption {
                type = types.bool;
                default = true;
                description = "Check the HTTPS browser route in Gatus when HTTPS monitoring is enabled.";
              };
            };
          }
        )
      );
    };
    groupOrder = mkOption {
      type = types.listOf types.str;
      default = [
        "Media"
        "Reading"
        "Household"
        "Services"
        "Automation"
        "Infrastructure"
      ];
      description = "Preferred section order. Undeclared groups follow in stable name order.";
    };
    groupColumns = mkOption {
      type = types.attrsOf types.ints.positive;
      default = { };
      description = "Number of columns per section; other sections use four.";
    };
    statusWidget = mkOption {
      type = types.bool;
      default = true;
      description = "Show a Gatus summary tile when Gatus is enabled.";
    };
    httpsMonitoring = mkOption {
      type = types.bool;
      default = ops.monitoring.enable;
      description = "Add HTTPS and certificate probes to the existing Gatus monitor.";
    };
    monitorInterval = mkOption {
      type = types.str;
      default = "5m";
      description = "Gatus interval for browser-facing HTTPS probes.";
    };
    monitorTimeout = mkOption {
      type = types.str;
      default = "5s";
      description = "HTTP timeout for browser-facing HTTPS probes.";
    };
    certificateWarning = mkOption {
      type = types.str;
      default = "168h";
      description = "Minimum accepted TLS certificate lifetime for browser-facing probes.";
    };
  };

  config = mkIf (ops.enable && cfg.enable) (
    lib.mkMerge [
      {
        homelab.operations.dashboard.catalog = if lan.enable then localCatalog else endpointCatalog;
        assertions = [
          {
            assertion = unaddressed == [ ];
            message = "Dashboard cards without an address: ${lib.concatStringsSep ", " unaddressed}. Set homelab.operations.dashboard.catalog.<name>.url, or correct the name: this host serves ${
              lib.concatStringsSep ", " (lib.attrNames (if lan.enable then localSites else endpointCatalog))
            }.";
          }
          {
            assertion = !cfg.exposeViaLanHttps || lan.enable;
            message = "homelab.operations.dashboard.exposeViaLanHttps needs homelab.operations.lanHttps.enable.";
          }
          {
            assertion =
              !(cfg.exposeViaLanHttps && lan.enable)
              || lan.sites.${cfg.siteName}.sso.enable
              || (
                cfg.authEnvironmentFile != null
                && lib.hasPrefix "/" cfg.authEnvironmentFile
                && !(lib.hasPrefix "/nix/store/" cfg.authEnvironmentFile)
              );
            message = "The published dashboard needs a login. Enable homelab.operations.lanHttps.sso, or set homelab.operations.dashboard.authEnvironmentFile to a runtime file.";
          }
          {
            assertion = !cfg.exposeViaLanHttps || plainLinks == [ ];
            message = "The published dashboard accepts only https:// links without credentials. Correct homelab.operations.dashboard.catalog.<name>.url for: ${lib.concatStringsSep ", " plainLinks}.";
          }
          {
            assertion = !cfg.httpsMonitoring || config.services.gatus.enable;
            message = "HTTPS dashboard probes require Gatus.";
          }
          {
            assertion = !cfg.exposeViaLanHttps || unreachableCards == [ ];
            message = "Some dashboard visitors could not open these cards, because their sites admit fewer devices: ${lib.concatStringsSep ", " unreachableCards}. For each, set homelab.operations.dashboard.catalog.<name>.allowRestricted = true to show it anyway, or visible = false.";
          }
        ];
        services.homepage-dashboard = {
          enable = true;
          customCSS = mkIf cfg.localIcons bundledIcons.css;
          openFirewall = mkDefault false;
          environmentFiles = lib.optional (cfg.authEnvironmentFile != null) cfg.authEnvironmentFile;
          services =
            lib.optional (serverCards != [ ]) { Status = serverCards; }
            ++ map (group: { ${group} = cards group; }) groups
            ++ lib.optional calendarEnabled { ${calendarGroup} = calendarCards; };
          settings = {
            title = mkDefault cfg.title;
            description = mkDefault "Private service directory";
            color = mkDefault "slate";
            disableIndexing = mkDefault true;
            # Nix owns the version, and failing widgets must not show private
            # addresses to visitors.
            disableUpdateCheck = mkDefault true;
            hideVersion = mkDefault true;
            hideErrors = mkDefault true;
            headerStyle = mkDefault "clean";
            useEqualHeights = mkDefault true;
            quicklaunch = {
              searchDescriptions = mkDefault true;
              hideInternetSearch = mkDefault true;
              showSearchSuggestions = mkDefault false;
            };
            layout =
              lib.optional (serverCards != [ ]) {
                Status = {
                  style = "row";
                  columns = lib.length serverCards;
                }
                // lib.optionalAttrs tabsEnabled { tab = cfg.tabs.householdTitle; };
              }
              ++ map (group: {
                ${group} = {
                  style = "row";
                  columns = cfg.groupColumns.${group} or 4;
                }
                // tabFor group;
              }) groups
              ++ lib.optional calendarEnabled {
                ${calendarGroup} = {
                  style = "row";
                  columns = 1;
                }
                // tabFor calendarGroup;
              };
          };
          widgets = mkDefault [
            {
              resources = {
                cpu = true;
                memory = true;
                disk = [ "/" ] ++ config.homelab.storage.requiredMounts;
              };
            }
            {
              search = {
                provider = "duckduckgo";
                target = "_blank";
              };
            }
          ];
        };
        systemd.services.homepage-dashboard = {
          after = mkIf (widgetFiles != { }) config.homelab.credentials.secretUnits;
          wants = mkIf (widgetFiles != { }) config.homelab.credentials.secretUnits;
          serviceConfig = lib.mkMerge [
            (mkIf cfg.localIcons {
              BindReadOnlyPaths =
                let
                  homepage = config.services.homepage-dashboard.package;
                in
                [ "${bundledIcons.publicDirectory homepage}:${homepage}/share/homepage/public" ];
            })
            (mkIf (widgetFiles != { }) {
              LoadCredential = lib.mapAttrsToList (variable: file: "${variable}:${file}") widgetFiles;
              RuntimeDirectory = [ (baseNameOf widgetDirectory) ];
              RuntimeDirectoryMode = "0700";
            })
          ];
          preStart =
            mkIf (widgetFiles != { })
              "${lib.getExe stageWidgetCredentials} ${widgetDirectory} ${lib.escapeShellArgs (builtins.attrNames widgetFiles)}";
        };
        systemd.services.homepage-dashboard.environment = {
          HOSTNAME = mkDefault "127.0.0.1";
        }
        // lib.optionalAttrs (cfg.authEnvironmentFile != null) { HOMEPAGE_AUTH_ENABLED = "true"; }
        // lib.optionalAttrs cfg.exposeViaLanHttps { HOMEPAGE_EXTERNAL_URL = publicUrl; }
        // lib.mapAttrs' (
          variable: _: lib.nameValuePair "HOMEPAGE_FILE_${variable}" "${widgetDirectory}/${variable}"
        ) widgetFiles;
      }
      (mkIf cfg.exposeViaLanHttps {
        homelab.operations.lanHttps.sites.${cfg.siteName} = {
          inherit (cfg) upstream;
          sso = {
            enable = mkDefault cfg.sso.enable;
            policy = mkDefault "one_factor";
          };
        };
        services.homepage-dashboard.allowedHosts = siteHost;
        services.nginx = {
          appendHttpConfig = ''
            limit_req_zone $binary_remote_addr zone=homepage_login:1m rate=5r/m;
          '';
          # Keep the conditional at the declared option boundary. Constructing
          # a dynamic hostname earlier forces the domain even when disabled.
          virtualHosts = mkIf cfg.exposeViaLanHttps {
            ${siteHost} = {
              # Widgets answer through this path with the application's own key.
              extraConfig = ''
                set $homelab_widget_request "";
                if ($request_method !~ ^(GET|HEAD)$) { set $homelab_widget_request write; }
                if ($uri ~* ^/api/services/proxy) {
                  set $homelab_widget_request "''${homelab_widget_request}-widget";
                }
                if ($homelab_widget_request = "write-widget") { return 405; }
              '';
              locations."= /api/auth/callback/credentials" = {
                proxyPass = cfg.upstream;
                recommendedProxySettings = false;
                extraConfig = ''
                    limit_req zone=homepage_login burst=5 nodelay;
                    limit_req_status 429;
                    proxy_set_header Host $host;
                    proxy_set_header X-Forwarded-Proto $scheme;
                    proxy_set_header X-Forwarded-For $remote_addr;
                    ${clearIdentityHeaders}
                  ${lib.optionalString lan.sso.enable withholdSession}
                    proxy_cookie_flags ~.* secure;
                '';
              };
            };
          };
        };
      })
      (mkIf cfg.httpsMonitoring {
        services.gatus.settings = {
          storage = {
            type = mkDefault "sqlite";
            path = mkDefault "/var/lib/gatus/data.db";
            maximum-number-of-results = mkDefault 720;
            maximum-number-of-events = mkDefault 100;
          };
          endpoints = lib.mkAfter (
            lib.mapAttrsToList probe tlsEntries
            ++ lib.optional cfg.exposeViaLanHttps (probe cfg.siteName { url = publicUrl; })
          );
        };
      })
    ]
  );
}
