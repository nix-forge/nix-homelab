# Helpers shared by the `facts` functions in ../catalog.
{ config, lib, ... }@args:
let
  url = import ./http-url.nix lib;
  inherit (config.homelab) integration;
  runtimePath =
    path:
    builtins.isString path
    && path != "/nix/store"
    && !(lib.hasPrefix "/nix/store/" path)
    && (import ./runtime-path.nix lib) path;
  # The first declared integration job for an application adapter, or null.
  job = kind: lib.findFirst (item: item.kind == kind) null (lib.attrValues integration.services);
  # The job for the instance on this host. Jobs reach other hosts over HTTPS.
  localJob =
    kind:
    lib.findFirst (
      name:
      integration.services.${name}.kind == kind
      && lib.hasPrefix "http://" integration.services.${name}.url
    ) null (lib.attrNames integration.services);
  # Whether a website login job covers the given service.
  loginJob =
    name:
    lib.any (account: account.serviceUnit == "${name}.service") (lib.attrValues integration.webAuth);
  # Installing the API key also makes Bazarr ask for a login from its first start.
  bazarrLogin =
    integration.enable && loginJob "bazarr" && job "bazarr" != null && (job "bazarr").installApiKey;
  # Login state of an application whose first visitor becomes administrator.
  firstVisitor =
    kind:
    if integration.enable && localJob kind != null then
      {
        authentication = "app";
        readyFile = (import ./first-visitor.nix).readyFile (localJob kind);
      }
    else
      { authentication = "setup"; };
  webAvailabilityUrl = address: {
    url = address;
    conditions = [ "[STATUS] == any(200, 302, 303, 307, 308, 401, 403)" ];
    description = "Web listener availability; authenticated application checks are host-owned";
  };
in
args
// {
  inherit
    url
    job
    loginJob
    firstVisitor
    bazarrLogin
    runtimePath
    webAvailabilityUrl
    ;
  runtimePaths =
    value:
    if builtins.isList value then value != [ ] && lib.all runtimePath value else runtimePath value;
  settings =
    kind:
    let
      declared = job kind;
    in
    if declared == null then { } else declared.settings;
  statePath = path: if lib.hasPrefix "/" path then path else "/var/lib/${path}";
  webAvailability = host: port: webAvailabilityUrl (url host port);
  # Endpoint and readiness shared by applications with Servarr's native server
  # settings and API resources.
  servarr =
    name:
    let
      inherit (config.services.${name}.settings) server;
      auth = config.services.${name}.settings.auth or { };
      segments = lib.filter (segment: segment != "") (lib.splitString "/" (server.urlbase or ""));
      base = lib.optionalString (segments != [ ]) "/${lib.concatStringsSep "/" segments}";
      origin = url server.bindaddress server.port;
    in
    {
      endpoint.url = "${origin}${base}";
      web = {
        upstream = origin;
        # A new installation has no login, and whoever opens it first may set
        # one. A login that spares local addresses would spare every client,
        # because Servarr trusts the address forwarded by the proxy on this host.
        authentication =
          if
            builtins.elem (lib.toLower (toString (auth.method or ""))) [
              "forms"
              "basic"
            ]
            && lib.toLower (toString (auth.required or "")) == "enabled"
          then
            "app"
          else
            "none";
      };
      checks = [
        {
          assertion =
            let
              declared = job name;
            in
            declared != null && runtimePath declared.apiKeyFile && declared.resources != [ ];
          message = "Production readiness requires configured ${
            config.homelab.catalog.${name}.title
          } integration resources and a runtime API key. Set homelab.integrations.automatic.enable = true, or declare homelab.integrations.servarr.${name}.";
        }
      ];
    };
}
