# Quick start

This page takes an existing NixOS host to a connected media server with one
HTTPS address per application. [The complete example](../examples/home-server.nix)
is a single file you can copy. [Setup](setup.md) covers the VPN profile and an
existing secret manager in more detail.

## What you need first

- A NixOS host with its media disk already mounted.
- For browsers on other devices: a domain, DNS records pointing at the host's
  private address, and a DNS provider token for the certificate. Nothing has to
  be reachable from the Internet.
- For torrents: a WireGuard provider profile.

## 1. Choose applications

Add the flake and its module to the host's own flake. To look around first,
`nix flake init -t github:nix-forge/nix-homelab` creates a small virtual machine
with the same applications. They are not connected to each other: the template's
lock file pins an earlier revision without `integrations.automatic`. To add it,
run `nix flake update nix-homelab`, then set the option as below.

```nix
{
  inputs.nix-homelab.url = "github:nix-forge/nix-homelab";
  # In nixosSystem: modules = [ inputs.nix-homelab.nixosModules.default ... ];
}
```

```nix
{
  homelab = {
    profiles.media.enable = true;
    integrations.automatic.enable = true;
    storage = {
      rootDir = "/mnt/homelab/media";
      requiredMounts = [ "/mnt/homelab" ];
    };
  };
}
```

`integrations.automatic` connects these applications when they are enabled:
Sonarr, Radarr, Lidarr, Prowlarr, Bazarr, qBittorrent, SABnzbd, Jellyfin, Seerr,
Navidrome and Audiobookshelf. Library folders, download clients, indexer
synchronization, subtitles, libraries and requests need no further declarations.
List an application in `integrations.automatic.exclude` to configure it yourself.

qBittorrent requires a VPN by default, so the configuration above also needs
your provider's WireGuard file. Save it on the host, readable only by root:

```nix
homelab.vpn = {
  enable = true;
  configFile = "/var/lib/homelab-vpn.conf";
};
```

[Setup](setup.md#wireguard-profile) shows how to keep it in a secret manager.
Every application that searches or downloads then uses the VPN, and has no other
network. After activation, `sudo homelab-vpn-status` shows whether it is
connected. Set `homelab.apps.qbittorrent.vpn.enable = false` to accept direct
peer traffic.
SABnzbd uses the unfree `unrar` package, which the host must allow.

Activate the configuration with `nixos-rebuild switch --flake .#HOST`.

## 2. Sign in

After activation, ask the host for the accounts it created:

```sh
sudo homelab-credentials
sudo homelab-credentials jellyfin
```

Each application gets its own administrator password. Save them in a password
manager. To use one password you already manage, set
`integrations.automatic.administrator.passwordFile`.

Some things still need a person: indexers in Prowlarr, a Usenet provider in
`services.sabnzbd.settings.servers`, and subtitle providers that need an account
in Bazarr. Two providers without an account are switched on at first setup.

### Add the people who will use it

```nix
homelab.people = {
  alice.administrator = true;
  sam = { };
};
```

Each person gets one password for Jellyfin, Navidrome, Audiobookshelf and, once
you add it, the sign-on page. They use Seerr with the Jellyfin account.
`sudo homelab-credentials sam` shows what to hand over. `administrator` opens
administration tools on the sign-on page. Accounts in the applications stay
ordinary, and the separate `admin` account manages them.

Removing a person takes away the sign-on account. Applications keep theirs until
you delete it there, so that nobody's history is lost by accident.

## 3. Reach it from other devices

Enable `homelab.operations.lanHttps` with a domain, listen addresses and allowed
client networks, then set `publishApps = true`. Every enabled application with a
login appears at `https://<application>.<domain>`. See
[private HTTPS and sign-on](private-https.md).

## 4. Add the dashboard

```nix
homelab.operations = {
  monitoring.enable = true;
  dashboard = {
    enable = true;
    exposeViaLanHttps = true;
  };
};
```

This builds a page from the enabled applications. Publishing it needs the
[sign-on page](private-https.md#add-a-sign-on-page) or a password file in
`dashboard.authEnvironmentFile`. It opens at `https://dashboard.<domain>`.
Everyday applications are on the first tab, and administration is on the second. Each card shows whether its application answers.

## 5. Protect the data

Declare a Restic job and name it in `backup.job`. The module adds the state of
every enabled application and their databases. Keep the repository on another
machine or disk:

```nix
{
  homelab.operations.backup.job = "homelab";
  services.restic.backups.homelab = {
    initialize = true;
    repositoryFile = "/run/secrets/restic-repository";
    passwordFile = "/run/secrets/restic-password";
    timerConfig = {
      OnCalendar = "04:00";
      Persistent = true;
    };
    pruneOpts = [
      "--keep-daily 7"
      "--keep-weekly 4"
      "--keep-monthly 6"
    ];
  };
}
```

Applications stop briefly while their state is copied. Media files are not part
of this backup. Store the Restic password somewhere other than this host, since
nothing can be restored without it. The Server card shows the age of the last
backup.

`sudo restic-homelab snapshots` lists the backups; the command is named after the
job. Practice bringing one application back before relying on them:

```sh
sudo homelab-restore mealie            # shows what would change
sudo homelab-restore mealie --replace  # keeps the previous state beside it
```

## Change your mind later

| Change | What to do |
| --- | --- |
| Turn an application off | Remove its `enable`. Its state stays on disk and returns if you enable it again. |
| Change a port | Set the application's own option, such as `services.sonarr.settings.server.port`. Connections, sites and checks follow. |
| Change the domain | Change `lanHttps.domain` and the certificate names. People sign in again. Devices that stored the old address need the new one. |
| Move the media | Stop the applications, copy the files, then change `storage.rootDir`. Library folders of the old location stay listed in Jellyfin and the library managers. Remove them there after checking the new ones. |

## When something is wrong

```sh
sudo homelab-doctor
```

It names each failing check and the next command to run.
