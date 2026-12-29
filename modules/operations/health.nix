{
  config,
  lib,
  pkgs,
  homelabPkgs,
  ...
}:
let
  python = pkgs.python3.withPackages (_: [ homelabPkgs.notification-process ]);
  cfg = config.homelab.operations;
  health = cfg.monitoring.health;
  integrations = lib.attrByPath [ "homelab" "integration" "services" ] { } config;
  inherit (config.homelab) vpn;
  backupConfiguration =
    if cfg.backup.job == null then { } else config.services.restic.backups.${cfg.backup.job};
  localRepository =
    if
      backupConfiguration ? repository
      && builtins.isString backupConfiguration.repository
      && lib.hasPrefix "/" backupConfiguration.repository
    then
      backupConfiguration.repository
    else
      null;
  loopbackPort =
    endpoint:
    let
      matched = builtins.match "https?://(127[.][0-9]+[.][0-9]+[.][0-9]+|localhost|[[]::1[]]):([0-9]+).*" endpoint.url;
    in
    if matched == null then null else lib.toInt (builtins.elemAt matched 1);
  # Some applications cannot listen on loopback alone and rely on the firewall.
  protectedPorts =
    health.firewallProtectedTcpPorts
    ++ lib.optionals config.networking.firewall.enable (
      map (service: loopbackPort service.endpoint) (
        lib.filter (service: service.enable && service.firewalled && service.endpoint != null) (
          lib.attrValues config.homelab.catalog
        )
      )
    );
  privateTcpPorts = lib.unique (
    lib.filter (port: port != null && !builtins.elem port protectedPorts) (
      map loopbackPort (lib.attrValues cfg.endpoints)
    )
  );
  # The health service's module publishes these markers. Without it they never
  # change, and a check that reads them could not pass.
  markersPublished = cfg.monitoring.enable && health.enable;
  pressureMarker = "/var/lib/homelab-monitoring/pressure";
  storagePolicy = cfg.pressure.enable || config.homelab.storage.enable;
  specificationData = {
    inherit (health) port;
    pressureMaxAge = health.pressureMaxAgeSeconds;
    pressureFile = if cfg.pressure.enable && markersPublished then pressureMarker else null;
    backup = cfg.backup.job != null && markersPublished;
    backupUnit = if cfg.backup.job == null then null else "restic-backups-${cfg.backup.job}.service";
    stamp = "/var/lib/homelab-monitoring/last-backup";
    maxAge = health.backupMaxAgeSeconds;
    # The free-space threshold belongs to pressure control. Media storage alone
    # only needs its mounts and a readable downloads directory.
    path = if storagePolicy then cfg.pressure.path else null;
    mounts = lib.optionals storagePolicy cfg.pressure.requiredMounts;
    minimumFree = if cfg.pressure.enable then cfg.pressure.pauseBytes else null;
    systemPath = "/var/lib";
    # Whether each service is meant to run all the time.
    applications =
      lib.genAttrs'
        (lib.filter (name: (config.systemd.services.${name}.enable or false)) (
          lib.unique (
            lib.concatMap (service: service.units) (
              lib.filter (service: service.enable) (lib.attrValues config.homelab.catalog)
            )
            ++ [
              "nginx"
              "postgresql"
            ]
            ++ map (name: if name == "" then "redis" else "redis-${name}") (
              lib.attrNames (lib.filterAttrs (_: server: server.enable) config.services.redis.servers)
            )
          )
        ))
        (
          name:
          let
            unit = config.systemd.services.${name};
          in
          lib.nameValuePair "${name}.service" (
            lib.any (target: builtins.elem target unit.wantedBy) [
              "multi-user.target"
              "homelab-deferred.target"
            ]
            && (unit.serviceConfig.Type or "simple") != "oneshot"
          )
        );
    units =
      (lib.optionals (lib.attrByPath [ "homelab" "integration" "enable" ] false config) (
        map (name: "homelab-integrate-${name}.service") (builtins.attrNames integrations)
      ))
      ++ map (name: "homelab-web-auth-${name}.service") (
        builtins.attrNames (lib.attrByPath [ "homelab" "integration" "webAuth" ] { } config)
      )
      ++ map (name: "${name}.service") (
        lib.filter (name: config.systemd.services ? ${name}) [
          "homelab-credentials"
          "homelab-credentials-derived"
          "homelab-configure-qbittorrent"
          "homelab-vpn-status"
          "recyclarr"
        ]
      )
      ++ lib.optional cfg.pressure.enable "homelab-storage-pressure.service"
      ++ lib.optional (cfg.backup.job != null) "restic-backups-${cfg.backup.job}.service";
  };
  specification = pkgs.writeText "homelab-operational-health.json" (
    builtins.toJSON specificationData
  );
  doctorSpecification = pkgs.writeText "homelab-doctor.json" (
    builtins.toJSON (
      specificationData
      // {
        hardlinkPaths = lib.optionals config.homelab.storage.enable [
          config.homelab.storage.downloadsDir
          config.homelab.storage.libraryDir
        ];
        inherit privateTcpPorts;
        backupRepositoryPath = localRepository;
        backupStagingPath = if localRepository == null then null else cfg.backup.stagingDir;
        vpnStatus = if vpn.enable then lib.getExe vpn.status.package else null;
      }
    )
  );
  doctor = pkgs.writeShellApplication {
    name = "homelab-doctor";
    runtimeInputs = [
      pkgs.iproute2
      python
      pkgs.systemd
    ];
    text = (import ../../lib/render-text.nix) ./scripts/homelab-doctor.sh {
      scripts_operations_health_py = ../../scripts/operations/health.py;
      inherit doctorSpecification;
    };
  };
in
{
  imports =
    lib.mapAttrsToList
      (
        old: new:
        lib.mkRenamedOptionModule
          [ "homelab" "operations" "monitoring" "health" old ]
          [ "homelab" "vpn" "status" new ]
      )
      {
        vpnMaxHandshakeAgeSeconds = "maxHandshakeAge";
        vpnDnsProbeHost = "host";
      };

  options.homelab.operations.monitoring.health = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Publish private backup, storage and job health, and a plain-language summary, when monitoring is enabled.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 9086;
      description = "Loopback-only operational health port.";
    };
    firewallProtectedTcpPorts = lib.mkOption {
      type = lib.types.listOf lib.types.port;
      default = [ ];
      description = "TCP ports whose non-loopback listeners are protected by host firewall rules, excluded from loopback listener checks.";
    };
    pressureMaxAgeSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 180;
      description = "Maximum pressure-marker age; increase when overriding the native pressure timer interval.";
    };
    backupMaxAgeSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 36 * 60 * 60;
      description = "Maximum age of a fully successful Restic unit before health fails.";
    };
  };
  config = lib.mkMerge [
    (lib.mkIf cfg.enable { environment.systemPackages = [ doctor ]; })
    (lib.mkIf (cfg.enable && cfg.monitoring.enable && health.enable) (
      lib.mkMerge [
        {
          users.groups.${config.homelab.storage.group} = { };
          users.groups.homelab-monitoring = { };
          systemd.tmpfiles.rules = [ "d /var/lib/homelab-monitoring 2770 root homelab-monitoring -" ];
          systemd.services.homelab-operational-health = {
            wantedBy = [ "multi-user.target" ];
            path = [ pkgs.systemd ];
            unitConfig = {
              StartLimitIntervalSec = "1min";
              StartLimitBurst = 3;
            };
            serviceConfig = {
              ExecStart = "${lib.getExe python} ${../../scripts/operations/health.py} ${specification}";
              Restart = "on-failure";
              RestartSec = "10s";
              DynamicUser = true;
              SupplementaryGroups = [
                config.homelab.storage.group
                "homelab-monitoring"
              ];
              NoNewPrivileges = true;
              ProtectSystem = "strict";
              ProtectHome = true;
              PrivateTmp = true;
              CapabilityBoundingSet = "";
              LockPersonality = true;
              MemoryDenyWriteExecute = true;
              PrivateDevices = true;
              ProtectClock = true;
              ProtectControlGroups = true;
              ProtectHostname = true;
              ProtectKernelLogs = true;
              ProtectKernelModules = true;
              ProtectKernelTunables = true;
              RestrictNamespaces = true;
              RestrictRealtime = true;
              SystemCallArchitectures = "native";
              SystemCallFilter = [ "@system-service" ];
              RestrictAddressFamilies = [
                "AF_UNIX"
                "AF_INET"
              ];
              MemoryMax = "96M";
              TasksMax = 16;
            };
          };
          services.gatus.settings.endpoints = [
            {
              name = "operational-health";
              url = "http://127.0.0.1:${toString health.port}/health";
              interval = "1m";
              conditions = [ "[STATUS] == 200" ];
              alerts = map (type: { inherit type; }) cfg.monitoring.alerts;
            }
          ];
        }
        (lib.mkIf cfg.pressure.enable {
          systemd.services.homelab-storage-pressure = {
            environment.HOMELAB_PRESSURE_MARKER = pressureMarker;
            serviceConfig.SupplementaryGroups = [ "homelab-monitoring" ];
            serviceConfig.ReadWritePaths = [ "/var/lib/homelab-monitoring" ];
          };
        })
        (lib.mkIf (cfg.backup.job != null) {
          systemd.services."restic-backups-${cfg.backup.job}".onSuccess = [
            "homelab-backup-success.service"
          ];
          systemd.services.homelab-backup-success = {
            serviceConfig.Type = "oneshot";
            script = "${pkgs.coreutils}/bin/touch /var/lib/homelab-monitoring/last-backup";
          };
        })
      ]
    ))
  ];
}
