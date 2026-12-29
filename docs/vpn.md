# VPN privacy

For the distinction between configuring the dependency, changing its source and
choosing security tradeoffs, read [integration ownership](vpn-ownership.md).

With `homelab.vpn.enable`, every application that searches for media or downloads
it runs inside the VPN. The tunnel is the only network these applications have.
When it is down they are offline; they cannot fall back to the home connection,
and neither can their DNS questions. Players, requests and books keep ordinary
host networking for playback and local connections.

Set `homelab.apps.<name>.vpn.enable`, or
`homelab.optional.apps.<name>.vpn.enable` for optional applications, to move one
of them out or in.

Hosts can opt selected ordinary-network units into
`homelab.networkPolicy.directServices` to deny private destination ranges while
retaining public metadata access. Select units in
`homelab.networkPolicy.localOnlyServices` when they need only loopback and the
homelab host link; that policy also gives them an empty `/run`, which holds the
resolver sockets of the host, and resolver files that name no working resolver. A service must appear in at
most one list. The module checks the resulting systemd policy, including after
other modules contribute settings. Both lists are empty by default; hosts own
the decision about which services need each route.

| Traffic                                                | Default | Reason                                                                                               |
| ------------------------------------------------------ | ------- | ---------------------------------------------------------------------------------------------------- |
| qBittorrent, slskd                                     | VPN     | Peers and trackers see the VPN address, and the ISP sees neither                                     |
| Prowlarr, FlareSolverr                                 | VPN     | Searches, `.torrent` files and challenge pages                                                       |
| Sonarr, Radarr, Lidarr                                 | VPN     | They fetch `.nzb` files, and search sources added without Prowlarr, themselves                       |
| SABnzbd, NZBGet                                        | VPN     | Hides the Usenet provider from the ISP, in addition to verified TLS                                  |
| Bazarr                                                 | VPN     | Subtitle sites learn which films and shows are in the library                                        |
| autobrr, cross-seed, Shelfmark                         | VPN     | Contact trackers or download sites themselves                                                        |
| Pinchflat                                              | Home    | Video sites often refuse VPN addresses. They see the home address                                    |
| Seerr, Jellyfin, Plex, music and books                 | Home    | Playback and discovery need ordinary networking. They fetch public metadata and artwork              |
| Backups, monitoring and desktop                        | Home    | Use their own TLS or SSH and host access policy                                                      |

If a metadata or subtitle service refuses the address of your VPN provider, try
another server of the provider before you move an application out.

Prowlarr hands `.torrent` files through itself. Its "Redirect" setting would send
the manager to the tracker instead, so the Prowlarr job turns it off for torrent
sources. `homelab.integrations.prowlarr.refuseTorrentRedirects = false` keeps it.

TLS protects payload contents. An ISP may still see destination IPs, timing and
volume, and DNS unless separately encrypted. A VPN shifts that visibility and
trust to its provider; it does not establish anonymity.
[Mullvad's VPN explanation](https://mullvad.net/en/help/why-mullvad-vpn)

## Incoming connections

Downloads work without a forwarded port, but peers cannot connect to you. What to
set depends on the provider:

| Your provider                                | Set                                                                              |
| -------------------------------------------- | -------------------------------------------------------------------------------- |
| forwards no port, like Mullvad               | nothing                                                                          |
| gives you a fixed port                       | `apps.qbittorrent.torrentingPort` and `apps.qbittorrent.vpn.allowInbound = true` |
| assigns a port over NAT-PMP, like Proton VPN | `vpn.portForwarding.enable = true`                                               |

All names are below `homelab`. An assigned port goes to qBittorrent, which
restarts when the port changes. `sudo homelab-vpn-status` shows it. Such a
provider assigns one port, so slskd can only use a fixed one.

Mullvad does not provide inbound port forwarding. Keep
`homelab.apps.qbittorrent.vpn.allowInbound = false`. Outbound peers can work,
but inbound reachability and seeding performance are limited. Opening a local
port does not restore provider forwarding.
[Mullvad port-forwarding removal](https://mullvad.net/en/blog/removing-the-support-for-forwarded-ports)

The same limitation applies to slskd. Leave
`homelab.apps.slskd.vpn.allowInbound = false` unless the selected VPN provider
forwards its peer port. Without forwarding, some Soulseek peers may be
unreachable. slskd requires an explicit `vpn.allowUnconfined = true` alongside
`vpn.enable = false` for a direct-network deployment; that choice exposes its
peer traffic to the local network and ISP. The web API remains bound to loopback
in direct mode. [slskd configuration](https://github.com/slskd/slskd/blob/master/docs/config.md)

## The namespace interface

The module uses strict resolver policy and a tunnel-only route through
Wyrmhole. IPv6 is disabled inside the namespace unless a tunnel IPv6
address is supplied. Literal endpoints avoid dependence on host DNS; with
`homelab.vpn.configFile` the endpoint may be a host name, which the host then
looks up. Runtime
keys remain outside the store.

The host's resolver services listen on sockets below `/run` and would answer from
the home network's DNS. Applications in the VPN have a `/run` of their own, which
contains none of them.

`homelab.vpn.namespace.bindAddress` is the derived namespace address. Confined
web interfaces listen there and only this host can connect. It is not a LAN
listener. `homelab.catalog.<name>.endpoint.url` and `endpoint.address` hold the
address of each application, wherever it runs, so use them in place of a literal
one.

The namespace has no route back to the host. A manager in the VPN may still need
Jellyfin, or a manager you moved out. For these connections systemd listens on the same
`127.0.0.1` port inside the namespace and passes each connection to that single
service. The catalog adds them automatically. Give confined applications access
to another local service with:

```nix
homelab.vpn.hostServices.my-app.port = 8123;
```

Everything inside the VPN can use a service listed there, so keep a login on it.

## See whether the VPN is connected

```sh
sudo homelab-vpn-status
sudo homelab-vpn-status --address
```

The command shows whether the tunnel is connected, whether the VPN's DNS servers
answer, and which applications use it. It looks names up with the same network,
resolver settings and sandbox as an application. Its Confinement line runs
`wyrmhole-doctor`, which compares the namespace firewall, routes and each
application's network and resolver with the configuration; run
`sudo wyrmhole-doctor` for every problem and the command that fixes it.
`--address` also asks
`homelab.vpn.status.addressUrl` which address it sees through the VPN. The exit
status is 1 while the VPN does not work.

With health monitoring this runs every five minutes, and `homelab-doctor`
includes it. It reports an outage: the applications in the VPN are offline and
continue by themselves when it returns. It is not a test for leaks. The network
namespace prevents those, whether anything is watching or not.

## Use the VPN for selected sources only

`homelab.indexerProxy` keeps Prowlarr on the host network and offers a confined
SOCKS5 proxy instead. Only sources with its tag use the VPN; every other source
sees the home address. Choose it when some sources refuse VPN addresses, or for
BookOrbit, which requires it.

`homelab.apps.prowlarr.proxyOnly` is on by default in this arrangement. It
denies Prowlarr every public connection, so a source without the tag fails
instead of using the home connection. Set it to `false` to allow direct sources.

The proxy needs a runtime `passwordFile`. Use `socks5h` in clients that expose a
proxy URL, so that hostname resolution also stays inside the namespace. The
proxy never listens on the LAN and does not log requests, because destinations
can contain indexer keys.

To try something as an application would see it, run one command in the VPN:

```sh
sudo wyrmhole-run vpnapps curl https://api.ipify.org
```

It starts the tunnel if it is stopped. For advanced namespaces use upstream `services.wyrmhole` and
`systemd.services.<name>.vpn` options directly. The homelab adapter keeps the
common single-provider setup small.
[Upstream options and threat model](https://github.com/nix-forge/wyrmhole)
