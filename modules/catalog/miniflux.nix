# The module owns recovery and health declarations for its bootstrap jobs.
{
  class = "optional";
  title = "Miniflux";
  description = "News and blogs without the noise";
  group = "Reading";
  icon = "miniflux";
  tier = "interactive";
  sso = {
    gate = "possible";
    oidc = true;
    clientPaths = [
      "/v1"
      "/fever"
      "/reader/api/0"
      "/accounts/ClientLogin"
    ];
  };
  facts = { config, lib, ... }: {
    units =
      lib.optional (
        config.homelab.optional.miniflux.adminCredentialsFile == null
      ) "homelab-miniflux-credentials"
      ++ lib.optional (config.homelab.optional.miniflux.initialFeeds != [ ]) "homelab-miniflux-bootstrap"
      ++ [ "miniflux" ];
    web.upstream = "http://${config.services.miniflux.config.LISTEN_ADDR}";
  };
}
