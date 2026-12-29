{
  class = "optional";
  title = "Sonarr Anime";
  description = "Finds and organizes anime series";
  group = "Automation";
  icon = "sonarr";
  media = "writer";
  tier = "background";
  # Default folder below the library root, and the player library it becomes.
  library = {
    folder = "anime";
    title = "Anime";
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
    {
      config,
      loginJob,
      url,
      runtimePath,
      ...
    }:
    let
      address = url (import ../lib/vpn-address.nix config
        config.homelab.optional.apps.sonarr-anime
      ) config.services.sonarr-anime.port;
    in
    {
      state = [ "/var/lib/homelab-sonarr-anime" ];
      endpoint.url = address;
      # A new installation has no login until a website login job sets one.
      web.authentication = if loginJob "sonarr-anime" then "app" else "none";
      checks = [
        {
          assertion =
            let
              declared = config.homelab.integration.services.sonarr-anime or null;
            in
            config.homelab.integration.enable
            && declared != null
            && declared.kind == "sonarr"
            && declared.url == address
            && runtimePath declared.apiKeyFile
            && declared.resources != [ ];
          message = "Production readiness requires a separate Sonarr Anime integration job, runtime API key, and resources.";
        }
      ];
    };
}
