{ inputs, lib, ... }:
let
  # Applications that Nixpkgs does not carry. A host that already applies the
  # nixpkgs-personal overlay keeps its own packages; other hosts need no overlay.
  packages =
    { pkgs, ... }:
    let
      extended = pkgs.extend inputs.nixpkgs-personal.overlays.default;
    in
    {
      _module.args.homelabPkgs = lib.genAttrs [
        "audiomuse-ai"
        "homelab-iot-scripts"
        "notification-process"
        "wardrowbe-backend"
        "wardrowbe-frontend"
      ] (name: pkgs.${name} or extended.${name});
    };
  packagesModule = {
    key = "nix-homelab/packages";
    imports = [ packages ];
  };
in
{
  # Device integrations can be used with a host-specific Nixpkgs pin without
  # importing the media catalog and its unrelated service options.
  flake.nixosModules.iot.imports = [
    packagesModule
    ../../modules/iot
  ];
  flake.nixosModules.lanHttps = ../../modules/operations/lan-https.nix;
  flake.nixosModules.default.imports = [
    packagesModule
    inputs.wyrmhole.nixosModules.default
    ../../modules
  ];
}
