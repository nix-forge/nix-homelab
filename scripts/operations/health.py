"""Private operational status without application data or credentials."""

import errno
import ipaddress
import json
import os
import shlex
import subprocess
import sys
import tempfile
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from time import CLOCK_MONOTONIC, clock_gettime, time

from notification_process import run as run_command

EXIT_STATUS = {
    "healthy": 0,
    "degraded": 1,
    "unsafe": 2,
    "inconclusive": 3,
}


# Jobs and markers from before a reboot get this long to be refreshed.
BOOT_GRACE_SECONDS = 15 * 60
PRESSURE_UNIT = "homelab-storage-pressure.service"
GIGABYTE = 10**9
TERABYTE = 10**12


def result(state, detail, summary=None, commands=(), **extra):
    """Describe one check.

    `detail` and `commands` are for the local administrator and can name units
    and paths. `summary` can appear on a dashboard, so it must never do so.

    Returns:
        The check as JSON-compatible data.

    """
    described = {"status": state, "detail": detail, **extra}
    if summary is not None:
        described["summary"] = summary
    if commands:
        described["next"] = [shlex.join(command) for command in commands]
    return described


def inspect_unit(unit):
    return [
        ["systemctl", "status", unit],
        ["journalctl", "-u", unit, "-b"],
    ]


def show_unit(unit, *properties):
    output = run_command(
        ["systemctl", "show", f"--property={','.join(properties)}", unit],
        check=True,
        capture_output=True,
        text=True,
        timeout=5,
    ).stdout
    return dict(line.split("=", 1) for line in output.splitlines() if "=" in line)


def check_job(unit, last_run_known):
    fields = show_unit(
        unit,
        "LoadState",
        "ActiveState",
        "Result",
        "InactiveExitTimestampMonotonic",
        "TriggeredBy",
    )
    if fields.get("LoadState") != "loaded":
        return result("degraded", "is not installed or cannot be loaded")
    outcome = fields.get("Result")
    if fields.get("ActiveState") == "failed" or outcome != "success":
        return result("degraded", f"failed ({outcome})")
    if fields.get("InactiveExitTimestampMonotonic", "0") != "0" or last_run_known:
        return result("healthy", "last run succeeded")
    # systemd reports success for a unit that has never started, and forgets
    # earlier runs at every boot. Decide whether a first run can still happen.
    if clock_gettime(CLOCK_MONOTONIC) < BOOT_GRACE_SECONDS:
        return result("inconclusive", "has not run since boot", pending=True)
    for trigger in fields.get("TriggeredBy", "").split():
        # An "elapsed" timer is active but has no next run.
        if show_unit(trigger, "SubState").get("SubState") in {"waiting", "running"}:
            return result(
                "inconclusive",
                f"has not run since boot; {trigger} will start it",
                pending=True,
            )
    return result("degraded", "has never run and no timer is due to start it")


def check_jobs(units, known):
    jobs = {}
    for unit in units:
        try:
            jobs[unit] = check_job(unit, unit in known)
        except OSError, subprocess.SubprocessError:
            jobs[unit] = result("inconclusive", "state could not be read")
    problems = {unit: job for unit, job in jobs.items() if job["status"] != "healthy"}
    if not problems:
        return result("healthy", "all declared jobs are loaded and non-failed")
    commands = [command for unit in problems for command in inspect_unit(unit)]
    details = [f"{unit} {job['detail']}" for unit, job in problems.items()]
    if any(job["status"] == "degraded" for job in problems.values()):
        return result(
            "degraded",
            "one or more declared jobs failed or cannot run",
            "An automatic task is not working",
            commands,
            problems=details,
        )
    if all(job.get("pending") for job in problems.values()):
        return result(
            "inconclusive",
            "one or more declared jobs are waiting for their first run",
            "Some automatic tasks have not had their first run yet",
            commands,
            problems=details,
            pending=True,
        )
    return result(
        "inconclusive",
        "job state could not be read",
        "Automatic tasks could not be checked",
        commands,
        problems=details,
    )


def check_backup(config):
    commands = inspect_unit(config["backupUnit"])
    try:
        age = time() - Path(config["stamp"]).stat().st_mtime
    except FileNotFoundError:
        return result(
            "degraded",
            "no successful backup marker is available",
            "No successful backup has been recorded",
            commands,
        )
    except OSError:
        return result(
            "inconclusive",
            "backup marker cannot be read",
            "Backups could not be checked",
            commands,
        )
    if 0 <= age <= config["maxAge"]:
        return result("healthy", "latest successful backup is within policy")
    return result(
        "degraded",
        "latest successful backup is outside policy or its time is in the future",
        "The latest backup is too old" if age > 0 else "The backup time looks wrong",
        commands,
    )


def check_pressure(config):
    commands = inspect_unit(PRESSURE_UNIT)
    unread = None
    marker = ""
    age = 0
    try:
        pressure = Path(config["pressureFile"])
        age = time() - pressure.stat().st_mtime
        marker = pressure.read_text(encoding="utf-8")
    except OSError:
        unread = result(
            "inconclusive",
            "storage pressure marker cannot be read",
            "Low-storage protection could not be checked",
            commands,
        )
    current = 0 <= age <= config["pressureMaxAge"]
    if unread or not current:
        if clock_gettime(CLOCK_MONOTONIC) < config["pressureMaxAge"]:
            return result(
                "inconclusive",
                "storage pressure has not been checked since boot",
                "Low-storage protection is still starting",
                commands,
                pending=True,
            )
        return unread or result(
            "degraded",
            "storage pressure marker is stale",
            "Low-storage protection has stopped updating",
            commands,
        )
    if marker == "ready\n":
        return result("healthy", "storage pressure is within policy")
    return result(
        "degraded",
        "storage pressure is active and downloads are paused",
        "Downloads are paused until more storage is free",
        commands,
    )


def check_storage(config):
    path = config.get("path")
    missing = [mount for mount in config["mounts"] if not os.path.ismount(mount)]
    if missing:
        return result(
            "unsafe",
            f"required mounts are absent: {', '.join(missing)}",
            "A storage drive is missing",
            [
                *(["findmnt", mount] for mount in missing),
                ["systemctl", "list-units", "--type=mount", "--all"],
            ],
        )
    if path:
        try:
            free = free_bytes(path)
        except OSError:
            return result(
                "inconclusive",
                f"storage capacity cannot be read at {path}",
                "Storage space could not be checked",
                [["df", "--human-readable", path], ["findmnt", "--target", path]],
            )
        minimum = config.get("minimumFree")
        if minimum is not None and free < minimum:
            return result(
                "degraded",
                f"available storage at {path} is below policy",
                "Storage space is running low",
                [["df", "--human-readable", path]],
            )
    return result("healthy", "required mounts and free space satisfy policy")


def free_bytes(path):
    storage = os.statvfs(path)
    return storage.f_bavail * storage.f_frsize


def check_services(units, backup_unit):
    """Find applications that failed, keep restarting or stayed stopped.

    Returns:
        One result for all applications.

    """
    try:
        output = run_command(
            [
                "systemctl",
                "show",
                "--property=Id,ActiveState,SubState,ConditionResult,ConditionTimestampMonotonic,InactiveEnterTimestampMonotonic",
                "--",
                *sorted(units),
            ],
            check=True,
            capture_output=True,
            text=True,
            timeout=10,
        ).stdout
    except OSError, subprocess.SubprocessError:
        return result(
            "inconclusive",
            "application state could not be read",
            "The apps could not be checked",
            [["systemctl", "--failed"]],
        )
    failed = []
    stopped = []
    now = clock_gettime(CLOCK_MONOTONIC)
    for block in output.split("\n\n"):
        fields = dict(line.split("=", 1) for line in block.splitlines() if "=" in line)
        if (
            fields.get("ActiveState") == "failed"
            or fields.get("SubState") == "auto-restart"
        ):
            failed.append(fields.get("Id", "unknown"))
        elif (
            units.get(fields.get("Id"))
            and fields.get("ActiveState") == "inactive"
            # systemd also answers "no" for a condition it never looked at.
            and (
                fields.get("ConditionResult") != "no"
                or fields.get("ConditionTimestampMonotonic", "0") == "0"
            )
            and now - int(fields.get("InactiveEnterTimestampMonotonic", 0)) / 1e6
            > BOOT_GRACE_SECONDS
        ):
            stopped.append(fields["Id"])
    # A backup stops applications while it copies their data.
    if (
        stopped
        and backup_unit
        and show_unit(backup_unit, "ActiveState").get("ActiveState") == "activating"
    ):
        stopped = []
    if not failed and not stopped:
        return result("healthy", "every application service is running")
    return result(
        "degraded",
        "; ".join(
            f"application services {state}: {', '.join(names)}"
            for state, names in (("failed", failed), ("stopped", stopped))
            if names
        ),
        "An app has stopped working",
        [command for unit in failed + stopped for command in inspect_unit(unit)],
    )


def check_system_space(path):
    commands = [["df", "--human-readable", path]]
    try:
        storage = os.statvfs(path)
    except OSError:
        return result(
            "inconclusive",
            f"free space cannot be read at {path}",
            "Space for app data could not be checked",
            commands,
        )
    free = storage.f_bavail * storage.f_frsize
    # Databases fail to write long before the last byte is gone.
    if free < min(5 * GIGABYTE, storage.f_blocks * storage.f_frsize // 10):
        return result(
            "degraded",
            f"{describe_free(free)} at {path}, where applications keep their data",
            "Space for app data is running low",
            commands,
        )
    return result("healthy", f"{describe_free(free)} at {path}")


def check_vpn(command):
    commands = [[Path(command).name]]
    try:
        output = run_command(
            [command, "--json"],
            capture_output=True,
            text=True,
            timeout=60,
        ).stdout
        findings = json.loads(output)
    except OSError, subprocess.SubprocessError, ValueError:
        return result(
            "inconclusive",
            "the VPN could not be tested",
            "The download VPN could not be checked",
            commands,
        )
    states = {finding["state"] for finding in findings.values()}
    detail = "; ".join(
        f"{name.lower()}: {finding['detail']}"
        for name, finding in findings.items()
        if states == {"pass"} or finding["state"] != "pass"
    )
    if "down" in states:
        offline = any(findings[name]["state"] == "down" for name in ("Names", "Tunnel"))
        return result(
            "degraded",
            detail,
            "The VPN is not connected, so download apps are offline"
            if offline
            else "The VPN is connected, but its setup has a problem",
            commands,
        )
    if "unknown" in states:
        return result(
            "inconclusive", detail, "The download VPN could not be checked", commands
        )
    return result("healthy", detail)


def diagnose(config):
    checks = {}
    if config["backup"]:
        checks["backup"] = check_backup(config)
    if config.get("pressureFile"):
        checks["pressure"] = check_pressure(config)
    if config["mounts"] or config.get("path"):
        checks["storage"] = check_storage(config)
    if config.get("systemPath"):
        checks["system"] = check_system_space(config["systemPath"])
    if config.get("applications"):
        checks["applications"] = check_services(
            config["applications"], config.get("backupUnit")
        )
    if config.get("hardlinkPaths"):
        source, destination = map(Path, config["hardlinkPaths"])
        source_file = None
        linked = False
        linked_file = destination / f".homelab-doctor-{os.getpid()}"
        try:
            with tempfile.NamedTemporaryFile(
                dir=source, prefix=".homelab-doctor-", delete=False
            ) as handle:
                source_file = Path(handle.name)
            os.link(source_file, linked_file)
            linked = True
            checks["hardlinks"] = result(
                "healthy", "download and library paths support hardlinks"
            )
        except OSError as error:
            commands = [
                ["findmnt", "--target", str(path)] for path in (source, destination)
            ]
            checks["hardlinks"] = (
                result(
                    "unsafe",
                    "download and library paths cannot hardlink",
                    "Finished downloads take up twice the space",
                    commands,
                )
                if error.errno == errno.EXDEV
                else result(
                    "inconclusive",
                    "hardlink capability could not be tested",
                    "Download storage could not be checked",
                    commands,
                )
            )
        finally:
            if linked:
                linked_file.unlink(missing_ok=True)
            if source_file is not None:
                source_file.unlink(missing_ok=True)
    repository = config.get("backupRepositoryPath")
    staging = config.get("backupStagingPath")
    if repository and staging:
        commands = [
            ["findmnt", "--target", repository],
            ["findmnt", "--target", staging],
        ]
        try:
            separated = Path(repository).stat().st_dev != Path(staging).stat().st_dev
            checks["backupSeparation"] = (
                result("healthy", "local backup repository is on a separate filesystem")
                if separated
                else result(
                    "unsafe",
                    "local backup repository shares the staging filesystem",
                    "Backups are on the same drive as the originals",
                    commands,
                )
            )
        except OSError:
            checks["backupSeparation"] = result(
                "inconclusive",
                "local backup repository separation cannot be verified",
                "The backup drive could not be checked",
                commands,
            )
    if config.get("vpnStatus"):
        checks["vpn"] = check_vpn(config["vpnStatus"])
    if config.get("privateTcpPorts"):
        listing = ["ss", "--numeric", "--listening", "--tcp", "--processes"]
        try:
            sockets = run_command(
                ["ss", "--numeric", "--listening", "--tcp"],
                check=True,
                capture_output=True,
                text=True,
                timeout=5,
            )
            exposed = set()
            for line in sockets.stdout.splitlines():
                fields = line.split()
                if len(fields) < 4 or ":" not in fields[3]:
                    continue
                address, raw_port = fields[3].rsplit(":", 1)
                if raw_port.isdigit() and int(raw_port) in config["privateTcpPorts"]:
                    try:
                        parsed = ipaddress.ip_address(address.strip("[]"))
                    except ValueError:
                        exposed.add(int(raw_port))
                        continue
                    if isinstance(parsed, ipaddress.IPv6Address) and parsed.ipv4_mapped:
                        parsed = parsed.ipv4_mapped
                    if not parsed.is_loopback:
                        exposed.add(int(raw_port))
            checks["listeners"] = (
                result(
                    "unsafe",
                    "private TCP ports listen on a non-loopback address: "
                    + ", ".join(map(str, sorted(exposed))),
                    "A private service may be open to other devices",
                    [[*listing, f"sport = :{port}"] for port in sorted(exposed)],
                )
                if exposed
                else result("healthy", "declared private TCP ports are loopback-only")
            )
        except OSError, subprocess.SubprocessError:
            checks["listeners"] = result(
                "inconclusive",
                "listener exposure could not be inspected",
                "Private services could not be checked",
                [listing],
            )
    # The marker outlives a reboot, so a current one proves the backup job works
    # even when it is not due to run again until tomorrow.
    known = (
        {config["backupUnit"]}
        if checks.get("backup", {}).get("status") == "healthy"
        else set()
    )
    checks["jobs"] = check_jobs(config["units"], known)
    states = {check["status"] for check in checks.values()}
    overall = next(
        (state for state in ("unsafe", "degraded", "inconclusive") if state in states),
        "healthy",
    )
    return {"status": overall, "checks": checks}


def status(config):
    # A job waiting for its first run after boot is expected, so it passes here.
    # Anything that could not be checked still fails: silence is not health.
    return {
        name: check["status"] == "healthy" or check.get("pending", False)
        for name, check in diagnose(config)["checks"].items()
    }


def describe_age(seconds):
    for size, unit in ((86400, "day"), (3600, "hour"), (60, "minute")):
        count = int(seconds // size)
        # Keep hours until two days have passed: "1 day ago" hides too much.
        if count >= (2 if unit == "day" else 1):
            return f"{count} {unit}{'' if count == 1 else 's'} ago"
    return "Just now"


def describe_backup(config):
    if not config["backup"]:
        return "Not configured"
    try:
        age = time() - Path(config["stamp"]).stat().st_mtime
    except FileNotFoundError:
        return "No successful backup yet"
    except OSError:
        return "Unknown"
    if age < 0:
        return "Unknown"
    return describe_age(age) + (" (overdue)" if age > config["maxAge"] else "")


def describe_storage(config, checks):
    check = checks.get("storage")
    if check is None:
        return "Not configured"
    if check["status"] == "unsafe":
        return "Drive missing"
    if not config.get("path"):
        return "Connected"
    try:
        return describe_free(free_bytes(config["path"]))
    except OSError:
        return "Unknown"


def describe_free(free):
    if free >= TERABYTE:
        return f"{free / TERABYTE:.1f} TB free"
    if free >= GIGABYTE:
        return f"{free // GIGABYTE} GB free"
    return "Less than 1 GB free"


def summarize(config):
    """Describe the homelab for a dashboard that household members read.

    Returns:
        Short sentences without unit names, paths or host details.

    """
    checks = diagnose(config)["checks"]
    waiting = [check for check in checks.values() if check.get("pending")]
    problems = [
        check
        for check in checks.values()
        if check["status"] != "healthy" and not check.get("pending")
    ]
    if any(check["status"] != "inconclusive" for check in problems):
        overall = "Needs attention"
    elif problems:
        overall = "Could not check everything"
    elif waiting:
        overall = "Starting up"
    else:
        overall = "All good"
    return {
        "status": overall,
        "backup": describe_backup(config),
        "storage": describe_storage(config, checks),
        "attention": "; ".join(check["summary"] for check in problems or waiting)
        or "Nothing",
    }


def check(config, json_output=False):
    report = diagnose(config)
    for item in report["checks"].values():
        # Most checks that cannot be read need more access than a login shell has.
        if (
            item["status"] == "inconclusive"
            and not item.get("pending")
            and os.geteuid() != 0
        ):
            item["next"] = ["sudo homelab-doctor", *item.get("next", [])]
    if json_output:
        print(json.dumps(report, sort_keys=True))
    else:
        print(f"homelab: {report['status']}")
        for name, item in sorted(report["checks"].items()):
            print(f"{name}: {item['status']}: {item['detail']}")
            for problem in item.get("problems", []):
                print(f"  problem: {problem}")
            for command in item.get("next", []):
                print(f"  next: {command}")
    return EXIT_STATUS[report["status"]]


class BoundedServer(HTTPServer):
    def get_request(self):
        connection, address = super().get_request()
        connection.settimeout(5)
        return connection, address

    def handle_error(self, request, client_address):
        # A visitor that does not wait for the answer is no problem of ours.
        if not isinstance(sys.exception(), ConnectionError | TimeoutError):
            super().handle_error(request, client_address)


def serve(config):
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/health":
                content = status(config)
                code = 200 if all(content.values()) else 503
            elif self.path == "/summary":
                # The text carries the problem. An error status would make a
                # dashboard card hide it.
                content = summarize(config)
                code = 200
            else:
                self.send_error(404)
                return
            body = json.dumps(content).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, format: str, *_args: object) -> None:
            pass

    BoundedServer(("127.0.0.1", config["port"]), Handler).serve_forever()


if __name__ == "__main__":
    if len(sys.argv) in {3, 4} and sys.argv[1] == "--check":
        configuration = json.loads(Path(sys.argv[2]).read_text(encoding="utf-8"))
        sys.exit(
            check(
                configuration,
                json_output=len(sys.argv) == 4 and sys.argv[3] == "--json",
            )
        )
    else:
        serve(json.loads(Path(sys.argv[1]).read_text(encoding="utf-8")))
