{ config, lib, ... }:
let
  catalog = config.homelab.catalog;
  known = (import ../catalog.nix).all;
  cfg = config.homelab.readiness;
  inherit (import ../lib/catalog-facts.nix { inherit config lib; }) runtimePath job;
  enabled = lib.filterAttrs (_: service: service.enable) catalog;
  active = lib.filterAttrs (name: _: known ? ${name}) enabled;
  # Bundled applications with an API adapter need a declared job.
  integrated = lib.filterAttrs (name: _: (known.${name}.integration or null) != null) active;
  backupJob =
    if config.homelab.operations.backup.job == null then
      null
    else
      config.services.restic.backups.${config.homelab.operations.backup.job} or null;
  operationsReady =
    config.homelab.operations.enable
    && config.homelab.operations.monitoring.enable
    && config.homelab.operations.notifications.enable
    && runtimePath config.homelab.operations.notifications.environmentFile
    && backupJob != null
    && (runtimePath backupJob.repositoryFile || runtimePath backupJob.environmentFile)
    && (runtimePath backupJob.passwordFile || runtimePath backupJob.environmentFile);
in
{
  options.homelab.readiness = {
    enable = lib.mkEnableOption ''
      strict checks that reject enabled applications without their production
      credentials, configuration ownership, recovery, and monitoring contracts
    '';
    hostManaged = lib.mkOption {
      type = lib.types.listOf (lib.types.enum (builtins.attrNames known));
      default = [ ];
      description = ''
        Applications whose account, provider, hardware, client, or destructive
        policy was configured and tested by the consuming host. Listing a name
        records responsibility; it does not make the setup safe by itself.
      '';
    };
    checks = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            assertion = lib.mkOption {
              type = lib.types.bool;
              description = "Whether this production-readiness condition is satisfied.";
            };
            message = lib.mkOption {
              type = lib.types.str;
              description = "Actionable failure message for an unsatisfied readiness condition.";
            };
          };
        }
      );
      readOnly = true;
      internal = true;
      description = "Evaluated production-readiness assertions exposed for focused validation.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = cfg.checks;
    homelab.readiness.checks =
      lib.concatMap (service: service.checks) (lib.attrValues enabled)
      ++ lib.mapAttrsToList (name: service: {
        assertion = config.homelab.integration.enable && job known.${name}.integration != null;
        message = "Production readiness requires a declared ${service.title} integration job.";
      }) integrated
      ++ lib.mapAttrsToList (name: _: {
        assertion = builtins.elem name cfg.hostManaged;
        message = "Production readiness requires acknowledged host-managed setup for ${name}. Add it to homelab.readiness.hostManaged after testing it.";
      }) active
      ++ lib.optional config.homelab.storage.enable {
        assertion = config.homelab.storage.requiredMounts != [ ];
        message = "Production readiness requires an explicit media mount in homelab.storage.requiredMounts.";
      }
      ++ lib.optional (active != { }) {
        assertion = operationsReady;
        message = "Production readiness requires operations, backup, monitoring, and notifications with runtime credentials.";
      };
  };
}
