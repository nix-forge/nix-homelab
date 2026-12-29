{
  config,
  lib,
  pkgs,
  ...
}:
let
  catalog = import ../catalog.nix;
  cfg = config.homelab.integration;
  inherit (config.homelab) vpn;
  json = pkgs.formats.json { };
  secretName = path: "secret-${builtins.substring 0 24 (builtins.hashString "sha256" path)}";
  secretPaths =
    value:
    if builtins.isAttrs value then
      if value ? _secret then [ value._secret ] else lib.concatMap secretPaths (lib.attrValues value)
    else if builtins.isList value then
      lib.concatMap secretPaths value
    else
      [ ];
  validSecretReferences = import ../lib/secret-references.nix lib;
  runtime =
    value:
    if builtins.isAttrs value then
      if value ? _secret then
        { _credential = secretName value._secret; }
      else
        lib.mapAttrs (_: runtime) value
    else if builtins.isList value then
      map runtime value
    else
      value;
  keysOnly =
    allowed: value:
    builtins.isAttrs value && lib.all (key: builtins.elem key allowed) (builtins.attrNames value);
  typedFields =
    schema: value:
    keysOnly (builtins.attrNames schema) value
    && lib.all (key: schema.${key} value.${key}) (builtins.attrNames value);
  strings = value: builtins.isList value && lib.all builtins.isString value;
  secretValue =
    value:
    builtins.isString value
    || (
      builtins.isAttrs value
      && builtins.attrNames value == [ "_secret" ]
      && builtins.isString value._secret
    );
  managerSettings =
    settings:
    let
      downloadHandling = {
        enableCompletedDownloadHandling = builtins.isBool;
        autoRedownloadFailed = builtins.isBool;
        autoRedownloadFailedFromInteractiveSearch = builtins.isBool;
      };
      mediaManagement = {
        recycleBin = builtins.isString;
        recycleBinCleanupDays = builtins.isInt;
        downloadPropersAndRepacks = builtins.isString;
        deleteEmptyFolders = builtins.isBool;
        fileDate = builtins.isString;
        rescanAfterRefresh = builtins.isString;
        setPermissionsLinux = builtins.isBool;
        chmodFolder = builtins.isString;
        chownGroup = builtins.isString;
        skipFreeSpaceCheckWhenImporting = builtins.isBool;
        minimumFreeSpaceWhenImporting = builtins.isInt;
        copyUsingHardlinks = builtins.isBool;
        useScriptImport = builtins.isBool;
        scriptImportPath = builtins.isString;
        importExtraFiles = builtins.isBool;
        extraFileExtensions = builtins.isString;
        enableMediaInfo = builtins.isBool;
        autoUnmonitorPreviouslyDownloadedEpisodes = builtins.isBool;
        createEmptySeriesFolders = builtins.isBool;
        episodeTitleRequired = builtins.isString;
        autoUnmonitorPreviouslyDownloadedMovies = builtins.isBool;
        createEmptyMovieFolders = builtins.isBool;
        autoRenameFolders = builtins.isBool;
        pathsDefaultStatic = builtins.isBool;
        autoUnmonitorPreviouslyDownloadedTracks = builtins.isBool;
        createEmptyArtistFolders = builtins.isBool;
        watchLibraryForChanges = builtins.isBool;
        allowFingerprinting = builtins.isString;
      };
      naming = {
        renameEpisodes = builtins.isBool;
        renameMovies = builtins.isBool;
        renameTracks = builtins.isBool;
        replaceIllegalCharacters = builtins.isBool;
        colonReplacementFormat = builtins.isInt;
        customColonReplacementFormat = builtins.isString;
        multiEpisodeStyle = builtins.isInt;
        standardEpisodeFormat = builtins.isString;
        dailyEpisodeFormat = builtins.isString;
        animeEpisodeFormat = builtins.isString;
        seriesFolderFormat = builtins.isString;
        seasonFolderFormat = builtins.isString;
        specialsFolderFormat = builtins.isString;
        standardMovieFormat = builtins.isString;
        movieFolderFormat = builtins.isString;
        standardTrackFormat = builtins.isString;
        multiDiscTrackFormat = builtins.isString;
        artistFolderFormat = builtins.isString;
      };
      metadataProvider = {
        writeAudioTags = builtins.isString;
        scrubAudioTags = builtins.isBool;
        embedCoverArt = builtins.isBool;
      };
      schemas = {
        inherit
          downloadHandling
          mediaManagement
          naming
          metadataProvider
          ;
      };
    in
    keysOnly (builtins.attrNames schemas ++ [ "refuseDangerousDownloads" ]) settings
    && builtins.isBool (settings.refuseDangerousDownloads or false)
    && lib.all (name: typedFields schemas.${name} settings.${name}) (
      builtins.attrNames (removeAttrs settings [ "refuseDangerousDownloads" ])
    );
  loginSettings =
    value:
    typedFields {
      username = secretValue;
      password = secretValue;
      hostname = builtins.isString;
      port = builtins.isInt;
      useSsl = builtins.isBool;
      urlBase = builtins.isString;
      email = secretValue;
      serverType = builtins.isInt;
    } value;
  jellyfinLibrary =
    value:
    typedFields {
      collectionType = builtins.isString;
      paths = strings;
      keepExtraPaths = builtins.isBool;
      options = builtins.isAttrs;
    } value
    && value ? collectionType
    && value ? paths;
  jellyfinUser =
    value:
    typedFields {
      name = secretValue;
      password = secretValue;
      policy = builtins.isAttrs;
    } value;
  jellyfinNetwork =
    value:
    typedFields {
      KnownProxies = strings;
      LocalNetworkAddresses = strings;
      LocalNetworkSubnets = strings;
      EnableRemoteAccess = builtins.isBool;
      EnableUPnP = builtins.isBool;
    } value;
  seerrDestination =
    value:
    typedFields {
      name = builtins.isString;
      hostname = builtins.isString;
      port = builtins.isInt;
      apiKey = secretValue;
      useSsl = builtins.isBool;
      baseUrl = builtins.isString;
      activeProfileName = builtins.isString;
      activeAnimeProfileName = builtins.isString;
      activeDirectory = builtins.isString;
      activeAnimeDirectory = builtins.isString;
      isDefault = builtins.isBool;
      is4k = builtins.isBool;
      externalUrl = builtins.isString;
      syncEnabled = builtins.isBool;
      preventSearch = builtins.isBool;
      minimumAvailability = builtins.isString;
      enableSeasonFolders = builtins.isBool;
    } value;
  audiobookLibrary =
    value:
    typedFields {
      folders =
        items:
        builtins.isList items && lib.all (item: typedFields { fullPath = builtins.isString; } item) items;
      mediaType = builtins.isString;
      icon = builtins.isString;
      keepExtraFolders = builtins.isBool;
    } value
    && value ? folders
    && value ? mediaType;
  accountSettings =
    value:
    typedFields {
      name = builtins.isString;
      username = secretValue;
      password = secretValue;
      isAdmin = builtins.isBool;
      type = builtins.isString;
      isActive = builtins.isBool;
      permissions = builtins.isAttrs;
    } value;
  typedSettings =
    kind: settings:
    if
      builtins.elem kind [
        "sonarr"
        "radarr"
        "lidarr"
        "prowlarr"
      ]
    then
      managerSettings settings
    else if kind == "jellyfin" then
      keysOnly [
        "login"
        "startup"
        "encoding"
        "network"
        "branding"
        "playback"
        "libraries"
        "users"
      ] settings
      && (!(settings ? login) || loginSettings settings.login)
      && (!(settings ? startup) || builtins.isAttrs settings.startup)
      && (!(settings ? encoding) || builtins.isAttrs settings.encoding)
      && (!(settings ? network) || jellyfinNetwork settings.network)
      && (
        !(settings ? playback)
        || typedFields {
          AudioLanguagePreference = builtins.isString;
          PlayDefaultAudioTrack = builtins.isBool;
          RememberAudioSelections = builtins.isBool;
          SubtitleLanguagePreference = builtins.isString;
          SubtitleMode = builtins.isString;
        } settings.playback
      )
      && (
        !(settings ? branding)
        || typedFields {
          CustomCss = builtins.isString;
          LoginDisclaimer = builtins.isString;
          SplashscreenEnabled = builtins.isBool;
        } settings.branding
      )
      && (
        !(settings ? libraries)
        ||
          builtins.isAttrs settings.libraries && lib.all jellyfinLibrary (lib.attrValues settings.libraries)
      )
      && (
        !(settings ? users)
        || builtins.isAttrs settings.users && lib.all jellyfinUser (lib.attrValues settings.users)
      )
    else if kind == "seerr" then
      keysOnly [
        "login"
        "libraries"
        "jellyfin"
        "radarr"
        "sonarr"
        "main"
        "network"
        "notifications"
        "autoApproveUsers"
      ] settings
      && (!(settings ? login) || loginSettings settings.login)
      && (!(settings ? libraries) || strings settings.libraries)
      && (
        !(settings ? jellyfin) || typedFields { externalHostname = builtins.isString; } settings.jellyfin
      )
      && (
        !(settings ? autoApproveUsers)
        || builtins.isList settings.autoApproveUsers && lib.all secretValue settings.autoApproveUsers
      )
      &&
        lib.all
          (
            name:
            !(builtins.hasAttr name settings)
            || builtins.isAttrs settings.${name} && lib.all seerrDestination (lib.attrValues settings.${name})
          )
          [
            "radarr"
            "sonarr"
          ]
      && lib.all (name: !(builtins.hasAttr name settings) || builtins.isAttrs settings.${name}) [
        "main"
        "network"
        "notifications"
      ]
    else if kind == "bazarr" then
      keysOnly [
        "general"
        "sonarr"
        "radarr"
        "providers"
        "languageProfiles"
        "enabledLanguages"
        "defaultProfiles"
        "seriesTypeProfiles"
        "initialProviders"
        "subsync"
      ] settings
      && lib.all (name: !(builtins.hasAttr name settings) || builtins.isAttrs settings.${name}) [
        "general"
        "subsync"
        "sonarr"
        "radarr"
        "providers"
        "languageProfiles"
        "defaultProfiles"
        "seriesTypeProfiles"
      ]
      && (!(settings ? enabledLanguages) || strings settings.enabledLanguages)
      && (!(settings ? initialProviders) || strings settings.initialProviders)
      && (
        !(settings ? seriesTypeProfiles)
        || lib.all builtins.isString (lib.attrValues settings.seriesTypeProfiles)
      )
    else if kind == "navidrome" then
      keysOnly [ "login" "users" ] settings
      && (!(settings ? login) || loginSettings settings.login)
      && (
        !(settings ? users)
        || builtins.isAttrs settings.users && lib.all accountSettings (lib.attrValues settings.users)
      )
    else if kind == "audiobookshelf" then
      keysOnly [ "login" "libraries" "users" ] settings
      && (!(settings ? login) || loginSettings settings.login)
      && (
        !(settings ? libraries)
        ||
          builtins.isAttrs settings.libraries && lib.all audiobookLibrary (lib.attrValues settings.libraries)
      )
      && (
        !(settings ? users)
        || builtins.isAttrs settings.users && lib.all accountSettings (lib.attrValues settings.users)
      )
    else if kind == "autobrr" then
      keysOnly [ "downloadClients" "filters" ] settings
      && lib.all (name: !(builtins.hasAttr name settings) || builtins.isAttrs settings.${name}) [
        "downloadClients"
        "filters"
      ]
    else
      settings == { };
  keyed = lib.filterAttrs (_: service: service.installApiKey) cfg.services;
  servarrKeys = lib.filterAttrs (_: service: service.kind != "bazarr") keyed;
  bazarrKeys = lib.filterAttrs (_: service: service.kind == "bazarr") keyed;
  localService = service: if service.localService == null then service.kind else service.localService;
  definition =
    service:
    {
      inherit (service) kind url mode;
      settings = lib.recursiveUpdate service.settings service.extraSettings;
      resources = service.resources ++ service.extraResources;
      apiKey = if service.apiKeyFile == null then "" else { _secret = service.apiKeyFile; };
    }
    // lib.optionalAttrs (
      vpn.enable && lib.hasPrefix "http://${vpn.namespace.bindAddress}:" service.url
    ) { allowLinkLocalHttp = true; }
    // lib.optionalAttrs (service.privateIndexersFile != null) {
      privateIndexers = {
        _secret = service.privateIndexersFile;
      };
    };
  paths = service: lib.unique (secretPaths (definition service));
  configFile =
    name: service: json.generate "homelab-${name}-integration.json" (runtime (definition service));
  command =
    name: service:
    "${pkgs.python3}/bin/python3 ${../../scripts/integration}/reconcile.py ${configFile name service}";
  integrationKinds = lib.unique (
    lib.filter (kind: kind != null) (
      map (service: service.integration or null) (lib.attrValues (catalog.core // catalog.optional))
    )
  );
  resourceType = lib.types.submodule {
    options = {
      endpoint = lib.mkOption {
        type = lib.types.enum [
          "rootfolder"
          "downloadclient"
          "indexer"
          "indexerproxy"
          "applications"
          "tag"
          "qualityprofile"
          "delayprofile"
          "notification"
          "remotepathmapping"
          "importlist"
          "releaseprofile"
        ];
        description = "Supported Arr collection endpoint.";
      };
      match = lib.mkOption {
        type = lib.types.attrsOf json.type;
        description = "Stable name, path, or label used to find exactly one owned object. Tag labels match without case distinctions.";
      };
      values = lib.mkOption {
        inherit (json) type;
        default = { };
        description = "Declared provider fields, validated against the running application's schema.";
      };
    };
  };
  inherit (import ../lib/first-visitor.nix)
    readyDirectory
    readyFile
    firstVisitorKind
    withhold
    ;
  claimable = lib.filterAttrs (_: service: firstVisitorKind service.kind) cfg.services;
  # Without an answer from the application, its site stays as it is.
  publishClaim = pkgs.writeShellScript "homelab-publish-claim" ''
    [ -f "$1" ] || exit 0
    case "$(${pkgs.coreutils}/bin/head -c 3 "$1")" in
      yes) ${pkgs.coreutils}/bin/touch "$2" ;;
      no) ${pkgs.coreutils}/bin/rm -f "$2" ;;
    esac
  '';
  # Jobs whose application runs on this host, by the unit that runs it.
  claimedLocally = lib.filterAttrs (
    _: service:
    lib.hasPrefix "http://" service.url && (config.services.${localService service}.enable or false)
  ) claimable;
in
{
  imports = [
    ./automatic.nix
    ./credentials.nix
    ./people.nix
    ./sign-on.nix
    ./services/jellyfin.nix
    ./services/prowlarr.nix
    ./services/seerr.nix
    ./services/servarr.nix
    ./web-auth.nix
  ];

  options.homelab.integration = {
    enable = lib.mkEnableOption "authenticated application reconciliation";
    interval = lib.mkOption {
      type = lib.types.str;
      default = "1h";
      description = "Delay between completed reconciliation runs. No overlapping jobs are started. Jobs also run at boot and at every activation.";
    };
    services = lib.mkOption {
      default = { };
      description = "Application API jobs. Settings support {_secret = /absolute/runtime/path;} references; values are loaded through systemd credentials.";
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }: {
            options = {
              kind = lib.mkOption {
                type = lib.types.enum integrationKinds;
                default = name;
                description = "Application API adapter.";
              };
              url = lib.mkOption {
                type = lib.types.strMatching "https?://[^@?#]+";
                description = "Local HTTP or remote HTTPS API base URL. Redirects and credential-bearing URLs are rejected.";
              };
              installApiKey = lib.mkOption {
                type = lib.types.bool;
                default = false;
                description = "Install a user-provided key into a local Servarr runtime environment file or Bazarr configuration. Restart the key unit when present and the application after rotation.";
              };
              localService = lib.mkOption {
                type = lib.types.nullOr (lib.types.enum [ "sonarr-anime" ]);
                default = null;
                description = "Local unit that owns this instance. Set to sonarr-anime for the independent anime process.";
              };
              apiKeyFile = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "User-supplied runtime API key file. Jellyfin, Seerr, Navidrome and Audiobookshelf may instead use settings.login.";
              };
              privateIndexersFile = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Runtime JSON document of private Prowlarr indexer selections. Loaded as a systemd credential, never copied to the Nix store.";
              };
              mode = lib.mkOption {
                type = lib.types.enum [
                  "bootstrap"
                  "managed"
                ];
                default = "bootstrap";
                description = "Bootstrap preserves existing objects. Managed updates declared fields. Neither mode deletes undeclared objects.";
              };
              after = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                description = "Additional prerequisite systemd units, including user secret activation and other integration jobs.";
              };
              resources = lib.mkOption {
                type = lib.types.listOf resourceType;
                default = [ ];
                description = "Typed Arr resource envelopes. Provider-specific values remain schema-validated by the running application.";
              };
              extraResources = lib.mkOption {
                type = lib.types.listOf json.type;
                default = [ ];
                description = "Unsupported raw Arr resources for forward compatibility. They retain runtime secret validation but carry no versioned compatibility promise.";
              };
              settings = lib.mkOption {
                inherit (json) type;
                default = { };
                description = "Typed adapter configuration for supported libraries, accounts, request policies and subtitle settings. See the integration guide.";
              };
              extraSettings = lib.mkOption {
                inherit (json) type;
                default = { };
                description = "Unsupported raw adapter settings recursively merged over typed settings for forward compatibility. These fields carry no versioned compatibility promise.";
              };
            };
          }
        )
      );
    };
  };
  config = lib.mkIf cfg.enable {
    services = lib.mapAttrs' (
      name: service:
      lib.nameValuePair (localService service) {
        environmentFiles = [ "/run/homelab-key-${name}/environment" ];
      }
    ) servarrKeys;
    assertions = [
      {
        assertion =
          builtins.length (lib.attrValues keyed)
          == builtins.length (lib.unique (map localService (lib.attrValues keyed)));
        message = "Only one integration job may install each local application's API key.";
      }
    ]
    ++ lib.flatten (
      lib.mapAttrsToList (name: service: [
        {
          assertion = service.localService == null || service.kind == "sonarr";
          message = "Integration ${name} can select sonarr-anime only for a Sonarr adapter.";
        }
        {
          assertion = validSecretReferences (definition service);
          message = "Integration ${name} passwords, API keys, tokens, cookies and webhook addresses must use runtime _secret references.";
        }
        {
          assertion = service.privateIndexersFile == null || service.kind == "prowlarr";
          message = "Private indexer documents are supported only by Prowlarr.";
        }
        {
          assertion = typedSettings service.kind service.settings;
          message = "Integration ${name} does not satisfy the ${service.kind} typed settings contract. Move unsupported upstream fields to extraSettings.";
        }
        {
          assertion = lib.all (
            path:
            builtins.isString path
            && lib.hasPrefix "/" path
            && !(lib.hasPrefix "/nix/store" path)
            && !(lib.hasInfix ":" path)
            && !(lib.hasInfix "\n" path)
          ) (paths service);
          message = "Integration ${name} needs absolute runtime secret paths outside the Nix store.";
        }
        {
          assertion = builtins.match "[a-zA-Z0-9_-]+" name != null;
          message = "Integration names must be safe systemd unit names.";
        }
        {
          assertion = lib.all (
            resource:
            resource.match != { }
            && lib.all (
              key:
              builtins.elem key [
                "name"
                "path"
                "label"
              ]
            ) (builtins.attrNames resource.match)
          ) service.resources;
          message = "Integration ${name} resources require a stable name, path, or label match.";
        }
        {
          assertion = lib.all (
            resource:
            (resource.endpoint == "importlist" -> service.kind != "prowlarr")
            && (
              resource.endpoint == "releaseprofile"
              -> (
                builtins.elem service.kind [
                  "sonarr"
                  "radarr"
                ]
                && resource.match ? name
              )
            )
          ) service.resources;
          message = "Integration ${name} declares an unsupported resource. Import lists need Sonarr, Radarr or Lidarr; release profiles need Sonarr or Radarr and a name match.";
        }
        {
          assertion =
            service.apiKeyFile != null
            || builtins.elem service.kind [
              "jellyfin"
              "seerr"
              "navidrome"
              "audiobookshelf"
            ];
          message = "Integration ${name} requires a user-supplied apiKeyFile.";
        }
        {
          assertion =
            service.installApiKey
            -> (
              builtins.elem service.kind [
                "sonarr"
                "radarr"
                "lidarr"
                "prowlarr"
                "bazarr"
              ]
              && config.services.${localService service}.enable
              && service.apiKeyFile != null
            );
          message = "API key installation supports local Servarr and Bazarr services only.";
        }
      ]) cfg.services
    );
    systemd.services =
      (lib.mapAttrs' (
        name: service:
        lib.nameValuePair "homelab-integrate-${name}" {
          description = "Reconcile ${name} application configuration";
          wantedBy = [
            "homelab-deferred.target"
          ]
          ++ lib.optional (claimedLocally ? ${name}) "${localService service}.service";
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
            "${localService service}.service"
          ]
          ++ service.after;
          # Prowlarr protects its sources even while the job of a manager fails.
          requires = lib.filter (
            unit: service.kind != "prowlarr" || !(lib.hasPrefix "homelab-integrate-" unit)
          ) service.after;
          # A run that began before the application stopped must not answer for
          # the application that starts next.
          partOf = lib.optional (claimedLocally ? ${name}) "${localService service}.service";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = command name service;
            # The job records whether an administrator exists, even when a later
            # step fails. The proxy cannot read its private directory, which
            # disappears with each run and so never holds an old answer.
            ExecStopPost = lib.mkIf (firstVisitorKind service.kind) [
              "+${publishClaim} /run/homelab-integrate-${name}/claimed ${readyFile name}"
            ];
            Restart = "on-failure";
            RestartSec = "30s";
            RestartSteps = 5;
            RestartMaxDelaySec = "15min";
            RestartPreventExitStatus = 65;
            LoadCredential = map (path: "${secretName path}:${path}") (paths service);
            DynamicUser = true;
            StateDirectory = "homelab-integrate-${name}";
            StateDirectoryMode = "0700";
            RuntimeDirectory = "homelab-integrate-${name}";
            RuntimeDirectoryMode = "0700";
            UMask = "0077";
            NoNewPrivileges = true;
            PrivateTmp = true;
            PrivateDevices = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectControlGroups = true;
            RestrictSUIDSGID = true;
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_INET6"
              "AF_UNIX"
            ];
            CapabilityBoundingSet = "";
            MemoryMax = "192M";
            CPUQuota = "25%";
            TimeoutStartSec = "5min";
          };
        }
      ) cfg.services)
      // (lib.concatMapAttrs (
        name: service: withhold pkgs name "${localService service}.service"
      ) claimedLocally)
      // (lib.mapAttrs' (
        name: service:
        lib.nameValuePair "homelab-key-${name}" {
          before = [ "${localService service}.service" ];
          requiredBy = [ "${localService service}.service" ];
          # The application waits for this unit. Order it after secret providers,
          # never after jobs which need a running application.
          after = lib.filter (
            unit:
            !lib.any (prefix: lib.hasPrefix prefix unit) [
              "homelab-configure-"
              "homelab-integrate-"
            ]
          ) service.after;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            RuntimeDirectory = "homelab-key-${name}";
            RuntimeDirectoryMode = "0700";
            LoadCredential = [ "api-key:${service.apiKeyFile}" ];
            ExecStart = "${pkgs.python3}/bin/python3 ${../../scripts/integration/api_key.py} ${lib.toUpper service.kind} /run/homelab-key-${name}/environment";
            UMask = "0077";
            NoNewPrivileges = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
            PrivateNetwork = true;
          };
        }
      ) servarrKeys)
      // (lib.mapAttrs' (
        _: service:
        lib.nameValuePair "bazarr" {
          serviceConfig.LoadCredential = [ "homelab-api-key:${service.apiKeyFile}" ];
          serviceConfig.ExecStartPre = [
            "${
              pkgs.python3.withPackages (ps: [ ps.pyyaml ])
            }/bin/python3 ${../../scripts/integration/bazarr_key.py} ${lib.escapeShellArg config.services.bazarr.dataDir}${
              lib.optionalString (lib.any (account: account.serviceUnit == "bazarr.service") (
                lib.attrValues cfg.webAuth
              )) " --require-login"
            }"
          ];
        }
      ) bazarrKeys);
    systemd.tmpfiles.settings.homelab-ready = lib.mkIf (claimable != { }) {
      ${readyDirectory}.d.mode = "0755";
    };
    systemd.timers = lib.mapAttrs' (
      name: _:
      lib.nameValuePair "homelab-integrate-${name}" {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          # A job whose first start failed on a dependency never ran, so it
          # has no inactive time to count from. This delay is separate from
          # the interval so that a long interval does not postpone that retry.
          OnBootSec = "15min";
          OnUnitInactiveSec = cfg.interval;
          RandomizedDelaySec = "30s";
        };
      }
    ) cfg.services;
  };
}
