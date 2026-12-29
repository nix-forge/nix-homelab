"""Create a stopped-writer recovery copy, preserving filesystem metadata."""

import contextlib
import errno
import fcntl
import grp
import json
import os
import pwd
import re
import shutil
import subprocess
import sys
from pathlib import Path

MARKER = "nix-homelab-recovery-v1"
# The requested work finished, but a unit it had stopped is not running again.
EXIT_UNRESTARTED = 4
UNIT_NAME = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_@.:\\-]*\.(path|service|socket|timer)")
# Starting any unit in these lists can start the writer as a dependency.
STARTED_BY = ("RequiredBy", "WantedBy", "BoundBy", "UpheldBy")
# Stopping the writer also stops every unit in these lists.
STOPPED_WITH = ("RequiredBy", "BoundBy", "ConsistsOf")
STOPPED = {"inactive", "failed"}


class RecoveryError(RuntimeError):
    """A failure whose message is safe to print in the system journal."""


def failure_kind(error):
    # Exception text can hold credentials or application file names. Its type,
    # errno name and exit status cannot.
    if isinstance(error, subprocess.CalledProcessError):
        return f"exit status {error.returncode}"
    if isinstance(error, OSError) and error.errno in errno.errorcode:
        return errno.errorcode[error.errno]
    return type(error).__name__


@contextlib.contextmanager
def phase(description):
    try:
        yield
    except RecoveryError:
        raise
    except Exception as error:  # ruff: ignore[blind-except] - never expose credential-bearing exception values
        raise RecoveryError(f"{description} failed ({failure_kind(error)})") from None


def warn(message):
    print(f"Recovery warning: {message}", file=sys.stderr)


def show(unit, *properties):
    output = subprocess.run(
        ["systemctl", "show", f"--property={','.join(properties)}", "--", unit],
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    return dict(line.split("=", 1) for line in output.splitlines() if "=" in line)


def related(units, properties):
    """Follow systemd's reverse dependency lists from units, excluding them.

    Returns:
        The names of every transitively related unit.

    """
    seen = set(units)
    pending = list(units)
    while pending:
        for names in show(pending.pop(), *properties).values():
            found = set(names.split()) - seen
            seen |= found
            pending.extend(found)
    return seen - set(units)


def triggers(writers):
    """Find timers, paths and sockets that could start a writer during the copy.

    Returns:
        The names of the triggering units outside the inventory.

    """
    found = set()
    for unit in writers:
        found |= set(show(unit, "TriggeredBy").get("TriggeredBy", "").split())
    for unit in related(writers, STARTED_BY):
        names = show(unit, "TriggeredBy").get("TriggeredBy", "").split()
        # A socket cannot be started again while its own service is running, and
        # these services are not all stopped for the copy.
        found |= {name for name in names if not name.endswith(".socket")}
    return found - set(writers)


def owner(inventory, unit):
    names = sorted(name for name, entry in inventory.items() if unit in entry["units"])
    if len(names) == 1:
        return f"{unit} of inventory entry {names[0]}"
    return f"{unit}, shared by {len(names)} inventory entries"


def validate_target(inventory, target):
    target = Path(target)
    if target.is_symlink():
        raise RecoveryError("staging destination must not be a symlink")
    resolved = target.resolve()
    parent = resolved.parent.stat()
    if parent.st_uid != os.geteuid() or parent.st_mode & 0o077:
        raise RecoveryError(
            "staging parent must be private and owned by the backup user"
        )
    # A private final directory is insufficient beneath a renameable ancestor.
    # Sticky ancestors owned by root or the backup user protect our child directories.
    for ancestor in resolved.parent.parents:
        metadata = ancestor.stat()
        trusted = metadata.st_uid in {0, os.geteuid()}
        protected = not (metadata.st_mode & 0o022)
        sticky_trusted = trusted and bool(metadata.st_mode & 0o1000)
        if not trusted or not (protected or sticky_trusted):
            raise RecoveryError(
                "staging ancestors must not be renameable by other users"
            )
    for name, entry in inventory.items():
        for original in entry["paths"]:
            source = Path(original).resolve()
            if (
                resolved == source
                or source in resolved.parents
                or resolved in source.parents
            ):
                raise RecoveryError(
                    f"state of inventory entry {name} overlaps the staging path"
                )
    return resolved


@contextlib.contextmanager
def exclusive(target, *, wait=True):
    """Keep backups and restores from stopping and starting the same units.

    Raises:
        RecoveryError: Another run holds the lock and wait is false.

    """
    lock = os.open(f"{target}.lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    try:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | (0 if wait else fcntl.LOCK_NB))
        except BlockingIOError:
            raise RecoveryError(
                "a backup or another restore is using the applications; "
                "try again when it has finished"
            ) from None
        yield
    finally:
        os.close(lock)


def cleanup(inventory, target):
    with phase("checking the staging location"):
        target = validate_target(inventory, target)
    # The journal carries its own ownership marker, so writers can return even
    # when the staging directory needs attention.
    unrestarted = resume(inventory, str(target) + ".writers")
    with phase("removing the previous staging copy"):
        if target.exists():
            marker = target / ".homelab-staging"
            if (
                marker.is_symlink()
                or not marker.is_file()
                or marker.read_text() != MARKER
            ):
                raise RecoveryError("refusing to remove unowned staging content")
            shutil.rmtree(target)
    return unrestarted


def read_journal(journal):
    with phase("reading the writer journal"):
        if journal.is_symlink():
            raise RecoveryError("writer journal must not be a symlink")
        if not journal.exists():
            return None
        record = json.loads(journal.read_text())
        if not isinstance(record, dict) or record.get("owner") != MARKER:
            raise RecoveryError("refusing to use an unowned writer journal")
        return record["units"] if isinstance(record.get("units"), list) else []


def write_journal(journal, units):
    # Publish atomically: a truncated journal would block every later backup.
    temporary = Path(f"{journal}.tmp")
    temporary.unlink(missing_ok=True)
    with temporary.open("x", encoding="utf-8") as output:
        temporary.chmod(0o600)
        json.dump({"owner": MARKER, "units": units}, output)
        output.flush()
        os.fsync(output.fileno())
    temporary.replace(journal)


def start(units):
    """Start each unit as its own job, so one failure cannot hold back others.

    Returns:
        The names of the units that did not start.

    """
    started = {}
    for unit in units:
        try:
            started[unit] = subprocess.Popen(
                ["systemctl", "start", "--", unit],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        except OSError:
            started[unit] = None
    return [
        unit
        for unit, process in started.items()
        if process is None or process.wait() != 0
    ]


def resume(inventory, journal):
    journal = Path(journal)
    recorded = read_journal(journal)
    if recorded is None:
        return []
    allowed = {unit for entry in inventory.values() for unit in entry["units"]}
    units = []
    failed = []
    for unit in recorded:
        if not isinstance(unit, str) or not UNIT_NAME.fullmatch(unit):
            warn("ignored a writer journal item that is not a valid unit name")
            continue
        if unit not in allowed:
            # Triggers and dependents are recorded too, and a configuration
            # change can remove a unit after an interrupted run recorded it.
            try:
                loaded = show(unit, "LoadState").get("LoadState") == "loaded"
            except OSError, subprocess.SubprocessError:
                failed.append(unit)
                continue
            if not loaded:
                warn(f"{unit} no longer exists and was not restarted")
                continue
        units.append(unit)
    # systemd refuses to start a socket whose service already runs. Timers and
    # paths go last so that they cannot race the services they trigger.
    for suffixes in ((".socket",), (".service",), (".timer", ".path")):
        failed += start([unit for unit in units if unit.endswith(suffixes)])
    # Always retire the journal: a unit that cannot start needs an operator, and
    # retrying it before every backup would only block those backups.
    journal.unlink()
    for unit in failed:
        warn(f"{unit} did not restart; run: systemctl status {unit}")
    return failed


def dump_databases(databases, target):
    for name, database in databases.items():
        destination = Path(target) / "databases" / f"{name}.dump"
        destination.parent.mkdir(mode=0o700, exist_ok=True)
        command = [
            "pg_dump",
            "--format=custom",
            "--host",
            database["host"],
            "--port",
            str(database["port"]),
            "--username",
            database["user"],
            "--dbname",
            database["database"],
        ]
        environment = os.environ.copy()
        environment["PGCONNECT_TIMEOUT"] = "20"
        environment["PGSSLMODE"] = "disable" if database["local"] else "verify-full"
        environment["PGSSLROOTCERT"] = database["caFile"]
        if database["local"]:
            command = ["runuser", "--user", "postgres", "--", *command]
        else:
            environment["PGPASSFILE"] = str(
                Path(os.environ["CREDENTIALS_DIRECTORY"]) / f"postgres-{name}"
            )
        with (
            phase(f"exporting database {name}"),
            destination.open("xb") as output,
        ):
            destination.chmod(0o600)
            subprocess.run(
                command,
                env=environment,
                stdout=output,
                stderr=subprocess.PIPE,
                check=True,
            )
    if databases:
        # Connection metadata is public configuration; secret paths/values are excluded.
        (Path(target) / "databases" / "manifest.json").write_text(
            json.dumps(databases, indent=2) + "\n"
        )


def stop_writers(inventory, journal):
    # Returns when each writer last left the inactive state, for confirm_quiet.
    writers = sorted({unit for entry in inventory.values() for unit in entry["units"]})
    with phase("reading writer unit states"):
        stopping = sorted(triggers(writers))
        # Targets are left alone: starting one again would also start units that
        # an operator stopped on purpose.
        dependents = {
            unit for unit in related(writers, STOPPED_WITH) if unit.endswith(".service")
        }
        running = []
        for unit in sorted({*writers, *stopping, *dependents}):
            fields = show(unit, "LoadState", "ActiveState", "Type")
            state = fields.get("ActiveState")
            if unit in writers:
                if fields.get("LoadState") != "loaded":
                    raise RecoveryError(
                        f"writer unit {owner(inventory, unit)}, does not exist"
                    )
                if state not in {"active", "activating", *STOPPED}:
                    raise RecoveryError(
                        f"writer unit {owner(inventory, unit)}, is {state}; retry later"
                    )
            if state == "activating" and fields.get("Type") == "oneshot":
                # An interrupted job is not a service to bring back. Its timer or
                # a unit that requires it runs it again.
                warn(f"{unit} was running a job, which is stopped and not restarted")
            elif state in {"active", "activating"}:
                running.append(unit)
        write_journal(journal, running)
    with phase("stopping writer units"):
        # Names of units that refuse to stop come from the state check below.
        for units in (stopping, writers):
            if units:
                subprocess.run(
                    ["systemctl", "stop", "--", *units],
                    check=False,
                    capture_output=True,
                )
        for unit in (*stopping, *writers):
            if show(unit, "ActiveState").get("ActiveState") not in STOPPED:
                raise RecoveryError(f"unit {unit} did not stop")
        return {
            unit: show(unit, "InactiveExitTimestampMonotonic").get(
                "InactiveExitTimestampMonotonic"
            )
            for unit in writers
        }


def confirm_quiet(inventory, baseline):
    # `systemctl mask --runtime` cannot keep writers stopped on NixOS. It links the
    # unit to /dev/null in /run/systemd/system, but systemd prefers the unit's real
    # file in /etc/systemd/system, which is a read-only store path. Known triggers
    # are stopped instead, and this check rejects the copy if anything else started
    # a writer. InactiveExitTimestampMonotonic changes on every start, including a
    # one-shot job that has finished again. It reads 0 if systemd has unloaded an
    # idle unit.
    with phase("checking that writers stayed stopped"):
        for unit, before in baseline.items():
            fields = show(unit, "ActiveState", "InactiveExitTimestampMonotonic")
            after = fields.get("InactiveExitTimestampMonotonic")
            if fields.get("ActiveState") not in STOPPED or after not in {before, "0"}:
                raise RecoveryError(
                    f"writer unit {owner(inventory, unit)}, started during the copy, "
                    f"so the copy was discarded; run: journalctl -u {unit} -b"
                )


def locate(original):
    # Resolves DynamicUser links into /var/lib/private. Returns None when nothing
    # has been created at this path yet.
    path = Path(original)
    for component in (*reversed(path.parents), path):
        try:
            component.lstat()
        except FileNotFoundError:
            return None
        # A dangling link is a fault, not a directory that is yet to be created.
        component.stat()
    source = path.resolve(strict=True)
    if not source.is_dir():
        raise NotADirectoryError(errno.ENOTDIR, "state source must be a directory")
    return source


def copy_state(inventory, target):
    manifest = {}
    for name, entry in inventory.items():
        manifest[name] = {"units": entry["units"], "paths": [], "absent": []}
        for index, original in enumerate(entry["paths"]):
            with phase(f"reading state directory {original} of inventory entry {name}"):
                source = locate(original)
            if source is None:
                warn(
                    f"inventory entry {name} has no state directory {original} yet; "
                    "it is recorded as absent and is not in this copy"
                )
                manifest[name]["absent"].append(original)
                continue
            destination = target / "services" / name / str(index)
            with phase(f"copying state of inventory entry {name}"):
                destination.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
                subprocess.run(
                    [
                        "cp",
                        "--archive",
                        "--reflink=auto",
                        "--",
                        str(source),
                        str(destination),
                    ],
                    check=True,
                    capture_output=True,
                )
            manifest[name]["paths"].append({
                "original": original,
                "resolved": str(source),
                "copy": str(destination.relative_to(target)),
            })
    with phase("writing the recovery manifest"):
        # Another machine can number the same accounts differently.
        identities = {
            "users": {entry.pw_name: entry.pw_uid for entry in pwd.getpwall()},
            "groups": {entry.gr_name: entry.gr_gid for entry in grp.getgrall()},
        }
        (target / "identities.json").write_text(json.dumps(identities) + "\n")
        (target / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        (target / "manifest.json").chmod(0o600)


def snapshot(inventory, target, databases=None):
    with phase("checking the staging location"):
        target = validate_target(inventory, target)
        if target.exists():
            raise RecoveryError("staging destination must be absent")
        journal = Path(str(target) + ".writers")
        if journal.exists() or journal.is_symlink():
            raise RecoveryError("recover previous writer journal before staging")
        target.mkdir(mode=0o700)
    try:
        try:
            (target / ".homelab-staging").write_text(MARKER)
            baseline = stop_writers(inventory, journal)
            for name, entry in inventory.items():
                if entry.get("prepareCommand"):
                    with phase(f"prepare command of inventory entry {name}"):
                        subprocess.run(
                            [entry["prepareCommand"]],
                            check=True,
                            stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL,
                        )
            dump_databases(databases or {}, target)
            copy_state(inventory, target)
            confirm_quiet(inventory, baseline)
        finally:
            unrestarted = resume(inventory, journal)
    except BaseException:
        # Report why staging failed even if the partial copy cannot be removed.
        try:
            shutil.rmtree(target)
        except OSError as error:
            warn(f"the partial copy was not fully removed ({failure_kind(error)})")
        raise
    return unrestarted


def main():
    try:
        with phase("reading the recovery configuration"):
            operation, inventory_file, target, *databases = sys.argv[1:]
            inventory = json.loads(Path(inventory_file).read_text(encoding="utf-8"))
            exports = (
                json.loads(Path(databases[0]).read_text(encoding="utf-8"))
                if databases
                else {}
            )
        with phase("checking the staging location"):
            target = validate_target(inventory, target)
        with exclusive(target):
            if operation == "stage":
                unrestarted = snapshot(inventory, target, exports)
                outcome = "Recovery copy is complete"
            elif operation == "cleanup":
                unrestarted = cleanup(inventory, target)
                outcome = "Recovery cleanup is complete"
            else:
                raise RecoveryError("unknown operation")
    except RecoveryError as error:
        print(f"Recovery staging failed: {error}", file=sys.stderr)
        return 1
    except Exception as error:  # ruff: ignore[blind-except] - never expose credential-bearing exception values
        # API credentials may be embedded in application filenames: never print
        # subprocess output or exception values in the system journal.
        print(f"Recovery staging failed ({failure_kind(error)})", file=sys.stderr)
        return 1
    if unrestarted:
        print(
            f"{outcome}, but these units did not restart: {', '.join(unrestarted)}",
            file=sys.stderr,
        )
        return EXIT_UNRESTARTED
    return 0


if __name__ == "__main__":
    sys.exit(main())
