{
  class = "optional";
  title = "Mealie";
  description = "Recipes, meal plans and shopping lists";
  group = "Household";
  icon = "mealie";
  tier = "interactive";
  sso = {
    gate = "recommended";
    oidc = true;
    clientPaths = [ "/api" ];
  };
  widget = {
    type = "mealie";
    secrets = [ "key" ];
    settings.version = 2;
  };
  facts =
    {
      config,
      lib,
      url,
      ...
    }:
    let
      native = config.services.mealie;
      address = url native.listenAddress native.port;
    in
    {
      state = [ "/var/lib/mealie" ];
      databases = lib.optional native.database.createLocally "mealie";
      endpoint = {
        url = address;
        healthUrl = "${address}/api/app/about";
      };
      web = {
        maxBodySize = "100m";
        # A new installation has a published default administrator password. Set
        # this to "app" after changing it.
        authentication = "none";
      };
    };
}
