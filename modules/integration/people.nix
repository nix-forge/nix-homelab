# The members of a household. One declaration gives a person the sign-on page
# and an account in each media application that automatic integration connects.
{ config, lib, ... }:
let
  inherit (lib) mkDefault mkOption types;
  cfg = config.homelab.people;
  lan = config.homelab.operations.lanHttps;
  inherit (config.homelab) catalog credentials;
  passwordName = name: "person-${name}-password";
  generatedPassword = name: "${credentials.directory}/${passwordName name}";
  # Where a person starts: the dashboard, else the first application with an
  # account for each person, else the sign-on page. Null when there is none.
  start = lib.findFirst (address: address != null) null (
    [
      (
        if lan.enable && lan.sites ? ${config.homelab.operations.dashboard.siteName} then
          "https://${config.homelab.operations.dashboard.siteName}.${lan.domain}"
        else
          null
      )
    ]
    ++
      map
        (
          app:
          if !app.enable then
            null
          else if app.web.publicUrl != null then
            app.web.publicUrl
          else
            app.endpoint.url or null
        )
        [
          catalog.jellyfin
          catalog.navidrome
          catalog.audiobookshelf
        ]
    ++ [ (if lan.enable && lan.sso.enable then "https://${lan.sso.portal}.${lan.domain}" else null) ]
  );
in
{
  options.homelab.people = mkOption {
    default = { };
    example = {
      alice.administrator = true;
      sam = { };
    };
    description = ''
      People who use this server, by user name. With the sign-on page enabled
      each can sign in there. With `integrations.automatic` each also gets an
      ordinary account in Jellyfin, Navidrome and Audiobookshelf where those are
      enabled, and can sign in to Seerr with the Jellyfin account. One password
      works everywhere. `sudo homelab-credentials` shows it.
    '';
    type = types.attrsOf (
      types.submodule (
        { name, ... }: {
          options = {
            displayName = mkOption {
              type = types.str;
              default = lib.toSentenceCase name;
              defaultText = lib.literalMD "the capitalized user name";
              description = "Name shown to other people.";
            };
            email = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Address for the sign-on page, or null for a placeholder.";
            };
            administrator = mkOption {
              type = types.bool;
              default = false;
              description = "Admit this person to administration tools through the sign-on page. Accounts in the applications stay ordinary.";
            };
            passwordFile = mkOption {
              type = types.strMatching "/[A-Za-z0-9_./-]+";
              default = generatedPassword name;
              defaultText = lib.literalMD "a generated file";
              description = "Runtime file with this person's password.";
            };
          };
        }
      )
    );
  };

  config = lib.mkIf (cfg != { }) {
    assertions = [
      {
        assertion = lib.all (name: builtins.match "[a-z0-9][a-z0-9-]*" name != null) (lib.attrNames cfg);
        message = "Names in homelab.people may contain lowercase letters, digits and hyphens.";
      }
      {
        assertion =
          !config.homelab.integrations.automatic.enable
          || !(cfg ? ${lib.toLower config.homelab.integrations.automatic.administrator.name});
        message = "homelab.people.${lib.toLower config.homelab.integrations.automatic.administrator.name} has the name of the applications' administrator account. Choose another name, or change homelab.integrations.automatic.administrator.name.";
      }
    ];
    homelab = {
      operations.lanHttps.sso.users = lib.mkIf (lan.enable && lan.sso.enable) (
        lib.mapAttrs (_: person: {
          displayName = mkDefault person.displayName;
          email = lib.mkIf (person.email != null) (mkDefault person.email);
          groups = lib.optional person.administrator "admins";
          passwordFile = mkDefault person.passwordFile;
        }) cfg
      );
      credentials = {
        generated = lib.concatMapAttrs (
          name: person:
          lib.optionalAttrs (person.passwordFile == generatedPassword name) {
            ${passwordName name}.kind = "password";
          }
        ) cfg;
        accounts = lib.mapAttrs' (
          name: person:
          lib.nameValuePair "person-${name}" {
            title = mkDefault person.displayName;
            url = mkDefault start;
            username = mkDefault name;
            passwordFile = mkDefault person.passwordFile;
          }
        ) cfg;
      };
    };
  };
}
