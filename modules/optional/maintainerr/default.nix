{
  config,
  options,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.homelab.optional.maintainerr;
  enabled = config.homelab.optional.apps.maintainerr.enable;
  serviceName = "homelab-maintainerr";
  user = serviceName;
  stateDir = "/var/lib/${serviceName}";
  dataDir = "${stateDir}/data";
  integrationState = import ../../operations/.integration-state.nix { inherit config lib; };
  operationsOptions = options.homelab.operations or { };
  # Nginx reads this file for each request and refuses access while it is
  # absent, so a missing secret closes this site without stopping the others.
  authUnit = "homelab-maintainerr-auth";
  authFile = "/run/${authUnit}/htpasswd";
  readiness = pkgs.writeShellApplication {
    name = "maintainerr-wait-ready";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
    ];
    text = (import ../../../lib/render-text.nix) ./scripts/maintainerr-wait-ready.sh {
      toString_cfg_backendPort = toString cfg.backendPort;
    };
  };
in
{
  options.homelab.optional = {
    maintainerr = {
      uid = lib.mkOption {
        type = lib.types.ints.positive;
        default = 62460;
        description = "Dedicated service UID; choose an unused host UID. Used numerically in the firewall ruleset.";
      };
      package = lib.mkPackageOption pkgs "maintainerr" { };
      htpasswdFile = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "/[A-Za-z0-9_./-]+");
        default = null;
        description = "User-provided nix-seal htpasswd file for HTTP Basic authentication. Use TLS when exposing the proxy beyond loopback.";
      };
      port = lib.mkOption {
        type = lib.types.port;
        default = 6246;
        description = "Authenticated loopback proxy port.";
      };
      backendPort = lib.mkOption {
        type = lib.types.port;
        default = 6247;
        description = "Loopback service port, restricted to nginx, root and the Maintainerr account by nftables.";
      };
    };
  };
  config = lib.mkIf enabled {
    homelab.operations =
      lib.optionalAttrs (operationsOptions ? endpoints) {
        endpoints.maintainerr = lib.mkIf config.homelab.operations.enable (
          lib.mkDefault {
            url = "http://127.0.0.1:${toString cfg.port}";
            conditions = [ "[STATUS] == 401" ];
            description = "Maintainerr authenticated gateway; authenticated backend checks are host-owned";
          }
        );
      }
      // lib.optionalAttrs (operationsOptions ? state) {
        state.maintainerr = lib.mkIf config.homelab.operations.enable (
          lib.mkDefault {
            paths = [ dataDir ];
            units = [ "${serviceName}.service" ] ++ integrationState.units;
          }
        );
      };
    assertions = [
      {
        assertion = cfg.htpasswdFile != null && !(lib.hasPrefix "/nix/store/" cfg.htpasswdFile);
        message = "Maintainerr requires a user-provided runtime htpasswdFile outside the Nix store.";
      }
      {
        assertion = cfg.port != cfg.backendPort;
        message = "Maintainerr authenticated and backend ports must differ.";
      }
    ];
    users.groups.${user} = { };
    users.users.${user} = {
      isSystemUser = true;
      inherit (cfg) uid;
      group = user;
      home = stateDir;
      homeMode = "0700";
      createHome = true;
    };
    networking.nftables = {
      enable = true;
      tables.homelab-maintainerr = {
        family = "inet";
        content = ''
          chain backend_access {
            type filter hook output priority 0; policy accept;
            ip daddr 127.0.0.1 tcp dport ${toString cfg.backendPort} meta skuid != { 0, ${
              toString config.users.users.${config.services.nginx.user}.uid
            }, ${toString cfg.uid} } reject
          }
        '';
      };
    };
    services.nginx = {
      enable = true;
      virtualHosts.homelab-maintainerr = {
        listen = [
          {
            addr = "127.0.0.1";
            inherit (cfg) port;
          }
        ];
        basicAuthFile = authFile;
        locations."/" = {
          proxyPass = "http://127.0.0.1:${toString cfg.backendPort}";
          extraConfig = ''
            proxy_buffering off;
            proxy_set_header Authorization "";
            proxy_set_header Host $host:$server_port;
            proxy_set_header X-Forwarded-Host $host:$server_port;
            proxy_set_header X-Forwarded-Proto $scheme;
            proxy_set_header X-Forwarded-For $remote_addr;
          '';
        };
      };
    };
    systemd = {
      services = {
        ${serviceName} = {
          description = "Maintainerr media-library maintenance";
          wantedBy = [ "multi-user.target" ];
          after = [ "nftables.service" ];
          requires = [ "nftables.service" ];
          bindsTo = [ "nftables.service" ];
          partOf = [ "nftables.service" ];
          environment = {
            DATA_DIR = dataDir;
            NODE_ENV = "production";
            UI_HOSTNAME = "127.0.0.1";
            UI_PORT = toString cfg.backendPort;
            TELEMETRY = "off";
            UV_USE_IO_URING = "0";
            VERSION_TAG = "stable";
          };
          serviceConfig = {
            Type = "simple";
            User = user;
            Group = user;
            ExecStart = lib.getExe cfg.package;
            ExecStartPost = lib.getExe readiness;
            Restart = "on-failure";
            RestartSec = "5s";
            # The first start prepares a database and can be slow on a small machine.
            TimeoutStartSec = "5min";
            TimeoutStopSec = "30s";

            StateDirectory = serviceName;
            StateDirectoryMode = "0700";
            UMask = "0077";

            AmbientCapabilities = "";
            CapabilityBoundingSet = "";
            DevicePolicy = "closed";
            LockPersonality = true;
            NoNewPrivileges = true;
            PrivateDevices = true;
            PrivateTmp = true;
            ProtectClock = true;
            ProtectControlGroups = true;
            ProtectHome = true;
            ProtectHostname = true;
            ProtectKernelLogs = true;
            ProtectKernelModules = true;
            ProtectKernelTunables = true;
            ProtectProc = "invisible";
            ProtectSystem = "strict";
            RemoveIPC = true;
            RestrictAddressFamilies = [
              "AF_UNIX"
              "AF_INET"
              "AF_INET6"
            ];
            RestrictNamespaces = true;
            RestrictRealtime = true;
            RestrictSUIDSGID = true;
            SystemCallArchitectures = "native";

            CPUQuota = "100%";
            CPUWeight = 25;
            IOWeight = 25;
            MemoryMax = "1G";
            Nice = 10;
            TasksMax = 256;
          };
        };
        ${authUnit} = lib.mkIf (cfg.htpasswdFile != null) {
          description = "Stage the Maintainerr password file for nginx";
          wantedBy = [ "nginx.service" ];
          before = [ "nginx.service" ];
          # Restarting nginx after a rotation also stages the new file.
          partOf = [ "nginx.service" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            User = config.services.nginx.user;
            Group = config.services.nginx.group;
            LoadCredential = [ "htpasswd:${cfg.htpasswdFile}" ];
            RuntimeDirectory = authUnit;
            RuntimeDirectoryMode = "0700";
            ExecStart = "${lib.getExe' pkgs.coreutils "install"} -m 0400 %d/htpasswd ${authFile}";
            Restart = "on-failure";
            RestartSec = "30s";
            UMask = "0077";
            CapabilityBoundingSet = "";
            NoNewPrivileges = true;
            PrivateDevices = true;
            PrivateNetwork = true;
            PrivateTmp = true;
            ProtectHome = true;
            ProtectSystem = "strict";
          };
        };
      };
    };
  };
}
