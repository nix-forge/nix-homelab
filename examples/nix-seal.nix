# Import in a host that already imports and configures nix-seal.
# Create each secret with `nix-seal set NAME --to HOST`.
{ config, ... }: {
  nixSeal.secrets = {
    "homelab-vpn-private-key" = {
      restartUnits = [ "wireguard-${config.homelab.vpn.interface.name}.service" ];
    };
    "homelab-qbittorrent-webui" = {
      restartUnits = [ "qbittorrent.service" ];
    };
  };
  homelab.vpn.interface.privateKeyFile = config.nixSeal.secrets."homelab-vpn-private-key".path;
  homelab.apps.qbittorrent.credentialsFile = config.nixSeal.secrets."homelab-qbittorrent-webui".path;
  systemd.services."wireguard-${config.homelab.vpn.interface.name}" = {
    after = [ "nix-seal.service" ];
    requires = [ "nix-seal.service" ];
  };
  systemd.services.qbittorrent = {
    after = [ "nix-seal.service" ];
    requires = [ "nix-seal.service" ];
  };
}
