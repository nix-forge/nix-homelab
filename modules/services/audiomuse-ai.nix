{
  config,
  lib,
  pkgs,
  homelabPkgs,
  ...
}:
let
  selectedPostgresSocket = (import ../lib/postgresql-socket.nix) lib config.services.postgresql.settings;
  postgresSocket =
    if selectedPostgresSocket == null then "/run/postgresql" else selectedPostgresSocket;
  postgresqlUnits = import ../lib/postgresql-units.nix;
  cfg = config.services.audiomuse-ai;
  runtimePath = lib.types.strMatching "/[A-Za-z0-9_./-]+";
  stateDir = "/var/lib/${cfg.stateDirectory}";
  cacheDir = "/var/cache/${cfg.cacheDirectory}";
  roles = [
    {
      name = "flask";
      command = "audiomuse-ai-web";
    }
    {
      name = "queue-worker-high";
      command = "audiomuse-ai-worker-high";
      priority = 20;
    }
    {
      name = "queue-worker-default";
      command = "audiomuse-ai-worker-default";
      priority = 20;
    }
    {
      name = "queue-maintenance";
      command = "audiomuse-ai-maintenance";
      priority = 30;
    }
    {
      name = "config-restart-listener";
      command = "audiomuse-ai-control";
      priority = 40;
    }
  ];
  renderRole = role: ''
    [program:${role.name}]
    command=${cfg.package}/bin/${role.command}
    ${lib.optionalString (role ? priority) "priority=${toString role.priority}"}
    autostart=true
    autorestart=true
    stopsignal=TERM
    stopasgroup=true
    killasgroup=true
    stopwaitsecs=30
    stdout_logfile=NONE
    stdout_syslog=true
    stderr_logfile=NONE
    stderr_syslog=true
  '';
  supervisorConfig = pkgs.writeText "audiomuse-ai-supervisord.conf" ''
    [supervisord]
    nodaemon=true
    logfile=/dev/null
    logfile_maxbytes=0
    pidfile=/run/audiomuse-ai/supervisord.pid
    childlogdir=/run/audiomuse-ai

    [unix_http_server]
    file=/run/audiomuse-ai/supervisor.sock
    chmod=0600

    [supervisorctl]
    serverurl=unix:///run/audiomuse-ai/supervisor.sock

    [rpcinterface:supervisor]
    supervisor.rpcinterface_factory=supervisor.rpcinterface:make_main_rpcinterface

    ${lib.concatMapStringsSep "\n" renderRole roles}
  '';
  readiness = pkgs.writeShellApplication {
    name = "audiomuse-ai-wait-ready";
    runtimeInputs = [ pkgs.curl ];
    text = (import ../../lib/render-text.nix) ./scripts/audiomuse-ai-wait-ready.sh {
      cfg_host = if lib.hasInfix ":" cfg.host then "[${cfg.host}]" else cfg.host;
      toString_cfg_port = toString cfg.port;
    };
  };
  protectedEnvironment = {
    APP_DATA_DIR = stateDir;
    AUDIO_MUSE_LISTENER_ID = config.networking.hostName;
    AUDIOMUSE_HOST = cfg.host;
    AUDIOMUSE_PORT = toString cfg.port;
    BACKUP_DIR = "${stateDir}/backups";
    DATABASE_TYPE = "postgres";
    DISABLE_FLASK_RESTART = "false";
    IVF_DISK_CACHE_DIR = "${cacheDir}/ivf";
    NUMBA_CACHE_DIR = "${cacheDir}/numba";
    ORT_DISABLE_AVX512 = "1";
    ORT_DISABLE_MEMORY_PATTERN_OPTIMIZATION = "1";
    ORT_FORCE_SHARED_PROVIDER = "1";
    PLUGIN_ALLOW_PIP = "false";
    PLUGINS_DIR = "${stateDir}/plugins";
    POSTGRES_DB = cfg.database.name;
    POSTGRES_HOST = postgresSocket;
    POSTGRES_PASSWORD = "";
    POSTGRES_PORT = toString config.services.postgresql.settings.port;
    POSTGRES_USER = cfg.database.name;
    RESTORE_LOG_DIR = "${stateDir}/backups";
    SUPERVISOR_CONF = supervisorConfig;
    SUPERVISORCTL_CMD = "${pkgs.python3Packages.supervisor}/bin/supervisorctl";
    TEMP_DIR = "${cacheDir}/temp-audio";
  };
  overriddenProtectedEnvironment = lib.intersectLists (builtins.attrNames protectedEnvironment) (
    builtins.attrNames cfg.extraEnvironment
  );
  serviceLauncher = pkgs.writeShellScript "audiomuse-ai-start" (
    (import ../../lib/render-text.nix) ./scripts/audiomuse-ai-start.sh {
      lib_concatMapStringsSep_n_name_export_name_lib_escapeShellAr = lib.concatMapStringsSep "\n" (
        name: "export ${name}=${lib.escapeShellArg protectedEnvironment.${name}}"
      ) (builtins.attrNames protectedEnvironment);
      pkgs_python3Packages_supervisor = pkgs.python3Packages.supervisor;
      inherit supervisorConfig;
    }
  );
in
{
  options.services.audiomuse-ai = {
    enable = lib.mkEnableOption "native AudioMuse-AI music discovery";
    package = lib.mkPackageOption homelabPkgs "audiomuse-ai" { };
    user = lib.mkOption {
      type = lib.types.str;
      default = "audiomuse";
      description = "System user and PostgreSQL role used by AudioMuse-AI.";
    };
    group = lib.mkOption {
      type = lib.types.str;
      default = "audiomuse";
      description = "Primary group used by AudioMuse-AI.";
    };
    host = lib.mkOption {
      type = lib.types.enum [
        "127.0.0.1"
        "::1"
        "localhost"
      ];
      default = "127.0.0.1";
      description = "Address for the unauthenticated AudioMuse-AI backend listener.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 8000;
      description = "Port for the AudioMuse-AI backend listener.";
    };
    environmentFile = lib.mkOption {
      # Keep this as a string: lib.types.path can copy a caller-provided
      # secret file into the Nix store while evaluating the configuration.
      type = lib.types.nullOr runtimePath;
      default = null;
      description = "Runtime environment file containing AudioMuse-AI secrets.";
    };
    extraEnvironment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      description = "Non-secret environment variables passed to every AudioMuse-AI role.";
    };
    stateDirectory = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z0-9_.-]+";
      default = "audiomuse-ai";
      description = "Name below /var/lib used for persistent application and plugin data.";
    };
    cacheDirectory = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z0-9_.-]+";
      default = "audiomuse-ai";
      description = "Name below /var/cache used for replaceable analysis data.";
    };
    database = {
      name = lib.mkOption {
        type = lib.types.strMatching "[A-Za-z0-9_-]+";
        default = "audiomusedb";
        description = "Local PostgreSQL database name.";
      };
      package = lib.mkOption {
        type = lib.types.nullOr lib.types.package;
        default = null;
        description = "Optional explicit shared PostgreSQL package selection. Null retains the native server package and existing deployment policy; changing database major versions requires an operator migration.";
      };
    };
    resources = {
      cpuQuota = lib.mkOption {
        type = lib.types.str;
        default = "800%";
        description = "systemd CPUQuota for the complete AudioMuse-AI process group.";
      };
      memoryMax = lib.mkOption {
        type = lib.types.str;
        default = "12G";
        description = "systemd MemoryMax for the complete AudioMuse-AI process group.";
      };
      tasksMax = lib.mkOption {
        type = lib.types.ints.positive;
        default = 1024;
        description = "Maximum process and thread count for AudioMuse-AI.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = selectedPostgresSocket != null;
        message = "AudioMuse-AI requires a canonical filesystem PostgreSQL socket directory.";
      }
      {
        assertion =
          cfg.environmentFile == null
          || (
            !(lib.hasPrefix "/nix/store" cfg.environmentFile)
            && !(lib.hasInfix "//" cfg.environmentFile)
            && !(lib.hasInfix "/../" "${cfg.environmentFile}/")
            && !(lib.hasInfix "/./" "${cfg.environmentFile}/")
          );
        message = "services.audiomuse-ai.environmentFile must be a normalized runtime path outside the Nix store.";
      }
      {
        assertion = overriddenProtectedEnvironment == [ ];
        message = "services.audiomuse-ai.extraEnvironment cannot override protected settings: ${lib.concatStringsSep ", " overriddenProtectedEnvironment}";
      }
      {
        assertion = cfg.user != "root" && cfg.user != "0" && cfg.group != "root" && cfg.group != "0";
        message = "services.audiomuse-ai must run with a non-root user and group.";
      }
    ];

    users.groups.${cfg.group} = { };
    users.users.${cfg.user} = {
      isSystemUser = true;
      inherit (cfg) group;
      home = stateDir;
      createHome = false;
    };

    services.postgresql = {
      enable = true;
      package = lib.mkIf (cfg.database.package != null) cfg.database.package;
      ensureDatabases = [ cfg.database.name ];
      ensureUsers = [
        {
          name = cfg.database.name;
          ensureDBOwnership = true;
        }
      ];
      identMap = ''
        audiomuse-ai ${cfg.user} ${cfg.database.name}
      '';
      authentication = lib.mkBefore ''
        local ${cfg.database.name} ${cfg.database.name} peer map=audiomuse-ai
      '';
    };

    homelab.profiles.desktop.backgroundUnits = [ "audiomuse-ai" ];

    systemd.services.audiomuse-ai = {
      description = "AudioMuse-AI music discovery";
      wantedBy = [ "multi-user.target" ];
      requires = postgresqlUnits;
      after = postgresqlUnits;
      environment = cfg.extraEnvironment;
      path = [ config.services.postgresql.package ];
      serviceConfig = {
        Type = "simple";
        User = cfg.user;
        Group = cfg.group;
        # Set module-owned safety and topology values after EnvironmentFile is
        # loaded so runtime secret files cannot weaken these invariants.
        ExecStart = serviceLauncher;
        ExecStartPost = lib.getExe readiness;
        EnvironmentFile = lib.optional (cfg.environmentFile != null) cfg.environmentFile;
        Restart = "on-failure";
        RestartSec = "10s";
        TimeoutStartSec = "150s";
        TimeoutStopSec = "90s";

        StateDirectory = cfg.stateDirectory;
        StateDirectoryMode = "0700";
        CacheDirectory = cfg.cacheDirectory;
        CacheDirectoryMode = "0700";
        RuntimeDirectory = "audiomuse-ai";
        RuntimeDirectoryMode = "0700";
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

        CPUQuota = cfg.resources.cpuQuota;
        CPUWeight = 25;
        IOWeight = 25;
        MemoryMax = cfg.resources.memoryMax;
        Nice = 10;
        TasksMax = cfg.resources.tasksMax;
      };
    };
  };
}
