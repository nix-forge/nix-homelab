{ config, lib, ... }:
let
  catalog = (import ./catalog.nix).core;
  names = builtins.attrNames catalog;
  enabled = lib.filter (name: config.homelab.apps.${name}.enable) names;
  sandboxed = lib.filter (name: catalog.${name}.sandbox or true) enabled;
in
{
  options.homelab.apps = lib.genAttrs names (name: {
    enable = lib.mkEnableOption "${catalog.${name}.title} with homelab defaults";
  });
  config = lib.mkIf (enabled != [ ]) {
    networking.firewall.enable = lib.mkDefault true;
    services = lib.genAttrs enabled (
      name:
      {
        enable = true;
      }
      // lib.optionalAttrs (catalog.${name}.firewallOption or true) {
        openFirewall = lib.mkDefault false;
      }
    );
    systemd.services = lib.genAttrs sandboxed (_: {
      serviceConfig = {
        NoNewPrivileges = lib.mkDefault true;
        PrivateTmp = lib.mkDefault true;
        # Prefer these stronger homelab defaults over the VPN baseline's
        # read-only/full defaults. Native service settings and explicit host
        # overrides still win, as does the VPN strict profile at priority 900.
        ProtectHome = lib.mkOverride 950 true;
        ProtectSystem = lib.mkOverride 950 "strict";
        ProtectKernelTunables = lib.mkDefault true;
        ProtectKernelModules = lib.mkDefault true;
        ProtectControlGroups = lib.mkDefault true;
        RestrictSUIDSGID = lib.mkDefault true;
      };
    });
  };
}
