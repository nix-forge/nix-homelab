"""Install a private NZBGet credential fragment without replacing UI settings."""

import os
import re
import sys
import tempfile
from pathlib import Path


class CredentialError(ValueError):
    """Describes a problem without repeating the file's contents."""


try:
    source = Path(os.environ["CREDENTIALS_DIRECTORY"]) / "nzbget-credentials"
    target = Path(sys.argv[1])
    replacements = {}
    for number, line in enumerate(source.read_text().splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        key, separator, value = line.partition("=")
        if not separator or not re.fullmatch(
            r"(?:ControlUsername|ControlPassword|RestrictedUsername|RestrictedPassword|AddUsername|AddPassword|Server[1-9][0-9]*\.(?:Username|Password))",
            key,
        ):
            raise CredentialError(f"line {number} has a name that is not a credential")
        if key in replacements or not value or "\x00" in value:
            raise CredentialError(f"line {number} is empty or repeats a name")
        replacements[key] = value
    if not replacements.get("ControlPassword"):
        raise CredentialError("ControlPassword is missing")
    lines = target.read_text(encoding="utf-8").splitlines()
    retained = [line for line in lines if line.partition("=")[0] not in replacements]
    retained.extend(f"{key}={value}" for key, value in replacements.items())
    os.umask(0o077)
    descriptor, name = tempfile.mkstemp(prefix=".credentials-", dir=target.parent)
    temporary = Path(name)
    try:
        with os.fdopen(descriptor, "w") as handle:
            handle.write("\n".join(retained) + "\n")
        temporary.replace(target)
    finally:
        temporary.unlink(missing_ok=True)
except CredentialError as error:
    sys.exit(f"The NZBGet credentials file cannot be used: {error}")
except OSError, ValueError, KeyError, IndexError:
    sys.exit("Could not install NZBGet runtime credentials")
