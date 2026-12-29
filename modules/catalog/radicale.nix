{
  class = "optional";
  title = "Radicale";
  description = "Shared calendars and contacts";
  group = "Household";
  icon = "radicale";
  tier = "interactive";
  sso = {
    gate = "unsuitable";
    reason = "Calendar and contact apps sign in with Radicale's own accounts on the website's paths.";
  };
  facts =
    {
      config,
      lib,
      url,
      ...
    }:
    let
      native = config.services.radicale.settings;
      listener = builtins.match "(.*):([0-9]+)" (lib.head (native.server.hosts or [ "127.0.0.1:5232" ]));
      address = url (lib.head listener) (lib.last listener);
    in
    {
      state = [ (native.storage.filesystem_folder or "/var/lib/radicale") ];
      endpoint = {
        url = address;
        healthUrl = "${address}/.web/";
      };
      checks = [
        {
          assertion = config.homelab.optional.radicale.usersFile != null;
          message = "Production readiness requires Radicale accounts in homelab.optional.radicale.usersFile.";
        }
      ];
    };
}
