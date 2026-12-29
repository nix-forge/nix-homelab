{
  class = "optional";
  title = "Kavita";
  description = "Read books, comics and manga";
  group = "Reading";
  icon = "kavita";
  media = "reader";
  tier = "interactive";
  sso = {
    gate = "possible";
    oidc = true;
    clientPaths = [ "/api" ];
  };
  widget = {
    type = "kavita";
    secrets = [ "key" ];
  };
  facts = { config, webAvailability, ... }: {
    state = [ config.services.kavita.dataDir ];
    endpoint = webAvailability "127.0.0.1" config.services.kavita.settings.Port;
    web = {
      streaming = true;
      authentication = "setup";
    };
  };
}
