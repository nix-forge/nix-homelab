{ config, lib, ... }:
let
  cfg = config.services.komga;
  java = import ../lib/java-options.nix lib;
  javaOptions = java.render cfg.jvm;
in
{
  options.services.komga.jvm = java.option;

  config = lib.mkIf (cfg.enable && javaOptions != "") {
    systemd.services.komga.environment.JAVA_TOOL_OPTIONS = javaOptions;
  };
}
