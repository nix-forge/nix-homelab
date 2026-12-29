{
  class = "core";
  title = "NZBGet";
  description = "Usenet downloads";
  group = "Automation";
  icon = "nzbget";
  media = "downloader";
  tier = "background";
  # The native module has no openFirewall option.
  firewallOption = false;
  sso.gate = "recommended";
  widget = {
    type = "nzbget";
    secrets = [
      "username"
      "password"
    ];
  };
  vpn = {
    default = true;
    reaches = [ ];
  };
  facts =
    {
      config,
      url,
      runtimePath,
      ...
    }:
    let
      app = config.homelab.apps.nzbget;
    in
    {
      state = [ "/var/lib/nzbget" ];
      endpoint.url = url app.bindAddress app.controlPort;
      checks = [
        {
          assertion = runtimePath app.credentialsFile;
          message = "Production readiness requires an NZBGet credentialsFile outside the Nix store.";
        }
      ];
    };
}
