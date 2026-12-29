{
  class = "optional";
  title = "Karakeep";
  description = "Save links, notes and pages for later";
  group = "Reading";
  icon = "karakeep";
  sso = {
    gate = "possible";
    oidc = true;
    clientPaths = [ "/api" ];
  };
  facts = { config, webAvailability, ... }: {
    units = [
      "homelab-karakeep-secrets"
      "karakeep-init"
      "karakeep-web"
      "karakeep-workers"
      "karakeep-browser"
      "meilisearch"
    ];
    # Meilisearch holds a rebuildable index, so it is stopped but not copied.
    state = [ "/var/lib/karakeep" ];
    endpoint = webAvailability "127.0.0.1" config.homelab.optional.karakeep.port;
    web = {
      maxBodySize = "100m";
      # Sign-up stays open until the host closes it.
      authentication =
        if (config.homelab.optional.karakeep.extraEnvironment.DISABLE_SIGNUPS or "false") == "true" then
          "app"
        else
          "setup";
    };
  };
}
