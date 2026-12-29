# Changelog

This file records user-visible changes and required migrations. The project has
not published its first release.

## Unreleased

### Added

- `homelab.integrations.automatic` connects enabled applications and creates
  their internal keys and first passwords. `homelab-credentials` shows accounts.
- `homelab.people` gives each member of a household one password for the sign-on
  page, Jellyfin, Navidrome and Audiobookshelf.
- `homelab-restore` brings an application's state and local databases back from
  the backup and keeps the previous state.
- `homelab.catalog` holds one record per service. Recovery, monitoring, HTTPS
  sites and the dashboard are generated from it, and hosts can add their own.
- `lanHttps.publishApps` publishes every enabled application with a login.
  `lanHttps.sso` adds an optional Authelia sign-on page to selected sites, and
  `lanHttps.sso.users` creates its accounts and secrets on the host.
- Dashboard tabs, status lights, a plain-language server card, local logos, live
  numbers and a release calendar.
- Vaultwarden, Mealie and Radicale as optional applications.
- Recovery copies export the local PostgreSQL databases of Immich, Paperless,
  Mealie and Vaultwarden without a separate declaration.
- Import lists and release profiles as typed Arr resources.
- Production-readiness checks for host-owned credentials, integration,
  recovery, monitoring, notifications, and real media mounts.
- A private operational health endpoint and `homelab-doctor` command.
- Generated option documentation and per-service evidence matrices.
- A versioned flake interface and minimal starter template.
- Native application, authenticated integration, VPN-failure, storage,
  workflow, and restore tests.
- `homelab.vpn.configFile` sets up the VPN from the provider's WireGuard file.
- `homelab.vpn.portForwarding` requests a port from the provider over NAT-PMP, as
  Proton VPN offers it, and gives it to qBittorrent.
- `homelab-vpn-status` shows whether the VPN is connected, whether
  `wyrmhole-doctor` finds the namespace as configured, and which
  applications use it. `homelab-doctor` includes it.
- `homelab.vpn.hostServices` lets confined applications use selected services of
  the host without a route to it.
- `apps.<name>.vpn.enable` moves any application that searches or downloads into
  the VPN or out of it.
- `homelab.catalog.<name>.endpoint.address` holds the host part of an address.
- Automatic integration also covers Unpackerr, Audiobookshelf podcasts,
  file naming, failed-download handling, Bazarr's first providers and subtitle
  synchronization, and the clients of the storage-pressure guard.
- Quality profiles prefer trusted release groups, and anime has its own profile.
  `homelab.optional.quality.allowRemux` admits very large copies.
- SABnzbd, Sonarr and Radarr reject downloads that contain programs or scripts.
- `apps.qbittorrent.resourcePolicy.seedRatio` and `seedDays` limit seeding.
- Radicale accounts come from `homelab.people`, and people can share calendars.
- `homelab-doctor` reports low space below `/var/lib` and applications that
  failed, keep restarting or stayed stopped.
- Scrutiny collects drive readings daily without waking sleeping drives.
- Services without their own restart or sandbox settings receive defaults.
- `homelab.profiles.desktop.interactiveUnits` and `backgroundUnits` place units of
  your own in the desktop profile's slices.

### Changed

- Every application that searches for media or downloads it runs inside the VPN
  when `homelab.vpn.enable` is set: Prowlarr, Sonarr, Radarr, Lidarr, Bazarr,
  SABnzbd, NZBGet, FlareSolverr, autobrr, cross-seed and Shelfmark join
  qBittorrent and slskd. Before, they used the home address and the home
  network's DNS. They now listen on `homelab.vpn.namespace.bindAddress`. Replace
  literal `127.0.0.1` addresses of these applications with
  `homelab.catalog.<name>.endpoint.url`, and remove them from
  `homelab.networkPolicy.directServices`, which would block the VPN's resolver.
- Services in `homelab.networkPolicy.localOnlyServices` get an empty `/run`.
- With `homelab.indexerProxy`, Prowlarr has no direct Internet access unless
  `apps.prowlarr.proxyOnly = false`.
- Prowlarr's "Redirect" setting is turned off for torrent sources when
  `homelab.vpn.enable` is set.
- New remux files are no longer downloaded unless
  `homelab.optional.quality.allowRemux` is set. Existing ones stay.
- Immich, Paperless, Miniflux, SABnzbd, Jellyfin and Plex use upstream resource
  settings where this project had set lower limits. A local Immich database has
  larger buffers.
- `homelab.operations.monitoring.health.vpnDnsProbeHost` and
  `vpnMaxHandshakeAgeSeconds` are now `homelab.vpn.status.host` and
  `maxHandshakeAge`.
- The exported modules no longer need the nixpkgs-personal overlay.
- **Breaking:** VPN enforcement comes from `nix-forge/wyrmhole`, the new name of
  `nix-forge/vpn-confinement`. The flake input `vpn-confinement` is now
  `wyrmhole`, and `services.vpnConfinement` is now `services.wyrmhole`.
- **Breaking:** `homelab.apps.bookorbit.prowlarr.bridgePort` is removed. BookOrbit
  reaches Prowlarr through `homelab.vpn.hostServices`, without its own bridge.
- `homelab.apps.qbittorrent.resourcePolicy.ignoreSlowTorrents` defaults to true, so
  slow torrents no longer count toward the active queue limits.
- With `homelab.optional.apps.scrutiny.enable`, the Scrutiny collector is on by
  default. It runs as root and enables `services.smartd`.
- Bazarr listens on loopback unless the host sets an address.
- AdGuard Home's default DNS port is 5354, because 5353 is multicast DNS.
- Private HTTPS sites remove identity headers sent by clients, and hand-declared
  sites follow the access rules of the service catalog. Confirm finished setups
  with `homelab.catalog.<name>.web.authentication = "app"`.
- Applications with a website login job ask for a login from their first start,
  also from local addresses. Set `services.<name>.settings.auth.required` to
  keep an exemption.
- With the sign-on page, administration tools admit only administrators once one
  is declared, through `lanHttps.sso.adminSubjects`.
- Stirling PDF listens on loopback unless the host sets `SERVER_ADDRESS`.
- `homelab.operations.enable` defaults to true with private HTTPS or automatic
  integration.
- The service catalog JSON uses schema version 3.
- Arr resources use a typed endpoint and stable-match envelope. Supported
  adapter settings are checked during Nix evaluation; `extraSettings` is the
  unsupported forward-compatibility escape hatch.
- Recurring Jellyfin reconciliation requires a dedicated API key in production
  readiness after attended bootstrap.
- The desktop profile places applications that answer a person, the sign-on
  services, the web server and the databases in `homelab_interactive.slice`. It
  adds Unpackerr, cross-seed, Pinchflat, Shelfmark, autobrr, AudioMuse-AI and
  the backup job to `homelab-background.slice`. The weight of 25 is now on
  `homelab.slice`, where it competes with the rest of the system. The host sets
  the weight of the interactive slice.
- Komga, Kavita, Miniflux, Mealie, Radicale, Vaultwarden and AdGuard Home no
  longer run at a lowered CPU and I/O priority.
- Jobs that configure applications after start-up, and Keycloak when its realm
  bootstrap is enabled, are started by `homelab-deferred.target`.
  `multi-user.target` no longer waits for them, so a switch returns before they
  finish and no longer reports one that fails. Run `homelab-doctor` or
  `systemctl --failed` after a switch.
- `homelab.integration.interval` and
  `homelab.apps.qbittorrent.configuration.interval` default to one hour, not 15
  minutes. Jobs still run at boot and at every activation.
- Gatus logs warnings and errors only. Set
  `systemd.services.gatus.environment.GATUS_LOG_LEVEL = "INFO"` for a line per
  probe.
- Successful storage-pressure checks are no longer logged.

### Fixed

- The indexer proxy stops at once instead of delaying shutdown by 90 seconds.
- Confined services no longer regain the host's DNS cache socket when nscd or
  systemd-resolved restarts.
- The VPN DNS probe of `homelab-doctor` no longer reports success from the
  host's resolver.
- An integration job waits and retries when an application's connection test
  fails, instead of failing permanently.
- Private HTTPS accepts IPv6 listen addresses.
- Navidrome and BookOrbit start again after a crash.
- Prowlarr inside the VPN namespace can be reconciled.
- A backup is discarded if a timer or socket started a writer during the copy.
- One service that does not restart no longer blocks later backups.
- Integration and qBittorrent timers start after a failed first boot.
- A missing Maintainerr password file no longer stops other nginx sites.
- Karakeep is included in recovery copies.
- API-key-authenticated Jellyfin administrator password rotation no longer
  sends the desired password as the stale current password.
- Production readiness no longer passes when shared media storage lacks an
  explicit required mount.
- Generated option documentation includes descriptions for internal readiness
  fields.

### Migration

- Rename `inputs.nix-homelab.inputs.vpn-confinement` to
  `inputs.nix-homelab.inputs.wyrmhole` in the host's flake. Nix only warns about
  an override of an input that no longer exists. Rename `services.vpnConfinement`
  to `services.wyrmhole`; the old options still work with an evaluation warning.
  Units, nftables tables and directories below `/run` have new names too. See
  [the Wyrmhole upgrade notes](https://github.com/nix-forge/wyrmhole/blob/main/site/content/docs/help/upgrading.md).
- Remove `homelab.apps.bookorbit.prowlarr.bridgePort`. Evaluation fails while it is
  set.
- Set `homelab.apps.qbittorrent.resourcePolicy.ignoreSlowTorrents = false` to keep
  the old queue behavior.
- Set `services.scrutiny.collector.enable = false` to keep only Scrutiny's web page,
  without the collector and smartd.
- Prowlarr's address changes from `127.0.0.1` to the namespace address when it
  moves into the VPN. Bookmarks need the new address; private HTTPS sites and
  connections made by this project follow it. Applications outside this project
  can use `homelab.catalog.prowlarr.endpoint.url`.
- Automatic integration now sets the file and folder names of Sonarr and Radarr.
  They apply to new imports; existing files keep their names. To keep your own,
  set `integrations.servarr.<name>.settings.naming`.
- Paperless creates its administrator only when it has none. If it already does,
  the password in `homelab-credentials` is not in use; set it with
  `paperless-manage changepassword`.
- Hosts enabling `homelab.readiness` with media applications must set
  `homelab.storage.requiredMounts` to the actual host mount point.
- After initial Jellyfin setup, create a dedicated administrator automation key
  and set the integration job's `apiKeyFile` to its runtime secret path.
- With `homelab.profiles.desktop.enable`, the first activation restarts the
  services that move to another slice, including the web server and the
  databases. Playback and sign-in are interrupted once. On every host, the first
  switch restarts Komga, Kavita, Miniflux, Mealie, Radicale, Vaultwarden,
  AdGuard Home and Gatus once.

### Evidence

- Release evidence will be recorded when a clean release candidate runs through
  local and hosted checks. Checked-in test names alone are not run results.
