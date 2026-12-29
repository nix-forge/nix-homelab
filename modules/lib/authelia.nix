# Shared settings for the homelab Authelia instance. The user database arrives
# as a systemd credential, and nothing here opens a site without a rule.
lib:
{
  domain,
  portalUrl,
  # Site host names mapped to { policy; subjects; }.
  sites,
  port ? 9091,
}:
rec {
  inherit port;
  address = "http://127.0.0.1:${toString port}";
  stateDir = "/var/lib/authelia-homelab";
  unit = "authelia-homelab";
  settings = {
    theme = "auto";
    log.level = "info";
    server.address = "tcp://127.0.0.1:${toString port}/";
    authentication_backend = {
      # The user file is a read-only credential, so the portal cannot change it.
      password_reset.disable = true;
      password_change.disable = true;
      file = {
        path = "/run/credentials/${unit}.service/users";
        watch = false;
      };
    };
    access_control = {
      default_policy = "deny";
      rules = lib.mapAttrsToList (
        host: site:
        {
          domain = host;
          inherit (site) policy;
        }
        // lib.optionalAttrs (site.subjects != [ ]) { subject = site.subjects; }
      ) sites;
    };
    session = {
      name = "homelab_session";
      same_site = "lax";
      inactivity = lib.mkDefault "5m";
      expiration = lib.mkDefault "1h";
      # Zero would select the one-month default. Authelia reads only the number,
      # not the text "-1", as disabled.
      remember_me = lib.mkDefault (-1);
      cookies = [
        {
          inherit domain;
          authelia_url = portalUrl;
        }
      ];
    };
    storage.local.path = "${stateDir}/db.sqlite3";
    notifier.filesystem.filename = "${stateDir}/notifications.txt";
    totp.issuer = domain;
    regulation = {
      max_retries = 3;
      find_time = "2m";
      ban_time = "5m";
    };
  };
}
