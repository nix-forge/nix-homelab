{
  class = "core";
  title = "Lidarr";
  description = "Finds and organizes music";
  group = "Automation";
  icon = "lidarr";
  integration = "lidarr";
  media = "manager";
  tier = "background";
  # Default folder below the library root, and the player library it becomes.
  library = {
    folder = "music";
    title = "Music";
    type = "music";
  };
  sso.gate = "recommended";
  widget = {
    type = "lidarr";
    secrets = [ "key" ];
  };
  vpn = {
    default = true;
    reaches = [
      "jellyfin"
      "nzbget"
      "prowlarr"
      "qbittorrent"
      "sabnzbd"
    ];
  };
  facts =
    { config, servarr, ... }: servarr "lidarr" // { state = [ config.services.lidarr.dataDir ]; };
}
