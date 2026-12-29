{
  class = "optional";
  title = "Immich";
  description = "Photos and videos from your phones";
  group = "Household";
  icon = "immich";
  sso = {
    gate = "unsuitable";
    oidc = true;
    reason = "Immich's phone app shares the website's paths. Use its native OIDC login instead.";
  };
  widget = {
    type = "immich";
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
      native = config.services.immich;
      address = url native.host native.port;
    in
    {
      units = [
        "immich-server"
      ]
      ++ lib.optional native.machine-learning.enable "immich-machine-learning";
      state = lib.unique [
        "/var/lib/immich"
        native.mediaLocation
      ];
      databases = lib.optional (
        native.database.enable && lib.hasPrefix "/" native.database.host
      ) native.database.name;
      endpoint = {
        url = address;
        healthUrl = "${address}/api/server/ping";
      };
      web = {
        streaming = true;
        maxBodySize = "50g";
        authentication = "setup";
      };
    };
}
