# Places applications that search for media or download it in the VPN.
#
# An entry in ../catalog opts in with `vpn`: `default` decides whether the
# application follows `homelab.vpn.enable`, and `reaches` names the applications
# it talks to. The ones outside the VPN stay reachable through ./host-services.nix.
{ config, lib, ... }:
let
  inherit (config.homelab) catalog vpn;
  routed = lib.filterAttrs (_: entry: entry ? vpn) (import ../catalog.nix).all;
  # These declare their own switch, because it interacts with other settings.
  switched = removeAttrs routed [
    "prowlarr"
    "qbittorrent"
    "slskd"
  ];
  ofClass = class: lib.filterAttrs (_: entry: entry.class == class) switched;
  settings =
    name:
    if routed.${name}.class == "core" then
      config.homelab.apps.${name}
    else
      config.homelab.optional.apps.${name};
  confined = lib.filter (name: (settings name).enable && (settings name).vpn.enable) (
    lib.attrNames routed
  );
  options = lib.mapAttrs (
    _: entry: {
      vpn.enable = lib.mkOption {
        type = lib.types.bool;
        default = entry.vpn.default && vpn.enable;
        defaultText =
          if entry.vpn.default then lib.literalExpression "config.homelab.vpn.enable" else "false";
        description =
          if entry.vpn.default then
            "Send all traffic of ${entry.title} through the VPN. It searches for media or downloads it, so it follows `homelab.vpn.enable`. Setting this to false shows the home address to every site it contacts."
          else
            "Send all traffic of ${entry.title} through the VPN. ${entry.vpn.note}";
      };
    }
  );
  loopbackPort =
    name:
    let
      matched = builtins.match "http://127[.]0[.]0[.]1:([0-9]+).*" (
        toString catalog.${name}.endpoint.url
      );
    in
    if matched == null then null else lib.toInt (builtins.head matched);
  port =
    name:
    lib.toInt (builtins.head (builtins.match "https?://[^/]*:([0-9]+).*" catalog.${name}.endpoint.url));
  # Applications outside the VPN that a confined one talks to.
  reached = lib.subtractLists confined (
    lib.filter (name: catalog.${name}.enable) (
      lib.unique (lib.concatMap (name: routed.${name}.vpn.reaches) confined)
    )
  );
  targets = lib.filter (name: loopbackPort name != null) reached;
  unreachable = lib.filter (
    name:
    loopbackPort name == null
    && !(lib.hasPrefix "http://${vpn.namespace.bindAddress}:" (toString catalog.${name}.endpoint.url))
  ) reached;
in
{
  options.homelab.apps = options (ofClass "core");
  options.homelab.optional.apps = options (ofClass "optional");

  config = {
    assertions = map (name: {
      assertion = vpn.enable;
      message = "${routed.${name}.title} needs homelab.vpn.enable. To run it on the home connection instead, set its vpn.enable to false.";
    }) confined;

    warnings = map (
      name:
      "homelab: applications in the VPN cannot use ${name}, because it listens on ${
        toString catalog.${name}.endpoint.url
      }. Let it listen on 127.0.0.1."
    ) unreachable;

    homelab.vpn = {
      namespace.hostIngressPorts.tcp = map port confined;
      hostServices = lib.genAttrs targets (name: {
        port = lib.mkDefault (loopbackPort name);
      });
    };

    systemd.services = lib.genAttrs (lib.concatMap (name: catalog.${name}.units) confined) (_: {
      vpn = {
        enable = true;
        namespace = vpn.namespace.name;
      };
      # A confined service needs no capability; the VPN module verifies this.
      serviceConfig = {
        CapabilityBoundingSet = lib.mkOverride 90 "";
        AmbientCapabilities = lib.mkOverride 90 "";
        ProtectHome = lib.mkOverride 950 true;
        ProtectSystem = lib.mkOverride 950 "strict";
      };
    });
  };
}
