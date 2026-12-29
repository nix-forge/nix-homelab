{ lib, config, ... }:
let
  inherit (lib)
    hasInfix
    hasPrefix
    hasSuffix
    mkEnableOption
    mkDefault
    mkIf
    mkOption
    optionalAttrs
    optionals
    removePrefix
    removeSuffix
    types
    ;

  cfg = config.homelab.vpn;
  inherit (config.homelab.apps) qbittorrent;
  fromFile = cfg.configFile != null;
  useIPv4 = cfg.interface.addressIPv4 != null;
  useIPv6 = cfg.interface.addressIPv6 != null;
  namespace = config.services.wyrmhole.namespaces.${cfg.namespace.name};

  # Format IPv6 endpoints; Wyrmhole owns IP and endpoint validation.
  rawEndpoint = if cfg.peer.endpointHost == null then "" else cfg.peer.endpointHost;
  endpointHost =
    if hasPrefix "[" rawEndpoint && hasSuffix "]" rawEndpoint then
      removeSuffix "]" (removePrefix "[" rawEndpoint)
    else
      rawEndpoint;
  endpoint =
    if hasInfix ":" endpointHost then
      "[${endpointHost}]:${toString cfg.peer.endpointPort}"
    else
      "${endpointHost}:${toString cfg.peer.endpointPort}";
  safeRuntimePath =
    path:
    path == null
    || (
      hasPrefix "/" path
      && !(hasPrefix "/nix/store" path)
      && !(hasInfix "/../" "${path}/")
      && !(hasInfix "/./" "${path}/")
      && !(hasInfix "//" path)
      && !(hasInfix ":" path)
      && !(hasInfix "\n" path)
      && !(hasInfix "\r" path)
    );

in
{
  options.homelab.vpn = {
    enable = mkEnableOption "WireGuard confinement for selected homelab services";

    configFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "/run/secrets/vpn.conf";
      description = ''
        Runtime path of the WireGuard file from the VPN provider, readable only
        by root. It replaces the `interface` and `peer` settings of the tunnel;
        `interface.dns` still overrides its resolvers. The file is read when the
        tunnel starts, so mistakes in it are not found when you build.
      '';
    };

    portForwarding = {
      enable = mkEnableOption "" // {
        description = ''
          Ask the VPN provider for a port over NAT-PMP, as Proton VPN offers it,
          and let qBittorrent accept peers on it. The provider chooses the port,
          and qBittorrent restarts when it changes. For a port that stays the
          same, use `homelab.apps.qbittorrent.vpn.allowInbound`.
        '';
      };

      gateway = mkOption {
        type = types.str;
        default = "10.2.0.1";
        description = "Address inside the tunnel that answers NAT-PMP. The default is that of Proton VPN.";
      };
    };

    namespace = {
      name = mkOption {
        type = types.str;
        default = "vpnapps";
        description = "Name of the namespace managed by nix-forge/wyrmhole.";
      };

      bindAddress = mkOption {
        type = types.str;
        readOnly = true;
        default = if cfg.enable then namespace.derived.hostLink.nsAddressIPv4 else "127.0.0.1";
        description = ''
          Service address on the namespace side of the host link. Derived by
          Wyrmhole when enabled; loopback when disabled. This link permits
          host access to declared TCP ports without opening the host firewall.
        '';
      };

      hostIngressPorts.tcp = mkOption {
        type = types.listOf types.port;
        default = [ ];
        description = "TCP ports published to the host. Enabled homelab services add their Web UI ports.";
      };
    };

    interface = {
      name = mkOption {
        type = types.str;
        default = "wg0";
        description = "WireGuard interface name. Must be unique on the host.";
      };

      privateKeyFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "/run/secrets/wireguard-private-key";
        description = "Absolute string path to a root-readable private key outside the Nix store.";
      };

      addressIPv4 = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "10.64.0.2";
        description = "Provider-assigned tunnel IPv4 address, without a prefix length.";
      };

      addressIPv6 = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "fd00::2";
        description = "Provider-assigned tunnel IPv6 address, without a prefix length. Null disables namespace IPv6.";
      };

      dns = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "10.64.0.1" ];
        description = "Literal resolver IPs reachable through the tunnel. DNS containment uses strict mode.";
      };

      mtu = mkOption {
        type = types.nullOr (types.ints.between 1280 65535);
        default = null;
        description = "WireGuard MTU. Null uses 1420, the default of WireGuard. Change only to match the provider or measured path MTU.";
      };
    };

    peer = {
      publicKey = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "VPN peer's WireGuard public key.";
      };

      endpointHost = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Literal public IPv4 or IPv6 peer address. Hostnames are rejected to avoid host-side DNS.";
      };

      endpointPort = mkOption {
        type = types.port;
        default = 51820;
        description = "VPN peer's WireGuard UDP port.";
      };

      persistentKeepalive = mkOption {
        type = types.ints.between 0 65535;
        default = 25;
        description = "WireGuard keepalive interval in seconds. Zero disables keepalives.";
      };

      presharedKeyFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Optional absolute string path to a preshared key outside the Nix store.";
      };
    };

    inboundPorts = {
      tcp = mkOption {
        type = types.listOf types.port;
        default = [ ];
        description = "TCP ports accepted from the tunnel. The VPN provider must forward these ports separately.";
      };

      udp = mkOption {
        type = types.listOf types.port;
        default = [ ];
        description = "UDP ports accepted from the tunnel. The VPN provider must forward these ports separately.";
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion =
          !cfg.portForwarding.enable
          || (qbittorrent.enable && qbittorrent.vpn.enable && !qbittorrent.vpn.allowInbound);
        message = "homelab.vpn.portForwarding gives the assigned port to qBittorrent, which must be enabled, in the VPN and without the fixed port of vpn.allowInbound.";
      }
    ]
    ++ optionals fromFile [
      {
        assertion = safeRuntimePath cfg.configFile;
        message = "homelab.vpn.configFile must be an absolute runtime path outside the Nix store.";
      }
      {
        assertion =
          !useIPv4
          && !useIPv6
          && cfg.interface.privateKeyFile == null
          && cfg.interface.mtu == null
          && cfg.peer.publicKey == null
          && cfg.peer.endpointHost == null
          && cfg.peer.presharedKeyFile == null;
        message = "homelab.vpn.configFile already defines the tunnel. Remove the addresses, key and mtu of homelab.vpn.interface and the homelab.vpn.peer settings, or remove configFile.";
      }
    ]
    ++ optionals (!fromFile) [
      {
        assertion = useIPv4 || useIPv6;
        message = "Set homelab.vpn.configFile to your provider's WireGuard file, or homelab.vpn.interface.addressIPv4 or addressIPv6 to a provider-assigned tunnel address.";
      }
      {
        assertion = cfg.peer.publicKey != null;
        message = "homelab.vpn.peer.publicKey must be set.";
      }
      {
        assertion = cfg.peer.endpointHost != null;
        message = "homelab.vpn.peer.endpointHost must be set.";
      }
      {
        assertion = safeRuntimePath cfg.interface.privateKeyFile && cfg.interface.privateKeyFile != null;
        message = "homelab.vpn.interface.privateKeyFile must be an absolute runtime path outside the Nix store.";
      }
      {
        assertion = safeRuntimePath cfg.peer.presharedKeyFile;
        message = "homelab.vpn.peer.presharedKeyFile must be an absolute runtime path outside the Nix store.";
      }
      {
        assertion = useIPv4 || builtins.all (hasInfix ":") cfg.interface.dns;
        message = "An IPv6-only VPN requires IPv6 DNS servers in homelab.vpn.interface.dns.";
      }
    ];

    services.wyrmhole.namespaces.${cfg.namespace.name} = {
      # Validate every attached service without restricting dynamic VPN peers.
      servicePolicy = "enforced";
      # Strict DNS and endpoint pinning are the module's defaults, for a
      # provider file and for its single-peer shorthand. Either routes all
      # traffic through the peer.
      wireguard = {
        interface = cfg.interface.name;
        inherit (cfg) configFile;
      }
      // optionalAttrs (!fromFile) {
        inherit (cfg.interface) privateKeyFile mtu;
        addresses =
          optionals useIPv4 [ "${cfg.interface.addressIPv4}/32" ]
          ++ optionals useIPv6 [ "${cfg.interface.addressIPv6}/128" ];
        # The assertions above explain missing values better than a type error.
        peer = mkIf (cfg.peer.publicKey != null && cfg.peer.endpointHost != null) {
          inherit (cfg.peer) publicKey presharedKeyFile;
          inherit endpoint;
          persistentKeepalive =
            if cfg.peer.persistentKeepalive == 0 then null else cfg.peer.persistentKeepalive;
        };
      };
      dns.servers = cfg.interface.dns;
      # With a provider file, a host opts into IPv6 on the namespace itself.
      ipv6.mode = mkDefault (if useIPv6 then "tunnel" else "disable");
      portForwarding = { inherit (cfg.portForwarding) enable gateway; };
      # Inherit egress from the namespace profile: balanced supports dynamic
      # tunnel peers; highAssurance retains its destination allowlist.
      hostLink.enable = true;
      publishToHost.tcp = cfg.namespace.hostIngressPorts.tcp;
      ingress.fromTunnel = cfg.inboundPorts;
    };
  };
}
