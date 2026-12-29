{
  config,
  lib,
  pkgs,
  ...
}:
{
  imports = [
    ./shuffle.nix
    ./artwork.nix
    ./lyrics.nix
  ];
  config = lib.mkMerge [
    (lib.mkIf config.homelab.apps.jellyfin.enable {
      services.jellyfin.transcoding = {
        # The native module currently exposes maxConcurrentStreams and
        # deleteSegments without serializing them into encoding.xml. The
        # integrated example enforces equivalent values through Jellyfin's API;
        # retaining them here makes the intended native policy explicit.
        maxConcurrentStreams = lib.mkDefault 2;
        throttleTranscoding = lib.mkDefault true;
        deleteSegments = lib.mkDefault true;
      };
    })
    # Upstream uses the card for nothing until each part is named. Every card
    # with a video unit from the last ten years supports these.
    (lib.mkIf
      (config.homelab.apps.jellyfin.enable && config.services.jellyfin.hardwareAcceleration.enable)
      {
        services.jellyfin.transcoding = {
          enableHardwareEncoding = lib.mkDefault true;
          hardwareDecodingCodecs = lib.genAttrs [ "h264" "hevc" "hevc10bit" ] (_: lib.mkDefault true);
        };
      }
    )
    # The native module admits only the named device, which CUDA cannot open alone.
    (lib.mkIf
      (
        config.homelab.apps.jellyfin.enable
        && config.services.jellyfin.hardwareAcceleration.enable
        && config.services.jellyfin.hardwareAcceleration.type == "nvenc"
      )
      {
        systemd.services.jellyfin.serviceConfig.DeviceAllow = [
          "/dev/nvidiactl rw"
          "/dev/nvidia-uvm rw"
        ];
      }
    )
    (lib.mkIf config.homelab.apps.navidrome.enable {
      services.navidrome.settings = {
        MusicFolder = "${config.homelab.storage.libraryDir}/music";
        EnableInsightsCollector = lib.mkDefault false;
        EnableSharing = lib.mkDefault false;
        EnforceNonRootUser = lib.mkDefault true;
        EnableTranscodingConfig = lib.mkDefault false;
        TranscodingCacheSize = lib.mkDefault "512MB";
        Scanner = {
          Schedule = lib.mkDefault "0 */6 * * *";
          WatcherWait = lib.mkDefault "30s";
          FollowSymlinks = lib.mkDefault false;
          PurgeMissing = lib.mkDefault "never";
        };
        Transcoding = {
          MaxConcurrent = lib.mkDefault 6;
          # Players prepare the next song while the current one plays.
          MaxConcurrentPerUser = lib.mkDefault 3;
          EnableCancellation = lib.mkDefault true;
        };
      };
      # Upstream leaves a crashed server stopped.
      systemd.services.navidrome.serviceConfig = {
        Restart = lib.mkDefault "on-failure";
        RestartSec = lib.mkDefault "5s";
      };
      # Storage preparation owns this path after checking the real mount.
      systemd.tmpfiles.settings.navidromeDirs.${config.services.navidrome.settings.MusicFolder} =
        lib.mkForce
          { };
    })
    (lib.mkIf config.homelab.apps.audiobookshelf.enable {
      services.audiobookshelf.host = lib.mkDefault "127.0.0.1";
      systemd.services.homelab-storage.script = lib.mkAfter (
        (import ../../lib/render-text.nix) ./scripts/prepare-podcast-storage.sh {
          pkgs_python3 = pkgs.python3;
          scripts_storage_prepare_py = ../../scripts/storage/prepare.py;
          lib_escapeShellArg_config_homelab_storage_group = lib.escapeShellArg config.homelab.storage.group;
          lib_escapeShellArg_config_homelab_storage_downloadsDir_podca = lib.escapeShellArg "${config.homelab.storage.downloadsDir}/podcasts";
        }
      );
      systemd.services.audiobookshelf.serviceConfig.ReadWritePaths = [
        "${config.homelab.storage.downloadsDir}/podcasts"
      ];
    })
  ];
}
