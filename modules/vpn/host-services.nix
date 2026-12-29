# Lets confined applications use selected services of this host.
#
# The namespace has no route to the host. Wyrmhole listens on the same
# loopback address inside the namespace and hands each connection to a proxy
# outside it, which can reach that one port and nothing else. Every process in
# the namespace can use these ports, so list only services that authenticate.
{ config, lib, ... }:
let
  cfg = config.homelab.vpn;
in
{
  options.homelab.vpn.hostServices = lib.mkOption {
    default = { };
    example = lib.literalExpression "{ sonarr.port = 8989; }";
    description = "Loopback services of this host that applications inside the VPN may use, at the same 127.0.0.1 address and port. Connections the catalog knows about are added automatically.";
    type = lib.types.attrsOf (
      lib.types.submodule {
        options.port = lib.mkOption {
          type = lib.types.port;
          description = "TCP port on 127.0.0.1, both on the host and inside the VPN.";
        };
      }
    );
  };

  config = lib.mkIf cfg.enable {
    services.wyrmhole.namespaces.${cfg.namespace.name}.connectToHost.tcp = lib.unique (
      map (service: service.port) (lib.attrValues cfg.hostServices)
    );
  };
}
