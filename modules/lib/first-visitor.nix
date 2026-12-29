# Applications whose first visitor creates the administrator, and which an
# integration job can set up instead. Their HTTPS sites wait for that job.
#
# Markers live in /run and are removed whenever the application starts, so a
# restored or emptied state directory is examined again before it is published.
# A separate unit removes them: some applications run in their own root
# directory, which also applies to their privileged ExecStartPre commands.
rec {
  readyDirectory = "/run/homelab-ready";
  firstVisitorKind =
    kind:
    builtins.elem kind [
      "audiobookshelf"
      "jellyfin"
      "navidrome"
      "seerr"
    ];
  # `name` is the job, because two jobs can manage applications of one kind.
  readyFile = name: "${readyDirectory}/${name}";
  withhold = pkgs: name: unit: {
    "homelab-withhold-${name}" = {
      description = "Withhold the ${name} site until its administrator is confirmed";
      before = [ unit ];
      requiredBy = [ unit ];
      # Without RemainAfterExit, every start of the application runs this again.
      serviceConfig = {
        Type = "oneshot";
        # Starting an application that already runs starts this unit too.
        ExecStart = pkgs.writeShellScript "homelab-withhold" ''
          ${pkgs.systemd}/bin/systemctl is-active --quiet ${unit} ||
            exec ${pkgs.coreutils}/bin/rm -f ${readyFile name}
        '';
      };
    };
  };
}
