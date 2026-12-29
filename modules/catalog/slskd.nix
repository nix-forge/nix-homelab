{
  class = "core";
  title = "Soulseek";
  description = "Music sharing network client";
  group = "Automation";
  icon = "slskd";
  tier = "background";
  sso.gate = "recommended";
  widget = {
    type = "slskd";
    secrets = [ "key" ];
  };
  vpn = {
    default = true;
    reaches = [ ];
  };
  facts =
    {
      config,
      lib,
      url,
      ...
    }:
    let
      app = config.homelab.apps.slskd;
    in
    {
      # The default download directory sits inside the state directory. Transfers
      # are not recovery data, so only a separate download path makes it eligible.
      state = lib.optional (
        !lib.any (lib.hasPrefix "/var/lib/slskd/") [
          app.downloadsDir
          app.incompleteDir
        ]
      ) "/var/lib/slskd";
      endpoint = {
        url = url (
          if app.vpn.enable then config.homelab.vpn.namespace.bindAddress else "127.0.0.1"
        ) app.webPort;
        conditions = [ "[STATUS] == any(200, 302, 401)" ];
      };
    };
}
