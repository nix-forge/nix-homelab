# Private HTTPS and sign-on

`homelab.operations.lanHttps` creates opt-in nginx virtual hosts named
`<site>.<domain>`. The host supplies the DNS domain, private listen addresses,
permitted client CIDRs, a certificate covering every selected name, and its
firewall policy. The module forwards to declared private HTTP backends, preserves
the original hostname and scheme, supports WebSockets, and can disable buffering
for media streams. Keep each backend's own authentication enabled and its direct
listener private. Do not publish unauthenticated dashboards or service APIs with
this module; place them behind the sign-on page below.

The module checks that the selected ACME certificate includes each site's exact
name or a wildcard for the domain. Upstreams must be literal private IPv4 endpoints with a port;
listener addresses and client CIDRs must be IP literals. Wildcard listeners and
all-client CIDRs are rejected. These checks run at evaluation time, but the host
still owns DNS resolution, certificate renewal, firewall rules, and verification
that the application's native login is active. Services without a browser UI
need no HTTPS virtual host. Internal API clients can continue using private HTTP
endpoints with their own credentials.

For a DNS-01 certificate, the host owns ACME and its DNS provider credential.
One zone-scoped token can renew a certificate covering several service names;
the module does not need a token for each service. Use explicit DNS records and
certificate names. A private LAN can publish DNS-only records pointing to its
private address without making the service reachable from the Internet. Restrict
the host firewall and reverse proxy to the intended LAN. See [Cloudflare's API
token scope guide](https://developers.cloudflare.com/fundamentals/api/get-started/create-token/)
and [Let's Encrypt's DNS-01 documentation](https://letsencrypt.org/docs/challenge-types/).

## Publish every enabled application

```nix
homelab.operations.lanHttps = {
  enable = true;
  domain = "home.example.org";
  certificateHost = "home.example.org";
  listenAddresses = [ "192.168.1.10" ];
  allowedCIDRs = [ "192.168.1.0/24" ];
  publishApps = true;
};
```

`publishApps` creates a site for each enabled application that has its own
login. Without it, sites are only those under `lanHttps.sites`. A site declared
there takes precedence over a generated one, field by field, and
[the same access rules](service-catalog.md#say-who-can-get-in) apply to it. Applications learn
their public address, so links and callbacks work without repeating it.

nginx must be able to read the certificate. Set
`security.acme.certs.<name>.group = config.services.nginx.group`.

## Add a sign-on page

`lanHttps.sso` runs Authelia on this host and asks for a sign-in before a
request reaches the application:

```nix
homelab = {
  operations.lanHttps.sso.enable = true;
  people = {
    alice.administrator = true;
    sam = { };
  };
};
```

The host creates a first password for each person and Authelia's own secrets.
`sudo homelab-credentials` shows the passwords. To change one, replace its file
in `/var/lib/homelab-credentials` and restart `authelia-homelab.service`. The
media applications follow at their next integration run. To give someone the
sign-on page without accounts in the applications, use `lanHttps.sso.users`. The portal appears at `auth.<domain>`; the
certificate must cover it.

To keep these secrets in your own secret manager, set
`usersFile`, `jwtSecretFile`, `sessionSecretFile` and
`storageEncryptionKeyFile` to runtime paths. `usersFile` is Authelia's
[user database](https://www.authelia.com/reference/guides/passwords/). The other
three each hold a different random value, for example from `openssl rand -hex 32`.

A session ends after five idle minutes or one hour. For a household, longer
values may suit better:

```nix
services.authelia.instances.homelab.settings.session = {
  inactivity = "1d";
  expiration = "7d";
};
```

Administration tools such as Sonarr, qBittorrent and Prowlarr are placed behind
the page by default. They need a second factor and admit only administrators.
If nobody is one, they admit everyone who can sign in, and evaluation warns.
With your own `usersFile`, name the administrators in `lanHttps.sso.adminSubjects`.
Change a single application through its catalog record:

```nix
homelab.catalog = {
  scrutiny.web.sso.subjects = [ "user:sam" ];
  bazarr.web.sso.policy = "one_factor";
  komga.web.sso.enable = true;
};
```

### Applications that stay outside

Jellyfin, Immich, Audiobookshelf, Vaultwarden, Radicale and Actual are used from
phone, TV or desktop apps that cannot complete a browser sign-in. A gate in
front of them breaks those apps, so evaluation rejects it. They keep their own
login, and several support OpenID Connect natively.

For applications whose API uses separate paths, `web.sso.allowClientPaths = true`
lets those paths skip the page. The application's own authentication is then the
only check there, so evaluation asks you to confirm its setup first. Leave it off unless an app needs it.

### What the page does and does not do

- An application's own login stays on. The sign-on page is a second barrier.
- If Authelia is down, protected sites refuse requests.
- Client networks are checked first. A sign-in does not admit another network.
- These identity headers are always removed from a request: `Remote-User`,
  `Remote-Groups`, `Remote-Name`, `Remote-Email`, `X-Remote-User`,
  `X-Forwarded-User`, `X-Forwarded-Groups`, `X-Forwarded-Email` and
  `X-Auth-User`. An application that trusts a different header needs it cleared
  in the same way.
- Applications do not receive the sign-on session cookie, so one compromised
  application cannot use it to open the others.
- Enrolling a second factor asks for a one-time code. Authelia writes it to
  `/var/lib/authelia-homelab/notifications.txt`. Read it as root, or configure
  mail delivery.
- Every location you add to a protected site by hand must proxy or serve files.
  A location that only returns a fixed response is answered before the check.

Keep nginx current. Versions before 1.30.9, and 1.31 releases before 1.31.11,
have a memory-safety flaw in request handling (CVE-2026-137663). Evaluation
warns when sign-on is enabled with an affected version.
