{
  class = "optional";
  title = "Paperless";
  description = "Scanned letters and documents";
  group = "Household";
  icon = "paperless-ngx";
  sso = {
    gate = "possible";
    oidc = true;
    clientPaths = [ "/api" ];
  };
  widget = {
    type = "paperlessngx";
    secrets = [ "key" ];
  };
  facts =
    {
      config,
      lib,
      webAvailability,
      ...
    }:
    let
      native = config.services.paperless;
    in
    {
      units = [
        "paperless-web"
        "paperless-consumer"
        "paperless-task-queue"
        "paperless-scheduler"
      ];
      state = lib.unique [
        native.dataDir
        native.mediaDir
        native.consumptionDir
      ];
      databases = lib.optional native.database.createLocally "paperless";
      endpoint = webAvailability native.address native.port;
      web = {
        maxBodySize = "512m";
        authentication = if native.passwordFile == null then "setup" else "app";
      };
      checks = [
        {
          assertion = native.exporter.enable;
          message = "Production readiness requires the Paperless document exporter in addition to state backup.";
        }
      ];
    };
}
