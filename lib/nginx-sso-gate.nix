# nginx fragments that place Authelia's sign-on page in front of a site.
#
# The gate sits at server level, so locations added elsewhere inherit it. A
# location that only returns a fixed response still answers without the gate,
# because `return` runs before nginx checks access.
{
  # Address of the Authelia authorization endpoint, without a trailing slash.
  authority,
  # Name of the shared session cookie.
  cookie ? "homelab_session",
}:
{
  # Identity headers are never trusted from a client. nginx inherits
  # proxy_set_header only into locations that set none, so every proxied
  # location needs these lines.
  clearIdentityHeaders = ''
    proxy_set_header Remote-User "";
    proxy_set_header Remote-Groups "";
    proxy_set_header Remote-Name "";
    proxy_set_header Remote-Email "";
    proxy_set_header X-Remote-User "";
    proxy_set_header X-Forwarded-User "";
    proxy_set_header X-Forwarded-Groups "";
    proxy_set_header X-Forwarded-Email "";
    proxy_set_header X-Auth-User "";
  '';

  # Applications never see the sign-on session. Otherwise one compromised
  # application could replay it against every other protected site.
  sessionFilter = ''
    map $http_cookie $homelab_application_cookie {
      default $http_cookie;
      # An application can plant a second cookie of this name to shield the
      # real one from the patterns below, so repeated names drop every cookie.
      "~${cookie}=.*${cookie}=" "";
      "~^${cookie}=[^;]*;?\s*(?<after>.*)$" $after;
      "~^(?<before>.*);\s*${cookie}=[^;]*(?<rest>.*)$" $before$rest;
    }
  '';
  withholdSession = "proxy_set_header Cookie $homelab_application_cookie;\n";

  server = ''
    set $homelab_sso_redirect "";
    auth_request /internal/homelab-sso/authz;
    auth_request_set $homelab_sso_redirect $upstream_http_location;
    error_page 401 = @homelab_sso_login;
  '';

  # Authorization is cleared so an application's API tokens never reach the
  # portal and only a sign-on session can satisfy it. The literal host keeps the
  # decision tied to the matched site, whatever Host the client sent.
  locations = host: {
    "= /internal/homelab-sso/authz" = {
      proxyPass = "${authority}/api/authz/auth-request";
      recommendedProxySettings = false;
      extraConfig = ''
        internal;
        proxy_pass_request_body off;
        proxy_set_header Content-Length "";
        proxy_set_header Connection "";
        proxy_set_header Authorization "";
        proxy_set_header X-Original-Method $request_method;
        proxy_set_header X-Original-URL https://${host}$request_uri;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_buffer_size 32k;
        proxy_buffers 4 32k;
        proxy_connect_timeout 5s;
        proxy_read_timeout 15s;
      '';
    };
    "@homelab_sso_login".extraConfig = ''
      auth_request off;
      if ($homelab_sso_redirect = "") { return 401; }
      return 302 $homelab_sso_redirect;
    '';
  };

  # A prefix the application authenticates itself. Matching stops at a path
  # boundary, so "/api" never opens "/apidocs".
  bypass =
    path: location:
    let
      open = location // {
        extraConfig = (location.extraConfig or "") + "auth_request off;\n";
      };
    in
    {
      "= ${path}" = open;
      "^~ ${path}/" = open;
    };
}
