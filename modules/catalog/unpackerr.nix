{
  class = "optional";
  title = "Unpackerr";
  description = "Extracts finished downloads";
  group = "Automation";
  icon = "unpackerr";
  media = "writer";
  tier = "background";
  facts = { config, lib, ... }: {
    checks = [
      {
        assertion = lib.any (name: (config.services.unpackerr.settings.${name} or [ ]) != [ ]) [
          "sonarr"
          "radarr"
          "lidarr"
          "readarr"
          "whisparr"
          "folder"
        ];
        message = "Production readiness requires at least one explicit Unpackerr manager or watch-folder.";
      }
    ];
  };
}
