{
  class = "optional";
  title = "FlareSolverr";
  description = "Answers browser challenges for search sources";
  group = "Automation";
  icon = "flaresolverr";
  vpn = {
    default = true;
    reaches = [ ];
  };
  facts = { config, url, ... }: {
    endpoint.url = url (import ../lib/vpn-address.nix config
      config.homelab.optional.apps.flaresolverr
    ) config.services.flaresolverr.port;
  };
}
