{
  class = "optional";
  title = "autobrr";
  description = "Reacts to new release announcements";
  group = "Automation";
  icon = "autobrr";
  integration = "autobrr";
  tier = "background";
  sso.gate = "recommended";
  widget = {
    type = "autobrr";
    secrets = [ "key" ];
  };
  vpn = {
    default = true;
    reaches = [
      "lidarr"
      "nzbget"
      "prowlarr"
      "qbittorrent"
      "radarr"
      "sabnzbd"
      "sonarr"
      "sonarr-anime"
    ];
  };
  facts =
    {
      config,
      options,
      lib,
      url,
      job,
      runtimePath,
      ...
    }:
    let
      native = config.services.autobrr;
      address = url native.settings.host native.settings.port;
      filterReady =
        filter:
        let
          values = filter.values or { };
        in
        (filter.indexers or [ ]) != [ ]
        && (filter.actions or { }) != { }
        && (values.max_downloads or 0) > 0
        && (values.max_size or "") != "";
    in
    {
      state = [ "/var/lib/autobrr" ];
      endpoint = {
        url = address;
        healthUrl = "${address}/api/healthz/readiness";
      };
      web.authentication = "setup";
      checks = [
        {
          assertion =
            let
              declared = job "autobrr";
              filters = lib.attrValues (declared.settings.filters or { });
            in
            declared != null
            && runtimePath declared.apiKeyFile
            && (declared.settings.downloadClients or { }) != { }
            && filters != [ ]
            && lib.all filterReady filters
            && (
              !(options.services.autobrr ? secretFile && (options.services.autobrr.secretFile.visible or true))
              || runtimePath native.secretFile
            );
          message = "Production readiness requires configured autobrr clients, bounded filters, and runtime secrets.";
        }
      ];
    };
}
