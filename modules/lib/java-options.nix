lib: {
  option = lib.mkOption {
    default = { };
    description = ''
      JVM options for this application. When configured, this option sets
      JAVA_TOOL_OPTIONS. Use extraOptions for additional arguments.
    '';
    type = lib.types.submodule {
      options = {
        extraOptions = lib.mkOption {
          type = lib.types.str;
          default = "";
          description = "Additional JVM arguments in JAVA_TOOL_OPTIONS syntax.";
        };
        idleCollectionIntervalSeconds = lib.mkOption {
          type = lib.types.nullOr (lib.types.ints.between 1 3600);
          default = null;
          description = "Interval for G1 to consider concurrent idle heap reclamation. Null leaves the JVM default in place.";
        };
        idleCollectionLoadThreshold = lib.mkOption {
          type = lib.types.ints.between 0 256;
          default = 0;
          description = "Skip periodic G1 collection above this one-minute system load. Zero disables the load check.";
        };
      };
    };
  };

  render =
    cfg:
    lib.concatStringsSep " " (
      lib.optional (cfg.extraOptions != "") cfg.extraOptions
      ++ lib.optionals (cfg.idleCollectionIntervalSeconds != null) [
        "-XX:G1PeriodicGCInterval=${toString (cfg.idleCollectionIntervalSeconds * 1000)}"
        "-XX:+G1PeriodicGCInvokesConcurrent"
        "-XX:G1PeriodicGCSystemLoadThreshold=${toString cfg.idleCollectionLoadThreshold}"
      ]
    );
}
