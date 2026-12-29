"""Merge Bazarr's runtime API key into its private YAML before application start."""

import os
import re
import secrets
import sys
import tempfile
from pathlib import Path

import yaml

step = "read the API key credential"
try:
    key = (
        (Path(os.environ["CREDENTIALS_DIRECTORY"]) / "homelab-api-key")
        .read_text()
        .strip()
    )
    if not re.fullmatch(r"[A-Za-z0-9]{32}", key):
        sys.exit("Bazarr API key must contain exactly 32 alphanumeric characters")
    step = "read the existing Bazarr configuration"
    target = Path(sys.argv[1]) / "config" / "config.yaml"
    os.umask(0o077)
    target.parent.mkdir(parents=True, exist_ok=True)
    existing = yaml.safe_load(target.read_text()) if target.exists() else {}
    existing = existing or {}
    step = "merge the API key into the existing Bazarr configuration"
    auth = existing.setdefault("auth", {})
    auth["apikey"] = key
    if "--require-login" in sys.argv[2:] and not auth.get("type"):
        # Bazarr would start open to everyone. Nobody knows this password, so
        # it only admits people once the login job has set the real one.
        auth.update(
            type="form", username="not-set-up-yet", password=secrets.token_hex(32)
        )
    existing.setdefault("general", {}).setdefault("ip", "127.0.0.1")
    step = "replace the Bazarr configuration"
    descriptor, name = tempfile.mkstemp(prefix=".homelab-key-", dir=target.parent)
    temporary = Path(name)
    try:
        with os.fdopen(descriptor, "w") as handle:
            handle.write(yaml.safe_dump(existing))
        temporary.replace(target)
    finally:
        temporary.unlink(missing_ok=True)
except (OSError, ValueError, TypeError, AttributeError, yaml.YAMLError) as error:
    # Name the step and error type only: YAML errors quote the configuration.
    reason = (error.strerror if isinstance(error, OSError) else None) or type(
        error
    ).__name__
    sys.exit(f"Could not install runtime Bazarr API key: failed to {step} ({reason})")
