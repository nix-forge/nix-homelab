# People who may use the sign-on page, with everything Authelia needs created
# on the host. A deployment with its own secret manager sets the files instead.
{ config, lib, ... }:
let
  inherit (lib) mkDefault mkOption types;
  lan = config.homelab.operations.lanHttps;
  inherit (lan) sso;
  inherit (config.homelab) credentials;
  own = name: "${credentials.directory}/${name}";
  secrets = {
    jwtSecretFile = "sign-on-identity-secret";
    sessionSecretFile = "sign-on-session-secret";
    storageEncryptionKeyFile = "sign-on-storage-key";
  };
  passwordName = name: "sign-on-${name}-password";
  administrators = lib.filterAttrs (_: user: builtins.elem "admins" user.groups) sso.users;
in
{
  options.homelab.operations.lanHttps.sso.users = mkOption {
    default = { };
    example = {
      alice.groups = [ "admins" ];
      sam = { };
    };
    description = ''
      People who may sign in, by user name. `homelab.people` fills this in. Their first passwords and Authelia's
      own secrets are then created on this host, and `sudo homelab-credentials`
      shows the passwords. Leave empty to supply `usersFile` and the
      three secret files yourself.
    '';
    type = types.attrsOf (
      types.submodule (
        { name, ... }: {
          options = {
            displayName = mkOption {
              type = types.str;
              default = lib.toSentenceCase name;
              defaultText = lib.literalMD "the capitalized user name";
              description = "Name shown on the sign-on page.";
            };
            email = mkOption {
              type = types.str;
              default = "${name}@${lan.domain}";
              defaultText = lib.literalMD "the user name at `lanHttps.domain`";
              description = "Address for one-time codes. Codes go to a local file unless the host configures mail.";
            };
            groups = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = "Groups that `sso.subjects` can refer to as `group:NAME`. Once someone is in `admins`, administration tools admit only that group.";
            };
            passwordFile = mkOption {
              type = types.strMatching "/[A-Za-z0-9_./-]+";
              default = own (passwordName name);
              defaultText = lib.literalMD "a generated file";
              description = "Runtime file with this person's password. It is hashed before Authelia reads it.";
            };
          };
        }
      )
    );
  };

  config = lib.mkIf (lan.enable && sso.enable && sso.users != { }) {
    assertions = [
      {
        assertion = lib.all (name: builtins.match "[a-z0-9][a-z0-9-]*" name != null) (
          builtins.attrNames sso.users
        );
        message = "Names in homelab.operations.lanHttps.sso.users may contain lowercase letters, digits and hyphens.";
      }
    ];
    warnings =
      lib.optional (sso.adminSubjects == [ ] && lib.length (lib.attrNames sso.users) > 1)
        ''homelab: everyone who can sign in may open administration tools such as Sonarr. Set homelab.people.<name>.administrator = true for the person who should, or lanHttps.sso.users.<name>.groups = [ "admins" ].'';
    homelab = {
      operations.lanHttps.sso = {
        usersFile = mkDefault (own "sign-on-users.yml");
        adminSubjects = lib.mkIf (administrators != { }) (mkDefault [ "group:admins" ]);
      }
      // lib.mapAttrs (_: name: mkDefault (own name)) secrets;
      credentials = {
        generated = lib.mkMerge [
          (lib.concatMapAttrs (
            option: name: lib.optionalAttrs (sso.${option} == own name) { ${name}.kind = "secret"; }
          ) secrets)
          (lib.concatMapAttrs (
            name: user:
            lib.optionalAttrs (user.passwordFile == own (passwordName name)) {
              ${passwordName name}.kind = "password";
            }
          ) sso.users)
          (lib.mkIf (sso.usersFile == own "sign-on-users.yml") {
            "sign-on-users.yml" = {
              kind = "authelia-users";
              from = lib.mapAttrs (_: user: user.passwordFile) sso.users;
              settings = lib.mapAttrs (_: user: {
                displayname = user.displayName;
                inherit (user) email groups;
              }) sso.users;
              consumers = [ "authelia-homelab.service" ];
            };
          })
        ];
        accounts = lib.mapAttrs' (
          name: user:
          lib.nameValuePair "sign-on-${name}" {
            title = mkDefault "Sign-on page (${name})";
            url = mkDefault "https://${sso.portal}.${lan.domain}";
            username = mkDefault name;
            passwordFile = mkDefault user.passwordFile;
          }
        ) (removeAttrs sso.users (lib.attrNames config.homelab.people));
      };
    };
  };
}
