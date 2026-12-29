# Restart and sandbox defaults that upstream service modules leave out.
{ config, lib, ... }:
let
  # Upstream leaves these stopped after a crash.
  restarted = [
    "bookorbit"
    "cross-seed"
    "mealie"
    "qbittorrent"
    "radicale"
    "redis-immich"
    "redis-paperless"
    "shelfmark"
    "stirling-pdf"
  ];
  # Network services without a sandbox of their own. None of them loads kernel
  # modules, uses hardware or needs a capability.
  sandboxed = [
    "audiobookshelf"
    "autobrr"
    "cross-seed"
    "kavita"
    "lidarr"
    "mealie"
    "nzbget"
    "pinchflat"
    "prowlarr"
    "sabnzbd"
    "seerr"
    "unpackerr"
  ];
  # A unit appears here only once its application is enabled.
  present = lib.filter (
    name:
    lib.any (service: service.enable && builtins.elem name service.units) (
      lib.attrValues config.homelab.catalog
    )
  );
  databases = lib.filter (
    name:
    lib.hasPrefix "redis-" name
    && (config.services.redis.servers.${lib.removePrefix "redis-" name}.enable or false)
  ) restarted;
in
{
  systemd.services = lib.mkMerge [
    (lib.genAttrs (present restarted ++ databases) (_: {
      serviceConfig = {
        Restart = lib.mkDefault "on-failure";
        RestartSec = lib.mkDefault "5s";
      };
    }))
    # It forks, so systemd cannot tell a crash from a normal end.
    (lib.genAttrs (present [ "sabnzbd" ]) (_: {
      serviceConfig = {
        Restart = lib.mkDefault "always";
        RestartSec = lib.mkDefault "5s";
      };
    }))
    (lib.genAttrs (present sandboxed) (_: {
      # Weaker than any upstream default, so a stricter or adapted upstream
      # setting always wins.
      serviceConfig = lib.mapAttrs (_: lib.mkOverride 1200) {
        CapabilityBoundingSet = "";
        LockPersonality = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        RemoveIPC = true;
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_NETLINK"
          "AF_UNIX"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
      };
    }))
  ];
}
