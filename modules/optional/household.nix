# Everyday applications for a household: passwords, recipes, calendars.
{ config, lib, ... }:
let
  inherit (lib) mkDefault mkIf;
  enabled = name: config.homelab.optional.apps.${name}.enable;
  publicUrl = name: config.homelab.catalog.${name}.web.publicUrl;
  runtimePath = import ../lib/runtime-path.nix lib;
  credentials = config.homelab.credentials.directory;
  radicale = config.homelab.optional.radicale;
  inherit (config.homelab) people;
  generatedUsers = "${credentials}/radicale-users";
in
{
  options.homelab.optional.vaultwarden.generateAdminToken = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Create the password of Vaultwarden's administration page, where people are invited. `sudo homelab-credentials vaultwarden` shows it. Disable when `services.vaultwarden.environmentFile` sets ADMIN_TOKEN.";
  };
  options.homelab.optional.radicale.usersFile = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = if people == { } then null else generatedUsers;
    example = "/run/secrets/radicale-users";
    defaultText = lib.literalMD "generated from `homelab.people`";
    description = "Runtime htpasswd file with one bcrypt entry per person, as `htpasswd -nB NAME` prints it. By default, `homelab.people` sign in with their own passwords. Without either nobody can sign in.";
  };

  config = lib.mkMerge [
    (mkIf (enabled "vaultwarden") {
      services.vaultwarden.config = {
        ROCKET_ADDRESS = mkDefault "127.0.0.1";
        ROCKET_PORT = mkDefault 8222;
        DOMAIN = mkIf (publicUrl "vaultwarden" != null) (mkDefault (publicUrl "vaultwarden"));
        # The administrator invites people. An open form would let anyone on the
        # network create a vault.
        SIGNUPS_ALLOWED = mkDefault false;
        SHOW_PASSWORD_HINT = mkDefault false;
        IP_HEADER = mkDefault "X-Forwarded-For";
      };
    })
    (mkIf (enabled "vaultwarden" && config.homelab.optional.vaultwarden.generateAdminToken) {
      homelab.credentials = {
        generated = {
          vaultwarden-admin-token.kind = "password";
          "vaultwarden.env" = {
            kind = "environment";
            from.ADMIN_TOKEN = "${credentials}/vaultwarden-admin-token";
            consumers = [ "vaultwarden.service" ];
          };
        };
        accounts.vaultwarden = {
          title = "Vaultwarden administration page";
          url =
            if publicUrl "vaultwarden" != null then
              "${publicUrl "vaultwarden"}/admin"
            else
              "${config.homelab.catalog.vaultwarden.endpoint.url}/admin";
          passwordFile = "${credentials}/vaultwarden-admin-token";
        };
      };
      services.vaultwarden.environmentFile = [ "${credentials}/vaultwarden.env" ];
    })
    (mkIf (enabled "mealie") {
      services.mealie = {
        listenAddress = mkDefault "127.0.0.1";
        openFirewall = mkDefault false;
        settings = {
          ALLOW_SIGNUP = mkDefault "false";
          # Hours a phone stays signed in: 30 days.
          TOKEN_TIME = mkDefault "720";
          BASE_URL = mkIf (publicUrl "mealie" != null) (mkDefault (publicUrl "mealie"));
        };
      };
    })
    (mkIf (enabled "radicale" && radicale.usersFile == generatedUsers) {
      homelab.credentials.generated.radicale-users = {
        kind = "htpasswd";
        from = lib.mapAttrs (_: person: person.passwordFile) people;
        consumers = [ "radicale.service" ];
      };
    })
    (mkIf (enabled "radicale") {
      assertions = [
        {
          assertion = radicale.usersFile == null || runtimePath radicale.usersFile;
          message = "homelab.optional.radicale.usersFile must be an absolute runtime path outside the Nix store.";
        }
      ];
      services.radicale.settings.auth =
        if radicale.usersFile == null then
          { type = mkDefault "denyall"; }
        else
          {
            type = mkDefault "htpasswd";
            htpasswd_filename = mkDefault "/run/credentials/radicale.service/users";
            htpasswd_encryption = mkDefault "autodetect";
          };
      # People can share a calendar with each other from Radicale's web page.
      services.radicale.settings.sharing = {
        type = mkDefault "csv";
        collection_by_map = mkDefault true;
        permit_create_map = mkDefault true;
      };
      systemd.services.radicale.serviceConfig.LoadCredential = lib.optional (
        radicale.usersFile != null
      ) "users:${radicale.usersFile}";
    })
  ];
}
