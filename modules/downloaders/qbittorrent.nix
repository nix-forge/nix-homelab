{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  cfg = config.homelab.apps.qbittorrent;
  vpn = config.homelab.vpn;
  # The provider then chooses the peer port while qBittorrent runs.
  assignedPort = cfg.vpn.enable && vpn.enable && vpn.portForwarding.enable;
  site = config.homelab.catalog.qbittorrent.web;
  pathType = lib.types.strMatching "/[A-Za-z0-9_./-]+";
  configured = cfg.configuration.categories != { } || cfg.configuration.tags != [ ];
  managedCategories = cfg.configuration.categories != { };
  configurationDependents = lib.filter (
    service: builtins.elem "homelab-configure-qbittorrent.service" service.requires
  ) (lib.attrValues config.systemd.services);
  application = config.services.qbittorrent;
  profileConfig = "${application.profileDir}/qBittorrent/config/qBittorrent.conf";
  webCredentials = pkgs.writeShellScript "qbittorrent-credentials" (
    (import ../../lib/render-text.nix) ./scripts/qbittorrent-credentials.sh {
      pkgs_coreutils = pkgs.coreutils;
      pkgs_python3 = pkgs.python3;
      scripts_downloaders_qbittorrent_credentials_py = ../../scripts/downloaders/qbittorrent_credentials.py;
      pkgs_crudini = pkgs.crudini;
      lib_escapeShellArg_config_services_qbittorrent_profileDir_qB = lib.escapeShellArg profileConfig;
    }
  );
  apiKeyInstaller = pkgs.writers.writePython3 "qbittorrent-api-key" {
    # The repository formats Python to 88 columns.
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ../../scripts/downloaders/qbittorrent_api_key.py);
  start = pkgs.writeShellApplication {
    name = "start-qbittorrent";
    text = (import ../../lib/render-text.nix) ./scripts/start-qbittorrent.sh {
      configureWebCredentials = lib.optionalString (cfg.credentialsFile != null) (
        lib.escapeShellArg (toString webCredentials)
      );
      configureApiKey = lib.optionalString (cfg.apiKeyFile != null) (
        lib.escapeShellArgs [
          apiKeyInstaller
          profileConfig
        ]
      );
    };
  };
  configurationFile = (pkgs.formats.json { }).generate "qbittorrent-resources.json" {
    url = "http://${cfg.bindAddress}:${toString cfg.webuiPort}";
    allowLinkLocalHttp = cfg.vpn.enable;
    inherit (cfg.configuration) mode categories tags;
  };
  # The reconciler imports integration/common.py. Preserve that relative
  # layout in the store instead of copying only the entry point.
  configurationScripts = pkgs.runCommand "homelab-qbittorrent-config-scripts" { } (
    (import ../../lib/render-text.nix) ./scripts/package-qbittorrent-config-scripts.sh {
      scripts_downloaders_qbittorrent_config_py = ../../scripts/downloaders/qbittorrent_config.py;
      scripts_integration_common_py = ../../scripts/integration/common.py;
    }
  );
in
{
  options.homelab.apps.qbittorrent = {
    bindAddress = lib.mkOption {
      type = lib.types.str;
      default = if cfg.vpn.enable then vpn.namespace.bindAddress else "127.0.0.1";
      description = "Web UI listen address. Confined traffic is reachable only from the host link.";
    };
    webuiPort = lib.mkOption {
      type = lib.types.port;
      default = 8081;
      description = "Web UI TCP port.";
    };
    torrentingPort = lib.mkOption {
      type = lib.types.port;
      default = 51413;
      description = "Peer TCP/UDP port. Unused with `homelab.vpn.portForwarding`.";
    };
    credentialsFile = lib.mkOption {
      type = lib.types.nullOr pathType;
      default = null;
      description = "Runtime INI file with WebUI username and Password_PBKDF2 under [Preferences]. Merged after public settings on every start.";
    };
    apiKeyFile = lib.mkOption {
      type = lib.types.nullOr pathType;
      default = null;
      description = "Runtime qBittorrent 5.2 API-key file installed into private preferences and used to reconcile categories and tags.";
    };
    configuration = {
      mode = lib.mkOption {
        type = lib.types.enum [
          "bootstrap"
          "managed"
        ];
        default = "bootstrap";
        description = "Bootstrap creates absent resources; managed also updates declared category paths. Neither mode deletes resources.";
      };
      interval = lib.mkOption {
        type = lib.types.str;
        default = "1h";
        description = "Delay between completed qBittorrent resource reconciliation runs.";
      };
      categories = lib.mkOption {
        default = { };
        description = "Named qBittorrent categories. Paths must stay under the homelab downloads directory.";
        type = lib.types.attrsOf (
          lib.types.submodule (
            { name, ... }: {
              options.savePath = lib.mkOption {
                type = pathType;
                default = "${config.homelab.storage.downloadsDir}/torrents/${name}";
                defaultText = lib.literalExpression ''"''${config.homelab.storage.downloadsDir}/torrents/''${name}"'';
                description = "Absolute category save path. The default isolates each workflow below the torrent download root.";
              };
            }
          )
        );
      };
      tags = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Tags to create if absent. Existing and undeclared tags are preserved.";
      };
    };
    resourcePolicy = {
      maxActiveDownloads = lib.mkOption {
        type = lib.types.ints.positive;
        default = 3;
        description = "Maximum number of torrents downloading concurrently.";
      };
      maxActiveUploads = lib.mkOption {
        type = lib.types.ints.positive;
        default = 5;
        description = "Maximum number of torrents seeding concurrently.";
      };
      maxActiveTorrents = lib.mkOption {
        type = lib.types.ints.positive;
        default = 8;
        description = "Maximum combined number of active downloading and seeding torrents.";
      };
      maxConnections = lib.mkOption {
        type = lib.types.ints.positive;
        default = 200;
        description = "Maximum global peer connections.";
      };
      maxConnectionsPerTorrent = lib.mkOption {
        type = lib.types.ints.positive;
        default = 50;
        description = "Maximum peer connections for one torrent.";
      };
      maxUploads = lib.mkOption {
        type = lib.types.ints.positive;
        default = 20;
        description = "Maximum global upload slots.";
      };
      maxUploadsPerTorrent = lib.mkOption {
        type = lib.types.ints.positive;
        default = 8;
        description = "Maximum upload slots for one torrent.";
      };
      ignoreSlowTorrents = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Whether slow torrents may exceed the active queue limits. Otherwise a few torrents without peers hold up every other download.";
      };
      seedRatio = lib.mkOption {
        type = lib.types.nullOr lib.types.numbers.nonnegative;
        default = null;
        example = 2;
        description = "Stop seeding a torrent after uploading this many times its size. Library managers then remove it. Null seeds without a limit. Private trackers can require more than one of their own.";
      };
      seedDays = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
        example = 14;
        description = "Stop seeding a torrent after this many days, or null for no limit. The first limit reached applies.";
      };
      localPeerDiscovery = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable local peer discovery. Disabled by default to avoid LAN discovery traffic from the VPN namespace.";
      };
    };
    vpn = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Confine BitTorrent traffic. Disable explicitly only if direct ISP-visible peer traffic is intended.";
      };
      allowInbound = lib.mkEnableOption "inbound peer traffic on `torrentingPort`, for a provider that forwards a fixed port";
    };
  };
  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !cfg.vpn.enable || cfg.bindAddress == vpn.namespace.bindAddress;
        message = "VPN-confined qBittorrent must bind its Web UI to the namespace host link.";
      }
      {
        assertion =
          cfg.credentialsFile == null
          || (lib.hasPrefix "/" cfg.credentialsFile && !(lib.hasPrefix "/nix/store" cfg.credentialsFile));
        message = "qBittorrent credentialsFile must be an absolute runtime path outside the Nix store.";
      }
      {
        assertion =
          cfg.apiKeyFile == null
          || (lib.hasPrefix "/" cfg.apiKeyFile && !(lib.hasPrefix "/nix/store" cfg.apiKeyFile));
        message = "qBittorrent apiKeyFile must be an absolute runtime path outside the Nix store.";
      }
      {
        assertion = !configured || cfg.apiKeyFile != null;
        message = "qBittorrent categories and tags require a qBittorrent 5.2 apiKeyFile.";
      }
      {
        assertion = lib.all (
          category:
          lib.hasPrefix "${config.homelab.storage.downloadsDir}/" category.savePath
          && !(lib.hasInfix "/../" "${category.savePath}/")
          && !(lib.hasInfix "/./" "${category.savePath}/")
        ) (lib.attrValues cfg.configuration.categories);
        message = "qBittorrent category save paths must be canonical descendants of homelab.storage.downloadsDir.";
      }
      {
        assertion =
          builtins.length cfg.configuration.tags == builtins.length (lib.unique cfg.configuration.tags)
          && lib.all (
            tag: tag != "" && !(lib.hasInfix "," tag) && !(lib.hasInfix "\n" tag) && !(lib.hasInfix "\r" tag)
          ) cfg.configuration.tags;
        message = "qBittorrent tags must be nonempty, unique and contain no commas or newlines.";
      }
    ];
    services.qbittorrent = {
      inherit (cfg) webuiPort;
      # Its command-line flag would win over the variable of the assigned port.
      torrentingPort = if assignedPort then null else cfg.torrentingPort;
      serverConfig = {
        Preferences.WebUI = {
          Address = cfg.bindAddress;
          LocalHostAuth = true;
          AuthSubnetWhitelistEnabled = false;
          CSRFProtection = true;
          ClickjackingProtection = true;
          HostHeaderValidation = true;
          ServerDomains = lib.mkIf (site.publicUrl != null) (
            lib.mkDefault (lib.removePrefix "https://" site.publicUrl)
          );
        };
        BitTorrent.Session = {
          DefaultSavePath = "${config.homelab.storage.downloadsDir}/torrents";
          IgnoreSlowTorrentsForQueueing = cfg.resourcePolicy.ignoreSlowTorrents;
          LSDEnabled = cfg.resourcePolicy.localPeerDiscovery;
          MaxActiveDownloads = cfg.resourcePolicy.maxActiveDownloads;
          MaxActiveTorrents = cfg.resourcePolicy.maxActiveTorrents;
          MaxActiveUploads = cfg.resourcePolicy.maxActiveUploads;
          MaxConnections = cfg.resourcePolicy.maxConnections;
          MaxConnectionsPerTorrent = cfg.resourcePolicy.maxConnectionsPerTorrent;
          MaxUploads = cfg.resourcePolicy.maxUploads;
          MaxUploadsPerTorrent = cfg.resourcePolicy.maxUploadsPerTorrent;
          QueueingSystemEnabled = true;
          TempPath = "${config.homelab.storage.downloadsDir}/incomplete";
          TempPathEnabled = true;
        }
        // lib.optionalAttrs (cfg.resourcePolicy.seedRatio != null) {
          GlobalMaxRatio = lib.mkDefault cfg.resourcePolicy.seedRatio;
        }
        // lib.optionalAttrs (cfg.resourcePolicy.seedDays != null) {
          GlobalMaxSeedingMinutes = lib.mkDefault (cfg.resourcePolicy.seedDays * 24 * 60);
        }
        // lib.optionalAttrs managedCategories {
          # Category save paths are ignored for new torrents in manual mode.
          DisableAutoTMMByDefault = false;
        }
        // lib.optionalAttrs cfg.vpn.enable {
          Interface = vpn.interface.name;
          InterfaceName = vpn.interface.name;
        };
        Network.PortForwardingEnabled = false;
      };
    };
    systemd.services.qbittorrent = {
      vpn.forwardedPortVariable = lib.mkIf assignedPort "QBT_TORRENTING_PORT";
      serviceConfig = {
        ReadWritePaths = [ config.services.qbittorrent.profileDir ];
        LoadCredential =
          lib.optional (cfg.credentialsFile != null) "webui:${cfg.credentialsFile}"
          ++ lib.optional (cfg.apiKeyFile != null) "api-key:${cfg.apiKeyFile}";
        RuntimeDirectory = lib.mkIf (cfg.credentialsFile != null) "qbittorrent-credentials";
        RuntimeDirectoryMode = lib.mkIf (cfg.credentialsFile != null) "0700";
        # Keep private initialization in the same command that execs the
        # listener. A daemon-reload during startup can discard remaining
        # ExecStartPre entries when their old source paths disappear.
        ExecStart = lib.mkIf (cfg.credentialsFile != null || cfg.apiKeyFile != null) (
          lib.mkOverride 90 (
            utils.escapeSystemdExecArgs (
              [
                (lib.getExe start)
                (lib.getExe application.package)
                "--profile=${application.profileDir}"
              ]
              ++ lib.optional (application.webuiPort != null) "--webui-port=${toString application.webuiPort}"
              ++ lib.optional (
                application.torrentingPort != null
              ) "--torrenting-port=${toString application.torrentingPort}"
              ++ application.extraArgs
            )
          )
        );
      };
    };
    homelab.vpn.inboundPorts = lib.mkIf (cfg.vpn.enable && cfg.vpn.allowInbound) {
      tcp = [ cfg.torrentingPort ];
      udp = [ cfg.torrentingPort ];
    };
    systemd.services.homelab-configure-qbittorrent = lib.mkIf configured {
      description = "Reconcile qBittorrent categories and tags";
      environment.PYTHONPATH = "${configurationScripts}/integration";
      wantedBy = [ "homelab-deferred.target" ];
      after = [
        "qbittorrent.service"
        "homelab-storage.service"
      ];
      requires = [
        "qbittorrent.service"
        "homelab-storage.service"
      ];
      unitConfig = {
        StartLimitIntervalSec = "10min";
        # systemd counts successful runs too, and every job that requires this
        # unit starts it again. Leave each of them its own few attempts, so a
        # busy hour does not look like a failing one.
        StartLimitBurst = 4 * (1 + lib.length configurationDependents);
      };
      serviceConfig = {
        Type = "oneshot";
        Restart = "on-failure";
        RestartSec = "15s";
        RestartPreventExitStatus = 65;
        # Library managers wait for this unit. Do not fail them between attempts.
        RestartMode = "direct";
        ExecStart = "${pkgs.python3}/bin/python3 ${configurationScripts}/downloaders/qbittorrent_config.py ${configurationFile}";
        LoadCredential = [ "api-key:${cfg.apiKeyFile}" ];
        DynamicUser = true;
        UMask = "0077";
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictSUIDSGID = true;
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
        ];
        IPAddressDeny = lib.mkIf cfg.vpn.enable [ "any" ];
        IPAddressAllow = lib.mkIf cfg.vpn.enable [ "${cfg.bindAddress}/32" ];
        CapabilityBoundingSet = "";
        MemoryMax = "96M";
        CPUQuota = "20%";
        TimeoutStartSec = "2min";
      };
    };
    systemd.timers.homelab-configure-qbittorrent = lib.mkIf configured {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        # Without a boot trigger, a run cancelled at start-up is never repeated.
        OnBootSec = "2min";
        OnUnitInactiveSec = cfg.configuration.interval;
        RandomizedDelaySec = "30s";
      };
    };
  };
}
