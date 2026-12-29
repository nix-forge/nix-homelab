{
  class = "core";
  title = "Bazarr";
  description = "Downloads subtitles for movies and shows";
  group = "Automation";
  icon = "bazarr";
  integration = "bazarr";
  media = "subtitles";
  tier = "background";
  sso.gate = "recommended";
  widget = {
    type = "bazarr";
    secrets = [ "key" ];
  };
  vpn = {
    default = true;
    reaches = [
      "radarr"
      "sonarr"
      "sonarr-anime"
    ];
  };
  facts =
    {
      config,
      lib,
      url,
      job,
      bazarrLogin,
      runtimePath,
      ...
    }:
    let
      inherit (config.services.bazarr.settings) general;
      address = import ../lib/vpn-address.nix config config.homelab.apps.bazarr;
    in
    {
      state = [ config.services.bazarr.dataDir ];
      endpoint.url =
        let
          segments = lib.filter (segment: segment != "") (lib.splitString "/" (general.base_url or ""));
        in
        url address general.port + lib.concatMapStrings (segment: "/${segment}") segments;
      # Bazarr starts without a login. A website login job supplies one.
      web.upstream = url address general.port;
      web.authentication = if bazarrLogin then "app" else "none";
      checks = [
        {
          assertion =
            let
              declared = job "bazarr";
            in
            declared != null && runtimePath declared.apiKeyFile && declared.settings != { };
          message = "Production readiness requires configured Bazarr integration settings and a runtime API key.";
        }
      ];
    };
}
