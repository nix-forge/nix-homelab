# Connects the applications a host enables. Everything here is a default written
# into the typed `homelab.integrations` options, so a host can override one
# field, or declare a connection itself, without giving up the rest.
{ config, lib, ... }:
let
  inherit (lib)
    mkDefault
    mkIf
    mkMerge
    mkOption
    types
    ;
  cfg = config.homelab.integrations.automatic;
  wired = config.homelab.integrations;
  inherit (config.homelab)
    apps
    catalog
    credentials
    storage
    ;
  lan = config.homelab.operations.lanHttps;
  proxied = lan.enable && catalog.jellyfin.web.publicUrl != null;
  jellyfinSite = lan.sites.${catalog.jellyfin.web.site};
  own = name: "${credentials.directory}/${name}";
  enabled = name: apps.${name}.enable && !(builtins.elem name cfg.exclude);
  anime =
    config.homelab.optional.apps.sonarr-anime.enable && !(builtins.elem "sonarr-anime" cfg.exclude);
  unpackerr = config.homelab.optional.apps.unpackerr.enable && managers != [ ];
  origin = name: catalog.${name}.web.upstream;
  hostOf =
    name:
    if lib.hasPrefix "http://" catalog.${name}.endpoint.url then
      catalog.${name}.endpoint.address
    else
      throw "homelab.integrations.automatic cannot connect ${name} at ${origin name}: it needs a plain http://ADDRESS:PORT listener.";
  withSeerr = enabled "seerr" && enabled "jellyfin";
  inherit (config.homelab.optional) quality;
  native = config.services;
  acceleration = native.jellyfin.hardwareAcceleration;
  naming = lib.mapAttrs (_: lib.mapAttrs (_: mkDefault)) (import ./naming.nix);

  libraries = lib.mapAttrs (_: entry: entry.library) (
    lib.filterAttrs (_: entry: entry ? library) (import ../catalog.nix).all
  );
  managers =
    lib.filter enabled [
      "sonarr"
      "radarr"
      "lidarr"
    ]
    ++ lib.optional anime "sonarr-anime";
  libraryPath = name: "${storage.libraryDir}/${libraries.${name}.folder}";
  rootPaths = name: map (folder: folder.path) (lib.attrValues wired.servarr.${name}.rootFolders);
  requestable = lib.filter (name: name == "sonarr" || name == "radarr") managers;
  clients = lib.filter enabled [
    "qbittorrent"
    "sabnzbd"
  ];
  websites =
    lib.filter enabled [
      "sonarr"
      "radarr"
      "lidarr"
      "prowlarr"
      "bazarr"
    ]
    ++ lib.optional anime "sonarr-anime";
  # Applications a person signs in to with an account created here.
  accounts = websites ++ lib.filter enabled [ "jellyfin" ] ++ audio ++ clients;
  audio = lib.filter enabled [
    "navidrome"
    "audiobookshelf"
  ];
  inherit (config.homelab) people;
  secret = file: { _secret = mkDefault file; };
  audioLogin = name: {
    username = secret usernameFile;
    password = secret (passwordFile name);
  };
  lookup = endpoint: name: { _lookup = { inherit endpoint name; }; };

  # Generate only what still points at the generated path.
  generate =
    name: path: file:
    lib.optionalAttrs (path == own name) { ${name} = file; };
  usernameFile = own "admin-username";
  passwordFile =
    name:
    if cfg.administrator.passwordFile == null then
      own "${name}-password"
    else
      cfg.administrator.passwordFile;
  apiKeyFiles =
    lib.genAttrs managers (name: wired.servarr.${name}.apiKeyFile)
    // lib.optionalAttrs (enabled "prowlarr") { prowlarr = wired.prowlarr.apiKeyFile; }
    // lib.optionalAttrs (enabled "bazarr") {
      bazarr = config.homelab.integration.services.bazarr.apiKeyFile;
    }
    // lib.optionalAttrs (enabled "sabnzbd") { sabnzbd = wired.downloadClients.sabnzbd.apiKeyFile; };
  bazarrManager =
    name: sync:
    let
      inherit (config.services.${name}.settings) server;
      segments = lib.filter (segment: segment != "") (lib.splitString "/" (server.urlbase or ""));
    in
    {
      ip = mkDefault (hostOf name);
      port = mkDefault server.port;
      base_url = mkDefault (lib.concatMapStrings (segment: "/${segment}") segments);
      apikey._secret = mkDefault wired.servarr.${name}.apiKeyFile;
      only_monitored = mkDefault true;
    }
    // lib.genAttrs sync (_: mkDefault 60);
in
{
  options.homelab.integrations.automatic = {
    enable = lib.mkEnableOption ''
      connections between the applications this host enables: library folders,
      download clients, indexer synchronization, subtitles, media libraries,
      requests and sign-in accounts. Navidrome and Audiobookshelf get their
      administrator and an account for each of `homelab.people`. Internal keys and first passwords are
      created on the host; `sudo homelab-credentials` shows the accounts.
      On an installation that already has accounts, set their passwords here first
    '';
    mode = mkOption {
      type = types.enum [
        "bootstrap"
        "managed"
      ];
      default = "managed";
      description = "Managed keeps the generated connections as declared. Bootstrap creates missing connections and leaves existing ones as they are.";
    };
    exclude = mkOption {
      type = types.listOf (
        types.enum [
          "audiobookshelf"
          "bazarr"
          "jellyfin"
          "lidarr"
          "navidrome"
          "prowlarr"
          "qbittorrent"
          "radarr"
          "sabnzbd"
          "seerr"
          "sonarr"
          "sonarr-anime"
        ]
      );
      default = [ ];
      description = "Enabled applications to leave alone. You configure their connections, keys and accounts yourself.";
    };
    administrator = {
      name = mkOption {
        type = types.strMatching "[A-Za-z0-9._-]+";
        default = "admin";
        description = "Name of the administrator account in each application.";
      };
      email = mkOption {
        type = types.str;
        default = "admin@homelab.invalid";
        description = "Address recorded for the Seerr administrator. Seerr mails it only after a mail agent is configured.";
      };
      passwordFile = mkOption {
        type = types.nullOr (types.strMatching "/[A-Za-z0-9_./-]+");
        default = null;
        description = "Runtime password file used for every administrator account. Null creates a separate password for each application.";
      };
    };
    subtitleLanguages = mkOption {
      type = types.nonEmptyListOf (types.strMatching "[a-z]{2}");
      default = [ "en" ];
      description = "Two-letter codes of the subtitle languages Bazarr looks for, most wanted first.";
    };
    qualityProfile = mkOption {
      type = types.str;
      default = if config.homelab.optional.quality.enable then "Homelab 1080p" else "HD-1080p";
      defaultText = lib.literalExpression ''if config.homelab.optional.quality.enable then "Homelab 1080p" else "HD-1080p"'';
      description = "Quality profile used for requests.";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion =
          !(enabled "qbittorrent")
          ||
            (apps.qbittorrent.credentialsFile == own "qbittorrent.ini") == (
              wired.downloadClients.qbittorrent.passwordFile == passwordFile "qbittorrent"
              && wired.downloadClients.qbittorrent.usernameFile == usernameFile
            );
        message = "homelab.apps.qbittorrent.credentialsFile and homelab.integrations.downloadClients.qbittorrent.{usernameFile,passwordFile} describe the same account. Override all of them or none.";
      }
    ];
    warnings = lib.optional (enabled "nzbget" && !(wired.downloadClients ? nzbget)) ''
      homelab: NZBGet keeps its own control password, so automatic integration cannot connect it. Declare the client and use it in each library manager:
        homelab.integrations.downloadClients.nzbget = { type = "nzbget"; name = "NZBGet"; port = ${toString apps.nzbget.controlPort}; usernameFile = "/run/..."; passwordFile = "/run/..."; };
        homelab.integrations.servarr.sonarr.downloadClients.nzbget.category = "sonarr";
    '';

    homelab = {
      credentials = {
        generated = mkMerge (
          [
            {
              admin-username = {
                kind = "text";
                text = cfg.administrator.name;
              };
            }
          ]
          ++ lib.mapAttrsToList (
            name: path: generate "${name}-api-key" path { kind = "api-key"; }
          ) apiKeyFiles
          ++ map (
            name: generate "${name}-password" credentials.accounts.${name}.passwordFile { kind = "password"; }
          ) accounts
          ++ lib.optionals (enabled "qbittorrent") [
            (generate "qbittorrent-api-key" apps.qbittorrent.apiKeyFile { kind = "qbittorrent-api-key"; })
            (generate "qbittorrent.ini" apps.qbittorrent.credentialsFile {
              kind = "qbittorrent-login";
              consumers = [ "qbittorrent.service" ];
              from = {
                username = usernameFile;
                password = passwordFile "qbittorrent";
              };
            })
          ]
          ++ lib.optional (enabled "sabnzbd") {
            "sabnzbd.ini" = {
              kind = "sabnzbd-login";
              consumers = [ "sabnzbd.service" ];
              from = {
                username = usernameFile;
                password = passwordFile "sabnzbd";
                api-key = wired.downloadClients.sabnzbd.apiKeyFile;
              };
            };
          }
        );
        accounts =
          let
            declared =
              name:
              if name == "qbittorrent" then
                wired.downloadClients.qbittorrent
              else if name == "jellyfin" then
                wired.jellyfin.administrator
              else if name == "sabnzbd" || builtins.elem name audio then
                {
                  inherit usernameFile;
                  passwordFile = passwordFile name;
                }
              else
                config.homelab.integration.webAuth.${name};
            account = title: name: source: {
              title = mkDefault title;
              url = mkDefault (
                if catalog.${name}.web.publicUrl != null then
                  catalog.${name}.web.publicUrl
                else
                  catalog.${name}.endpoint.url
              );
              username = mkIf (source.usernameFile == null) (mkDefault source.name);
              usernameFile = mkDefault source.usernameFile;
              passwordFile = mkDefault source.passwordFile;
            };
          in
          lib.genAttrs accounts (name: account catalog.${name}.title name (declared name))
          // lib.optionalAttrs withSeerr {
            seerr = account "${catalog.seerr.title} (signs in with Jellyfin)" "seerr" (declared "jellyfin");
          };
      };

      apps.qbittorrent = mkIf (enabled "qbittorrent") {
        credentialsFile = mkDefault (own "qbittorrent.ini");
        apiKeyFile = mkDefault (own "qbittorrent-api-key");
        configuration.mode = mkDefault cfg.mode;
      };

      optional.quality = mkIf quality.enable {
        sonarrApiKeyFile = mkIf (enabled "sonarr") (mkDefault wired.servarr.sonarr.apiKeyFile);
        radarrApiKeyFile = mkIf (enabled "radarr") (mkDefault wired.servarr.radarr.apiKeyFile);
        sonarrAnimeApiKeyFile = mkIf anime (mkDefault wired.servarr.sonarr-anime.apiKeyFile);
      };

      integrations = {
        downloadClients = {
          qbittorrent = mkIf (enabled "qbittorrent") {
            type = mkDefault "qbittorrent";
            name = mkDefault "qBittorrent";
            host = mkDefault apps.qbittorrent.bindAddress;
            port = mkDefault apps.qbittorrent.webuiPort;
            usernameFile = mkDefault usernameFile;
            passwordFile = mkDefault (passwordFile "qbittorrent");
            manageCategories = mkDefault true;
          };
          sabnzbd = mkIf (enabled "sabnzbd") {
            type = mkDefault "sabnzbd";
            name = mkDefault "SABnzbd";
            host = mkDefault (hostOf "sabnzbd");
            port = mkDefault apps.sabnzbd.port;
            apiKeyFile = mkDefault (own "sabnzbd-api-key");
            after = mkDefault [ "sabnzbd.service" ];
          };
        };

        servarr = lib.genAttrs managers (name: {
          kind = mkDefault (if name == "sonarr-anime" then "sonarr" else name);
          localService = mkIf (name == "sonarr-anime") (mkDefault "sonarr-anime");
          url = mkDefault catalog.${name}.endpoint.url;
          apiKeyFile = mkDefault (own "${name}-api-key");
          installApiKey = mkDefault true;
          mode = mkDefault cfg.mode;
          after = [ "homelab-storage.service" ] ++ credentials.secretUnits;
          rootFolders.main = {
            path = mkDefault (libraryPath name);
            extraSettings = mkIf (name == "lidarr") {
              name = mkDefault "Music";
              defaultMetadataProfileId = mkDefault (lookup "metadataprofile" "Standard");
              defaultQualityProfileId = mkDefault (lookup "qualityprofile" "Standard");
              defaultMonitorOption = mkDefault "future";
              defaultNewItemMonitorOption = mkDefault "none";
              defaultTags = mkDefault [ ];
            };
          };
          downloadClients = lib.genAttrs clients (_: {
            category = mkDefault name;
            # A torrent leaves the client only after it reached its seeding limit.
            removeCompletedDownloads = mkDefault true;
            removeFailedDownloads = mkDefault true;
          });
          settings = {
            downloadHandling = {
              enableCompletedDownloadHandling = mkDefault true;
              autoRedownloadFailed = mkDefault true;
            };
            mediaManagement = {
              copyUsingHardlinks = mkDefault true;
              recycleBin = mkDefault "${storage.libraryDir}/.recycle/${name}";
              recycleBinCleanupDays = mkDefault 30;
              # The quality profiles rank corrected releases themselves.
              downloadPropersAndRepacks = mkIf (quality.enable && name != "lidarr") (mkDefault "doNotPrefer");
            };
            naming = naming.${wired.servarr.${name}.kind};
            refuseDangerousDownloads = mkIf (name != "lidarr") (mkDefault true);
          };
        });

        prowlarr = mkIf (enabled "prowlarr") {
          url = mkDefault catalog.prowlarr.endpoint.url;
          apiKeyFile = mkDefault (own "prowlarr-api-key");
          installApiKey = mkDefault true;
          mode = mkDefault cfg.mode;
          after = credentials.secretUnits;
          applications = lib.genAttrs managers (_: { });
          proxies = {
            vpn = mkIf config.homelab.indexerProxy.enable {
              type = mkDefault "socks5";
              tags = mkDefault [ "vpn" ];
              host = mkDefault config.homelab.vpn.namespace.bindAddress;
              inherit (config.homelab.indexerProxy)
                port
                username
                usernameFile
                passwordFile
                ;
            };
            flaresolverr = mkIf config.homelab.optional.apps.flaresolverr.enable {
              type = mkDefault "flaresolverr";
              url = mkDefault "${catalog.flaresolverr.endpoint.url}/";
              tags = mkDefault [ "flaresolverr" ];
            };
          };
        };

        jellyfin = mkIf (enabled "jellyfin") {
          url = mkDefault "http://127.0.0.1:8096";
          mode = mkDefault cfg.mode;
          after = [ "homelab-storage.service" ] ++ credentials.secretUnits;
          administrator = {
            name = mkDefault cfg.administrator.name;
            passwordFile = mkDefault (passwordFile "jellyfin");
          };
          libraries = lib.listToAttrs (
            map (
              name:
              lib.nameValuePair libraries.${name}.title {
                collectionType = mkDefault libraries.${name}.type;
                paths = mkDefault (rootPaths name);
                # A library of this name may already hold other folders.
                keepExtraPaths = mkDefault true;
                # Imports appear at once instead of after the daily scan.
                enableRealtimeMonitor = mkDefault true;
              }
            ) managers
          );
          encoding = {
            enableThrottling = mkDefault native.jellyfin.transcoding.throttleTranscoding;
            enableSegmentDeletion = mkDefault native.jellyfin.transcoding.deleteSegments;
          }
          // lib.optionalAttrs acceleration.enable {
            hardwareAccelerationType = mkDefault acceleration.type;
            hardwareDecodingCodecs = mkDefault (
              lib.attrNames (
                lib.filterAttrs (
                  codec: allowed: allowed && !(lib.hasSuffix "bit" codec)
                ) native.jellyfin.transcoding.hardwareDecodingCodecs
              )
            );
            extraSettings = lib.mapAttrs (_: mkDefault) (
              {
                EnableHardwareEncoding = native.jellyfin.transcoding.enableHardwareEncoding;
                EnableTonemapping = native.jellyfin.transcoding.enableToneMapping;
                AllowHevcEncoding = native.jellyfin.transcoding.hardwareEncodingCodecs.hevc;
                AllowAv1Encoding = native.jellyfin.transcoding.hardwareEncodingCodecs.av1;
                EnableDecodingColorDepth10Hevc = native.jellyfin.transcoding.hardwareDecodingCodecs.hevc10bit;
              }
              // lib.optionalAttrs (acceleration.device != null) (
                {
                  vaapi.VaapiDevice = acceleration.device;
                  qsv.QsvDevice = acceleration.device;
                }
                .${acceleration.type} or { }
              )
            );
          };
          users = lib.mapAttrs (_: person: {
            passwordFile = mkDefault person.passwordFile;
            enableAllFolders = mkDefault true;
            # Browsers and televisions cannot play every format themselves.
            enableAudioPlaybackTranscoding = mkDefault true;
            enableVideoPlaybackTranscoding = mkDefault true;
          }) people;
          # Behind the local proxy, Jellyfin otherwise sees every client as this host.
          network = mkIf proxied {
            knownProxies = mkDefault [ "127.0.0.1" ];
            # Jellyfin refuses clients outside these networks.
            localNetworkSubnets = mkDefault (
              if jellyfinSite.allowedCIDRs == null then lan.allowedCIDRs else jellyfinSite.allowedCIDRs
            );
          };
        };

        seerr = mkIf withSeerr {
          url = mkDefault catalog.seerr.endpoint.url;
          mode = mkDefault cfg.mode;
          after = credentials.secretUnits;
          jellyfin = {
            email = mkDefault cfg.administrator.email;
            libraries = mkDefault (
              map (name: libraries.${name}.title) (requestable ++ lib.optional anime "sonarr-anime")
            );
            externalUrl = mkIf proxied (mkDefault catalog.jellyfin.web.publicUrl);
          };
          extraMainSettings = mkIf (catalog.seerr.web.publicUrl != null) {
            applicationUrl = mkDefault catalog.seerr.web.publicUrl;
          };
          destinations = lib.genAttrs requestable (name: {
            manager = mkDefault name;
            rootFolder = mkDefault "main";
            qualityProfile = mkDefault cfg.qualityProfile;
            isDefault = mkDefault true;
          });
        };
      };

      storage.extraDirectories = lib.filter (lib.hasPrefix "${storage.rootDir}/") (
        lib.concatMap rootPaths managers
      );

      integration = {
        enable = mkDefault true;
        services.navidrome = mkIf (enabled "navidrome") {
          url = mkDefault catalog.navidrome.endpoint.url;
          mode = mkDefault cfg.mode;
          after = credentials.secretUnits;
          settings = {
            login = audioLogin "navidrome";
            users = lib.mapAttrs (_: person: {
              name = mkDefault person.displayName;
              password = secret person.passwordFile;
              isAdmin = mkDefault false;
            }) people;
          };
        };
        services.audiobookshelf = mkIf (enabled "audiobookshelf") {
          url = mkDefault catalog.audiobookshelf.endpoint.url;
          mode = mkDefault cfg.mode;
          after = [ "homelab-storage.service" ] ++ credentials.secretUnits;
          settings = {
            login = audioLogin "audiobookshelf";
            libraries.Audiobooks = {
              folders = mkDefault [ { fullPath = "${storage.libraryDir}/audiobooks"; } ];
              mediaType = mkDefault "book";
              icon = mkDefault "audiobookshelf";
              keepExtraFolders = mkDefault true;
            };
            libraries.Podcasts = {
              folders = mkDefault [ { fullPath = "${storage.downloadsDir}/podcasts"; } ];
              mediaType = mkDefault "podcast";
              icon = mkDefault "podcast";
              keepExtraFolders = mkDefault true;
            };
            users = lib.mapAttrs (_: person: {
              password = secret person.passwordFile;
              type = mkDefault "user";
              isActive = mkDefault true;
            }) people;
          };
        };
        services.bazarr = mkIf (enabled "bazarr") {
          url = mkDefault catalog.bazarr.endpoint.url;
          apiKeyFile = mkDefault (own "bazarr-api-key");
          installApiKey = mkDefault true;
          mode = mkDefault cfg.mode;
          after = map (name: "homelab-integrate-${name}.service") requestable ++ credentials.secretUnits;
          settings = {
            enabledLanguages = mkDefault cfg.subtitleLanguages;
            languageProfiles.Household = mkDefault {
              cutoff = 1;
              items = lib.imap1 (id: language: {
                inherit id language;
                hi = "False";
                forced = "False";
                audio_exclude = "False";
                audio_only_include = "False";
              }) cfg.subtitleLanguages;
            };
            defaultProfiles = {
              series = mkDefault "Household";
              movies = mkDefault "Household";
            };
            general = {
              use_sonarr = mkDefault (enabled "sonarr");
              use_radarr = mkDefault (enabled "radarr");
            };
            # Sources that need no account, until someone chooses others.
            initialProviders = mkDefault [
              "gestdown"
              "yifysubtitles"
            ];
            # Shifts subtitles that do not match the soundtrack.
            subsync = {
              use_subsync = mkDefault true;
              use_subsync_threshold = mkDefault true;
              use_subsync_movie_threshold = mkDefault true;
            };
            sonarr = mkIf (enabled "sonarr") (bazarrManager "sonarr" [ "series_sync" ]);
            radarr = mkIf (enabled "radarr") (bazarrManager "radarr" [ "movies_sync" ]);
          };
        };
        webAuth = lib.genAttrs websites (name: {
          kind = mkDefault (if name == "sonarr-anime" then "sonarr" else name);
          serviceUnit = mkDefault "${name}.service";
          url = mkDefault catalog.${name}.endpoint.url;
          usernameFile = mkDefault usernameFile;
          passwordFile = mkDefault (passwordFile name);
          apiKeyFile = mkDefault apiKeyFiles.${name};
          after = [ "homelab-integrate-${name}.service" ] ++ credentials.secretUnits;
          allowedCIDRs = mkIf (!(lib.hasPrefix "127." (hostOf name))) (mkDefault [ "${hostOf name}/32" ]);
        });
      };
    };

    homelab.operations.pressure.clients = lib.mapAttrs (_: lib.mapAttrs (_: mkDefault)) (
      lib.optionalAttrs (enabled "qbittorrent") {
        qbittorrent = {
          inherit (catalog.qbittorrent.endpoint) url;
          credentialsFile = apps.qbittorrent.apiKeyFile;
        };
      }
      // lib.optionalAttrs (enabled "sabnzbd") {
        sabnzbd = {
          inherit (catalog.sabnzbd.endpoint) url;
          credentialsFile = wired.downloadClients.sabnzbd.apiKeyFile;
        };
      }
    );

    services = {
      unpackerr.settings = mkIf unpackerr (
        lib.mapAttrs (_: mkDefault) (
          lib.zipAttrs (
            map (name: {
              ${wired.servarr.${name}.kind} = {
                inherit (wired.servarr.${name}) url;
                api_key = "filepath:/run/credentials/unpackerr.service/${name}";
                paths = [ "${storage.downloadsDir}/torrents" ];
                protocols = "torrent";
                # Seeding continues from the archive.
                delete_orig = false;
              };
            }) managers
          )
        )
      );
      sabnzbd = mkIf (enabled "sabnzbd") {
        secretFiles = [ "/run/credentials/sabnzbd.service/homelab-login" ];
        # Library managers refuse a category the client does not know.
        settings.categories = lib.genAttrs managers (name: {
          name = mkDefault name;
          dir = mkDefault name;
          pp = mkDefault 3;
          script = mkDefault "Default";
          priority = mkDefault (-100);
        });
      };
    };

    systemd.services = mkMerge [
      (mkIf (enabled "sabnzbd") {
        sabnzbd.serviceConfig.LoadCredential = [ "homelab-login:${own "sabnzbd.ini"}" ];
      })
      (mkIf unpackerr {
        unpackerr = {
          after = credentials.secretUnits;
          wants = credentials.secretUnits;
          serviceConfig.LoadCredential = map (name: "${name}:${wired.servarr.${name}.apiKeyFile}") managers;
        };
      })
      # Bazarr reads its key itself, before its integration job is ordered.
      (mkIf (enabled "bazarr") {
        bazarr = {
          after = credentials.secretUnits;
          wants = credentials.secretUnits;
        };
      })
      # Requests need the quality profile. Without this it first appears at the
      # weekly synchronization. Ordering alone: requests already set up outlive a guide outage.
      (mkIf quality.enable {
        recyclarr.wantedBy = [ "homelab-deferred.target" ];
        homelab-integrate-seerr = mkIf withSeerr { after = [ "recyclarr.service" ]; };
      })
    ];
  };
}
