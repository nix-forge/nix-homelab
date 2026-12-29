{
  class = "optional";
  title = "Vaultwarden";
  description = "Passwords for the whole household";
  group = "Household";
  icon = "vaultwarden";
  tier = "interactive";
  sso = {
    gate = "unsuitable";
    reason = "Bitwarden's browser extensions and phone apps cannot complete the sign-on page. Vaultwarden encrypts each vault with its owner's own password.";
  };
  facts =
    {
      config,
      lib,
      url,
      ...
    }:
    let
      native = config.services.vaultwarden;
      address = url native.config.ROCKET_ADDRESS native.config.ROCKET_PORT;
    in
    {
      state = [
        "/var/lib/${
          if lib.versionOlder config.system.stateVersion "24.11" then "bitwarden_rs" else "vaultwarden"
        }"
      ];
      databases = lib.optional native.configurePostgres "vaultwarden";
      endpoint = {
        url = address;
        healthUrl = "${address}/alive";
      };
      web.maxBodySize = "525m";
      checks = [
        {
          assertion = config.homelab.catalog.vaultwarden.web.publicUrl != null;
          message = "Vaultwarden needs an HTTPS site: browsers refuse the encryption it uses on plain HTTP.";
        }
      ];
    };
}
