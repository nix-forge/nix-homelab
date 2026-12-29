{
  class = "optional";
  title = "Shelfmark";
  description = "Find and request books";
  group = "Reading";
  icon = "shelfmark";
  media = "writer";
  tier = "background";
  sso.gate = "possible";
  vpn = {
    default = true;
    reaches = [
      "nzbget"
      "prowlarr"
      "qbittorrent"
      "sabnzbd"
    ];
  };
  facts =
    {
      config,
      webAvailability,
      runtimePaths,
      ...
    }:
    let
      native = config.services.shelfmark.environment;
    in
    {
      state = [ native.CONFIG_DIR ];
      endpoint = webAvailability (import ../lib/vpn-address.nix config
        config.homelab.optional.apps.shelfmark
      ) native.FLASK_PORT;
      # Proxy mode believes a header that any client could send.
      web.authentication =
        if
          builtins.elem (native.AUTH_METHOD or "none") [
            "none"
            "proxy"
          ]
        then
          "none"
        else
          "setup";
      checks = [
        {
          assertion = runtimePaths (config.systemd.services.shelfmark.serviceConfig.EnvironmentFile or null);
          message = "Production readiness requires a Shelfmark runtime environment file with authentication and provider credentials.";
        }
      ];
    };
}
