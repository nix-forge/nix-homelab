{
  class = "optional";
  title = "Komga";
  description = "Read comics and ebooks";
  group = "Reading";
  icon = "komga";
  media = "reader";
  tier = "interactive";
  sso = {
    gate = "possible";
    oidc = true;
    clientPaths = [
      "/api"
      "/opds"
    ];
  };
  widget = {
    type = "komga";
    secrets = [
      "username"
      "password"
    ];
    settings.version = 2;
  };
  facts = { config, webAvailability, ... }: {
    state = [ config.services.komga.stateDir ];
    endpoint = webAvailability "127.0.0.1" config.services.komga.settings.server.port;
    web = {
      streaming = true;
      authentication = "setup";
    };
  };
}
