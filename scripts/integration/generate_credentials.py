"""Create missing credential files and derived login fragments."""

import base64
import binascii
import hashlib
import hmac
import json
import os
import re
import secrets
import string
import subprocess
import sys
import tempfile
from pathlib import Path

ALPHANUMERIC = string.ascii_letters + string.digits
API_KEY_BYTES = 16
PASSWORD_LENGTH = 24
SECRET_LENGTH = 64
AUTHELIA_ITERATIONS = 310_000
QBITTORRENT_KEY_LENGTH = 28
# qBittorrent stores PBKDF2-HMAC-SHA512 with these fixed parameters.
PBKDF2_ITERATIONS = 100_000
PBKDF2_SALT_BYTES = 16
CRYPT_SALT_LENGTH = 16
EXPECTED_ARGUMENTS = 2


def token(length: int) -> str:
    return "".join(secrets.choice(ALPHANUMERIC) for _ in range(length))


def replace(target: Path, content: str) -> None:
    descriptor, name = tempfile.mkstemp(prefix=".new-", dir=target.parent)
    temporary = Path(name)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as output:
            output.write(content)
            output.flush()
            os.fsync(output.fileno())
        temporary.replace(target)
    finally:
        temporary.unlink(missing_ok=True)


def source(files: dict[str, str], field: str) -> str:
    value = Path(files[field]).read_text(encoding="utf-8").rstrip("\r\n")
    if not value or not value.isprintable():
        raise ValueError(f"the {field} file is empty or not a single line")
    return value


def password_hash(password: str, salt: bytes) -> str:
    digest = hashlib.pbkdf2_hmac("sha512", password.encode(), salt, PBKDF2_ITERATIONS)
    return f"{base64.b64encode(salt).decode()}:{base64.b64encode(digest).decode()}"


def qbittorrent_login(target: Path, files: dict[str, str]) -> str:
    username = source(files, "username")
    password = source(files, "password")
    # Keep the salt while the password is unchanged, so the file stays stable.
    salt = secrets.token_bytes(PBKDF2_SALT_BYTES)
    if target.exists():
        found = re.search(
            r"@ByteArray\(([A-Za-z0-9+/=]+):([A-Za-z0-9+/=]+)\)",
            target.read_text(encoding="utf-8"),
        )
        if found:
            try:
                previous = base64.b64decode(found[1], validate=True)
            except binascii.Error:
                previous = b""
            current = f"{found[1]}:{found[2]}"
            if previous and hmac.compare_digest(
                password_hash(password, previous), current
            ):
                salt = previous
    return (
        "[Preferences]\n"
        f"WebUI\\Username={username}\n"
        f'WebUI\\Password_PBKDF2="@ByteArray({password_hash(password, salt)})"\n'
    )


def configobj_value(files: dict[str, str], field: str) -> str:
    """Quote a value for ConfigObj, which knows no escape sequences.

    Returns:
        The quoted value.

    Raises:
        ValueError: ConfigObj cannot represent the value.

    """
    value = source(files, field)
    if "%(" in value or ('"' in value and "'" in value):
        raise ValueError(
            f"SABnzbd cannot store this {field}: avoid %( and mixed quotes"
        )
    quote = "'" if '"' in value else '"'
    return f"{quote}{value}{quote}"


def sabnzbd_login(files: dict[str, str]) -> str:
    key = configobj_value(files, "api-key")
    return (
        "[misc]\n"
        f"username = {configobj_value(files, 'username')}\n"
        f"password = {configobj_value(files, 'password')}\n"
        f"api_key = {key}\n"
        f"nzb_key = {key}\n"
    )


def environment(files: dict[str, str]) -> str:
    lines = []
    for variable in sorted(files):
        value = source(files, variable)
        if "'" in value:
            raise ValueError(f"the {variable} file contains a single quote")
        lines.append(f"{variable}='{value}'\n")
    return "".join(lines)


def adapted_base64(value: bytes) -> str:
    return base64.b64encode(value).decode().rstrip("=").replace("+", ".")


def authelia_users(target: Path, entry: dict) -> str:
    try:
        previous = json.loads(target.read_text(encoding="utf-8"))["users"]
    except FileNotFoundError, ValueError, KeyError, TypeError:
        previous = {}
    users = {}
    for name in sorted(entry["from"]):
        password = source(entry["from"], name)
        # Keep the salt while the password is unchanged, so the file stays stable.
        known = str(previous.get(name, {}).get("password", ""))
        found = re.fullmatch(
            r"\$pbkdf2-sha512\$\d+\$([A-Za-z0-9./]+)\$[A-Za-z0-9./]+", known
        )
        salts = [secrets.token_bytes(PBKDF2_SALT_BYTES)]
        if found:
            encoded = found[1].replace(".", "+")
            salts.insert(0, base64.b64decode(encoded + "=" * (-len(encoded) % 4)))
        for salt in salts:
            digest = hashlib.pbkdf2_hmac(
                "sha512", password.encode(), salt, AUTHELIA_ITERATIONS
            )
            verifier = (
                f"$pbkdf2-sha512${AUTHELIA_ITERATIONS}"
                f"${adapted_base64(salt)}${adapted_base64(digest)}"
            )
            if hmac.compare_digest(verifier, known):
                break
        users[name] = {**entry["settings"][name], "password": verifier}
    # JSON is valid YAML, which is the format Authelia reads.
    return json.dumps({"users": users}, indent=2) + "\n"


def htpasswd(target: Path, files: dict[str, str]) -> str:
    known = {}
    if target.exists():
        known = dict(
            line.split(":", 1)
            for line in target.read_text(encoding="utf-8").splitlines()
            if ":" in line
        )
    lines = []
    for name in sorted(files):
        password = source(files, name)
        previous = known.get(name, "")
        # Keep the salt while the password is unchanged, so the file stays stable.
        salts = [token(CRYPT_SALT_LENGTH)]
        if found := re.match(r"\$6\$([A-Za-z0-9./]+)\$", previous):
            salts.insert(0, found[1])
        for salt in salts:
            verifier = subprocess.run(
                [os.environ["OPENSSL"], "passwd", "-6", "-stdin", "-salt", salt],
                input=password,
                check=True,
                capture_output=True,
                text=True,
            ).stdout.strip()
            if hmac.compare_digest(verifier, previous):
                break
        lines.append(f"{name}:{verifier}\n")
    return "".join(lines)


def derive(target: Path, entry: dict) -> str:
    files = entry["from"]
    match entry["kind"]:
        case "qbittorrent-login":
            return qbittorrent_login(target, files)
        case "sabnzbd-login":
            return sabnzbd_login(files)
        case "environment":
            return environment(files)
        case "authelia-users":
            return authelia_users(target, entry)
        case "htpasswd":
            return htpasswd(target, files)
        case kind:
            raise ValueError(f"unknown derived format {kind}")


def generate(kind: str) -> str:
    match kind:
        case "api-key":
            return secrets.token_hex(API_KEY_BYTES)
        case "qbittorrent-api-key":
            return f"qbt_{token(QBITTORRENT_KEY_LENGTH)}"
        case "secret":
            return token(SECRET_LENGTH)
        case "password":
            return token(PASSWORD_LENGTH)
        case _:
            raise ValueError(f"unknown format {kind}")


def create(target: Path, entry: dict) -> None:
    if entry["from"]:
        content = derive(target, entry)
    elif entry["kind"] == "text":
        content = entry["text"] + "\n"
    elif target.exists() and target.stat().st_size:
        return
    else:
        content = generate(entry["kind"]) + "\n"
    if not target.exists() or target.read_text(encoding="utf-8") != content:
        replace(target, content)


def main() -> int:
    if len(sys.argv) != EXPECTED_ARGUMENTS:
        return 2
    specification = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    os.umask(0o077)
    directory = Path(specification["directory"])
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    directory.chmod(0o700)
    files = specification["files"]
    failed = False
    for name in sorted(files):
        try:
            create(directory / name, files[name])
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            reason = error.strerror if isinstance(error, OSError) else str(error)
            sys.stderr.write(f"Could not create credential {name}: {reason}\n")
            failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
