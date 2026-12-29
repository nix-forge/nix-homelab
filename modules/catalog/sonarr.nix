{
  class = "core";
  title = "Sonarr";
  description = "Finds and organizes TV series";
  group = "Automation";
  icon = "sonarr";
  integration = "sonarr";
  media = "manager";
  tier = "background";
  # Default folder below the library root, and the player library it becomes.
  library = {
    folder = "tv";
    title = "Shows";
    type = "tvshows";
  };
  sso.gate = "recommended";
  widget = {
    type = "sonarr";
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
    { config, servarr, ... }: servarr "sonarr" // { state = [ config.services.sonarr.dataDir ]; };
}
