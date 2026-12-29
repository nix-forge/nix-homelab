# A household media server on a private network: connected applications, one
# HTTPS address each, a sign-on page and a dashboard. Import it beside the
# host's hardware, disks and secrets, and replace the example.org values.
{ config, ... }:
let
  domain = "home.example.org";
in
{
  homelab = {
    profiles.media.enable = true;
    # One password each, shown by `sudo homelab-credentials`.
    people = {
      alice.administrator = true;
      sam = { };
    };
    # Connects the applications and creates their internal keys and first
    # passwords. `sudo homelab-credentials` shows where to sign in.
    integrations.automatic.enable = true;
    optional = {
      quality.enable = true;
      apps.vaultwarden.enable = true;
    };
    storage = {
      rootDir = "/mnt/homelab/media";
      requiredMounts = [ "/mnt/homelab" ];
    };
    # The WireGuard file of the VPN provider, readable only by root. To accept
    # direct peer traffic instead, set apps.qbittorrent.vpn.enable = false.
    vpn = {
      enable = true;
      configFile = "/var/lib/homelab-vpn.conf";
    };

    operations = {
      enable = true;
      monitoring.enable = true;
      dashboard = {
        enable = true;
        exposeViaLanHttps = true;
        widgets.reuseIntegrationKeys = true;
      };
      lanHttps = {
        enable = true;
        inherit domain;
        certificateHost = domain;
        listenAddresses = [
          "127.0.0.1"
          "192.168.1.10"
        ];
        allowedCIDRs = [
          "127.0.0.0/8"
          "192.168.1.0/24"
        ];
        publishApps = true;
        sso.enable = true;
      };
    };
  };

  security.acme = {
    acceptTerms = true;
    defaults.email = "admin@example.org";
    certs.${domain} = {
      inherit (config.services.nginx) group;
      extraDomainNames = [ "*.${domain}" ];
      dnsProvider = "cloudflare";
      credentialFiles.CF_DNS_API_TOKEN_FILE = "/run/secrets/dns-token";
    };
  };

  # Admit only the home network. Do not open port 443 on every interface.
  networking.nftables.enable = true;
  networking.firewall.extraInputRules = ''
    ip saddr 192.168.1.0/24 tcp dport 443 accept
  '';
}
