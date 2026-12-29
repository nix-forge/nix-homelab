# The module owns recovery and health declarations for its private gateway.
{
  class = "optional";
  title = "Maintainerr";
  description = "Suggests watched media to clean up";
  group = "Automation";
  icon = "maintainerr";
  nativeService = false;
  # Its unit has a dedicated sandbox and name.
  sandbox = false;
  sso.gate = "recommended";
  facts = { config, url, ... }: {
    units = [ "homelab-maintainerr" ];
    web = {
      upstream = url "127.0.0.1" config.homelab.optional.maintainerr.port;
      # The gateway validates the Host name it was configured with.
      upstreamHostHeader = true;
    };
  };
}
