{
  class = "optional";
  title = "Syncthing";
  description = "Keeps folders in sync between devices";
  group = "Household";
  icon = "syncthing";
  # Has no option to listen on loopback only.
  firewalled = true;
  sso.gate = "recommended";
  widget = {
    type = "syncthing";
    secrets = [ "key" ];
  };
  facts =
    {
      config,
      lib,
      webAvailabilityUrl,
      runtimePath,
      ...
    }:
    let
      native = config.services.syncthing;
      # Syncthing asks for a login only when it has both a name and a password.
      login = runtimePath native.guiPasswordFile && (native.settings.gui.user or "") != "";
    in
    {
      state = lib.unique [
        native.configDir
        native.databaseDir
      ];
      writers = lib.optional (config.systemd.services ? syncthing-init) "syncthing-init.service";
      endpoint = webAvailabilityUrl "http://${native.guiAddress}";
      web = {
        authentication = if login then "app" else "none";
        # The password arrives after the first start.
        readyFile = if login then (import ../lib/first-visitor.nix).readyFile "syncthing" else null;
        # Whoever opens it can share any folder it may read.
        audience = "administrators";
        # Syncthing rejects unknown Host names on its loopback listener.
        upstreamHostHeader = true;
      };
      checks = [
        {
          assertion =
            native.settings.devices != { }
            && (
              let
                folders = lib.attrValues native.settings.folders;
              in
              folders != [ ]
              && lib.all (
                folder: folder.devices != [ ] && lib.attrByPath [ "versioning" "type" ] "" folder != ""
              ) folders
            )
            && login;
          message = "Production readiness requires explicit Syncthing devices, versioned folders, and services.syncthing.guiPasswordFile with settings.gui.user.";
        }
      ];
    };
}
