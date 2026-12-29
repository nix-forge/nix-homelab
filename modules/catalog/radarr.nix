{
  class = "core";
  title = "Radarr";
  description = "Finds and organizes movies";
  group = "Automation";
  icon = "radarr";
  integration = "radarr";
  media = "manager";
  tier = "background";
  # Default folder below the library root, and the player library it becomes.
  library = {
    folder = "movies";
    title = "Movies";
    type = "movies";
  };
  sso.gate = "recommended";
  widget = {
    type = "radarr";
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
    { config, servarr, ... }: servarr "radarr" // { state = [ config.services.radarr.dataDir ]; };
}
