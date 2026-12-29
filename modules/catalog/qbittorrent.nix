{
  class = "core";
  title = "qBittorrent";
  description = "Torrent downloads";
  group = "Automation";
  icon = "qbittorrent";
  media = "downloader";
  tier = "background";
  sso = {
    gate = "recommended";
    clientPaths = [ "/api/v2" ];
  };
  widget = {
    type = "qbittorrent";
    secrets = [ "key" ];
  };
  vpn = {
    default = true;
    reaches = [ ];
  };
  facts =
    {
      config,
      url,
      runtimePath,
      ...
    }:
    let
      app = config.homelab.apps.qbittorrent;
    in
    {
      state = [ config.services.qbittorrent.profileDir ];
      endpoint.url = url app.bindAddress app.webuiPort;
      checks = [
        {
          assertion = runtimePath app.credentialsFile;
          message = "Production readiness requires a qBittorrent credentialsFile outside the Nix store.";
        }
      ];
    };
}
