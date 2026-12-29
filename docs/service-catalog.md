# Service catalog

`homelab.catalog.<name>` holds one record per application. Recovery copies,
health checks, HTTPS sites, sign-on policy and dashboard cards are generated
from it, so a fact is stated once.

Records for bundled applications fill themselves in when you enable the
application. The documentation site lists those with a switch under
`homelab.apps` or `homelab.optional.apps`; `nix build .#support-matrix` builds
the same table. Actual, BookOrbit, Keycloak, Stirling PDF and Wardrowbe register
when you enable their `services` module.

## Change one thing

Every field is a default. Override the one you care about:

```nix
homelab.catalog = {
  jellyfin.title = "Movies";
  seerr.web.site = "requests";
  sonarr.web.expose = false;
};
```

## Add your own service

A record gives a service of your own the same treatment:

```nix
homelab.catalog.notes = {
  enable = true;
  title = "Notes";
  description = "Household notes";
  group = "Household";
  units = [ "notes-server" ];
  state = [ "/var/lib/notes" ];
  endpoint.url = "http://127.0.0.1:3010";
  web = {
    gate = "recommended";
    authentication = "app";
  };
};
```

With `lanHttps.publishApps` this creates the site `notes.<domain>`, a dashboard
card, a health check and a recovery entry. The host still enables and configures
the service itself.

## Say who can get in

`web.authentication` states what protects the application itself. Bundled
records work it out from your configuration. Your own record must say it.

| Value | Meaning | Result |
| --- | --- | --- |
| `app` | It asks for a login | Published normally |
| `setup` | Whoever opens it first creates the administrator | Published with a warning until you confirm the setup |
| `none` | Anyone who reaches it is in | Published only behind the sign-on page |

The rules cover every private HTTPS site that forwards to the application,
including sites you declare under `lanHttps.sites`. Evaluation fails when a site
would give everyone access. If that is what you want, for example for a tool
that stores nothing, set `web.allowAnonymous = true` on its record.

A site label also inherits the upload limit, streaming and sign-on defaults of
the record that uses it.

Komga, Kavita, Immich and similar applications are `setup`. Create the first
account yourself, then confirm it:

```nix
homelab.catalog.komga.web.authentication = "app";
```

Mealie is `none` because new installations share a published default password.
Change the password before you set it to `app`.

Jellyfin, Seerr, Navidrome and Audiobookshelf can be set up by an integration
job. With such a job, their sites answer 503 until an administrator exists. If
the page stays unavailable, `homelab-doctor` names the failed job.

For Sonarr, Radarr, Lidarr and Prowlarr, `app` needs a login that applies to
every address: `services.<name>.settings.auth` with `method = "Forms"` and
`required = "Enabled"`. Website login jobs set both. An exemption for local
addresses would exempt everyone who comes through the proxy.

## Say who it is for

`web.audience` is `administrators` for the Automation and Infrastructure
sections and `household` otherwise. The [sign-on page](private-https.md) admits
only administrators to the former. Override it, or name people directly in
`web.sso.subjects`.

## Contribute an application

Add `modules/catalog/<name>.nix`. Recovery, health checks, sites, dashboard,
readiness and the application list read it. The file holds plain data plus an
optional `facts` function for values that follow configuration. Name every
PostgreSQL database on this host in `databases`, or backups miss it.

Some behavior lives elsewhere:

- Private listener defaults go in the matching module under `modules/optional`.
- An application that writes media needs its directory in
  `modules/optional/applications.nix`.
- A logo that no other application uses goes in
  `modules/operations/dashboard-icons.nix`. Without it browsers load the logo
  from the internet.
- Accounts and connections need an adapter, described in
  [integration](integration.md).
