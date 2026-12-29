{ config, lib, ... }:
let
  address = import ../lib/vpn-address.nix config;
  enabled = lib.filter (name: config.homelab.apps.${name}.enable) [
    "sonarr"
    "radarr"
    "lidarr"
  ];
in
{
  services =
    lib.genAttrs enabled (name: {
      settings.server.bindaddress = lib.mkDefault (address config.homelab.apps.${name});
    })
    # Only declared Bazarr settings override those saved through its UI.
    // lib.optionalAttrs config.homelab.apps.bazarr.enable {
      bazarr.settings.general.ip = lib.mkDefault (address config.homelab.apps.bazarr);
    };
  systemd.tmpfiles.settings.homelab-sonarr = lib.mkIf config.homelab.apps.sonarr.enable {
    ${config.services.sonarr.dataDir}.d = {
      mode = "0700";
      inherit (config.services.sonarr) user group;
    };
  };
  systemd.services =
    lib.genAttrs (enabled ++ lib.optional config.homelab.apps.bazarr.enable "bazarr")
      (name: {
        serviceConfig.ReadWritePaths = [ config.services.${name}.dataDir ];
      });
}
