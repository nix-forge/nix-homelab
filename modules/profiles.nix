{ config, lib, ... }:
let
  catalog = import ./catalog.nix;
  cfg = config.homelab.profiles.desktop;
  # Applications of a tier, by the unit that carries their name.
  tiered =
    tier: entries: apps:
    lib.filter (name: (entries.${name}.tier or null) == tier && apps.${name}.enable) (
      builtins.attrNames entries
    );
  ofTier =
    tier:
    tiered tier catalog.core config.homelab.apps
    ++ tiered tier catalog.optional config.homelab.optional.apps;
  instances =
    prefix: set:
    map (name: if name == "" then prefix else "${prefix}-${name}") (
      builtins.attrNames (lib.filterAttrs (_: instance: instance.enable) set)
    );
in
{
  options.homelab.profiles = {
    media.enable = lib.mkEnableOption "Jellyfin, Seerr, Sonarr, Radarr, Bazarr, Prowlarr and confined qBittorrent";
    desktop = {
      enable = lib.mkEnableOption "CPU and I/O priority tiers for services on a shared desktop";
      interactiveUnits = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "notes-server" ];
        description = "Service units, without the `.service` suffix, that answer a person who is waiting. The desktop profile places them in `homelab_interactive.slice`.";
      };
      backgroundUnits = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "thumbnail-worker" ];
        description = "Service units, without the `.service` suffix, whose work nobody waits for. The desktop profile places them in `homelab-background.slice` with lowered CPU and I/O priority.";
      };
    };
  };
  config = lib.mkMerge [
    (lib.mkIf config.homelab.profiles.media.enable {
      homelab.apps =
        lib.genAttrs
          [
            "jellyfin"
            "seerr"
            "sonarr"
            "radarr"
            "bazarr"
            "prowlarr"
            "qbittorrent"
          ]
          (_: {
            enable = lib.mkDefault true;
          });
    })
    (lib.mkIf cfg.enable {
      homelab.profiles.desktop = {
        # A web server or database shared by both tiers follows the tier that
        # has a person waiting.
        interactiveUnits =
          ofTier "interactive"
          ++ lib.optional config.services.nginx.enable "nginx"
          ++ lib.optional config.services.postgresql.enable "postgresql"
          ++ instances "redis" config.services.redis.servers
          ++ instances "authelia" config.services.authelia.instances;
        backgroundUnits = ofTier "background";
      };
      assertions = [
        {
          assertion = lib.mutuallyExclusive cfg.interactiveUnits cfg.backgroundUnits;
          message = "A unit cannot be in both homelab.profiles.desktop.interactiveUnits and backgroundUnits.";
        }
        {
          assertion = lib.all (name: !lib.hasSuffix ".service" name) (
            cfg.interactiveUnits ++ cfg.backgroundUnits
          );
          message = "homelab.profiles.desktop unit lists take names without the .service suffix.";
        }
      ];
      systemd.slices = {
        # Weights compare siblings only. homelab.slice is a child of the root,
        # beside user.slice and system.slice; homelab-background.slice below
        # it has no sibling to be weighed against.
        homelab.sliceConfig = {
          CPUWeight = lib.mkDefault 25;
          IOWeight = lib.mkDefault 25;
        };
        homelab-background.description = "Homelab work nobody waits for";
        # The underscore keeps this slice at the root. With a dash it would
        # be a child of homelab.slice and share the batch weight. Its weight
        # is left to the host, which also owns the weight of user.slice.
        homelab_interactive.description = "Homelab services that answer a person";
      };
      systemd.services = lib.mkMerge [
        (lib.genAttrs cfg.interactiveUnits (_: {
          serviceConfig.Slice = lib.mkDefault "homelab_interactive.slice";
        }))
        (lib.genAttrs cfg.backgroundUnits (_: {
          serviceConfig = {
            Slice = lib.mkDefault "homelab-background.slice";
            Nice = lib.mkDefault 10;
            IOSchedulingClass = lib.mkDefault "best-effort";
            IOSchedulingPriority = lib.mkDefault 7;
          };
        }))
      ];
    })
  ];
}
