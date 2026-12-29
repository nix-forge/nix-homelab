# The module owns recovery and health declarations for its PHP and updater jobs.
{
  class = "optional";
  title = "FreshRSS";
  description = "News and blogs in one place";
  group = "Reading";
  icon = "freshrss";
  sso = {
    gate = "possible";
    clientPaths = [
      "/api/greader.php"
      "/api/fever.php"
    ];
  };
  facts =
    {
      config,
      lib,
      url,
      ...
    }:
    let
      inherit (config.services.freshrss) pool;
      app = config.homelab.optional.freshrss;
    in
    {
      units = [
        "freshrss-config"
        "freshrss-updater"
        "homelab-freshrss-bootstrap"
      ]
      ++ lib.optional (pool != null) "phpfpm-${pool}";
      web.upstream = url app.bindAddress app.port;
    };
}
