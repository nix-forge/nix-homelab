# nix-homelab

[![OpenSSF Baseline](https://www.bestpractices.dev/projects/14638/baseline)](https://www.bestpractices.dev/en/projects/14638/baseline-2)
[![OpenSSF Developer Best Practices](https://www.bestpractices.dev/projects/14638/badge)](https://www.bestpractices.dev/en/projects/14638/passing)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/nix-forge/nix-homelab/badge)](https://scorecard.dev/viewer/?uri=github.com/nix-forge/nix-homelab)

Composable NixOS modules for a home media server, with private network defaults,
shared media storage and selected services confined through
[nix-forge/wyrmhole](https://github.com/nix-forge/wyrmhole).

The consuming host owns its disks, hardware, user-provided
[nix-seal](https://github.com/nix-forge/nix-seal) secrets and backup
destinations. Importing this flake enables no applications.

The generated handbook is published at
[nix-forge.github.io/nix-homelab](https://nix-forge.github.io/nix-homelab/).

## Start here

Add this flake to your existing system configuration and import
`inputs.nix-homelab.nixosModules.default`. Follow [setup](docs/setup.md) for the
input, runtime secrets, VPN profile and application connections, or the shorter
[quick start](docs/quick-start.md). The remote is `github:nix-forge/nix-homelab`.

```nix
{
  homelab.profiles.media.enable = true;
  # Connect the applications and create their internal keys and first passwords.
  homelab.integrations.automatic.enable = true;
  homelab.storage = {
    rootDir = "/mnt/homelab/media";
    requiredMounts = [ "/mnt/homelab" ];
  };
  # The WireGuard file of the VPN provider, readable only by root.
  homelab.vpn = {
    enable = true;
    configFile = "/var/lib/homelab-vpn.conf";
  };
}
```

The media profile selects Jellyfin, Seerr, Sonarr, Radarr, Bazarr, Prowlarr and
qBittorrent. Applications that contact peers, trackers or book sources run
inside the VPN and are offline when it is down. The profile refuses configuration
without VPN settings unless direct networking is explicitly selected. Every
application can be enabled or disabled individually under `homelab.apps`.

What you get beyond the applications themselves:

- **Connected on first start.** [Automatic integration](docs/integration.md)
  links managers, download clients, indexers, subtitles, libraries and requests.
  `sudo homelab-credentials` shows where to sign in.
- **One address per application.** [Private HTTPS](docs/private-https.md)
  publishes enabled applications on your own network, with an optional sign-on
  page in front of the administration tools.
- **A dashboard that stays current.** Cards, health checks and backup status come
  from the [service catalog](docs/service-catalog.md). Your own services can join.
- **Backups you can restore.** [Operations](docs/operations.md) stops writers,
  exports databases and copies state together, and says when a copy is too old.

| Optional application | Purpose                                                                   |
| -------------------- | ------------------------------------------------------------------------- |
| Sonarr Anime         | Independent anime manager with separate API, state and library           |
| Lidarr               | Music library management                                                  |
| slskd                | Optional Soulseek client with VPN-confined traffic and private web API   |
| SABnzbd or NZBGet    | Usenet downloads inside the VPN, in addition to provider TLS              |
| Navidrome            | Music playback                                                            |
| Audiobookshelf       | Audiobooks and podcasts                                                   |
| [Plex](docs/plex.md) | Alternative player with attended account setup and explicit GPU selection |

[BookOrbit](docs/bookorbit.md) provides opt-in, read-only discovery and moderated
requests for ebooks, audiobooks and comics through a private HTTPS site.

[Application integration](docs/integration.md) configures authenticated Arr
connections, libraries, accounts and Seerr destinations. The
[integrated media example](examples/integrated-media.nix) includes a restrained
1080p Recyclarr policy. [Audio](examples/audio.nix) and [Usenet](docs/usenet.md)
have separate configurations.
Opt-in integration helpers can reconcile Arr/Bazarr website logins and
Navidrome album artwork without placing credentials or a host library path in
this project's defaults.

[Optional services](docs/optional-services.md) cover release automation,
cross-seeding, archive extraction, book readers, channel archives, photos,
documents, passwords, recipes, calendars, synchronization, DNS, disk monitoring
and authenticated Maintainerr.
[Actual Budget](modules/services/actual.nix) uses the native NixOS service with private
listener, recovery inventory, and staged first-user enrollment.
[Device integrations](docs/device-integrations.md) document the separate IoT
module export for Homebridge and Scrypted on hosts with another Nixpkgs pin.
[Portable feature configuration](docs/portable-features.md) explains custom indexer
definitions, private music shuffle, adjustable captions and native service ownership.
[Operations](docs/operations.md) supplies state inventory, backup preparation,
storage-pressure handling, monitoring and a generated dashboard.
[Production-readiness checks](docs/readiness.md) reject enabled services whose
credential, integration, recovery or host-ownership declarations are missing.
[The extras example](examples/extras.nix) adds a private node exporter, autobrr
and the shared quality policy. SMART device selection belongs in the host. The
[service research](docs/research/media-services.md) compares additional tools,
including books, photos, monitoring and backups. Readarr is retired and is no
longer part of the supported catalog.

## Safety and operation

Service firewall ports stay closed. Some upstream applications listen on all
addresses, so the host firewall remains part of the security model. Use local
access or a host-managed authenticated reverse proxy. VPN namespace web ports
are accessible from the host, not automatically published on the LAN.

Downloads and libraries share a filesystem for hardlink imports. Players get a
read-only library mount. Missing required media mounts prevent service startup.
Application state stays under each upstream service's state directory, normally
on the system SSD. The desktop profile lowers background CPU and I/O priority.
It does not select GPU drivers or impose an unmeasured memory budget.

Read [storage and recovery](docs/storage.md), [VPN privacy](docs/vpn.md), and
[security](SECURITY.md) before using real data. Turn on the
[readiness gate](docs/readiness.md) once the host supplies its runtime inputs. A
database upgrade may require restoring a backup to roll back.

## Development and project direction

```sh
nix develop
just check
just test
nix build .#support-matrix
nix build .#documentation-site
```

[Testing](docs/testing.md) describes Nix library tests, static checks and their
runtime limits. Checks use pinned inputs and nix-forge
shared CI actions. [Contribution guidance](CONTRIBUTING.md) and
[agent workflows](docs/agents/workflows.md) define the maintenance process.

The [public project comparison](docs/research/project-comparison.md) records
what strong peers do well. The [roadmap](docs/roadmap.md) turns those findings
into acceptance work. This project does not claim to outrank every public
homelab. Runtime and recovery evidence remain separate deployment concerns.
The [current Nixflix audit](docs/research/nixflix-parity-2026-09.md) maps its
implemented features to this repository and names the remaining gaps.

Build the generated module option reference with `nix build .#options`. An
enabled operations profile also installs `homelab-doctor`; run
`homelab-doctor --json` before activation and after storage, VPN, or backup
changes.

## Native and cross builds

Ordinary flake outputs use their native platform. `lib.packagesFor` accepts an
explicit Linux `buildSystem` and `hostSystem`: matching architectures stay
native, while different architectures select cross-compilation in either
direction. Documentation-only packages run natively on the selected worker.
CPU emulation is separate and only needed to execute foreign target programs.
