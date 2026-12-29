# `homelab-vpn-status`: whether the VPN is connected and which applications use it.
#
# Applications in the VPN have no other network, so there is nothing to detect
# here but an outage: while the tunnel is down, they are offline.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.homelab.vpn;
  inherit (config.homelab.operations) monitoring;
  monitored = config.homelab.operations.enable && monitoring.enable && monitoring.health.enable;
  routed = lib.filterAttrs (
    name: entry: entry ? vpn && config.homelab.catalog.${name}.enable
  ) (import ../catalog.nix).all;
  titles =
    confined:
    lib.mapAttrsToList (_: entry: entry.title) (
      lib.filterAttrs (name: _: isConfined name == confined) routed
    );
  isConfined =
    name:
    let
      settings = config.homelab.apps.${name} or config.homelab.optional.apps.${name};
    in
    # Proxy-only Prowlarr reaches the Internet through the VPN alone.
    settings.vpn.enable || (name == "prowlarr" && settings.proxyOnly);
  # The module installs its commands but offers no option for their packages.
  command =
    name:
    lib.getExe' (lib.findFirst (
      package: lib.getName package == name
    ) (throw "Wyrmhole no longer installs ${name}") config.environment.systemPackages) name;
  specification = pkgs.writeText "homelab-vpn-status.json" (
    builtins.toJSON {
      namespace = cfg.namespace.name;
      unit = "wireguard-${cfg.interface.name}.service";
      doctor = command "wyrmhole-doctor";
      run = command "wyrmhole-run";
      getent = lib.getExe pkgs.getent;
      curl = lib.getExe pkgs.curl;
      inherit (cfg.status) maxHandshakeAge host addressUrl;
      inside = titles true;
      outside = titles false;
    }
  );
in
{
  options.homelab.vpn.status = {
    package = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      description = "The homelab-vpn-status command of this host.";
      default = pkgs.writeShellApplication {
        name = "homelab-vpn-status";
        runtimeInputs = [
          pkgs.python3
          config.systemd.package
        ];
        text = ''exec python3 ${../../scripts/vpn/status.py} ${specification} "$@"'';
      };
      defaultText = lib.literalMD "generated from `homelab.vpn`";
    };
    host = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z0-9.-]+";
      default = "example.com";
      description = "Public name looked up through the resolvers of the VPN.";
    };
    addressUrl = lib.mkOption {
      type = lib.types.strMatching "https://[A-Za-z0-9./-]+";
      default = "https://api.ipify.org/";
      description = "Page that answers with the visitor's IPv4 address. Only `homelab-vpn-status --address` contacts it, through the VPN.";
    };
    maxHandshakeAge = lib.mkOption {
      type = lib.types.ints.positive;
      default = 180;
      description = "Age in seconds from which the last WireGuard handshake counts as a lost connection.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ cfg.status.package ];
    # Reports an outage through the operational health check, like any other job.
    systemd.services.homelab-vpn-status = lib.mkIf monitored {
      description = "Report whether the VPN is connected";
      startAt = "*:0/5";
      # The target follows the peer units too; the interface alone has no peer.
      after = [ "wireguard-${cfg.interface.name}.target" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe cfg.status.package;
        TimeoutStartSec = "2min";
      };
    };
  };
}
