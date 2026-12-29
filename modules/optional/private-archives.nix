{
  config,
  lib,
  pkgs,
  ...
}:
let
  enabled = name: config.homelab.optional.apps.${name}.enable;
  inherit (import ../lib/first-visitor.nix) readyDirectory withhold;
  inherit (config.services) immich paperless;
  site = config.homelab.catalog.paperless.web;
  generatedPassword = "${config.homelab.credentials.directory}/paperless-password";
  syncthingReady = config.homelab.catalog.syncthing.web.readyFile;
  confirmSyncthingLogin = pkgs.writeShellScript "homelab-confirm-syncthing-login" ''
    password=${lib.escapeShellArg config.services.syncthing.guiPasswordFile}
    if ! ${pkgs.gnugrep}/bin/grep -q . "$password"; then
      echo "Syncthing stays unpublished: $password must be readable by the user ${config.services.syncthing.user} and not empty." >&2
      exit 1
    fi
    if ! ${pkgs.gnugrep}/bin/grep -q '<password>[^<]' ${lib.escapeShellArg "${config.services.syncthing.configDir}/config.xml"}; then
      echo "Syncthing stays unpublished: it did not store the password." >&2
      exit 1
    fi
  '';
in
{
  config = lib.mkMerge [
    (lib.mkIf (enabled "immich") {
      services.immich = {
        host = lib.mkDefault "127.0.0.1";
        openFirewall = lib.mkDefault false;
      };
      # Values Immich recommends for its own database container, which this
      # host's PostgreSQL replaces.
      services.postgresql.settings =
        lib.mkIf (immich.database.enable && lib.hasPrefix "/" immich.database.host)
          (
            lib.mapAttrs (_: lib.mkDefault) {
              shared_buffers = "512MB";
              work_mem = "16MB";
              max_wal_size = "5GB";
              wal_compression = "on";
            }
          );
    })
    (lib.mkIf (enabled "paperless") {
      homelab.credentials = lib.mkIf (paperless.passwordFile == generatedPassword) {
        generated.paperless-password.kind = "password";
        accounts.paperless = {
          title = "Paperless";
          url =
            if site.publicUrl != null then site.publicUrl else config.homelab.catalog.paperless.endpoint.url;
          username = paperless.settings.PAPERLESS_ADMIN_USER or "admin";
          passwordFile = generatedPassword;
        };
      };
      services.paperless = {
        # Upstream tests use libc local time alongside Python ZoneInfo. Supply
        # libc's timezone database in the sandbox so their dates agree.
        package = lib.mkDefault (
          pkgs.paperless-ngx.overrideAttrs { TZDIR = "${pkgs.tzdata}/share/zoneinfo"; }
        );
        address = lib.mkDefault "127.0.0.1";
        passwordFile = lib.mkDefault generatedPassword;
        settings = {
          PAPERLESS_URL = lib.mkIf (site.publicUrl != null) (lib.mkDefault site.publicUrl);
          PAPERLESS_TRUSTED_PROXIES = lib.mkIf (site.publicUrl != null) (lib.mkDefault "127.0.0.1");
          # Reads 03/04/2026 the way the language of this host writes dates.
          PAPERLESS_DATE_ORDER = lib.mkIf (lib.hasPrefix "en_US" config.i18n.defaultLocale) (
            lib.mkDefault "MDY"
          );
          # One document at a time, with every processor core.
          PAPERLESS_TASK_WORKERS = lib.mkDefault 1;
          PAPERLESS_OCR_LANGUAGE = lib.mkDefault "eng";
          PAPERLESS_OCR_MODE = lib.mkDefault "auto";
          PAPERLESS_CONSUMER_RECURSIVE = lib.mkDefault false;
          PAPERLESS_AI_ENABLED = lib.mkDefault false;
        };
      };
    })
    (lib.mkIf (enabled "syncthing") {
      # Syncthing creates declared folders at runtime. A blanket read-only root
      # would prevent both its config bootstrap and new folder creation.
      systemd.services.syncthing.unitConfig.RequiresMountsFor = [
        config.services.syncthing.configDir
        config.services.syncthing.databaseDir
      ]
      ++ map (folder: folder.path) (
        lib.attrValues (
          lib.filterAttrs (_: folder: folder.enable) config.services.syncthing.settings.folders
        )
      );
      services.syncthing = {
        openDefaultPorts = lib.mkDefault false;
        guiAddress = lib.mkDefault "127.0.0.1:8384";
        settings.options = {
          globalAnnounceEnabled = lib.mkDefault false;
          localAnnounceEnabled = lib.mkDefault false;
          relaysEnabled = lib.mkDefault false;
          urAccepted = lib.mkDefault (-1);
        };
        # Without a name Syncthing ignores the password and lets everyone in.
        settings.gui.user = lib.mkIf (config.services.syncthing.guiPasswordFile != null) (
          lib.mkDefault "admin"
        );
      };
      systemd.tmpfiles.settings.homelab-ready = lib.mkIf (syncthingReady != null) {
        ${readyDirectory}.d.mode = "0755";
      };
    })
    # Upstream installs the password after the first start.
    (lib.mkIf (enabled "syncthing" && syncthingReady != null) {
      systemd.services = withhold pkgs "syncthing" "syncthing.service" // {
        syncthing-init = {
          wantedBy = [ "syncthing.service" ];
          # Upstream carries on without a password when it cannot read the file.
          serviceConfig.ExecStartPost = [
            confirmSyncthingLogin
            "+${pkgs.coreutils}/bin/touch ${syncthingReady}"
          ];
        };
      };
    })
  ];
}
