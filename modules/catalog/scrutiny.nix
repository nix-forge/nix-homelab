{
  class = "optional";
  title = "Scrutiny";
  description = "Disk health and failure warnings";
  group = "Infrastructure";
  icon = "scrutiny";
  sso.gate = "recommended";
  widget = {
    type = "scrutiny";
    settings.highlight.failed.numeric = [
      {
        level = "danger";
        when = "gt";
        value = 0;
      }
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
      native = config.services.scrutiny;
      inherit (native.settings.web) listen;
    in
    {
      state = [ "/var/lib/scrutiny" ] ++ lib.optional native.influxdb.enable "/var/lib/influxdb2";
      writers =
        lib.optional native.influxdb.enable "influxdb2.service"
        ++ lib.optionals native.collector.enable [
          "scrutiny-collector.service"
          "scrutiny-collector.timer"
        ];
      endpoint.url = "${url listen.host listen.port}${listen.basepath}";
      # Scrutiny has no login of its own.
      web = {
        upstream = url listen.host listen.port;
        authentication = "none";
      };
      checks = [
        {
          assertion =
            native.collector.enable
            && (
              let
                devices = native.collector.settings.allow_listed_devices or [ ];
              in
              devices != [ ] && lib.all (lib.hasPrefix "/dev/disk/by-id/") devices
            );
          message = "Production readiness requires an enabled Scrutiny collector and device allowlist.";
        }
      ];
    };
}
