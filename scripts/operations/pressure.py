"""Pause only owned downloads while the actual media filesystem is pressured."""

import http.cookiejar
import ipaddress
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from time import sleep

STARTUP_ATTEMPTS = 16


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise RuntimeError("credential-bearing redirects are forbidden")


class API:
    def __init__(self, url):
        parsed = urllib.parse.urlsplit(url)
        if parsed.scheme not in {"http", "https"} or not parsed.hostname:
            raise ValueError("invalid downloader API URL")
        if parsed.username or parsed.password or parsed.query or parsed.fragment:
            raise ValueError(
                "downloader API URL contains forbidden credentials or delimiters"
            )
        try:
            local_or_private = ipaddress.ip_address(parsed.hostname).is_private
        except ValueError:
            local_or_private = parsed.hostname == "localhost"
        if parsed.scheme != "https" and not local_or_private:
            raise ValueError(
                "plaintext downloader API URLs must use a local or private address"
            )
        self.url = url.rstrip("/")
        self.client = urllib.request.build_opener(
            urllib.request.ProxyHandler({}),
            urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()),
            NoRedirect(),
        )

    def request(self, path, fields=None):
        data = None if fields is None else urllib.parse.urlencode(fields).encode()
        request = urllib.request.Request(
            self.url + path, data=data, headers={"Referer": self.url + "/"}
        )
        with self.client.open(request, timeout=20) as response:
            return response.read()


class Qbit(API):
    def __init__(self, url, secret):
        super().__init__(url)
        text = Path(secret).read_text(encoding="utf-8").strip()
        if not text.startswith("{"):
            # An API key of qBittorrent 5.2 needs no session.
            self.client.addheaders = [("Authorization", f"Bearer {text}")]
            self.verify()
            return
        credentials = json.loads(text)
        # A started service can still be preparing its WebUI. Retry only a
        # refused initial connection, never rejected credentials or mutations.
        for attempt in range(STARTUP_ATTEMPTS):
            try:
                login = self.request("/api/v2/auth/login", credentials)
                break
            except urllib.error.URLError as error:
                if (
                    not isinstance(error.reason, ConnectionRefusedError)
                    or attempt == STARTUP_ATTEMPTS - 1
                ):
                    raise
                sleep(1)
        if login.strip() not in {b"Ok.", b""}:
            raise RuntimeError("login failed")
        self.verify()

    def verify(self):
        # Newer qBittorrent returns an empty 204; older releases return "Ok.".
        # Neither body alone establishes that the cookie grants API access.
        if not isinstance(json.loads(self.request("/api/v2/torrents/info")), list):
            raise TypeError("authenticated torrent API returned a non-list response")

    def reconcile(self, pressured, owned):
        torrents = json.loads(self.request("/api/v2/torrents/info"))
        current = {torrent["hash"]: torrent["state"] for torrent in torrents}
        if pressured:
            active = {
                key
                for key, state in current.items()
                if state
                in {
                    "downloading",
                    "stalledDL",
                    "queuedDL",
                    "metaDL",
                    "forcedMetaDL",
                    "forcedDL",
                    "allocating",
                }
            }
            if active:
                self.request(
                    "/api/v2/torrents/stop", {"hashes": "|".join(sorted(active))}
                )
            return sorted(set(owned) | active)
        resume = set(owned) & {
            key for key, state in current.items() if state == "stoppedDL"
        }
        if resume:
            self.request("/api/v2/torrents/start", {"hashes": "|".join(sorted(resume))})
        return []


class Sab(API):
    def __init__(self, url, secret):
        super().__init__(url)
        self.key = Path(secret).read_text(encoding="utf-8").strip()

    def call(self, mode):
        # POST keeps the API key out of URL/access logs.
        return json.loads(
            self.request("/api", {"apikey": self.key, "mode": mode, "output": "json"})
        )

    def reconcile(self, pressured, owned):
        paused = self.call("queue")["queue"]["paused"]
        if pressured and not paused:
            if not self.call("pause")["status"]:
                raise RuntimeError("pause rejected")
            return True
        if not pressured and owned:
            if paused and not self.call("resume")["status"]:
                raise RuntimeError("resume rejected")
            return False
        return owned


def pressured(config, previous):
    path = Path(config["path"])
    if not all(os.path.ismount(mount) for mount in config["requiredMounts"]):
        return True
    # A missing directory never falls back to a parent's free-space reading.
    try:
        stat = os.statvfs(path)
    except OSError:
        return True
    available = stat.f_bavail * stat.f_frsize
    threshold = config["resumeBytes"] if previous else config["pauseBytes"]
    return available < threshold


def reconcile(config, journal, credentials):
    journal = Path(journal)
    state = json.loads(journal.read_text()) if journal.exists() else {}
    pressure = pressured(config, state.get("pressured", False))
    state["pressured"] = pressure
    failures = False
    for name, client in config["clients"].items():
        try:
            constructor = {"qbittorrent": Qbit, "sabnzbd": Sab}[name]
            api = constructor(client["url"], Path(credentials) / name)
            state[name] = api.reconcile(
                pressure, state.get(name, [] if name == "qbittorrent" else False)
            )
        except Exception:  # ruff: ignore[blind-except] - never expose credential-bearing exception values
            # Preserve ownership on timeout/failure for a subsequent attempt.
            failures = True
    temporary = journal.with_suffix(".tmp")
    temporary.write_text(json.dumps(state) + "\n")
    temporary.chmod(0o600)
    temporary.replace(journal)
    if failures:
        raise RuntimeError("one or more downloader APIs unavailable")
    return pressure


def publish(marker, pressure):
    # Health monitoring reads this word alone. Queue identifiers stay in the
    # private journal.
    marker = Path(marker)
    temporary = marker.with_name(f".{marker.name}.tmp")
    # A run killed before the rename leaves this file behind. Removing it needs
    # only the directory, so a leftover of another user cannot block this run.
    temporary.unlink(missing_ok=True)
    # Other units can write to this directory, so never open a file that one of
    # them put here first.
    descriptor = os.open(
        temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644
    )
    with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
        handle.write("paused\n" if pressure else "ready\n")
        os.fchmod(handle.fileno(), 0o644)
    temporary.replace(marker)


def main():
    try:
        pressure = reconcile(
            json.loads(Path(sys.argv[1]).read_text(encoding="utf-8")),
            sys.argv[2],
            os.environ["CREDENTIALS_DIRECTORY"],
        )
    except Exception:  # ruff: ignore[blind-except] - never expose credential-bearing exception values
        print(
            "Storage pressure check failed; inspect mount and downloader health locally.",
            file=sys.stderr,
        )
        return 1
    marker = os.environ.get("HOMELAB_PRESSURE_MARKER")
    if marker:
        try:
            publish(marker, pressure)
        except OSError:
            print("Could not publish pressure health", file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
