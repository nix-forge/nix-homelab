{
  class = "core";
  title = "Navidrome";
  description = "Listen to your music library";
  group = "Media";
  icon = "navidrome";
  integration = "navidrome";
  media = "reader";
  tier = "interactive";
  sso = {
    gate = "possible";
    clientPaths = [ "/rest" ];
  };
  widget = {
    type = "navidrome";
    secrets = [
      "user"
      "token"
      "salt"
    ];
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
      native = config.services.navidrome.settings;
      policy = settings "navidrome";
    in
    {
      state = [ (native.DataFolder or "/var/lib/navidrome") ];
      endpoint.url = url (native.Address or "0.0.0.0") native.Port;
      web = {
        streaming = true;
      }
      // firstVisitor "navidrome";
      checks = [
        {
          assertion = lib.all (field: (policy.${field} or { }) != { }) [
            "login"
            "users"
          ];
          message = "Production readiness requires configured Navidrome integration policy for login and non-admin users.";
        }
      ];
    };
}
