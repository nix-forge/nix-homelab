{ config, lib, ... }:
let
  cfg = config.homelab.apps.sabnzbd;
in
{
  options.homelab.apps.sabnzbd = {
    port = lib.mkOption {
      type = lib.types.port;
      default = 8080;
      description = "SABnzbd Web UI port.";
    };
  };
  config = lib.mkIf cfg.enable {
    services.sabnzbd = {
      configFile = null;
      settings.misc = {
        host = import ../lib/vpn-address.nix config cfg;
        inherit (cfg) port;
        # SABnzbd refuses unknown Host names while it has no login.
        host_whitelist = lib.mkIf (config.homelab.catalog.sabnzbd.web.publicUrl != null) (
          lib.mkDefault (lib.removePrefix "https://" config.homelab.catalog.sabnzbd.web.publicUrl)
        );
        download_dir = "${config.homelab.storage.downloadsDir}/incomplete/sabnzbd";
        complete_dir = "${config.homelab.storage.downloadsDir}/usenet";
        enable_https_verification = lib.mkDefault true;
        inet_exposure = lib.mkDefault 0;
        max_art_tries = lib.mkDefault 3;
        # Without a limit SABnzbd writes every article to the disk separately.
        # It lowers this one to what the machine can spare.
        cache_limit = lib.mkDefault "1G";
        # Continue by itself once there is space again.
        fulldisk_autoresume = lib.mkDefault true;
        # A film or album never contains a program. Fail such a download, so
        # that the library manager looks for another one.
        action_on_unwanted_extensions = lib.mkDefault 2;
        unwanted_extensions = lib.mkDefault (import ../lib/unwanted-extensions.nix);
        permissions = "0770";
        download_free = "20G";
      };
    };
  };
}
