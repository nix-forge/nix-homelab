{
  class = "core";
  title = "SABnzbd";
  description = "Usenet downloads";
  group = "Automation";
  icon = "sabnzbd";
  media = "downloader";
  tier = "background";
  sso.gate = "recommended";
  widget = {
    type = "sabnzbd";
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
      statePath,
      runtimePaths,
      ...
    }:
    {
      state = [ (statePath config.services.sabnzbd.stateDir) ];
      endpoint.url = url config.services.sabnzbd.settings.misc.host config.homelab.apps.sabnzbd.port;
      # Other secret files may hold only provider accounts.
      web.authentication = if config.homelab.credentials.generated ? "sabnzbd.ini" then "app" else "none";
      checks = [
        {
          assertion = runtimePaths config.services.sabnzbd.secretFiles;
          message = "Production readiness requires SABnzbd secretFiles with Web UI, API, and provider credentials.";
        }
      ];
    };
}
