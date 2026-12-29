{
  class = "core";
  title = "Plex";
  description = "Watch movies and shows";
  group = "Media";
  icon = "plex";
  # Has no option to listen on loopback only.
  firewalled = true;
  media = "reader";
  tier = "interactive";
  # Plex's FHS launcher needs its upstream sandbox choices.
  sandbox = false;
  sso = {
    gate = "unsuitable";
    reason = "Plex apps authenticate through plex.tv and cannot complete a browser login on this host.";
  };
  facts = { config, ... }: {
    state = [ config.services.plex.dataDir ];
    endpoint.url = "http://127.0.0.1:32400/web";
    web = {
      upstream = "http://127.0.0.1:32400";
      streaming = true;
      # An unclaimed server accepts any connection that comes from this host,
      # which includes everything the proxy forwards.
      authentication = "setup";
    };
  };
}
