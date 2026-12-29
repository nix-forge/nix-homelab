let
  render = import ../render-text.nix;
  execArgs = import ../systemd-args.nix;
  template = ./fixtures/template.txt;
  gate = import ../nginx-sso-gate.nix { authority = "http://127.0.0.1:9091"; };
  bypassed = gate.bypass "/api" { extraConfig = "proxy_buffering off;\n"; };
in
{
  rendering = {
    testReplacesRepeatedTokens = {
      expr = render template {
        name = "value";
        keep = "other";
      };
      expected = "value|other|value\n";
    };
    testNullPreservesMarker = {
      expr = render template {
        name = "value";
        keep = null;
      };
      expected = "value|@keep@|value\n";
    };
    testConvertsNumbers = {
      expr = render template {
        name = 42;
        keep = "";
      };
      expected = "42||42\n";
    };
    testConvertsPaths = {
      expr = render template {
        name = template;
        keep = null;
      };
      expected = "${template}|@keep@|${template}\n";
    };
    testRejectsInvalidNames = {
      expr = render template { "invalid-name" = "value"; };
      expectedError.type = "ThrownError";
      expectedError.msg = "renderText: invalid placeholder name";
    };
    testRejectsMissingValues = {
      expr = render template { name = "value"; };
      expectedError.type = "ThrownError";
      expectedError.msg = "renderText: missing replacements.*keep";
    };
    testRejectsUnusedValues = {
      expr = render template {
        name = "value";
        keep = null;
        extra = "unused";
      };
      expectedError.type = "ThrownError";
      expectedError.msg = "renderText: unused replacements.*extra";
    };
  };
  systemdArguments = {
    testEmptyList = {
      expr = execArgs [ ];
      expected = "";
    };
    testEmptyArgument = {
      expr = execArgs [ "" ];
      expected = "\"\"";
    };
    testSpaces = {
      expr = execArgs [
        "one two"
        "three"
      ];
      expected = "\"one two\" \"three\"";
    };
    testExpansionCharacters = {
      expr = execArgs [
        "$HOME"
        "%n"
      ];
      expected = "\"$$HOME\" \"%%n\"";
    };
    testQuotesAndBackslashes = {
      expr = execArgs [
        "a\"b"
        "c\\d"
      ];
      expected = "\"a\\\"b\" \"c\\\\d\"";
    };
  };
  signOnGate = {
    testBypassStopsAtPathBoundary = {
      expr = builtins.attrNames bypassed;
      expected = [
        "= /api"
        "^~ /api/"
      ];
    };
    testBypassKeepsLocationSettings = {
      expr = bypassed."= /api".extraConfig;
      expected = "proxy_buffering off;\nauth_request off;\n";
    };
    testDecisionUsesDeclaredHost = {
      expr =
        builtins.match ".*X-Original-URL https://app[.]example[.]org[$]request_uri;.*"
          (gate.locations "app.example.org")."= /internal/homelab-sso/authz".extraConfig != null;
      expected = true;
    };
  };
}
