"""Show the administrator where to sign in, and with which account."""

import json
import os
import sys
from pathlib import Path

EXPECTED_ARGUMENTS = (2, 3)


def read(path: str) -> str:
    try:
        return Path(path).read_text(encoding="utf-8").rstrip("\r\n")
    except FileNotFoundError:
        return "(not created yet)"


def main() -> int:
    if len(sys.argv) not in EXPECTED_ARGUMENTS or sys.argv[-1] in {"-h", "--help"}:
        sys.stderr.write(
            "Usage: homelab-credentials [APPLICATION]\n"
            "Shows the address, user name and password of each application.\n"
        )
        return 2
    if os.geteuid() != 0:
        sys.stderr.write("Run this with sudo: credentials are readable only by root.\n")
        return 1
    accounts = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    if len(sys.argv) == max(EXPECTED_ARGUMENTS):
        wanted = sys.argv[2].casefold()
        matches = [
            item
            for item in accounts
            if wanted in item["title"].casefold()
            or wanted == (item["username"] or "").casefold()
        ]
        if not matches:
            titles = ", ".join(item["title"] for item in accounts)
            sys.stderr.write(f"No application matches {sys.argv[2]}. Known: {titles}\n")
            return 1
        accounts = matches
    for account in accounts:
        user = account["username"]
        if account["usernameFile"]:
            user = read(account["usernameFile"])
        sys.stdout.write(f"{account['title']}\n")
        if account["url"]:
            sys.stdout.write(f"  address   {account['url']}\n")
        if user:
            sys.stdout.write(f"  user      {user}\n")
        sys.stdout.write(f"  password  {read(account['passwordFile'])}\n\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
