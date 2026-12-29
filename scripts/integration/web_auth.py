"""Set managed web credentials through native APIs without changing other settings."""

from __future__ import annotations

import hashlib
import hmac
import ipaddress
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from http import HTTPStatus
from http.client import HTTPException
from pathlib import Path
from typing import TYPE_CHECKING, Any, cast, override

from common import password_fingerprint

if TYPE_CHECKING:
    from email.message import Message
    from http.client import HTTPResponse


EX_DATAERR = 65
EX_TEMPFAIL = 75
LEGACY_FINGERPRINT_LENGTH = 64


class ProvisionError(RuntimeError):
    """Sanitized failure which names a step, never a response or credential."""


class UnavailableError(ProvisionError):
    """Failure of the application to answer, which a later attempt can clear."""


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """Reject redirects to prevent forwarding local credentials."""

    @override
    def redirect_request(
        self,
        req: urllib.request.Request,
        fp: object,
        code: int,
        msg: str,
        headers: Message,
        newurl: str,
    ) -> None:
        """Return no redirected request."""


def _backoff(deadline: float, attempt: int) -> None:
    """Block between safe protocol reads without extending their deadline."""
    remaining = deadline - time.monotonic()
    if remaining > 0:
        # The remote protocol has no readiness notification. Finite
        # exponential backoff blocks between idempotent requests.
        time.sleep(min(2**attempt, remaining))


def _open_write(
    opener: urllib.request.OpenerDirector, request: urllib.request.Request, step: str
) -> HTTPResponse:
    """Send a write exactly once.

    Returns:
        The native HTTP response.

    Raises:
        UnavailableError: The application did not answer.
        urllib.error.HTTPError: The application refused the request.

    """
    timeout = float(os.environ["HTTP_TIMEOUT_SECONDS"])
    try:
        return cast("HTTPResponse", opener.open(request, timeout=timeout))
    except urllib.error.HTTPError:
        raise
    except OSError:
        raise UnavailableError(f"{step} received no response") from None


def _open_read(
    opener: urllib.request.OpenerDirector, request: urllib.request.Request, step: str
) -> HTTPResponse:
    """Wait within one deadline for read response headers.

    Returns:
        The native HTTP response.

    Raises:
        UnavailableError: The read deadline or retry limit was exhausted.
        urllib.error.HTTPError: A request failed with a non-retryable HTTP status.

    """
    timeout = float(os.environ["HTTP_TIMEOUT_SECONDS"])
    attempts = int(os.environ["HTTP_READ_ATTEMPTS"])
    deadline = time.monotonic() + float(os.environ["HTTP_READ_RETRY_BUDGET_SECONDS"])
    reason = "no attempt completed"
    for attempt in range(attempts):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        try:
            return cast(
                "HTTPResponse", opener.open(request, timeout=min(timeout, remaining))
            )
        except urllib.error.HTTPError as error:
            if error.code not in {429, 502, 503, 504}:
                raise
            reason = f"HTTP {error.code}"
            error.close()
        except OSError:
            reason = "no response"
        if attempt + 1 < attempts:
            _backoff(deadline, attempt)
    raise UnavailableError(f"{step} gave up after retries: {reason}")


def _request(  # ruff: ignore[too-many-arguments] - native JSON/form protocol fields
    step: str,
    url: str,
    key: str | None = None,
    method: str = "GET",
    data: dict[str, Any] | None = None,
    *,
    form: bool = False,
    allow_redirect: bool = False,
) -> tuple[int, Message, dict[str, Any] | None]:

    headers = {"Accept": "application/json"}
    if key:
        headers["X-Api-Key"] = key
    payload = None
    if data is not None:
        payload = (urllib.parse.urlencode(data) if form else json.dumps(data)).encode()
        headers["Content-Type"] = (
            "application/x-www-form-urlencoded" if form else "application/json"
        )
    req = urllib.request.Request(  # ruff: ignore[suspicious-url-open-usage] - main restricts local HTTP endpoints
        url, data=payload, headers=headers, method=method
    )
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    try:
        response = (_open_read if method == "GET" else _open_write)(opener, req, step)
    except urllib.error.HTTPError as error:
        if not allow_redirect or error.code not in {
            HTTPStatus.MOVED_PERMANENTLY,
            HTTPStatus.FOUND,
            HTTPStatus.SEE_OTHER,
        }:
            error.close()
            # Applications answer 5xx, and Bazarr plain 500, while they start.
            temporary = (
                error.code == HTTPStatus.TOO_MANY_REQUESTS
                or error.code >= HTTPStatus.INTERNAL_SERVER_ERROR
            )
            raise (UnavailableError if temporary else ProvisionError)(
                f"{step} returned HTTP {error.code}"
            ) from None
        response = error
    with response:
        try:
            raw = response.read(2 * 1024 * 1024 + 1)
        except OSError, HTTPException:
            raise UnavailableError(f"{step} lost its response") from None
        if len(raw) > 2 * 1024 * 1024:
            raise ProvisionError(f"{step} returned an oversized response")
        try:
            decoded = json.loads(raw) if raw and not form else None
        except ValueError:
            raise ProvisionError(
                f"{step} returned HTTP {response.status} without valid JSON"
            ) from None
        return cast("int", response.status), response.headers, decoded


def _settings(url: str, key: str) -> dict[str, Any]:
    step = "reading the authentication settings"
    _, _, current = _request(step, url, key)
    if not isinstance(current, dict) or not current:
        raise ProvisionError(f"{step} returned no settings object")
    return current


def _verify_login(base: str, username: str, password: str, *, bazarr: bool) -> None:
    step = "verifying the website login"
    data = {"username": username, "password": password}
    if bazarr:
        status, _, _ = _request(
            step,
            base + "/api/system/account",
            method="POST",
            data={"action": "login", **data},
            form=True,
        )
        accepted = status == HTTPStatus.NO_CONTENT
    else:
        status, headers, _ = _request(
            step,
            base + "/login",
            method="POST",
            data=data,
            form=True,
            allow_redirect=True,
        )
        accepted = (
            status in {HTTPStatus.FOUND, HTTPStatus.SEE_OTHER}
            and bool(headers.get("Set-Cookie"))
            and "loginFailed" not in headers.get("Location", "")
        )
    if not accepted:
        raise ProvisionError(f"{step} was not accepted (HTTP {status})")


def _verify_current(  # ruff: ignore[too-many-arguments] - explicit application credential fields
    base: str,
    version: str,
    username: str,
    password: str,
    key: str,
    *,
    bazarr: bool,
) -> None:
    path = "/api/system/settings" if bazarr else f"/api/{version}/config/host"
    current = _settings(base + path, key)
    if bazarr:
        if current.get("auth", {}).get("type") not in {"form", "basic"}:
            raise ProvisionError("Bazarr authentication is not form or basic")
    elif str(current.get("authenticationMethod", "")).lower() != "forms":
        # Basic auth may bypass authentication for loopback requests. Refuse
        # unsupported mode rather than report a bypass as verified credentials.
        raise ProvisionError("the application does not use forms authentication")
    _verify_login(base, username, password, bazarr=bazarr)


def _configure(  # ruff: ignore[too-many-arguments] - explicit application credential fields
    base: str,
    version: str,
    username: str,
    password: str,
    key: str,
    *,
    bazarr: bool = False,
) -> None:
    write_step = "writing the website credentials"
    if bazarr:
        url = base + "/api/system/settings"
        auth = _settings(url, key).get("auth", {})
        auth_type = auth.get("type")
        if auth_type not in {"form", "basic", None, ""}:
            raise ProvisionError("Bazarr uses an unsupported authentication type")
        if not auth_type and (auth.get("username") or auth.get("password")):
            raise ProvisionError(
                "Bazarr authentication is disabled but already has credentials"
            )
        desired = {
            "settings-auth-username": username,
            "settings-auth-password": password,
        }
        if not auth_type:
            desired["settings-auth-type"] = "form"
        _request(write_step, url, key, "POST", desired, form=True)
    else:
        url = f"{base}/api/{version}/config/host"
        current = _settings(url, key)
        mode = str(current.get("authenticationMethod", "")).lower()
        if mode not in {"forms", "none"}:
            raise ProvisionError(
                "the application uses an unsupported authentication method"
            )
        # A new installation starts without a website account. Bootstrap it
        # only when no existing credentials could be replaced accidentally.
        if mode == "none" and (current.get("username") or current.get("password")):
            raise ProvisionError(
                "authentication is disabled but already has credentials"
            )
        identity = current.get("id")
        if not isinstance(identity, int) or identity < 1:
            raise ProvisionError("the host settings have no usable identifier")
        # Returned password is a hash. Replace it with the sealed plaintext;
        # preserve every other resource field, including authenticationRequired.
        desired = {
            **current,
            "authenticationMethod": "forms",
            "username": username,
            "password": password,
            "passwordConfirmation": password,
        }
        _request(write_step, f"{url}/{identity}", key, "PUT", desired)
    _verify_login(base, username, password, bazarr=bazarr)


def _credentials() -> tuple[str, str, str]:
    directory = Path(os.environ["CREDENTIALS_DIRECTORY"])
    values = []
    for field in ("username", "password", "api-key"):
        try:
            value = (directory / field).read_text(encoding="utf-8").rstrip("\r\n")
        except OSError, ValueError:
            raise ProvisionError(f"the {field} credential is unreadable") from None
        if not value or (field != "password" and "\n" in value):
            raise ProvisionError(f"the {field} credential is empty or malformed")
        values.append(value)
    username, password, key = values
    return username, password, key


def _fingerprint(marker: Path, identity: str) -> tuple[str, bool]:
    """Fingerprint the declared login and compare it with the recorded one.

    Returns:
        A salted fingerprint, and whether the marker records the same login.

    """
    try:
        previous = marker.read_text(encoding="utf-8").strip()
    except FileNotFoundError:
        previous = ""
    if len(previous) == LEGACY_FINGERPRINT_LENGTH:
        # Earlier versions stored an unsalted digest. Recognize it once, so the
        # upgrade replaces the marker without resetting the application login.
        legacy = hashlib.sha256(identity.encode()).hexdigest()
        matches = hmac.compare_digest(previous.encode(), legacy.encode())
        return password_fingerprint(identity), matches
    try:
        digest = password_fingerprint(identity, previous)
    except ValueError:
        digest = password_fingerprint(identity)
    return digest, digest == previous


def _record(marker: Path, digest: str) -> None:
    temporary = marker.with_suffix(".tmp")
    temporary.write_text(digest + "\n", encoding="utf-8")
    temporary.chmod(0o600)
    temporary.replace(marker)


def _validate_base(base: str) -> None:
    parsed = urllib.parse.urlsplit(base)
    try:
        address = ipaddress.ip_address(parsed.hostname or "")
    except ValueError:
        raise ProvisionError("the API URL needs a literal IP address") from None
    if (
        parsed.scheme != "http"
        or not (address.is_loopback or address.is_link_local)
        or any((parsed.username, parsed.query, parsed.fragment))
        or not re.fullmatch(r"(/(?!\.\.?(/|$))[A-Za-z0-9._~-]+)*", parsed.path)
    ):
        raise ProvisionError("the API URL is not a plain local HTTP address")


def main() -> None:
    """Apply runtime credentials and commit a private verification marker.

    Raises:
        UnavailableError: The application did not answer; retry later.

    """
    name, kind, base, version = sys.argv[1:]
    _validate_base(base)
    username, password, key = _credentials()
    marker = Path(os.environ["STATE_DIRECTORY"]) / f"{name}.fingerprint"
    digest, recorded = _fingerprint(marker, json.dumps([username, password]))
    bazarr = kind == "bazarr"
    if recorded:
        try:
            _verify_current(base, version, username, password, key, bazarr=bazarr)
        except UnavailableError:
            # An application which does not answer says nothing about its login.
            raise
        except ProvisionError:
            # A restored database can invalidate the marker. Repair through
            # the native API while preserving existing authentication policy.
            marker.unlink(missing_ok=True)
        else:
            _record(marker, digest)
            return
    _configure(base, version, username, password, key, bazarr=bazarr)
    _record(marker, digest)


if __name__ == "__main__":
    try:
        main()
    except ProvisionError as error:
        sys.stderr.write(f"Managed website credential update failed: {error}\n")
        sys.exit(EX_TEMPFAIL if isinstance(error, UnavailableError) else EX_DATAERR)
    except (
        RuntimeError,
        OSError,
        ValueError,
        KeyError,
        TypeError,
        AttributeError,
    ) as error:
        # Application data can appear in the message, so report only the type.
        sys.stderr.write(
            f"Managed website credential update failed: {type(error).__name__}\n"
        )
        sys.exit(EX_DATAERR)
