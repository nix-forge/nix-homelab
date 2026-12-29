# Work that follows start-up without being part of it.
_: {
  # multi-user.target is ordered after every unit it wants, so a slow or
  # failing job delays the target and everything ordered after it. A target
  # with default dependencies off is not ordered after its wanted units
  # (systemd.target(5)), so this one is reached at once and its jobs finish in
  # their own time. The shutdown dependencies replace the default ones.
  systemd.targets.homelab-deferred = {
    description = "Homelab work that follows start-up";
    wantedBy = [ "multi-user.target" ];
    conflicts = [ "shutdown.target" ];
    before = [ "shutdown.target" ];
    unitConfig.DefaultDependencies = false;
  };
}
