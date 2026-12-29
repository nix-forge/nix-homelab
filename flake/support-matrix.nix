_: {
  perSystem =
    { pkgs, lib, ... }:
    let
      catalog = import ../modules/catalog.nix;
      records =
        lib.concatMap
          (
            class:
            map (name: {
              inherit class name;
              inherit (catalog.${class}.${name}) title description group;
              signOn = catalog.${class}.${name}.sso.gate or null;
              integrationAdapter = catalog.${class}.${name}.integration or null;
            }) (builtins.attrNames catalog.${class})
          )
          [
            "core"
            "optional"
          ];
      markdown = ''
        # Service catalog

        Generated from `modules/catalog`. Entries describe available modules and
        integration adapters; they do not claim runtime or recovery coverage. The
        last column says whether a shared sign-on page in front of the whole site
        suits the application.

        | Service | What it is for | Option | Integration adapter | Sign-on page |
        | --- | --- | --- | --- | --- |
        ${lib.concatMapStringsSep "\n" (
          item:
          "| ${item.title} | ${item.description} | `homelab.${
            if item.class == "core" then "apps" else "optional.apps"
          }.${item.name}` | ${
            if item.integrationAdapter == null then "none" else item.integrationAdapter
          } | ${if item.signOn == null then "no browser interface" else item.signOn} |"
        ) records}
      '';
    in
    {
      packages.support-matrix = pkgs.writeText "nix-homelab-service-catalog.md" markdown;
      packages.support-matrix-json = pkgs.writeText "nix-homelab-service-catalog.json" (
        builtins.toJSON {
          schemaVersion = 3;
          services = records;
        }
      );
    };
}
