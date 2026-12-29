{
  class = "core";
  title = "Audiobookshelf";
  description = "Listen to audiobooks and podcasts";
  group = "Reading";
  icon = "audiobookshelf";
  integration = "audiobookshelf";
  media = "reader";
  tier = "interactive";
  sso = {
    gate = "unsuitable";
    oidc = true;
    reason = "Audiobookshelf's phone apps share the website's paths. Use its native OIDC login instead.";
  };
  widget = {
    type = "audiobookshelf";
    secrets = [ "key" ];
  };
  facts =
    {
      config,
      lib,
      firstVisitor,
      url,
      statePath,
      settings,
      ...
    }:
    let
      policy = settings "audiobookshelf";
    in
    {
      state = [ (statePath config.services.audiobookshelf.dataDir) ];
      endpoint.url = url config.services.audiobookshelf.host config.services.audiobookshelf.port;
      web = {
        streaming = true;
        maxBodySize = "4g";
      }
      // firstVisitor "audiobookshelf";
      checks = [
        {
          assertion = lib.all (field: (policy.${field} or { }) != { }) [
            "login"
            "libraries"
            "users"
          ];
          message = "Production readiness requires configured Audiobookshelf integration policy for login, libraries, and users.";
        }
      ];
    };
}
