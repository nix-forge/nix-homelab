{
  config,
  options,
  lib,
  pkgs,
  ...
}:
let
  selectedPostgresSocket = (import ../lib/postgresql-socket.nix) lib config.services.postgresql.settings;
  postgresPort = config.services.postgresql.settings.port;
  postgresSocket =
    if selectedPostgresSocket == null then "/run/postgresql" else selectedPostgresSocket;
  cfg = config.homelab.operations;
  inherit (lib)
    mkOption
    mkEnableOption
    mkIf
    mkDefault
    types
    ;
  postgresPackage =
    if options.services.postgresql.package.isDefined then
      config.services.postgresql.package
    else
      pkgs.postgresql;
  caBundle = config.security.pki.caBundle;
  runtimeFile = types.strMatching "/[A-Za-z0-9_./-]+";
  # Generated records. Setting one field on a host keeps the other defaults.
  fieldDefaults = lib.mapAttrs (_: lib.mapAttrs (_: mkDefault));
  catalog = lib.filterAttrs (_: service: service.enable) config.homelab.catalog;
  integrationState = import ./.integration-state.nix { inherit config lib; };
  integrationUnits = integrationState.units;
  catalogState = lib.mapAttrs (_: service: {
    paths = service.state;
    units = map (unit: "${unit}.service") service.units ++ service.writers ++ integrationUnits;
  }) (lib.filterAttrs (_: service: service.state != [ ]) catalog);
  catalogEndpoints = lib.mapAttrs (
    _: service:
    let
      inherit (service) endpoint;
    in
    {
      inherit (endpoint) url monitor;
      description =
        if endpoint.description != null then
          endpoint.description
        else if service.description != "" then
          service.description
        else
          service.title;
    }
    // lib.optionalAttrs (endpoint.healthUrl != null) { inherit (endpoint) healthUrl; }
    // lib.optionalAttrs (endpoint.conditions != null) { inherit (endpoint) conditions; }
  ) (lib.filterAttrs (_: service: service.endpoint != null) catalog);
  # Applications that keep their data in the local database server.
  catalogDatabases = lib.concatMapAttrs (
    name: service:
    lib.listToAttrs (
      map (database: {
        name = if service.databases == [ database ] then name else "${name}-${database}";
        value = { inherit database; };
      }) service.databases
    )
  ) catalog;
  ownState = name: {
    paths = [ "/var/lib/${name}" ];
    units = [ "${name}.service" ] ++ integrationUnits;
  };
  enabled = name: catalog ? ${name};
  endpointUrlType = types.strMatching "https?://([-A-Za-z0-9._]+|[[][0-9A-Fa-f:.]+[]])(:[0-9]+)?(/[-A-Za-z0-9_./]*)?";
  renderedState = lib.mapAttrs (
    name: state:
    state
    // {
      prepareCommand =
        if state.prepareCommand == null then
          null
        else
          pkgs.writeShellScript "homelab-prepare-${name}" state.prepareCommand;
    }
  ) cfg.state;
  inventory = pkgs.writeText "homelab-state-inventory.json" (builtins.toJSON renderedState);
  databaseConfig = pkgs.writeText "homelab-database-exports.json" (
    builtins.toJSON (lib.mapAttrs (_: database: removeAttrs database [ "passwordFile" ]) cfg.postgresql)
  );
  restoreConfig = pkgs.writeText "homelab-database-restore.json" (builtins.toJSON cfg.postgresql);
  applicationRestoreConfig = pkgs.writeText "homelab-restore.json" (
    builtins.toJSON {
      inherit (cfg.backup) job;
      inherit staging;
      inventory = renderedState;
      databases = cfg.postgresql;
    }
  );
  recovery = "${pkgs.python3}/bin/python3 ${../../scripts/operations/recovery.py}";
  staging = "${cfg.backup.stagingDir}/snapshot";
  pressureConfig = pkgs.writeText "homelab-pressure.json" (
    builtins.toJSON {
      inherit (cfg.pressure)
        path
        requiredMounts
        pauseBytes
        resumeBytes
        ;
      clients = lib.mapAttrs (_: client: { inherit (client) url; }) cfg.pressure.clients;
    }
  );
  endpoints = lib.filterAttrs (_: endpoint: endpoint.enable) cfg.endpoints;
  safeRuntime = file: file == null || (lib.hasPrefix "/" file && !(lib.hasPrefix "/nix/store" file));
  pathSafe =
    path: path != "/" && !(lib.hasPrefix "/nix/store" path) && !(lib.hasInfix "/../" "${path}/");
in
{
  imports = [
    ./health.nix
    ./access.nix
    ./lan-https.nix
    ./dashboard.nix
    ./arr-postgresql.nix
  ];
  options.homelab.operations = {
    enable = mkOption {
      type = types.bool;
      default = cfg.lanHttps.enable || config.homelab.integrations.automatic.enable;
      defaultText = lib.literalMD "true with `lanHttps` or `integrations.automatic`";
      description = "Keep an inventory of application state, install `homelab-doctor`, and allow backup, monitoring and dashboard integrations.";
    };
    state = mkOption {
      default = { };
      description = "State directories and every writer to stop for a consistent copy. Override entries when external databases or queue paths are used. Media and secret catalogs are separate host backup decisions.";
      type = types.attrsOf (
        types.submodule {
          options = {
            paths = mkOption {
              type = types.listOf runtimeFile;
              description = "Persistent directories; DynamicUser symlinks are resolved during staging.";
            };
            prepareCommand = mkOption {
              type = types.nullOr types.lines;
              default = null;
              description = "Host export command run after all writers stop and before state copies. A failure aborts staging and restarts writers. It must not start a writer. Read secrets from runtime files.";
            };
            units = mkOption {
              type = types.listOf (types.strMatching "[A-Za-z0-9_@.:-]+\\.(service|timer)");
              description = "All systemd writers and timer triggers for these directories.";
            };
          };
        }
      );
    };
    paperlessDatabase = mkOption {
      type = types.enum [
        "sqlite"
        "postgresql"
      ];
      default =
        if (config.services.paperless.settings.PAPERLESS_DBHOST or "") != "" then
          "postgresql"
        else
          "sqlite";
      description = "Declare PostgreSQL explicitly when Paperless selects its database through a private environment file; native public DBHOST is detected.";
    };
    postgresql = mkOption {
      default = { };
      description = "Explicit logical database exports included in the stopped-writer recovery copy. Local exports use PostgreSQL peer authentication; remote exports require a runtime pgpass file.";
      type = types.attrsOf (
        types.submodule (
          { name, config, ... }: {
            options = {
              database = mkOption {
                type = types.strMatching "[A-Za-z0-9_-]+";
                default = name;
                description = "Existing database to export.";
              };
              local = mkOption {
                type = types.bool;
                default = true;
                description = "Use the local postgres operating-system account and peer authentication.";
              };
              host = mkOption {
                type = types.strMatching "[A-Za-z0-9_./:-]+";
                default = if config.local then postgresSocket else "localhost";
                description = "Socket directory or trusted PostgreSQL hostname.";
              };
              port = mkOption {
                type = types.port;
                default = if config.local then postgresPort else 5432;
                description = "PostgreSQL port.";
              };
              user = mkOption {
                type = types.strMatching "[A-Za-z0-9_-]+";
                default = if config.local then "postgres" else config.database;
                description = "Export/restore database login.";
              };
              caFile = mkOption {
                type = runtimeFile;
                default = caBundle;
                description = "Trusted CA bundle for remote PostgreSQL verify-full TLS. Override with the host's private CA when needed.";
              };
              passwordFile = mkOption {
                type = types.nullOr runtimeFile;
                default = null;
                description = "nix-seal pgpass file for a remote database, loaded through systemd credentials during backup.";
              };
            };
          }
        )
      );
    };
    endpoints = mkOption {
      default = { };
      description = "Host-visible health and dashboard endpoints. Keep credentials in Gatus environment files, never URLs.";
      type = types.attrsOf (
        types.submodule (
          { name, config, ... }: {
            options = {
              enable = mkOption {
                type = types.bool;
                default = true;
                description = "Include this endpoint in generated operations views.";
              };
              url = mkOption {
                type = endpointUrlType;
                description = "Credential-free URL reachable from the host.";
              };
              monitor = mkOption {
                type = types.bool;
                default = true;
                description = "Create a Gatus probe as well as a dashboard link. Disable when authentication or API semantics require a host-owned check.";
              };
              healthUrl = mkOption {
                type = endpointUrlType;
                default = config.url;
                defaultText = lib.literalExpression "config.url";
                description = "Health probe URL, separate from the browser dashboard link.";
              };
              description = mkOption {
                type = types.str;
                default = name;
                description = "Dashboard description.";
              };
              conditions = mkOption {
                type = types.listOf types.str;
                default = [ "[STATUS] == 200" ];
                description = "Gatus health conditions; select an application health API where available.";
              };
            };
          }
        )
      );
    };
    backup = {
      job = mkOption {
        type = types.nullOr (types.strMatching "[A-Za-z0-9_-]+");
        default = null;
        description = "Existing root-owned native Restic job to extend; host supplies repository, password, schedule and retention.";
      };
      stagingDir = mkOption {
        type = runtimeFile;
        default = "/var/lib/homelab-recovery";
        description = "Private staging on a filesystem with room for application state. Writers stop only during this local copy.";
      };
    };
    pressure = {
      enable = mkEnableOption "download pausing with filesystem headroom and hysteresis";
      path = mkOption {
        type = runtimeFile;
        default = config.homelab.storage.downloadsDir;
        description = "Existing directory on the filesystem whose available space is measured.";
      };
      requiredMounts = mkOption {
        type = types.listOf runtimeFile;
        default = config.homelab.storage.requiredMounts;
        description = "Mountpoints that must exist; absence forces the pause policy.";
      };
      pauseBytes = mkOption {
        type = types.ints.positive;
        default = 40 * 1024 * 1024 * 1024;
        description = "Pause below these available bytes; tune for unpacking and backup headroom.";
      };
      resumeBytes = mkOption {
        type = types.ints.positive;
        default = 60 * 1024 * 1024 * 1024;
        description = "Resume owned pauses only above this free-space threshold.";
      };
      clients = mkOption {
        default = { };
        description = "qBittorrent v5 and/or SABnzbd APIs. `integrations.automatic` fills these in. The qBittorrent file holds an API key or a JSON username/password object; SABnzbd uses a raw API key file.";
        type = types.attrsOf (
          types.submodule {
            options = {
              url = mkOption {
                type = endpointUrlType;
                description = "Trusted private API origin, including an optional base path.";
              };
              credentialsFile = mkOption {
                type = runtimeFile;
                description = "User-provided nix-seal runtime file, loaded with systemd credentials.";
              };
            };
          }
        );
      };
    };
    monitoring = {
      enable = mkEnableOption "Gatus checks generated from the endpoint inventory";
      alerts = mkOption {
        type = types.listOf types.str;
        default = lib.attrNames (config.services.gatus.settings.alerting or { });
        defaultText = lib.literalMD "every provider under `services.gatus.settings.alerting`";
        description = "Native Gatus alert types for generated endpoints; configure their providers under services.gatus.settings.alerting.";
      };
    };
    notifications = {
      enable = mkEnableOption "private deny-by-default ntfy notifications";
      environmentFile = mkOption {
        type = types.nullOr runtimeFile;
        default = null;
        description = "nix-seal EnvironmentFile containing NTFY_AUTH_USERS and NTFY_AUTH_ACCESS declarations and optional tokens.";
      };
    };
  };

  config = lib.mkMerge [
    {
      warnings =
        lib.optional
          (!cfg.enable && (cfg.monitoring.enable || cfg.dashboard.enable || cfg.notifications.enable))
          "homelab: monitoring, dashboard and notification settings have no effect until homelab.operations.enable = true.";
    }
    (mkIf cfg.enable (
      lib.mkMerge [
        {
          homelab.operations.state = fieldDefaults (
            catalogState
            // integrationState.entries
            // lib.optionalAttrs config.services.recyclarr.enable {
              recyclarr = {
                paths = [ "/var/lib/recyclarr" ];
                units = [
                  "recyclarr.service"
                  "recyclarr.timer"
                ]
                ++ integrationUnits;
              };
            }
            // lib.optionalAttrs cfg.notifications.enable { ntfy = ownState "ntfy-sh"; }
            // lib.optionalAttrs cfg.monitoring.enable { gatus = ownState "gatus"; }
          );
          homelab.operations.endpoints = fieldDefaults catalogEndpoints;
          homelab.operations.postgresql = fieldDefaults catalogDatabases;
          environment.etc."homelab/state-inventory.json".source = inventory;
          environment.etc."homelab/database-exports.json".source = databaseConfig;
          assertions = [
            {
              assertion = lib.all pathSafe (
                lib.concatMap (entry: entry.paths) (builtins.attrValues cfg.state) ++ [ cfg.backup.stagingDir ]
              );
              message = "Operations state paths must be dedicated paths outside /nix/store without parent traversal.";
            }
            {
              assertion = lib.all (entry: entry.paths != [ ] && entry.units != [ ]) (
                builtins.attrValues cfg.state
              );
              message = "Each recovery state entry needs paths and writer units.";
            }
            {
              assertion = lib.all (name: builtins.match "[A-Za-z0-9_-]+" name != null) (
                builtins.attrNames cfg.state
              );
              message = "Recovery state entry names must be safe directory components.";
            }
          ];
        }
        (mkIf (cfg.backup.job != null) {
          assertions = [
            {
              assertion = cfg.state != { };
              message = "Recovery integration requires a nonempty state inventory.";
            }
            {
              assertion = config.services.restic.backups.${cfg.backup.job}.user == "root";
              message = "Recovery staging requires a root-owned Restic job.";
            }
            {
              assertion = lib.all (
                path:
                !(lib.hasPrefix "${path}/" "${cfg.backup.stagingDir}/")
                && !(lib.hasPrefix "${cfg.backup.stagingDir}/" "${path}/")
              ) (lib.concatMap (entry: entry.paths) (builtins.attrValues cfg.state));
              message = "Recovery staging and source directories must not overlap.";
            }
          ]
          ++ (
            (lib.mapAttrsToList (name: database: {
              assertion =
                builtins.match "[A-Za-z0-9_-]+" name != null
                && (
                  if database.local then
                    config.services.postgresql.enable && database.user == "postgres" && lib.hasPrefix "/" database.host
                  else
                    database.passwordFile != null && safeRuntime database.passwordFile
                );
              message = "PostgreSQL exports need a safe name and either local PostgreSQL peer authentication or a runtime pgpass file.";
            }) cfg.postgresql)
            ++ [
              {
                assertion =
                  !(enabled "immich")
                  || lib.any (database: database.database == config.services.immich.database.name) (
                    builtins.attrValues cfg.postgresql
                  );
                message = "Backups would miss the Immich database ${config.services.immich.database.name}, which is not on this host. Declare it: homelab.operations.postgresql.immich = { database = \"${config.services.immich.database.name}\"; local = false; host = \"...\"; passwordFile = \"/run/...\"; };";
              }
              {
                assertion =
                  !(enabled "paperless")
                  || cfg.paperlessDatabase == "sqlite"
                  || lib.any (
                    database: database.database == (config.services.paperless.settings.PAPERLESS_DBNAME or "paperless")
                  ) (builtins.attrValues cfg.postgresql);
                message = "Backups would miss the Paperless database, which this module does not create. Declare it as homelab.operations.postgresql.paperless with its database, host and passwordFile, or local = true.";
              }
            ]
          );
          environment.systemPackages = [
            (pkgs.writeShellApplication {
              name = "homelab-restore";
              runtimeInputs = [
                pkgs.coreutils
                pkgs.python3
                pkgs.systemd
                pkgs.util-linux
                postgresPackage
              ];
              text = ''
                exec python3 ${../../scripts/operations}/restore.py ${applicationRestoreConfig} "$@"
              '';
            })
          ]
          ++ lib.optional (cfg.postgresql != { }) (
            pkgs.writeShellApplication {
              name = "homelab-restore-postgresql";
              runtimeInputs = [
                pkgs.python3
                pkgs.systemd
                pkgs.util-linux
                postgresPackage
              ];
              text = (import ../../lib/render-text.nix) ./scripts/homelab-restore-postgresql.sh {
                scripts_operations_restore_postgres_py = ../../scripts/operations/restore_postgres.py;
                inherit inventory;
                inherit restoreConfig;
              };
            }
          );
          services.restic.backups.${cfg.backup.job} = {
            paths = [ staging ];
            # Each staging copy has new inodes. Without this Restic reads every
            # file again, however little has changed.
            extraBackupArgs = [ "--ignore-inode" ];
          };
          homelab.profiles.desktop.backgroundUnits = [ "restic-backups-${cfg.backup.job}" ];
          systemd.services."restic-backups-${cfg.backup.job}" = {
            path = [
              pkgs.coreutils
              pkgs.systemd
              pkgs.util-linux
              postgresPackage
            ];
            preStart = lib.mkAfter (
              (import ../../lib/render-text.nix) ./scripts/stage-recovery-backup.sh {
                inherit recovery;
                inherit inventory;
                lib_escapeShellArg_staging = lib.escapeShellArg staging;
                inherit databaseConfig;
              }
            );
            unitConfig.RequiresMountsFor = [
              cfg.backup.stagingDir
            ]
            ++ lib.concatMap (entry: entry.paths) (builtins.attrValues cfg.state);
            serviceConfig = {
              UMask = "0077";
              Nice = mkDefault 10;
              CPUWeight = mkDefault 25;
              IOWeight = mkDefault 25;
              TimeoutStartSec = "infinity";
              LoadCredential = lib.mapAttrsToList (name: database: "postgres-${name}:${database.passwordFile}") (
                lib.filterAttrs (_: database: !database.local) cfg.postgresql
              );
              ExecStopPost = lib.mkBefore [ "${recovery} cleanup ${inventory} ${staging}" ];
            };
          };
          systemd.tmpfiles.rules = [ "d ${cfg.backup.stagingDir} 0700 root root -" ];
        })
        (mkIf cfg.pressure.enable {
          users.groups.${config.homelab.storage.group} = { };
          assertions = [
            {
              assertion = cfg.pressure.resumeBytes > cfg.pressure.pauseBytes;
              message = "Pressure resumeBytes must exceed pauseBytes for hysteresis.";
            }
            {
              assertion =
                cfg.pressure.clients != { }
                && lib.all (
                  name:
                  builtins.elem name [
                    "qbittorrent"
                    "sabnzbd"
                  ]
                ) (builtins.attrNames cfg.pressure.clients);
              message = "Pressure guard supports nonempty qBittorrent v5 and SABnzbd clients.";
            }
            {
              assertion = lib.all (client: safeRuntime client.credentialsFile) (
                builtins.attrValues cfg.pressure.clients
              );
              message = "Pressure credentials must remain in runtime files outside the Nix store.";
            }
          ];
          systemd.services.homelab-storage-pressure = {
            description = "Pause owned downloads while media storage is pressured";
            after = [
              "network.target"
            ]
            ++ map (name: "${name}.service") (builtins.attrNames cfg.pressure.clients);
            serviceConfig = {
              Type = "oneshot";
              ExecStart = "${pkgs.python3}/bin/python3 ${../../scripts/operations/pressure.py} ${pressureConfig} /var/lib/homelab-storage-pressure/state.json";
              LoadCredential = lib.mapAttrsToList (
                name: client: "${name}:${client.credentialsFile}"
              ) cfg.pressure.clients;
              StateDirectory = "homelab-storage-pressure";
              StateDirectoryMode = "0700";
              DynamicUser = true;
              SupplementaryGroups = [ config.homelab.storage.group ];
              UMask = "0077";
              NoNewPrivileges = true;
              ProtectSystem = "strict";
              ProtectHome = true;
              PrivateTmp = true;
              ProtectKernelTunables = true;
              ProtectKernelModules = true;
              ProtectControlGroups = true;
              RestrictAddressFamilies = [
                "AF_UNIX"
                "AF_INET"
                "AF_INET6"
              ];
              TimeoutStartSec = "2min";
              # A run every minute would write four lines of routine state at
              # info. The manager reports a failure at notice and above, so
              # notice is the highest threshold that keeps all of it.
              # Everything the script prints is a failure, so its output is
              # logged as one.
              LogLevelMax = mkDefault "notice";
              SyslogLevel = mkDefault "err";
            };
          };
          systemd.timers.homelab-storage-pressure = {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnBootSec = "1min";
              OnUnitInactiveSec = "1min";
            };
          };
        })
        (mkIf cfg.monitoring.enable {
          services.gatus = {
            enable = true;
            openFirewall = mkDefault false;
            settings = {
              web = {
                address = mkDefault "127.0.0.1";
                port = mkDefault 8085;
              };
              endpoints = lib.mapAttrsToList (name: endpoint: {
                inherit name;
                inherit (endpoint) conditions;
                url = endpoint.healthUrl;
                interval = "1m";
                alerts = map (type: { inherit type; }) cfg.monitoring.alerts;
              }) (lib.filterAttrs (_: endpoint: endpoint.monitor) endpoints);
            };
          };
          # Gatus writes a line for every probe at INFO. Results stay in its
          # interface, its alerts and the health endpoint. Remove once Gatus
          # logs state changes only.
          systemd.services.gatus.environment.GATUS_LOG_LEVEL = mkDefault "WARN";
        })
        (mkIf cfg.notifications.enable {
          assertions = [
            {
              assertion = safeRuntime cfg.notifications.environmentFile;
              message = "ntfy credentials must be supplied at runtime outside the Nix store.";
            }
          ];
          services.ntfy-sh = {
            enable = true;
            environmentFile = cfg.notifications.environmentFile;
            settings = {
              base-url = mkDefault "http://127.0.0.1:2586";
              # Prefer the private IPv4 listener over nixpkgs' default IPv6
              # listener, while allowing a consuming host to choose another bind.
              listen-http = lib.mkOverride 900 "127.0.0.1:2586";
              auth-default-access = "deny-all";
              enable-signup = false;
              cache-duration = mkDefault "24h";
              attachment-total-size-limit = mkDefault "100M";
              attachment-file-size-limit = mkDefault "5M";
            };
          };
        })
      ]
    ))
  ];
}
