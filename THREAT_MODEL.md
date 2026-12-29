# Threat model

## Scope

This model covers the reusable NixOS service modules, deployment examples,
generated configuration, documentation, and repository automation. It does not
cover a consumer's host, credentials, hardware, or external service provider.

## Assets and actors

Assets include service credentials, generated configuration, network policy,
dependency pins, deployment instructions, and CI access. Contributors and
pull requests are untrusted. Maintainers approve changes and control
repository, Pages, Actions, and future release settings. CI may evaluate
pull-request code but must not receive repository secrets.

## Trust boundaries

The Nix evaluator, generated system configuration, deployed service, and GitHub
Actions runner are separate boundaries. Secrets must enter through the
consumer's secret mechanism, never through public Nix source or CI logs.

## Main threats and controls

| Threat | Control |
| --- | --- |
| A service default exposes a port or credential | Secure defaults, review, integration tests, and documented options |
| An application without a login is published to the network | The service catalog marks it, and evaluation fails unless the sign-on page protects every site that forwards to it |
| Someone else finishes the setup of a new application | Servarr and Bazarr login jobs require a login from the first start. Sites with an integration job that creates the administrator open only afterwards, and a warning names the rest |
| A client forges an identity header | Private HTTPS sites clear identity headers on every generated location |
| A compromised application replays a sign-on session | Applications never receive the session cookie |
| The sign-on service fails | nginx refuses requests to protected sites instead of passing them through |
| Generated credentials are read from disk | A root-only directory outside the store; full-disk encryption is a host decision |
| The dashboard process is compromised | It holds no credentials by default; reusing integration keys is a separate, documented choice, and its HTTPS site refuses writes through widgets |
| A pull request changes deployment behavior unnoticed | Required tests, dependency review, CodeQL, DCO, and protected main |
| CI exposes a repository token to untrusted code | Empty default permissions, job scopes, pinned actions, and no fork secrets |
| A dependency introduces a known flaw | Lockfile review, dependency review, CodeQL, and release gating |
| Documentation causes an unsafe deployment | Reviewed operations guides, testing evidence, and this model |

Review this model before changing network exposure, credentials, service
lifecycle, privilege boundaries, or CI and release automation.

## Review cadence

The maintainers review this model before each release and whenever service
behavior, deployment defaults, dependencies, CI permissions, Pages, or secret
handling changes. A release candidate includes an explicit attack-surface
review and records new trust boundaries and residual risk in its release
notes. Incidents trigger an out-of-cycle review and a dated follow-up issue.
