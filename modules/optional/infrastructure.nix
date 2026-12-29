{ config, lib, ... }:
let
  enabled = name: config.homelab.optional.apps.${name}.enable;
in
{
  config = lib.mkMerge [
    (lib.mkIf (enabled "adguardhome") {
      services.adguardhome = {
        openFirewall = lib.mkDefault false;
        allowDHCP = lib.mkDefault false;
        settings.http.address = lib.mkDefault "127.0.0.1:3000";
        settings.dns = {
          bind_hosts = lib.mkDefault [ "127.0.0.1" ];
          # 5353 belongs to multicast DNS, which Avahi and browsers use.
          port = lib.mkDefault 5354;
        };
      };
    })
    (lib.mkIf (enabled "scrutiny") {
      services.scrutiny = {
        openFirewall = lib.mkDefault false;
        settings.web = {
          listen = {
            host = lib.mkDefault "127.0.0.1";
            port = lib.mkDefault 8083;
          };
          influxdb.host = lib.mkDefault "127.0.0.1";
        };
        # Without readings the page stays empty.
        collector = {
          enable = lib.mkDefault true;
          schedule = lib.mkDefault "daily";
          # Let sleeping drives sleep.
          settings.commands.metrics_smart_args = lib.mkDefault "--xall --json --nocheck=standby";
        };
      };
      services.smartd = lib.mkIf config.services.scrutiny.collector.enable {
        defaults.monitored = lib.mkDefault "-a -n standby,q";
        # Memory cards and virtual disks have no such readings.
        extraOptions = [ "--quit=never" ];
      };
      services.influxdb2.settings.http-bind-address = lib.mkIf config.services.scrutiny.influxdb.enable (
        lib.mkDefault "127.0.0.1:8086"
      );
    })
  ];
}
