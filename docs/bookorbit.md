# BookOrbit discovery and requests

`homelab.apps.bookorbit.enable` opts into a BookOrbit catalog and a
moderated ebook, audiobook, and comic request queue. The module runs BookOrbit
and PostgreSQL 18 with pgvector as native NixOS services. The application runs
in the enforced VPN namespace and the database accepts only a private Unix
socket connection. `homelab.apps.bookorbit.acquisition.enable` optionally
connects the host's VPN-confined qBittorrent client and enables automatic grabs
only after a request is approved.
A consuming host supplies a dedicated UID/GID, persistent storage paths, media
directories and runtime credential files. Keep those files in the host's
sealed-secret catalog; do not put credential values in Nix.

The host must initialize a PostgreSQL 18 cluster owned by `bookorbit` under
`stateDir + "/postgres/native"`, with a `bookorbit` database and the `vector`,
`pg_trgm` and `uuid-ossp` extensions. The database service refuses to start
without `PG_VERSION`. Migrations run after PostgreSQL announces readiness and
before the application starts. Database access uses the service account and
private socket; it requires no database password.

The experimental OCI fallback and its image options have been removed. Remove
`native`, `image`, `databaseImage`, `databaseMajor`, `imageCacheDir` and
`credentials.postgres-password` from older module declarations. Existing OCI data requires an attended export and restore
before selecting the native state directory; the module does not convert or
upgrade that data automatically. Preserve the source database and backups until
a native restore has been verified. PostgreSQL major upgrades require a separate
migration plan.

The module creates a read-only `/books` mount when acquisition is disabled, a private database listener,
source reconciliation, and a private HTTPS site through
`homelab.operations.lanHttps`. The site returns 503 until the initial metadata
policy, sealed administrator, libraries, and vetted sources pass their startup
checks. Set `homelab.apps.bookorbit.https.allowedCIDRs` on the host when its client
policy differs from the gateway default. Certificate coverage, listeners, and
firewall policy remain host responsibilities.

## Prowlarr route

Use `homelab.indexerProxy.enable`, which also switches on
`homelab.apps.prowlarr.proxyOnly`. The latter gives Prowlarr access to
loopback and the VPN namespace's host-link address while denying direct public
IP connections and host DNS. Configure a Prowlarr SOCKS5 proxy on that host-link address,
using a distinct route tag. Supply the matching name, tag, host, and port under
`homelab.apps.bookorbit.prowlarr`. Startup checks the live Prowlarr proxy and only
enables torrent indexers with that route tag and a book category. A missing or
mismatched proxy keeps the BookOrbit HTTPS site closed on startup. Direct
Prowlarr egress remains denied if the proxy changes later.

BookOrbit reaches host-local Prowlarr at `127.0.0.1:<prowlarr.port>` inside the
VPN namespace through `homelab.vpn.hostServices`, which Wyrmhole serves
with `connectToHost`. Every service in the namespace can open that port, so
Prowlarr must keep authentication enabled for local addresses. It is not
exposed on the LAN. The Prowlarr API key enters BookOrbit through a systemd
credential and is encrypted by BookOrbit's sealed request key.

## Boundaries and verification

The host provides two media paths: `storage.libraryDir`, mounted read-only at
`/books`, and `storage.mediaDirs`, which receive read and traverse ACLs. Define
`libraries` with matching application paths and format filters. For automated
fulfillment, declare a dedicated qBittorrent category under the downloads tree,
sealed Web UI username and password files, a Book Dock beside that category's
download directory, and the precise library folders BookOrbit may write. The
module prepares host-managed bind mounts under `/run` for only the intake and
declared writable book folders. The service mount namespace receives only those
writable paths and retains the VPN resolver bindings. It mounts the common intake
parent once so the download-to-Dock hardlink test is meaningful. It checks the live qBittorrent category path and client
connection, then enables score-gated grabs and import verification. A failed
check keeps the HTTPS site closed. The module
records application and database state in the homelab operations inventory;
select and test an off-device backup destination in the consuming host.

The BookOrbit dashboard reflects scanned, owned files. The Requests form uses
metadata providers to find missing works; moderators can then search releases
through Prowlarr. Acquisition requires the optional qBittorrent configuration;
ordinary requests still need approval. Client devices have their own
DNS and VPN policy: server confinement cannot protect a browser or mobile app
outside the server. Verify HTTPS, source counts, representative searches, and
forced VPN/proxy failure on each deployment before claiming a leak-free path.

The reusable checks cover option invariants, scoped mounts, private
listeners, proxy-only egress policy, and bootstrap rejection of a mismatched
proxy. Runtime packet capture and client-side testing are still needed for a
specific network.

## Native startup and recovery check

`checks.x86_64-linux.bookorbit-native-recovery` runs the generated PostgreSQL 18,
migration and application units in an isolated VM. It exercises real setup,
login and library creation, read-only media access, staged credential ownership,
and a stopped-writer logical database/app-data restore.

The fixture disables external acquisition and metadata providers. Public HTTPS,
Prowlarr source bootstrap and production disk recovery remain separate integration
checks; the fixture keeps the public bootstrap-ready gate closed.
