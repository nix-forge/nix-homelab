{
  config,
  lib,
  pkgs,
  ...
}:
let
  catalog = (import ../catalog.nix).optional;
  cfg = config.homelab.optional;
  storage = config.homelab.storage;
  names = builtins.attrNames catalog;
  enabled = name: cfg.apps.${name}.enable;
  selected = lib.filter enabled names;
  nativeSelected = lib.filter (name: catalog.${name}.nativeService or true) selected;
  withRole = access: lib.filter (name: (catalog.${name}.media or null) == access) selected;
  readers = withRole "reader";
  writers = withRole "writer";
  media = readers ++ writers;
  units = lib.concatMap (name: config.homelab.catalog.${name}.units) (
    lib.filter (name: catalog.${name}.sandbox or true) selected
  );
  # Applications that answer a person keep the default weight.
  interactive = lib.concatMap (name: config.homelab.catalog.${name}.units) (
    lib.filter (name: (catalog.${name}.tier or null) == "interactive") selected
  );
  shelfmarkDirs = lib.unique [
    config.services.shelfmark.environment.INGEST_DIR
    config.services.shelfmark.environment.DESTINATION_AUDIOBOOK
  ];
  guardedDirs =
    lib.optionals (enabled "cross-seed") config.services.cross-seed.settings.linkDirs
    ++ lib.optionals (enabled "sonarr-anime") [
      "${storage.libraryDir}/anime"
      "${storage.libraryDir}/.recycle/sonarr-anime"
    ]
    ++ lib.optionals (enabled "shelfmark") shelfmarkDirs
    ++ lib.optionals (enabled "pinchflat") [ config.services.pinchflat.mediaDir ];
in
{
  options.homelab.optional.apps = lib.genAttrs names (name: {
    enable = lib.mkEnableOption "${catalog.${name}.title} with private homelab defaults";
  });
  config = lib.mkMerge [
    (lib.mkIf (selected != [ ]) {
      networking.firewall.enable = lib.mkDefault true;
      services = lib.genAttrs nativeSelected (_: {
        enable = true;
      });
      # Preserve upstream sandbox exceptions, including browser and JIT runtimes.
      systemd.services = lib.genAttrs units (name: {
        serviceConfig =
          lib.optionalAttrs (!builtins.elem name interactive) {
            CPUWeight = lib.mkDefault 25;
            IOWeight = lib.mkDefault 25;
            Nice = lib.mkDefault 10;
          }
          // {
            NoNewPrivileges = lib.mkDefault true;
            ProtectHome = lib.mkDefault (name != "syncthing");
            PrivateTmp = lib.mkDefault true;
            ProtectSystem = lib.mkDefault (if name == "syncthing" then "full" else "strict");
            RestrictSUIDSGID = lib.mkDefault true;
          };
      });
    })
    (lib.mkIf (media != [ ]) {
      homelab.storage.enable = true;
      assertions = map (path: {
        assertion =
          lib.hasPrefix "${storage.rootDir}/" path
          && !(lib.hasInfix "/../" "${path}/")
          && !(lib.hasInfix "\n" path);
        message = "Optional media output directories must be descendants of homelab.storage.rootDir without parent traversal.";
      }) guardedDirs;
      systemd.services = {
        homelab-optional-storage = {
          description = "Prepare optional media outputs after the required mount checks";
          requires = [ "homelab-storage.service" ];
          after = [ "homelab-storage.service" ];
          before = map (name: "${name}.service") media;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            UMask = "0007";
          };
          script = (import ../../lib/render-text.nix) ./scripts/prepare-application-storage.sh {
            pkgs_python3 = pkgs.python3;
            scripts_storage_prepare_py = ../../scripts/storage/prepare.py;
            lib_escapeShellArg_storage_group = lib.escapeShellArg storage.group;
            lib_escapeShellArgs_guardedDirs = lib.escapeShellArgs guardedDirs;
          };
        };
      }
      // lib.genAttrs media (name: {
        after = [ "homelab-optional-storage.service" ];
        requires = [ "homelab-optional-storage.service" ];
        unitConfig.RequiresMountsFor = storage.requiredMounts ++ [ storage.rootDir ];
        serviceConfig = {
          SupplementaryGroups = [ storage.group ];
          UMask = lib.mkForce "0007";
        }
        // lib.optionalAttrs (builtins.elem name readers) { BindReadOnlyPaths = [ storage.libraryDir ]; }
        // lib.optionalAttrs (name == "cross-seed") {
          # One bind mount preserves hardlinks across data and link directories.
          ReadWritePaths = [
            storage.rootDir
            config.services.cross-seed.configDir
          ];
        }
        // lib.optionalAttrs (name == "sonarr-anime") {
          # Keep imports and hardlinks on one writable bind of the media root.
          ReadWritePaths = [ storage.rootDir ];
        }
        // lib.optionalAttrs (name == "unpackerr") {
          ReadWritePaths = [ storage.downloadsDir ];
          BindReadOnlyPaths = [ storage.libraryDir ];
        }
        // lib.optionalAttrs (name == "shelfmark") {
          ReadWritePaths = shelfmarkDirs;
          BindReadOnlyPaths = [ storage.downloadsDir ];
        }
        // lib.optionalAttrs (name == "pinchflat") {
          ReadWritePaths = [ config.services.pinchflat.mediaDir ];
        };
      });
    })
  ];
}
