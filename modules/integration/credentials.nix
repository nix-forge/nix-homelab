# Credentials created on the host itself.
#
# Internal API keys and first passwords have no reason to be typed by a person.
# A host may replace any generated file with its own secret manager's path.
{
  config,
  options,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.homelab.credentials;
  runtimePath = types.strMatching "/[A-Za-z0-9_./-]+";
  safeName = types.strMatching "[a-z0-9][a-z0-9.-]*";
  python = "${pkgs.python3}/bin/python3";
  specification =
    name: files:
    (pkgs.formats.json { }).generate "${name}.json" {
      inherit (cfg) directory;
      files = lib.mapAttrs (_: file: {
        inherit (file)
          kind
          text
          from
          settings
          ;
      }) files;
    };
  derived = lib.filterAttrs (_: file: file.from != { }) cfg.generated;
  original = lib.filterAttrs (_: file: file.from == { }) cfg.generated;
  derivedSpecification = specification "homelab-credentials-derived" derived;
  consumers = lib.unique (lib.concatMap (file: file.consumers) (lib.attrValues derived));
  generator = file: {
    Type = "oneshot";
    ExecStart = "${python} ${../../scripts/integration/generate_credentials.py} ${file}";
    Environment = [ "OPENSSL=${lib.getExe pkgs.openssl}" ];
    UMask = "0077";
    NoNewPrivileges = true;
    PrivateNetwork = true;
    ProtectHome = "read-only";
  };
  accounts = (pkgs.formats.json { }).generate "homelab-accounts.json" (
    lib.mapAttrsToList (_: account: {
      inherit (account)
        title
        url
        username
        usernameFile
        passwordFile
        ;
    }) cfg.accounts
  );
  show = pkgs.writeShellApplication {
    name = "homelab-credentials";
    text = ''
      exec ${python} ${../../scripts/integration/show_credentials.py} ${accounts} "$@"
    '';
  };
in
{
  options.homelab.credentials = {
    directory = mkOption {
      type = runtimePath;
      default = "/var/lib/homelab-credentials";
      description = "Private directory for credentials generated on this host.";
    };
    secretUnits = mkOption {
      type = types.listOf (types.strMatching "[A-Za-z0-9@_.-]+\\.(service|target)");
      default = [ ];
      example = [ "sops-install-secrets.service" ];
      description = "Units of the host's own secret manager that must finish before its files are read. Leave empty when secrets are placed during activation.";
    };
    generated = mkOption {
      default = { };
      description = ''
        Credential files created on first start and never changed afterwards,
        except files derived with `from`. They are readable only by root and
        reach services as systemd credentials.
      '';
      type = types.attrsOf (
        types.submodule {
          options = {
            kind = mkOption {
              type = types.enum [
                "api-key"
                "qbittorrent-api-key"
                "password"
                "text"
                "qbittorrent-login"
                "sabnzbd-login"
                "environment"
                "secret"
                "authelia-users"
                "htpasswd"
              ];
              description = "Format of the file. Login formats, `environment`, `authelia-users` and `htpasswd` combine the files named in `from`.";
            };
            text = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Public content of a `text` file, such as a user name.";
            };
            from = mkOption {
              type = types.attrsOf runtimePath;
              default = { };
              description = "Credential files this file is derived from, by field or environment variable.";
            };
            settings = mkOption {
              inherit (pkgs.formats.json { }) type;
              default = { };
              description = "Public details of each `authelia-users` account.";
            };
            consumers = mkOption {
              type = types.listOf (types.strMatching "[A-Za-z0-9@_.-]+\\.service");
              default = [ ];
              description = "Services that read a derived file. It is derived again before each of their starts, so restarting the service applies a changed password.";
            };
          };
        }
      );
    };
    accounts = mkOption {
      default = { };
      description = "Sign-in details that `sudo homelab-credentials` shows to the administrator.";
      type = types.attrsOf (
        types.submodule (
          { name, ... }: {
            options = {
              title = mkOption {
                type = types.str;
                default = name;
                description = "Application name.";
              };
              url = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Address to sign in at, if there is a single one.";
              };
              username = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Public user name, when no file holds it.";
              };
              usernameFile = mkOption {
                type = types.nullOr runtimePath;
                default = null;
                description = "Runtime file containing the user name.";
              };
              passwordFile = mkOption {
                type = runtimePath;
                description = "Runtime file containing the password.";
              };
            };
          }
        )
      );
    };
  };

  config = lib.mkMerge [
    (lib.mkIf (cfg.generated != { }) {
      assertions = lib.mapAttrsToList (name: file: {
        assertion =
          safeName.check name
          && (file.kind == "text") == (file.text != null)
          &&
            (
              lib.hasSuffix "-login" file.kind
              || builtins.elem file.kind [
                "environment"
                "authelia-users"
                "htpasswd"
              ]
            ) == (file.from != { })
          && (file.consumers == [ ] || file.from != { });
        message = "homelab.credentials.generated.${name} needs a plain name, `text` only for text files, and `from` and `consumers` only for formats that combine files.";
      }) cfg.generated;
      # Runs before ordinary services at boot and before unit changes on switch,
      # so no consumer has to name it.
      systemd.services.homelab-credentials = {
        description = "Create missing homelab credentials";
        # Not required: a failure must not stop the host from booting or switching.
        wantedBy = [
          "sysinit.target"
          "sysinit-reactivation.target"
        ];
        before = [
          "sysinit.target"
          "sysinit-reactivation.target"
          "shutdown.target"
        ];
        conflicts = [ "shutdown.target" ];
        after = [ "systemd-random-seed.service" ];
        unitConfig = {
          DefaultDependencies = false;
          RequiresMountsFor = [ cfg.directory ];
        };
        serviceConfig = generator (specification "homelab-credentials" original);
      };
    })
    (lib.mkIf (derived != { }) {
      # Reads files the host's secret manager may place late in boot. It does not
      # stay active, so it runs again before every start of a consumer.
      systemd.services = {
        homelab-credentials-derived = {
          description = "Derive homelab login files";
          wantedBy = consumers;
          before = consumers;
          wants = [ "homelab-credentials.service" ] ++ cfg.secretUnits;
          after = [ "homelab-credentials.service" ] ++ cfg.secretUnits;
          unitConfig.RequiresMountsFor = [ cfg.directory ];
          serviceConfig = generator derivedSpecification;
        };
      }
      // lib.genAttrs (map (lib.removeSuffix ".service") consumers) (_: {
        restartTriggers = [ derivedSpecification ];
      });
    })
    (lib.mkIf (cfg.accounts != { }) { environment.systemPackages = [ show ]; })
    (lib.optionalAttrs (options.homelab.operations ? state) {
      homelab.operations.state = lib.mkIf (cfg.generated != { } && config.homelab.operations.enable) {
        credentials = {
          paths = [ cfg.directory ];
          units = [
            "homelab-credentials.service"
          ]
          ++ lib.optional (derived != { }) "homelab-credentials-derived.service";
        };
      };
    })
  ];
}
