{
  class = "core";
  title = "Jellyfin";
  description = "Watch movies and shows";
  group = "Media";
  icon = "jellyfin";
  # Has no option to listen on loopback only.
  firewalled = true;
  integration = "jellyfin";
  media = "reader";
  tier = "interactive";
  sso = {
    gate = "unsuitable";
    reason = "Jellyfin's TV and phone apps use the same paths as the website and cannot complete a browser login.";
  };
  widget = {
    type = "jellyfin";
    secrets = [ "key" ];
    settings = {
      version = 2;
      enableBlocks = true;
      enableNowPlaying = false;
      # Every dashboard visitor would otherwise be offered pause buttons.
      enableMediaControl = false;
    };
  };
  facts =
    {
      config,
      lib,
      firstVisitor,
      settings,
      runtimePath,
      job,
      ...
    }:
    let
      integration = config.homelab.integrations.jellyfin;
      address = if integration == null then "http://127.0.0.1:8096" else integration.url;
      policy = settings "jellyfin";
    in
    {
      state = lib.unique [
        config.services.jellyfin.dataDir
        config.services.jellyfin.configDir
      ];
      endpoint = {
        url = address;
        healthUrl = "${lib.removeSuffix "/" address}/health";
        conditions = [
          "[STATUS] == 200"
          "[BODY] == Healthy"
        ];
      };
      web = {
        streaming = true;
      }
      // firstVisitor "jellyfin";
      checks = [
        {
          assertion =
            let
              declared = job "jellyfin";
            in
            declared != null && runtimePath declared.apiKeyFile;
          message = "Production readiness requires a dedicated Jellyfin API key for recurring reconciliation after attended bootstrap. Create one in Jellyfin under Dashboard, API Keys, and set homelab.integrations.jellyfin.apiKeyFile.";
        }
        {
          assertion = lib.all (field: (policy.${field} or { }) != { }) [
            "login"
            "libraries"
            "users"
          ];
          message = "Production readiness requires a Jellyfin administrator, libraries and at least one other person. Declare people in homelab.people, or fill homelab.integrations.jellyfin.{administrator,libraries,users}.";
        }
      ];
    };
}
