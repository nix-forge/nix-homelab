"""Bring applications back from a recovery copy, keeping what they had before."""

import argparse
import contextlib
import grp
import json
import os
import pwd
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
from datetime import UTC, datetime
from pathlib import Path

import recovery
import restore_postgres
from recovery import EXIT_UNRESTARTED, MARKER, RecoveryError, phase, warn

PRIVATE_STATE = Path("/var/lib/private")
# Integration jobs remember here which passwords they have already set.
INTEGRATION_STATE = "homelab-integrate-{name}"


class Interrupted(BaseException):
    """The operator or the system asked the restore to stop."""


SIGNALS = (signal.SIGHUP, signal.SIGINT, signal.SIGTERM)


def finish_undisturbed():
    for number in SIGNALS:
        signal.signal(number, signal.SIG_IGN)


def interrupt(number, _frame):
    finish_undisturbed()
    if number == signal.SIGHUP:
        # The terminal is gone, and writing to it would stop the undoing.
        null = os.open(os.devnull, os.O_WRONLY)
        os.dup2(null, 1)
        os.dup2(null, 2)
    raise Interrupted


def private_directory(path):
    """Accept only a directory that no other user can fill or replace.

    Returns:
        The resolved directory.

    Raises:
        RecoveryError: Another user could change the directory.

    """
    path = Path(path)
    if path.is_symlink() or not path.is_dir():
        raise RecoveryError(f"{path} is not a directory")
    metadata = path.stat()
    if metadata.st_uid != os.geteuid() or metadata.st_mode & 0o022:
        raise RecoveryError(f"{path} must belong to root and be writable only by root")
    return path.resolve()


def restic(config, *arguments):
    """Run the backup job's own command, which knows the repository.

    Returns:
        What the command printed.

    Raises:
        RecoveryError: The command is missing or failed.

    """
    command = f"restic-{config['job']}"
    # Restic explains repository and password problems better than we can.
    try:
        return subprocess.run(
            [command, *arguments], check=True, stdout=subprocess.PIPE, text=True
        ).stdout
    except FileNotFoundError:
        raise RecoveryError(
            f"the command {command} is missing; extract the backup yourself and "
            "pass its location with --from"
        ) from None
    except subprocess.CalledProcessError:
        raise RecoveryError("Restic could not read the backup") from None


def choose_snapshot(config, wanted, host):
    """Find one backup, because machines can share a repository.

    Returns:
        The full snapshot ID.

    Raises:
        RecoveryError: No backup matches.

    """
    listing = json.loads(
        restic(config, "snapshots", "--json", "--path", config["staging"])
    )
    if wanted == "latest":
        found = [item for item in listing if item["hostname"] == host]
        if not found:
            others = ", ".join(sorted({item["hostname"] for item in listing}))
            raise RecoveryError(
                f"there is no backup of {host} in the repository"
                + (f"; choose another machine with --host: {others}" if others else "")
            )
        chosen = max(found, key=lambda item: datetime.fromisoformat(item["time"]))
    else:
        found = [item for item in listing if item["id"].startswith(wanted)]
        if len(found) != 1:
            raise RecoveryError(f"no single recovery backup has the ID {wanted}")
        chosen = found[0]
    taken = datetime.fromisoformat(chosen["time"]).astimezone()
    print(
        f"Backup {chosen['id'][:8]} of {chosen['hostname']}, {taken:%Y-%m-%d %H:%M %Z}"
    )
    return chosen["id"]


def fetch(config, names, snapshot, target):
    """Extract only what the restore needs from the backup repository."""
    wanted = ["/.homelab-staging", "/manifest.json", "/identities.json"]
    for name in names:
        wanted.append(f"/services/{name}")
        wanted += [f"/databases/{item}.dump" for item in databases_of(config, name)]
    restic(
        config,
        "restore",
        f"{snapshot}:{config['staging']}",
        "--target",
        str(target),
        *(argument for path in wanted for argument in ("--include", path)),
    )


def databases_of(config, name):
    # A database belongs to the application with the longest matching name, so
    # that sonarr-anime-main is not mistaken for part of sonarr.
    def belongs(database, application):
        return database == application or database.startswith(f"{application}-")

    return [
        database
        for database in config["databases"]
        if max(
            (item for item in config["inventory"] if belongs(database, item)),
            key=len,
            default=None,
        )
        == name
    ]


def destination(original, recorded):
    """Find where the state lives on this host.

    Returns:
        The real directory, which may not exist yet.

    Raises:
        RecoveryError: The location cannot be replaced safely.
        FileNotFoundError: The location is a link that leads nowhere.

    """
    original = Path(original)
    try:
        current = recovery.locate(original)
    except FileNotFoundError:
        # systemd's link outlived the state it points to.
        target = original.parent / original.readlink()
        if target.parent != PRIVATE_STATE:
            raise
        return target
    if current is None:
        # systemd keeps the state of dynamic users apart and links to it.
        private = PRIVATE_STATE / original.name
        current = private if recorded == str(private) else original
        if not current.parent.is_dir():
            raise RecoveryError(
                f"{current.parent} does not exist; start the application once first"
            )
    for mount in mounts():
        # Renaming the directory would carry a mounted disk along with it.
        if mount == current or current in mount.parents:
            raise RecoveryError(
                f"a file system is mounted at {mount}; restore {original} by hand"
            )
    return current


def mounts():
    with Path("/proc/self/mountinfo").open(encoding="utf-8") as table:
        return [
            Path(
                re.sub(
                    r"\\([0-7]{3})", lambda code: chr(int(code[1], 8)), line.split()[4]
                )
            )
            for line in table
        ]


def changed_identities(source):
    """Match numeric owners in the copy to the same names on this host.

    Returns:
        New user and group numbers by old number.

    """
    recorded = source / "identities.json"
    if not recorded.is_file():
        warn("this copy names no owners; check them if this is another machine")
        return {}, {}
    names = json.loads(recorded.read_text(encoding="utf-8"))
    users, groups = {}, {}
    for name, number in names["users"].items():
        with contextlib.suppress(KeyError):
            users[number] = pwd.getpwnam(name).pw_uid
    for name, number in names["groups"].items():
        with contextlib.suppress(KeyError):
            groups[number] = grp.getgrnam(name).gr_gid
    return (
        {old: new for old, new in users.items() if old != new},
        {old: new for old, new in groups.items() if old != new},
    )


def adopt(tree, users, groups):
    if not users and not groups:
        return
    paths = [tree]
    for directory, directories, files in os.walk(tree):
        paths += [Path(directory) / name for name in (*directories, *files)]
    converted = set()
    for path in paths:
        metadata = path.lstat()
        # Another name of a file that already has its new owner.
        if (metadata.st_dev, metadata.st_ino) in converted:
            continue
        converted.add((metadata.st_dev, metadata.st_ino))
        user = users.get(metadata.st_uid, metadata.st_uid)
        group = groups.get(metadata.st_gid, metadata.st_gid)
        if (user, group) != (metadata.st_uid, metadata.st_gid):
            os.chown(path, user, group, follow_symlinks=False)
            if not path.is_symlink():
                # Changing the owner clears set-user and set-group bits.
                path.chmod(metadata.st_mode & 0o7777)


def plan(config, source, names):
    marker = source / ".homelab-staging"
    if marker.is_symlink() or not marker.is_file() or marker.read_text() != MARKER:
        raise RecoveryError(f"{source} is not a homelab recovery copy")
    manifest = json.loads((source / "manifest.json").read_text(encoding="utf-8"))
    steps = []
    for name in names:
        if name not in manifest:
            raise RecoveryError(f"this copy does not contain {name}")
        declared = config["inventory"][name]["paths"]
        for item in manifest[name]["paths"]:
            # Only directories this host declares are ever replaced.
            if item["original"] not in declared:
                raise RecoveryError(
                    f"{name} kept its state in {item['original']} when the copy was "
                    "made, and this host uses another directory; restore it by hand"
                )
            index = Path(item["copy"]).name
            copy = source / "services" / name / index
            if not index.isdigit() or copy.is_symlink() or not copy.is_dir():
                raise RecoveryError(f"the copy of {item['original']} is incomplete")
            steps.append((copy, destination(item["original"], item["resolved"])))
        for original in manifest[name]["absent"]:
            warn(f"{original} did not exist when this copy was made and is kept")
    # A directory inside another one comes back with it.
    outer = {current for _, current in steps}
    steps = [step for step in steps if not outer & set(step[1].parents)]
    dumps = []
    for name in names:
        for database in databases_of(config, name):
            if not config["databases"][database]["local"]:
                raise RecoveryError(
                    f"database {database} is on another server; stop {name}, then "
                    "use homelab-restore-postgresql and restore its directories by hand"
                )
            dump = source / "databases" / f"{database}.dump"
            if dump.is_symlink() or not dump.is_file():
                raise RecoveryError(f"this copy has no export of database {database}")
            with phase(f"reading the export of database {database}"):
                archived = restore_postgres.archived_name(dump)
            if archived != config["databases"][database]["database"]:
                raise RecoveryError(
                    f"the export of database {database} was made from a database "
                    f"called {archived}; restore it by hand"
                )
            dumps.append((database, dump))
    return steps, dumps


def replace(config, steps, dumps, stamp):
    """Swap the prepared state in, or put everything back.

    Returns:
        The directories and the databases that hold the previous state.

    """
    directories = []
    databases = []
    try:
        # Each step is recorded before it is taken, because an interruption can
        # arrive between the two.
        for prepared, current in steps:
            previous = current.with_name(f"{current.name}.before-restore-{stamp}")
            existed = current.exists()
            directories.append((current, previous, existed))
            if existed:
                current.rename(previous)
            prepared.rename(current)
        for name, dump in dumps:
            database = config["databases"][name]
            with phase(f"restoring database {name}"):
                previous = restore_postgres.previous_name(database, stamp)
                existed = restore_postgres.exists(database, database["database"])
                databases.append((name, previous, existed))
                if existed:
                    restore_postgres.set_aside(database, previous)
                restore_postgres.recreate(database, dump)
        finish_undisturbed()
    except BaseException:
        finish_undisturbed()
        put_back(config, directories, databases)
        raise
    return (
        [previous for _, previous, existed in directories if existed],
        [previous for _, previous, existed in databases if existed],
    )


def put_back(config, directories, databases):
    """Undo replace, however far it got.

    Raises:
        RecoveryError: Something still needs the operator.

    """
    stuck = []
    for name, previous, existed in reversed(databases):
        try:
            restore_postgres.put_back(
                config["databases"][name], previous, existed=existed
            )
        except OSError, subprocess.SubprocessError:
            stuck.append(f"database {name} (its previous content is in {previous})")
    for current, previous, existed in reversed(directories):
        try:
            renamed = previous.exists()
            if (renamed or not existed) and current.exists():
                shutil.rmtree(current)
            if renamed:
                previous.rename(current)
        except OSError:
            stuck.append(f"{current} (its previous content is in {previous})")
    if stuck:
        raise RecoveryError(
            "the restore was undone, except for these, which you must put back: "
            + ", ".join(stuck)
        )


def forget_passwords(names):
    """Make integration jobs set every password again.

    The restored application may still have an older one.
    """
    for name in names:
        state = PRIVATE_STATE / INTEGRATION_STATE.format(name=name)
        for record in state.glob("*password-state.json"):
            record.unlink(missing_ok=True)


def report(kept, names, inventory, unrestarted):
    directories, databases = kept
    print("Restored.")
    if directories or databases:
        print("Delete the previous state once the applications work as expected:")
    for path in directories:
        print(f"  directory {path}")
    for name in databases:
        print(f"  database {name} (sudo runuser -u postgres -- dropdb {name})")
    for unit in sorted({unit for name in names for unit in inventory[name]["units"]}):
        fields = recovery.show(unit, "ActiveState", "Type")
        if (
            unit.endswith(".service")
            and unit not in unrestarted
            and fields.get("Type") != "oneshot"
            and fields.get("ActiveState") in recovery.STOPPED
        ):
            print(f"{unit} was not running before. Start it: systemctl start {unit}")
    if "credentials" in names:
        print("Restart the computer, so that every service reads the same credentials.")


def restore(config, source, names, confirmed):
    with phase("reading the recovery copy"):
        steps, dumps = plan(config, source, names)
    print("This replaces:")
    for _, current in steps:
        print(f"  {current}")
    for name, _ in dumps:
        print(f"  database {name}")
    journal = Path(config["staging"]).parent / "restore.writers"
    if journal.exists():
        warn(
            "another restore is running or was cut off. If none is running, look "
            "for names with before-restore beside the state directories and in "
            "PostgreSQL. The applications it stopped start again with --replace"
        )
    if not confirmed:
        print("Nothing was changed. Add --replace to do it.")
        return []
    stamp = datetime.now(UTC).strftime("%Y%m%dT%H%M%SZ")
    inventory = {name: config["inventory"][name] for name in names}
    # An interrupted restore left these stopped.
    recovery.resume(config["inventory"], journal)
    prepared = []
    unrestarted = []
    try:
        users, groups = changed_identities(source)
        # Copy first, so that applications stop only for the exchange.
        for copy, current in steps:
            temporary = current.with_name(f".{current.name}.restoring-{stamp}")
            prepared.append((temporary, current))
            with phase(f"copying the saved state for {current}"):
                subprocess.run(
                    [
                        "cp",
                        "--archive",
                        "--reflink=auto",
                        "--",
                        str(copy),
                        str(temporary),
                    ],
                    check=True,
                    capture_output=True,
                )
                adopt(temporary, users, groups)
        try:
            recovery.stop_writers(inventory, journal)
            with phase("exchanging the state"):
                kept = replace(config, prepared, dumps, stamp)
                forget_passwords(names)
        finally:
            finish_undisturbed()
            unrestarted = recovery.resume(inventory, journal)
    finally:
        for temporary, _ in prepared:
            if temporary.exists():
                shutil.rmtree(temporary)
    report(kept, names, config["inventory"], unrestarted)
    return unrestarted


def main():
    config = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    parser = argparse.ArgumentParser(
        prog="homelab-restore",
        description="Bring applications back from a backup. Without --replace it "
        "only shows what would change.",
        epilog="Applications: " + ", ".join(sorted(config["inventory"])),
    )
    parser.add_argument("application", nargs="+", choices=sorted(config["inventory"]))
    source = parser.add_mutually_exclusive_group()
    source.add_argument(
        "--snapshot", default="latest", help="Restic snapshot (default: latest)"
    )
    source.add_argument(
        "--from", dest="directory", help="recovery copy that is already extracted"
    )
    parser.add_argument(
        "--host",
        default=socket.gethostname(),
        help="machine whose latest backup to use (default: this one)",
    )
    parser.add_argument("--replace", action="store_true", help="replace current state")
    args = parser.parse_args(sys.argv[2:])
    if not args.snapshot.isalnum():
        parser.error("--snapshot takes a snapshot ID or latest")
    if args.directory is not None and not args.directory:
        parser.error("--from needs a directory")
    if os.geteuid() != 0:
        print("Run this with sudo.", file=sys.stderr)
        return 1
    names = list(dict.fromkeys(args.application))
    for number in SIGNALS:
        signal.signal(number, interrupt)
    try:
        with contextlib.ExitStack() as cleanup:
            if args.directory:
                directory = private_directory(args.directory)
            else:
                parent = private_directory(Path(config["staging"]).parent)
                directory = Path(
                    cleanup.enter_context(
                        tempfile.TemporaryDirectory(prefix="restore-", dir=parent)
                    )
                )
                chosen = choose_snapshot(config, args.snapshot, args.host)
                fetch(config, names, chosen, directory)
            if args.replace:
                cleanup.enter_context(recovery.exclusive(config["staging"], wait=False))
            unrestarted = restore(config, directory, names, args.replace)
    except Interrupted:
        print("Interrupted. Everything is as it was before.", file=sys.stderr)
        return 1
    except RecoveryError as error:
        print(f"Restore failed: {error}", file=sys.stderr)
        return 1
    except Exception as error:  # ruff: ignore[blind-except] - never expose credential-bearing exception values
        print(f"Restore failed ({recovery.failure_kind(error)})", file=sys.stderr)
        return 1
    if unrestarted:
        print(f"These did not restart: {', '.join(unrestarted)}", file=sys.stderr)
        return EXIT_UNRESTARTED
    return 0


if __name__ == "__main__":
    sys.exit(main())
