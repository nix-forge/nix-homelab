{
  class = "optional";
  title = "Pinchflat";
  description = "Archives video channels";
  group = "Automation";
  icon = "pinchflat";
  # Has no option to listen on loopback only.
  firewalled = true;
  media = "writer";
  tier = "background";
  # Video sites often refuse the addresses of VPN providers.
  vpn = {
    default = false;
    note = "Video sites often refuse VPN addresses. Without it, they see the home address.";
    reaches = [ ];
  };
  sso.gate = "recommended";
  facts = { config, webAvailability, ... }: {
    state = [ "/var/lib/pinchflat" ];
    endpoint = webAvailability (import ../lib/vpn-address.nix config
      config.homelab.optional.apps.pinchflat
    ) config.services.pinchflat.port;
    # Its optional basic authentication comes from a private environment file,
    # which evaluation cannot confirm.
    web.authentication = "none";
  };
}
