{
  class = "core";
  title = "Prowlarr";
  description = "Manages the search sources used by the other apps";
  group = "Automation";
  icon = "prowlarr";
  integration = "prowlarr";
  sso.gate = "recommended";
  widget = {
    type = "prowlarr";
    secrets = [ "key" ];
  };
  vpn = {
    default = true;
    reaches = [
      "flaresolverr"
      "lidarr"
      "radarr"
      "sonarr"
      "sonarr-anime"
    ];
  };
  facts =
    { config, servarr, ... }: servarr "prowlarr" // { state = [ config.services.prowlarr.dataDir ]; };
}
