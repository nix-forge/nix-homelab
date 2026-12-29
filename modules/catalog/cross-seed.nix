{
  class = "optional";
  title = "cross-seed";
  description = "Finds matching torrents on other trackers";
  group = "Automation";
  icon = "cross-seed";
  media = "writer";
  tier = "background";
  vpn = {
    default = true;
    reaches = [
      "lidarr"
      "prowlarr"
      "qbittorrent"
      "radarr"
      "sonarr"
      "sonarr-anime"
    ];
  };
  facts = { config, url, ... }: {
    state = [ config.services.cross-seed.configDir ];
    endpoint = {
      url = url config.services.cross-seed.settings.host config.services.cross-seed.settings.port;
      monitor = false;
      description = "cross-seed API; configure an authenticated health probe on the host";
    };
  };
}
