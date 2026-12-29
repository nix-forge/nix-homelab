{
  class = "core";
  title = "Seerr";
  description = "Request a movie or show";
  group = "Media";
  icon = "seerr";
  integration = "seerr";
  tier = "interactive";
  sso = {
    gate = "possible";
    clientPaths = [ "/api/v1" ];
  };
  widget = {
    type = "seerr";
    secrets = [ "key" ];
  };
  facts =
    {
      config,
      lib,
      firstVisitor,
      url,
      settings,
      ...
    }:
    let
      address = url "127.0.0.1" config.services.seerr.port;
      policy = settings "seerr";
    in
    {
      state = [ config.services.seerr.configDir ];
      endpoint = {
        url = address;
        healthUrl = "${address}/api/v1/status";
      };
      web = firstVisitor "seerr";
      checks = [
        {
          assertion =
            (policy.login or { }) != { }
            && (policy.libraries or [ ]) != [ ]
            && (policy.main or { }) != { }
            && lib.any (manager: (policy.${manager} or { }) != { }) [
              "radarr"
              "sonarr"
            ];
          message = "Production readiness requires configured Seerr integration policy for login, libraries, requests, and a media manager.";
        }
      ];
    };
}
