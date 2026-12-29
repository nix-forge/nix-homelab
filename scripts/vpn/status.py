"""Show whether the VPN is connected and which applications use it."""

import argparse
import functools
import ipaddress
import json
import os
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlsplit


def run(*command, check=True):
    return subprocess.run(
        command,
        check=check,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=30,
    )


def inside(config, *command):
    """Run a command with the network, resolvers and sandbox of the applications.

    Returns:
        What the command printed.

    """
    return run(config["run"], config["namespace"], *command).stdout.strip()


@functools.cache
def inspect(doctor, namespace):
    """Compare the live namespace with its configuration.

    Returns:
        The report of wyrmhole-doctor.

    Raises:
        OSError: The doctor could not run.

    """
    result = run(doctor, namespace, "--json", check=False)
    if result.returncode not in {0, 1}:
        raise OSError("wyrmhole-doctor could not run")
    [report] = json.loads(result.stdout)
    return report


def check_names(config):
    # Running a command in the namespace would start a stopped tunnel.
    if run("systemctl", "is-active", "--quiet", config["unit"], check=False).returncode:
        return "down", "the tunnel is stopped"
    try:
        inside(config, config["getent"], "ahostsv4", config["host"])
    except subprocess.SubprocessError:
        return "down", "the resolvers of the VPN do not answer"
    return "pass", "the resolvers of the VPN answer"


def check_tunnel(config):
    report = inspect(config["doctor"], config["namespace"])
    ages = [age for age in report["handshakeAgesSeconds"] if age is not None]
    if not ages or min(ages) > config["maxHandshakeAge"]:
        return (
            "down",
            "not connected; the applications in it are offline until it returns",
        )
    if port := report["forwardedPort"]:
        return "pass", f"connected; the provider forwards port {port}"
    return "pass", "connected"


def check_confinement(config):
    problems = inspect(config["doctor"], config["namespace"])["problems"]
    if not problems:
        return "pass", "firewall, routes, resolver and every application as configured"
    first = problems[0]
    return (
        "down",
        f"{first['severity']}: {first['message']}; see sudo wyrmhole-doctor",
    )


def check_address(config):
    url = config["addressUrl"]
    curl = (config["curl"], "--silent", "--fail", "--ipv4", "--max-time", "10", url)
    try:
        seen = ipaddress.ip_address(inside(config, *curl))
    except subprocess.SubprocessError, ValueError:
        return "down", f"{urlsplit(url).hostname} cannot be reached through the VPN"
    return "pass", f"websites and peers see {seen}"


CHECKS = {
    # First, because a question also wakes an idle tunnel.
    "Names": check_names,
    "Tunnel": check_tunnel,
    "Confinement": check_confinement,
    "Address": check_address,
}


def examine(config, *, address):
    results = {}
    for name, check in CHECKS.items():
        if check is check_address and not address:
            continue
        try:
            state, detail = check(config)
        except (OSError, subprocess.SubprocessError, ValueError, KeyError) as error:
            state, detail = "unknown", f"could not be checked ({type(error).__name__})"
        results[name] = {"state": state, "detail": detail}
    return results


def main():
    parser = argparse.ArgumentParser(prog="homelab-vpn-status", description=__doc__)
    parser.add_argument("specification", type=Path, help=argparse.SUPPRESS)
    parser.add_argument(
        "--address",
        action="store_true",
        help="ask a website which address it sees through the VPN",
    )
    parser.add_argument("--json", action="store_true", help="print JSON")
    options = parser.parse_args()
    if os.geteuid() != 0:
        parser.error("run this command with sudo")
    config = json.loads(options.specification.read_text(encoding="utf-8"))
    results = examine(config, address=options.address)
    if options.json:
        print(json.dumps(results))  # ruff: ignore[print] - Command output.
    else:
        lines = [
            f"{check['state'].upper():8}{name}: {check['detail']}"
            for name, check in results.items()
        ]
        if config["inside"]:
            lines.append(f"Only through the VPN: {', '.join(config['inside'])}")
        if config["outside"]:
            lines.append(
                f"On the home connection, by your choice: {', '.join(config['outside'])}"
            )
        print("\n".join(lines))  # ruff: ignore[print] - Command output.
    return 0 if all(check["state"] == "pass" for check in results.values()) else 1


if __name__ == "__main__":
    sys.exit(main())
