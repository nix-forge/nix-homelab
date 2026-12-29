{
  class = "optional";
  title = "AdGuard Home";
  description = "Blocks ads and trackers for the whole network";
  group = "Infrastructure";
  icon = "adguard-home";
  tier = "interactive";
  sso.gate = "recommended";
  widget = {
    type = "adguard";
    secrets = [
      "username"
      "password"
    ];
  };
  facts =
    {
      config,
      options,
      lib,
      webAvailability,
      ...
    }:
    let
      native = config.services.adguardhome;
      # New native modules expose the listener through nullable settings, not
      # the deprecated nullable port option. Read their actual declared default.
      nativeAddress = (options.services.adguardhome.settings.type.getSubOptions [ ]).http.address.default;
      address = if native.settings == null then nativeAddress else native.settings.http.address;
      components = lib.splitString ":" address;
      host = lib.removePrefix "[" (lib.removeSuffix "]" (lib.concatStringsSep ":" (lib.init components)));
      settings = if native.settings == null then { } else native.settings;
      users = settings.users or [ ];
    in
    {
      state = [ "/var/lib/AdGuardHome" ];
      endpoint = webAvailability host (lib.toInt (lib.last components));
      web.authentication = if users == [ ] then "none" else "app";
      checks = [
        {
          assertion =
            !native.mutableSettings
            && (settings.dns.upstream_dns or [ ]) != [ ]
            && (settings.dns.bootstrap_dns or [ ]) != [ ]
            && users != [ ]
            && lib.all (
              user:
              (user.name or "") != ""
              && builtins.match "\\$2[aby]\\$[0-9][0-9]\\$[./A-Za-z0-9]{53}" (user.password or "") != null
            ) users;
          message = "Production readiness requires explicit AdGuard Home upstream, bootstrap, bcrypt users, and immutable settings.";
        }
      ];
    };
}
