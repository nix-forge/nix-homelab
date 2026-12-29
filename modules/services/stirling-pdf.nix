{ config, lib, ... }:
let
  cfg = config.services.stirling-pdf;
  inherit (config.homelab.catalog.stirling-pdf.web) publicUrl;
  java = import ../lib/java-options.nix lib;
  javaOptions = java.render cfg.jvm;
  # Both the boolean and its text form are valid environment values.
  loginEnabled = builtins.elem (cfg.environment.SECURITY_ENABLELOGIN or false) [
    true
    "true"
  ];
in
{
  options.services.stirling-pdf.jvm = java.option;

  config = lib.mkIf cfg.enable {
    services.stirling-pdf.environment = {
      # Upstream listens on every interface.
      SERVER_ADDRESS = lib.mkDefault "127.0.0.1";
      JAVA_TOOL_OPTIONS = lib.mkIf (javaOptions != "") javaOptions;
      SYSTEM_ENABLEANALYTICS = lib.mkDefault "false";
    };
    # The native options decide whether a public address exists at all.
    systemd.services.stirling-pdf.environment = lib.mkIf (publicUrl != null) {
      SYSTEM_FRONTENDURL = lib.mkDefault publicUrl;
      SYSTEM_CORSALLOWEDORIGINS = lib.mkDefault publicUrl;
    };
    homelab.catalog.stirling-pdf = {
      enable = lib.mkDefault true;
      title = lib.mkDefault "Stirling PDF";
      description = lib.mkDefault "Edit, merge and sign PDF files";
      group = lib.mkDefault "Household";
      icon = lib.mkDefault "stirling-pdf";
      web = {
        site = lib.mkDefault "pdf";
        upstream = lib.mkDefault "http://127.0.0.1:${toString (cfg.environment.SERVER_PORT or 8080)}";
        maxBodySize = lib.mkDefault "512m";
        # The login is off by default. Turning it on creates an account with a
        # published password unless a private environment file replaces it.
        authentication = lib.mkDefault (
          if loginEnabled && cfg.environmentFiles != [ ] then "app" else "none"
        );
        gate = lib.mkDefault "recommended";
      };
    };
    homelab.profiles.desktop.interactiveUnits = [ "stirling-pdf" ];
  };
}
