"""Attended logical PostgreSQL restore into an existing host-owned database."""

import json
import os
import re
import subprocess
import sys
from pathlib import Path


def restore(inventory, database, archive):
    for unit in sorted({
        unit for entry in inventory.values() for unit in entry["units"]
    }):
        loaded = subprocess.run(
            ["systemctl", "show", "--property=LoadState", "--value", unit],
            check=True,
            capture_output=True,
        ).stdout.strip()
        if loaded != b"loaded":
            raise RuntimeError("every inventory writer must exist before restoring")
        state = subprocess.run(
            ["systemctl", "show", "--property=ActiveState", "--value", unit],
            check=True,
            capture_output=True,
        ).stdout.strip()
        if state not in {b"inactive", b"failed"}:
            raise RuntimeError("stop all inventory writers and timers before restoring")
    load(database, archive)


def load(database, archive):
    command = [
        "pg_restore",
        "--clean",
        "--if-exists",
        "--single-transaction",
        "--exit-on-error",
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
        environment["PGPASSFILE"] = database["passwordFile"]
    # Open as the operator so postgres need not read the private restore directory.
    with Path(archive).open("rb") as source:
        subprocess.run(
            command,
            stdin=source,
            capture_output=True,
            env=environment,
            check=True,
        )


# How PostgreSQL lists the sessions that belong to a restore.
SESSION = "homelab-restore"


def as_postgres(command, **options):
    # Unlike runuser, setpriv becomes the command, so that stopping the restore
    # also stops the command.
    return subprocess.run(
        [
            "setpriv",
            "--reuid=postgres",
            "--regid=postgres",
            "--init-groups",
            "--",
            *command,
        ],
        check=True,
        capture_output=True,
        env={**os.environ, "PGAPPNAME": SESSION, "PGCONNECT_TIMEOUT": "20"},
        **options,
    )


def query(database, statements):
    # Names come from Nix options that allow only letters, digits, _ and -.
    return as_postgres(
        [
            "psql",
            "--no-psqlrc",
            "--quiet",
            "--tuples-only",
            "--no-align",
            "--set=ON_ERROR_STOP=1",
            f"--host={database['host']}",
            f"--port={database['port']}",
            f"--username={database['user']}",
            "--dbname=postgres",
        ],
        input=statements,
        text=True,
    ).stdout.strip()


def archived_name(archive):
    """Read which database an archive recreates.

    Returns:
        The database name, or None if the archive does not say.

    """
    listing = subprocess.run(
        ["pg_restore", "--list", str(archive)],
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    found = re.search(r"^;\s+dbname: (.*)$", listing, re.MULTILINE)
    return found[1] if found else None


def exists(database, name):
    return bool(query(database, f"SELECT 1 FROM pg_database WHERE datname = '{name}';"))


def previous_name(database, stamp):
    # PostgreSQL silently shortens names after 63 bytes.
    return f"{database['database'][:31]}_before_restore_{stamp}"


def set_aside(database, previous):
    """Rename a local database, which keeps it whole and makes room for another."""
    name = database["database"]
    query(
        database,
        "SELECT pg_terminate_backend(pid) FROM pg_stat_activity "
        f"WHERE datname = '{name}';\n"
        f'ALTER DATABASE "{name}" RENAME TO "{previous}";\n',
    )


def recreate(database, archive):
    """Create a local database from an archive, with its owner and settings.

    Restoring into the existing database would keep every table that is newer
    than the archive.
    """
    with Path(archive).open("rb") as source:
        as_postgres(
            [
                "pg_restore",
                "--create",
                "--exit-on-error",
                f"--host={database['host']}",
                f"--port={database['port']}",
                f"--username={database['user']}",
                "--dbname=postgres",
            ],
            stdin=source,
        )


def put_back(database, previous, *, existed):
    """Undo set_aside and recreate, however far they got."""
    name = database["database"]
    # The server finishes a statement even after its client has gone.
    query(
        database,
        "SELECT pg_terminate_backend(pid, 30000) FROM pg_stat_activity "
        f"WHERE application_name = '{SESSION}' AND pid <> pg_backend_pid();",
    )
    renamed = exists(database, previous)
    if renamed or not existed:
        query(database, f'DROP DATABASE IF EXISTS "{name}" WITH (FORCE);')
    if renamed:
        query(database, f'ALTER DATABASE "{previous}" RENAME TO "{name}";')


def main():
    try:
        if len(sys.argv) != 6 or sys.argv[5] != "--replace":
            raise RuntimeError("expected database archive --replace")
        inventory = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
        database = json.loads(Path(sys.argv[2]).read_text(encoding="utf-8"))[
            sys.argv[3]
        ]
        restore(inventory, database, sys.argv[4])
    except Exception:  # ruff: ignore[blind-except] - errors may contain application data or credentials
        print(
            "Database restore failed. Supply NAME ARCHIVE --replace and stop inventory writers first; inspect host database connectivity locally.",
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
