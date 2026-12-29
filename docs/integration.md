# Application integration

Import `nixosModules.default`, choose the applications, and start with the typed
`homelab.integrations` declarations. Keep `homelab.integration.services` as the
schema-checked compatibility layer for applications without a focused module. The
[integrated media example](../examples/integrated-media.nix) connects Sonarr,
Radarr, Lidarr, Prowlarr, qBittorrent, Jellyfin, Seerr and Bazarr. It also
selects a Recyclarr quality profile. Host configuration must supply the VPN,
existing mounts and nix-seal secret files before enabling it.

An enabled daemon does not imply a configured workflow. Integration jobs call
application APIs after startup and repeat on a bounded timer. Their journals
contain operation counts and sanitized errors, never response bodies or secrets.
A failed job leaves its failure visible; a later run retries from the current
API state. Writes are not automatically retried after an ambiguous network
failure.

## Let the applications find each other

```nix
homelab.integrations.automatic.enable = true;
```

This fills in the declarations described on the rest of this page for every
enabled Sonarr, Radarr, Lidarr, Prowlarr, Bazarr, qBittorrent, SABnzbd,
Jellyfin, Seerr, Navidrome and Audiobookshelf. Each of `homelab.people` gets an
ordinary account in the players. Everything it writes is a default. Override one field, and the rest
stays:

```nix
homelab.integrations = {
  automatic = {
    enable = true;
    subtitleLanguages = [ "en" "es" ];
  };
  servarr.radarr.rootFolders.main.path = "/srv/media/library/films";
  seerr.quotas.movie = { limit = 5; days = 7; };
};
```

Internal API keys and administrator passwords are created once in
`/var/lib/homelab-credentials`, which only root can read. They are stored
unencrypted, like the application databases that also contain them. To manage a
key elsewhere, set its option to your own runtime path; nothing is generated for
it. If your secret manager places files with a systemd unit, name that unit in
`homelab.credentials.secretUnits`.

To change a password, replace the content of its file and then:

| Application | Next step |
| --- | --- |
| Sonarr, Radarr, Lidarr, Prowlarr, Bazarr | `systemctl restart homelab-web-auth-<name>` |
| qBittorrent | Restart `qbittorrent`, then at once `homelab-integrate-<name>` for each library manager. If they kept trying the old password, qBittorrent blocks them for an hour; restarting it again lifts that |
| SABnzbd, Vaultwarden | Restart `sabnzbd` or `vaultwarden` |
| Navidrome, Audiobookshelf | Change it in the application first, then restart `homelab-integrate-<name>` |
| A person in `homelab.people` | Restart `homelab-integrate-<name>` for each player, and `authelia-homelab` with the sign-on page |
| Jellyfin administrator | Change it in Jellyfin first, because the job signs in with the file. Then restart `homelab-integrate-jellyfin` |

Prowlarr indexers, Usenet and subtitle providers and NZBGet still need your
input. Plex is not connected either.

**On an existing installation** the jobs apply these accounts to applications
that are already set up. A person whose name matches an existing account takes
that account over, and its password changes to the one in their file. Before enabling it, point `passwordFile` and the key
options at the credentials in use, or be ready to sign in with the new ones.
Folders already in a Jellyfin library named Movies, Shows, Music or Anime stay;
`integrations.jellyfin.libraries.<name>.keepExtraPaths = false` removes them.
Behind private HTTPS, Jellyfin's lists of known proxies and local networks are
replaced; add your own entries under `integrations.jellyfin.network`. Leave an
application out entirely with `integrations.automatic.exclude`.
Jellyfin may need one restart before it trusts the local proxy.

## Ownership and safe updates

Every job chooses a mode:

- `bootstrap` creates missing collection objects and preserves existing objects.
  It does not continually overwrite changes made in the application UI.
- `managed` updates the fields explicitly declared for matching objects. Other
  fields and undeclared objects remain intact.

Neither mode deletes libraries, users, indexers, profiles or manager connections
when declarations disappear. Remove those objects explicitly in the application
only after reviewing their data and dependent settings. Provider implementation
changes and ambiguous names fail rather than replacing an existing object.

Singleton settings need special care. Seerr applies bootstrap singleton settings
only during initial onboarding. Bazarr has no equivalent onboarding state;
bootstrap leaves its existing settings untouched. Use managed mode for declared
Bazarr settings.

The CLI accepts a generated JSON configuration and `--dry-run`. Run previews
with an isolated systemd credential directory and the same endpoint access as
the real job. Dry runs can authenticate and validate connections, but do not
write application configuration. An uninitialized player or portal reports that
bootstrap is required before a full preview is possible.

## User-provided credentials

Use `apiKeyFile` for an API key and `{ _secret = "/run/..."; }` for secret
values inside settings or resource fields. The module transforms these into
systemd `LoadCredential` references. Never use `builtins.readFile` on a secret
or put a password directly in a Nix value. Fields whose names look like API
keys, passwords, tokens, cookies, passkeys, RSS keys or webhook addresses reject
literal nonempty text during evaluation, also when written as
`{ name = "apiKey"; value = "..."; }`. Booleans, numbers and null are accepted.

For local Sonarr, Radarr, Lidarr and Prowlarr, `installApiKey = true` installs
the same key into a private runtime environment file for the native service.
For the optional second Sonarr process, set `localService = "sonarr-anime"` on
its named instance so its key goes to the separate unit and state directory.
Supply a 32-character alphanumeric API key. Remote services should leave this
option disabled. Keep native browser authentication enabled.

In nix-conf, order key installation and integration after the consuming nix-seal
activation unit. Key installation ignores `homelab-integrate-*` and
`homelab-configure-*` entries in `after`, because those jobs can need the
application which waits for its key. Configure the secret's restart units to include its
`homelab-key-NAME.service`, the application and
`homelab-integrate-NAME.service`. The runtime key installation unit must rerun
before the application restart after a rotation. A timer refreshes API client
credentials; it does not independently replace an application's own key.

qBittorrent uses its existing runtime INI for the login verifier. Client
connections also need the corresponding username and plaintext password as
separate runtime credentials. Bazarr also supports `installApiKey`, merging its
key into private YAML before startup while preserving other settings. Restart
Bazarr after replacing its key. It does not use the Servarr environment
mechanism. Bazarr listens on `127.0.0.1` unless the host sets
`services.bazarr.settings.general.ip`; that declared address overrides one saved
in the UI. Provider registrations, subtitle accounts and Plex account claims
remain user-supplied deployment inputs.

### Website login reconciliation

`homelab.integration.webAuth.<name>` optionally manages a Servarr or Bazarr
website login through the application's native API. Supply `url`,
`usernameFile`, `passwordFile`, and `apiKeyFile` as runtime inputs. The job reads
them through systemd credentials, preserves unrelated host settings, verifies
the new login, and stores only a private salted fingerprint. A restored database
is rechecked even when that fingerprint is unchanged. The job retries while the
application is unavailable. It stops after a rejected request or an unusable
setting, and its journal names the step and HTTP status; correct the cause, then
restart the job. It accepts only local HTTP
API addresses and rejects redirects; `allowedCIDRs` limits the systemd unit's
network access. Set `after` and `requires` for the host's secret activation. For
a separately named instance, set both its application `kind` and `serviceUnit`
(for example, `kind = "sonarr"; serviceUnit = "sonarr-anime.service";`). Entries
are opt-in; declaring none creates no jobs. Keep the secret catalog and rotation
policy in the host.

## Managers and indexers

`homelab.integrations.downloadClients` declares each connection once.
`homelab.integrations.servarr.<instance>` then references those clients and owns
typed roots, categories, tags, import policy, naming, and notifications. Instance
names are independent of application kinds, so two Sonarr or Radarr deployments
can coexist when their URLs, roots, and categories are distinct. qBittorrent
categories are created from the same declaration before manager reconciliation;
undeclared categories and tags are never removed.

To run an independent anime manager, enable
`homelab.optional.apps.sonarr-anime.enable`. It listens only on loopback port
8990 and keeps its database in `/var/lib/homelab-sonarr-anime`. Declare a
separate `homelab.integrations.servarr.sonarr-anime` instance with
`kind = "sonarr"`, `localService = "sonarr-anime"`, its own `apiKeyFile`,
`url = "http://127.0.0.1:8990"`, and a root folder at
`${config.homelab.storage.libraryDir}/anime`. Give it a distinct downloader
category and register it as a separate Prowlarr application and Seerr
destination. The enabled service gets its own recovery inventory entry and
inherits media mount gating. Production readiness checks for the separate API
job, key and root resources. The default media profile does not enable this
additional process.

`homelab.integrations.prowlarr` references those same named Servarr instances.
It supplies the pinned Prowlarr category defaults, creates application links,
and supports typed HTTP, SOCKS5, and FlareSolverr indexer proxies. Indexer
providers remain opt-in because their fields and accounts vary by provider.
Put provider credentials in `secretFields`; literal fields whose names look like
passwords, tokens, cookies, passkeys, webhook addresses, or API keys fail
evaluation. A dry run can
plan a proxy whose tag is created earlier in the same declaration without
inventing a server-side ID.

When even the provider list is private, set `homelab.integrations.prowlarr.privateIndexersFile`
to a protected runtime JSON path. The integration service loads it through a
systemd credential. The sealed document has this shape:

```json
{"indexers":[{"name":"Example Provider","implementation":"Cardigann","priority":25,"tags":["vpn"],"fields":{"definitionFile":"example"}}]}
```

`enable` defaults to true, `priority` to 25, and `appProfile` to `Standard`.
Each entry must have exactly one of `vpn` or `direct`; `browser-challenge`
also requires `vpn`. Duplicate names and invalid routes stop reconciliation
before any API write. Provider fields, including credentials when needed, stay
inside the protected document. The reconciler still validates them against
Prowlarr's running schema. Keep the real JSON out of Nix strings and the store.

Prowlarr runs inside the VPN by default, so its sources need no proxy. To use
the VPN for selected sources only, enable `homelab.indexerProxy` with a runtime
`passwordFile` as described in [VPN privacy](vpn.md). It is exposed to Prowlarr
as an authenticated SOCKS5 proxy tagged `vpn`. Set `usernameFile` with a MicroSocks package that supports credential
files; otherwise evaluation warns that local users can read the proxy password
in the process arguments.

Each Arr resource has an `endpoint`, a stable `match` and `values`. Match by
`name`, `path` or `label`. Supported collection endpoints include root folders,
download clients, indexers, Prowlarr applications, quality profiles, tags,
notifications, delay profiles, remote path mappings, import lists and release
profiles. Tag labels match without case distinctions, because the applications
store them in lower case.

`importlist` works with Sonarr, Radarr and Lidarr, and needs an `implementation`
like other providers. `releaseprofile` works with Sonarr and Radarr and matches
by `name`; Lidarr release profiles have no name, so they are rejected:

```nix
{
  endpoint = "releaseprofile";
  match.name = "Reject samples";
  values.ignored = [ "sample" ];
}
```

The applications return stored secrets only as a mask. The job keeps a salted
fingerprint of each masked value it wrote in its private state directory, so an
unchanged secret is not sent again and a rotated one is. A secret written before
its fingerprint existed is sent once more.

Supported `settings` keys are checked against an adapter-specific contract
during Nix evaluation. This catches misspelled sections and wrong structural
types before a timer reaches an application. Fast-moving upstream fields can be
placed under `extraSettings`; those values recursively override `settings`,
retain runtime-secret checks, and carry no compatibility promise. Arr provider
payloads have the equivalent `extraResources` escape hatch. Prefer the typed
surface and move a field back from an escape hatch once the module adopts it.

For managers, `settings.downloadHandling` manages completed-download and retry
policy. `settings.mediaManagement` covers the bounded, storage-relevant Servarr
settings, and `settings.naming` covers the native Sonarr, Radarr and Lidarr
naming models. The integrated recipe enables hardlinks, keeps a 20 GiB import
floor, moves deleted or upgraded media into per-manager recycle directories for
30 days, rescans after manual refreshes, and records quality, codec, custom
format and release-group metadata in video filenames. It retains completed and
failed downloader jobs for attended cleanup and disables automatic failed-job
retry. The adapter validates each field against the selected manager and merges
only declared values. Bootstrap mode preserves singleton settings; managed mode
updates declared fields without replacing unrelated values.
[Radarr download-handling settings](https://github.com/Radarr/Radarr/blob/develop/src/Radarr.Api.V3/Config/DownloadClientConfigResource.cs),
[per-client removal policy](https://github.com/Radarr/Radarr/blob/develop/src/Radarr.Api.V3/DownloadClient/DownloadClientResource.cs).

Provider resources declare an `implementation`. On creation the job obtains the
application's schema and merges declared fields into its defaults. Unknown
provider fields fail. On updates it preserves unspecified fields. For example:

```nix
{
  endpoint = "downloadclient";
  match.name = "qBittorrent";
  values = {
    implementation = "QBittorrent";
    enable = true;
    fields = {
      host = config.homelab.apps.qbittorrent.bindAddress;
      port = config.homelab.apps.qbittorrent.webuiPort;
      movieCategory = "radarr";
      username._secret = "/run/nix-seal/system/secrets/qbit-user";
      password._secret = "/run/nix-seal/system/secrets/qbit-password";
    };
  };
}
```

Use the same filesystem paths in the downloader and manager. Native applications
validate provider connectivity and paths; an invalid integration must fail its
job. Recyclarr should own quality settings where enabled. Do not configure the
same profiles with two competing reconcilers.

The integrated recipe always registers qBittorrent and conditionally registers
SABnzbd or NZBGet when either is enabled. A category must be unique for a given
client; distinct clients may use the same workflow category.
SABnzbd needs `sabnzbd-api-key`; NZBGet needs `nzbget-username` and
`nzbget-password` runtime secrets in addition to its native credential fragment.
This intentional separation lets systemd pass only the fields each integration
job needs. Import the Usenet example to create matching native categories and
provider policy. Do not enable both Usenet clients for the same provider queue
unless the host deliberately wants both choices.

## Jellyfin and Seerr

`homelab.integrations.jellyfin` exposes initial administrator setup, portable
encoding limits, selected branding fields, named libraries, and named users.
Branding can set a login disclaimer, custom CSS, and the splash-screen switch.
No external stylesheet is loaded by default; a CSS `@import` would make the
browser contact that third party. In `bootstrap` mode existing branding is
preserved after initial setup; `managed` mode updates only declared fields.
User defaults allow playback
and remuxing but deny administration, deletion, downloads, remote access,
transcoding, and blanket library access. Any broader grant is visible in the
host configuration. Playback preferences apply to the declared administrator and
users in managed mode, and only to accounts the job creates in bootstrap mode;
other accounts keep their own choices. Native `services.jellyfin` options still own packages,
devices, hardware acceleration, and process configuration. Version-specific
library, policy, and encoding fields have narrowly named escape hatches.

In managed mode, a library's declared paths replace its actual media path
references. New paths are attached before old references are removed. This
preserves the library ID and the files on disk. Bootstrap mode leaves existing
paths alone, and removing a library declaration does not delete that library.

Managed user passwords update through the API when their runtime value changes.
A private state file records salted scrypt password fingerprints so periodic
runs do not revoke sessions unnecessarily. Include this state in operational
backups. Changing the administrator credential used to authenticate requires
coordination with the server's current credential or a separately supplied
administrator API key.

Jellyfin bootstrap can begin with `settings.login`. After onboarding, create a
dedicated administrator API key, store it in a runtime secret, and set
`apiKeyFile`. Recurring reconciliation then survives attended administrator
password changes. Production readiness rejects password-only recurring
Jellyfin automation. When an API key rotates the administrator password, the
request intentionally omits the stale `CurrentPw` field.

`homelab.integrations.seerr` derives administrator credentials from the typed
Jellyfin declaration and derives each request destination from a named Servarr
instance and root. It resolves quality profiles by name and validates the root
against the live manager. Default permissions grant requests without automatic
approval. Auto-approval and automatic-request permissions fail evaluation until
`allowAutomaticRequests` is explicitly enabled. Movie and television quotas are
typed rolling windows; omitted quotas remain unmanaged. Existing manual
destinations remain intact.

Bazarr settings mirror its nested API settings, such as `general`, `sonarr` and
`radarr`. The adapter validates field names against the running service and
sends form-encoded updates. This differs from the JSON request body in the
inspected peer example: current Bazarr reads `request.form`.
[Bazarr settings implementation](https://github.com/morpheus65535/bazarr/blob/master/bazarr/api/system/settings.py).

## Verification

`integration-behavior` exercises the public CLI with authenticated local HTTP
fixtures. It covers creation, repeated application, manual-field preservation,
credential replacement, dry runs, bootstrap behavior, provider schema errors,
player onboarding, request destination selection and Bazarr form encoding.
`configuration-integration` evaluates the Nix credential, timer, resource and
native key wiring contracts. Real-service VM tests provide separate evidence;
these HTTP fixtures alone do not prove an external-provider download workflow.

## Music, audiobooks and podcasts

slskd is an optional Soulseek source for music discovery. Enable it with
`homelab.apps.slskd.enable = true` and set `credentialsFile` to an absolute
runtime secret path outside the Nix store. The file must contain
`SLSKD_SLSK_USERNAME`, `SLSKD_SLSK_PASSWORD`, `SLSKD_USERNAME`,
`SLSKD_PASSWORD`, `SLSKD_API_KEY` and `SLSKD_JWT_KEY`. The first pair is the
Soulseek account; the rest protect the private web API. Keep the file readable
only to the service manager and use a JWT key of at least 32 characters.
The module binds the web API to the VPN namespace host link, closes the LAN
firewall, disables remote configuration, and creates private download folders.
`webPort` and `peerPort` can be changed per host. It adds Lidarr to the slskd
group when Lidarr is enabled, so Lidarr can read completed downloads without
sharing the media library with peers. A Lidarr import workflow still needs an
explicit connector; enabling slskd alone does not request or import releases.
[slskd configuration](https://github.com/slskd/slskd/blob/master/docs/config.md)

The [audio example](../examples/audio.nix) bootstraps Navidrome and
Audiobookshelf accounts from runtime passwords. Managed mode updates declared
user fields and rotates changed passwords; undeclared accounts remain intact.
Audiobookshelf creates explicit audiobook and podcast libraries. Existing media
is read-only to the players; podcast downloads have a separate writable path.

Navidrome uses its authenticated native API with `X-ND-Authorization`. Its first
administrator endpoint independently rejects initialization after any user
exists. Audiobookshelf uses its initialization endpoint only while the server
reports that no root account exists, then authenticates through its login API.
After bootstrap, create a named Audiobookshelf API key for a dedicated
automation administrator and set the integration job's `apiKeyFile` to its
runtime secret path. These keys are revocable, may expire and are intended for
server-to-server automation. When a key is present, the reconciler uses it as a
Bearer credential instead of retaining a human login password. Keep
password-based bootstrap only as long as initialization requires it.
Administrator login-password changes need coordination with the current server
credential. Navidrome rejects the integration administrator in `settings.users`;
change that account through an attended native account update, then update the
login credential. Names match without case distinctions, and duplicate
declarations are rejected before account writes. Do not use the everyday
listener account for configuration.
[Navidrome authentication](https://github.com/navidrome/navidrome/blob/v0.63.2/server/auth.go),
[Audiobookshelf API](https://api.audiobookshelf.org/), and
[Audiobookshelf API keys](https://audiobookshelf.org/docs/documentation/server-management/api-keys/).

The Navidrome defaults bound concurrent transcodes to six overall and three per
user, cancel abandoned transcodes, limit the transcoding cache and delay scans
until file activity settles. Symlink traversal and public sharing are disabled.
Override native settings deliberately if the existing library requires symlinks.

`homelab.music.artwork.enable` optionally maintains canonical album covers for
a writable Navidrome music library. It identifies albums from the Navidrome
database, accepts only approved front art with sufficient resolution, preserves
user-provided covers, and keeps retryable receipts in a private state directory.
`libraryDir` and `databaseFile` can be set for another storage layout. The job
waits for Navidrome and the shared storage service when enabled, checks the
library mount, and refreshes each changed cover through Navidrome once. An album
without a suitable cover, or without a unique MusicBrainz match, is retried after
a week and does not fail the job. Enable it only
when the Navidrome service user can write cover files in the library.

`homelab.music.lyrics.enable` adds missing LRC files. A track the provider
rejects is retried after a week. When the provider is unavailable the run stops
and fails, and the next run starts with the following track. Five rejections in a
row also fail the run, because they indicate a provider change.

[Jellyfin's encoding settings](https://github.com/jellyfin/jellyfin/blob/master/MediaBrowser.Model/Configuration/EncodingOptions.cs)
can be managed through `settings.encoding`; unknown fields fail. The integrated
example bounds encoding threads and enables throttling and segment deletion
without selecting an unverified GPU. Host-selected hardware remains a native
Jellyfin configuration choice.

Named Arr foreign keys can use
`{ _lookup = { endpoint = "qualityprofile"; name = "Standard"; }; }`. The
adapter resolves exactly one current ID and fails if the name is absent or
ambiguous. The complete media example uses this for Lidarr's metadata and
quality profiles, so fresh databases need no guessed IDs. Its music root
monitors future releases without automatically monitoring every newly discovered
item.

Bazarr's `settings.languageProfiles` maps names to language profile fields. The
adapter retains undeclared profiles because Bazarr's API replaces the entire
collection. Avoid editing language profiles in the UI during a reconciliation
run; that upstream endpoint has no conditional-update mechanism. Provider
selection and credentials remain explicit user inputs. Put provider fields in
`settings.providers.<name>`, which maps to the native Bazarr section of the same
name, and select providers in `settings.general.enabled_providers`. Choose
providers before scheduling searches.

The audio example requires a stable `ND_PASSWORDENCRYPTIONKEY` in the Navidrome
runtime environment file. Preserve that key with the host's encrypted secret
catalog and recovery material. Changing it after Navidrome encrypts passwords
can prevent authentication. This key has a different lifecycle from account
passwords. See
[Navidrome's security guidance](https://www.navidrome.org/docs/usage/admin/security/).

Bazarr also accepts `settings.enabledLanguages = [ "en" ]` and
`settings.defaultProfiles = { series = "English"; movies = "English"; }`.
Defaults resolve the declared or existing profile by name and apply to newly
added media. Existing per-title assignments are preserved. Enabled languages are
added to the current selection. The integrated example runs one subtitle job at
a time, searches daily, and checks upgrades weekly without upgrading manually
downloaded subtitles. Provider selection and runtime account credentials remain
explicit operator inputs. These
controls do not guarantee subtitle availability.
[Bazarr configuration](https://github.com/morpheus65535/bazarr/blob/master/bazarr/app/config.py),
[settings API](https://github.com/morpheus65535/bazarr/blob/master/bazarr/api/system/settings.py).

Autobrr has a separate [connection and filter recipe](autobrr.md), including
named client/indexer references, bounded filters and private credential
rotation. It uses the same timers, previews and runtime credential transport.
