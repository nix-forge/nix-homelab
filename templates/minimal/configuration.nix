{ modulesPath, ... }: {
  imports = [ "${modulesPath}/virtualisation/qemu-vm.nix" ];

  networking.hostName = "homelab";
  system.stateVersion = "26.05";

  homelab = {
    profiles.media.enable = true;
    # On a real host, also list the media disk in storage.requiredMounts.
    storage.rootDir = "/srv/media";
    apps.qbittorrent.vpn.enable = false;
  };

  # Add a real media mount, VPN policy, private HTTPS, backups and the readiness
  # gate before using this with production data. See docs/quick-start.md.
}
