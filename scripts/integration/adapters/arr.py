"""Reconcile Sonarr, Radarr, Lidarr and Prowlarr resources."""

import json
import os
from pathlib import Path

from common import (
    APIError,
    APIUnavailableError,
    ConfigurationError,
    merge,
    password_fingerprint,
)

# Placeholder which the applications return instead of a stored secret.
MASK = "********"
# The application contacts the other side of these before it stores them.
TESTED_ENDPOINTS = {
    "applications",
    "downloadclient",
    "importlist",
    "indexer",
    "indexerproxy",
    "notification",
}
RELEASE_PROFILE_DEFAULTS = {
    "enabled": True,
    "required": [],
    "ignored": [],
    "indexerId": 0,
    "tags": [],
}


class ConnectionTestError(APIUnavailableError):
    """An application could not reach the service it was asked to use."""


def save_resource(client, method, path, endpoint, values):
    """Store one resource, and retry later when its connection test failed.

    Returns:
        The resource as the application stored it.

    Raises:
        ConnectionTestError: The other side may not be reachable yet.
        APIError: The application refused the values.

    """
    if endpoint not in TESTED_ENDPOINTS:
        return client.request(method, path, values)
    try:
        return client.request(method, path, values, timeout=90)
    except APIError as error:
        if error.status != 400:
            raise
        raise ConnectionTestError(
            f"The connection test of {endpoint} {values.get('name')!r} failed"
        ) from None


def refuse_torrent_redirects(client, prefix, dry_run):
    """Have Prowlarr fetch torrent files itself, over its own connection.

    Returns:
        The number of changed search sources.

    """
    changed = [
        source
        for source in client.request("GET", prefix + "indexer")
        if source.get("protocol") == "torrent" and source.get("redirect")
    ]
    for source in changed:
        if not dry_run:
            client.request(
                "PUT",
                f"{prefix}indexer/{source['id']}?forceSave=true",
                {**source, "redirect": False},
                timeout=60,
            )
    return len(changed)


def refuse_dangerous_downloads(client, prefix, dry_run):
    """Fail downloads that hold programs, unless a source has its own choice.

    Returns:
        The number of changed search sources.

    """
    changed = 0
    for source in client.request("GET", prefix + "indexer"):
        field = next(
            (item for item in source["fields"] if item["name"] == "failDownloads"), None
        )
        if field is None or field.get("value"):
            continue
        changed += 1
        # Executables, and other files that can run code.
        field["value"] = [0, 1]
        if not dry_run:
            client.request(
                "PUT",
                f"{prefix}indexer/{source['id']}?forceSave=true",
                source,
                timeout=60,
            )
    return changed


def apply_source_rules(client, prefix, config, *, dry_run):
    """Apply the rules that hold for every search source, declared or not.

    Returns:
        The number of changed search sources.

    """
    settings = config.get("settings", {})
    changed = 0
    # Bootstrap mode keeps existing sources, but never one that leaves the VPN.
    if settings.get("refuseTorrentRedirects"):
        changed += refuse_torrent_redirects(client, prefix, dry_run)
    if settings.get("refuseDangerousDownloads") and config["mode"] != "bootstrap":
        changed += refuse_dangerous_downloads(client, prefix, dry_run)
    return changed


SOURCE_RULES = {"refuseDangerousDownloads", "refuseTorrentRedirects"}


def save_secret_state(path, state):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(".tmp")
    with open(
        temporary,
        "w",
        encoding="utf-8",
        opener=lambda name, flags: os.open(name, flags, 0o600),
    ) as handle:
        json.dump(state, handle)
    temporary.replace(path)


def mask_unchanged_secret(state_key, current_value, declared, secret_state):
    """Compare a declared value with one the application returns only as a mask.

    Returns:
        The value to compare with the application, and the fingerprint to record
        after a successful write, or None when the application returned no mask.

    """
    if current_value != MASK or not isinstance(declared, str):
        return declared, None
    known = secret_state.get(state_key)
    digest = password_fingerprint(declared, known)
    return (MASK if digest == known else declared), digest


def mask_unchanged_secrets(endpoint, current, values, comparable, secret_state):
    fingerprints = {}
    current_fields = {
        field["name"]: field.get("value") for field in current.get("fields", [])
    }
    declared = values.get("fields", {})
    for field in comparable.get("fields", []):
        name = field["name"]
        if name not in declared:
            continue
        state_key = f"{endpoint}/{current['id']}/{name}"
        field["value"], digest = mask_unchanged_secret(
            state_key, current_fields.get(name), declared[name], secret_state
        )
        if digest is not None:
            fingerprints[state_key] = digest
    return fingerprints


def record_masked_secrets(  # ruff: ignore[too-many-arguments, too-many-positional-arguments] - One write's inputs and result.
    path, secret_state, endpoint, values, saved, fingerprints
):
    """Remember what was written, including fields first masked in the response."""
    if isinstance(saved, dict) and "id" in saved:
        fingerprints = {
            **mask_unchanged_secrets(
                endpoint, saved, values, merge({}, saved), secret_state
            ),
            **fingerprints,
        }
    if fingerprints:
        secret_state.update(fingerprints)
        save_secret_state(path, secret_state)


def named_objects(objects, endpoint, key, name):
    """Find objects by identity; Arr applications store tag labels in lower case.

    Returns:
        Exact matches, or tags that differ from the declared label only in case.

    """
    matches = [item for item in objects if item.get(key) == name]
    if not matches and endpoint == "tag" and isinstance(name, str):
        matches = [
            item
            for item in objects
            if str(item.get(key, "")).casefold() == name.casefold()
        ]
    return matches


def planned_identity(endpoint, name):
    return endpoint, name.casefold() if endpoint == "tag" else name


def named_fields(fields):
    """Accept the application's own `[{name, value}]` form of provider fields.

    Returns:
        Declared provider values by field name.

    """
    if isinstance(fields, list):
        return {field["name"]: field.get("value") for field in fields}
    return fields


def release_profile_values(kind, objects, values):
    """Normalize release profiles, which have no provider schema to start from.

    Returns:
        Declared values with term lists in the form the application returns.

    Raises:
        ConfigurationError: The application cannot identify profiles by name.

    """
    if kind not in {"sonarr", "radarr"} or any(
        "name" not in profile for profile in objects
    ):
        raise ConfigurationError(
            "Named release profiles are only supported by Sonarr and Radarr"
        )
    return {
        key: [term.strip() for term in value.split(",") if term.strip()]
        if key in {"required", "ignored"} and isinstance(value, str)
        else value
        for key, value in values.items()
    }


def resolve_arr_lookups(client, prefix, value, planned=None, dependencies=None):
    if isinstance(value, dict):
        if "_lookup" in value:
            spec = value["_lookup"]
            if set(value) != {"_lookup"} or set(spec) != {"endpoint", "name"}:
                raise ConfigurationError("Invalid named resource lookup")
            if spec["endpoint"] not in {
                "qualityprofile",
                "metadataprofile",
                "appprofile",
                "tag",
            }:
                raise ConfigurationError("Unsupported named resource lookup")
            candidates = client.request("GET", prefix + spec["endpoint"])
            key = "label" if spec["endpoint"] == "tag" else "name"
            matches = named_objects(candidates, spec["endpoint"], key, spec["name"])
            if len(matches) != 1:
                dependency = {"endpoint": spec["endpoint"], "name": spec["name"]}
                if (
                    not matches
                    and planned is not None
                    and planned_identity(spec["endpoint"], spec["name"]) in planned
                ):
                    if dependencies is not None and dependency not in dependencies:
                        dependencies.append(dependency)
                    return {"_plannedLookup": dependency}
                raise ConfigurationError("Named resource is missing or ambiguous")
            return matches[0]["id"]
        return {
            key: resolve_arr_lookups(client, prefix, item, planned, dependencies)
            for key, item in value.items()
        }
    if isinstance(value, list):
        return [
            resolve_arr_lookups(client, prefix, item, planned, dependencies)
            for item in value
        ]
    return value


def reconcile_arr(client, config, dry_run):
    version = "v1" if config["kind"] in {"lidarr", "prowlarr"} else "v3"
    prefix = f"/api/{version}/"
    counts = {"created": 0, "updated": 0, "unchanged": 0}
    state_path = (
        Path(os.environ.get("STATE_DIRECTORY", ".")) / "masked-secret-state.json"
    )
    secret_state = json.loads(state_path.read_text()) if state_path.exists() else {}
    host_proxy = config.get("settings", {}).get("hostProxy")
    if host_proxy is not None:
        required = {
            "enabled",
            "type",
            "host",
            "port",
            "username",
            "password",
            "bypassLocalAddresses",
        }
        disabled = host_proxy == {"enabled": False}
        if (
            config["kind"] not in {"prowlarr", "sonarr", "radarr", "lidarr"}
            or config["mode"] != "managed"
        ):
            raise ConfigurationError("Invalid managed Arr host proxy")
        if not disabled:
            if (
                set(host_proxy) != required
                or host_proxy["enabled"] is not True
                or host_proxy["type"] not in {"http", "socks5"}
            ):
                raise ConfigurationError("Invalid managed Arr host proxy")
            if host_proxy["type"] == "socks5" and not host_proxy["password"]:
                raise ConfigurationError("Invalid managed Arr host proxy")
            if host_proxy["type"] == "http" and (
                host_proxy["username"] or host_proxy["password"]
            ):
                raise ConfigurationError("Invalid managed Arr host proxy")
        current = client.request("GET", prefix + "config/host")
        fields = (
            {
                "proxyEnabled": False,
                "proxyUsername": "",
                "proxyPassword": "",
            }
            if disabled
            else {
                "proxyEnabled": True,
                "proxyType": host_proxy["type"],
                "proxyHostname": host_proxy["host"],
                "proxyPort": host_proxy["port"],
                "proxyUsername": host_proxy["username"],
                "proxyPassword": host_proxy["password"],
                "proxyBypassLocalAddresses": host_proxy["bypassLocalAddresses"],
                "proxyBypassFilter": "",
            }
        )
        if (
            not isinstance(current, dict)
            or set(fields) - current.keys()
            or "id" not in current
        ):
            raise ConfigurationError("Arr does not expose host proxy settings")
        desired = merge(current, fields)
        state_key = "config/host/proxyPassword"
        compared, digest = mask_unchanged_secret(
            state_key, current["proxyPassword"], fields["proxyPassword"], secret_state
        )
        if {**desired, "proxyPassword": compared} == current:
            counts["unchanged"] += 1
        else:
            counts["updated"] += 1
            if not dry_run:
                saved = client.request(
                    "PUT", prefix + "config/host/" + str(current["id"]), desired
                )
                if digest is None and isinstance(saved, dict):
                    # The first password is masked only from this response on.
                    _, digest = mask_unchanged_secret(
                        state_key,
                        saved.get("proxyPassword"),
                        fields["proxyPassword"],
                        secret_state,
                    )
                if digest is not None:
                    secret_state[state_key] = digest
                    save_secret_state(state_path, secret_state)
    allowed = {
        "rootfolder",
        "downloadclient",
        "indexer",
        "indexerproxy",
        "applications",
        "tag",
        "qualityprofile",
        "delayprofile",
        "notification",
        "remotepathmapping",
        "importlist",
        "releaseprofile",
    }
    planned = set()
    dependencies = []
    settings = {
        name: value
        for name, value in config.get("settings", {}).items()
        if name not in SOURCE_RULES and name != "hostProxy"
    }
    media_fields = {
        "recycleBin": str,
        "recycleBinCleanupDays": int,
        "downloadPropersAndRepacks": str,
        "deleteEmptyFolders": bool,
        "fileDate": str,
        "rescanAfterRefresh": str,
        "setPermissionsLinux": bool,
        "chmodFolder": str,
        "chownGroup": str,
        "skipFreeSpaceCheckWhenImporting": bool,
        "minimumFreeSpaceWhenImporting": int,
        "copyUsingHardlinks": bool,
        "useScriptImport": bool,
        "scriptImportPath": str,
        "importExtraFiles": bool,
        "extraFileExtensions": str,
        "enableMediaInfo": bool,
    }
    media_fields.update(
        {
            "sonarr": {
                "autoUnmonitorPreviouslyDownloadedEpisodes": bool,
                "createEmptySeriesFolders": bool,
                "episodeTitleRequired": str,
            },
            "radarr": {
                "autoUnmonitorPreviouslyDownloadedMovies": bool,
                "createEmptyMovieFolders": bool,
                "autoRenameFolders": bool,
                "pathsDefaultStatic": bool,
            },
            "lidarr": {
                "autoUnmonitorPreviouslyDownloadedTracks": bool,
                "createEmptyArtistFolders": bool,
                "watchLibraryForChanges": bool,
                "allowFingerprinting": str,
            },
        }.get(config["kind"], {})
    )
    naming_fields = {
        "sonarr": {
            "renameEpisodes": bool,
            "replaceIllegalCharacters": bool,
            "colonReplacementFormat": int,
            "customColonReplacementFormat": str,
            "multiEpisodeStyle": int,
            "standardEpisodeFormat": str,
            "dailyEpisodeFormat": str,
            "animeEpisodeFormat": str,
            "seriesFolderFormat": str,
            "seasonFolderFormat": str,
            "specialsFolderFormat": str,
        },
        "radarr": {
            "renameMovies": bool,
            "replaceIllegalCharacters": bool,
            "colonReplacementFormat": int,
            "standardMovieFormat": str,
            "movieFolderFormat": str,
        },
        "lidarr": {
            "renameTracks": bool,
            "replaceIllegalCharacters": bool,
            "colonReplacementFormat": int,
            "standardTrackFormat": str,
            "multiDiscTrackFormat": str,
            "artistFolderFormat": str,
        },
    }.get(config["kind"], {})
    allowed_values = {
        "downloadPropersAndRepacks": {
            "preferAndUpgrade",
            "doNotUpgrade",
            "doNotPrefer",
        },
        "rescanAfterRefresh": {"always", "afterManual", "never"},
        "fileDate": {
            "none",
            "cinemas",
            "physicalRelease",
            "digitalRelease",
            "release",
            "localAirDate",
            "utcAirDate",
        },
        "episodeTitleRequired": {"always", "bulkSeasonReleases", "never"},
        "allowFingerprinting": {"allFiles", "newFiles", "never"},
        "writeAudioTags": {"no", "newFiles", "allFiles", "sync"},
    }
    policies = {
        "downloadHandling": (
            "downloadclient",
            {
                "enableCompletedDownloadHandling": bool,
                "autoRedownloadFailed": bool,
                "autoRedownloadFailedFromInteractiveSearch": bool,
            },
        ),
        "mediaManagement": ("mediamanagement", media_fields),
        "naming": ("naming", naming_fields),
    }
    if config["kind"] == "lidarr":
        policies["metadataProvider"] = (
            "metadataprovider",
            {"writeAudioTags": str, "scrubAudioTags": bool, "embedCoverArt": bool},
        )
    # The typed module emits empty sections for managers that do not use them.
    if settings.get("metadataProvider") == {} and config["kind"] != "lidarr":
        settings.pop("metadataProvider")
    if set(settings) - policies.keys():
        raise ConfigurationError("Unsupported manager settings section")
    for section, (endpoint_name, fields) in policies.items():
        declared = settings.get(section, {})
        if not declared:
            continue
        if (
            config["kind"] == "prowlarr"
            or set(declared) - fields.keys()
            or any(type(value) is not fields[name] for name, value in declared.items())
        ):
            raise ConfigurationError("Unsupported manager import policy")
        if any(
            isinstance(value, int) and not isinstance(value, bool) and value < 0
            for value in declared.values()
        ):
            raise ConfigurationError("Manager policy numbers cannot be negative")
        if any(
            name in allowed_values and value not in allowed_values[name]
            for name, value in declared.items()
        ):
            raise ConfigurationError("Unsupported manager policy value")
        if section == "naming" and any(
            fields[name] is str
            and name != "customColonReplacementFormat"
            and not value.strip()
            for name, value in declared.items()
        ):
            raise ConfigurationError("Manager naming formats cannot be empty")
        endpoint = prefix + "config/" + endpoint_name
        current = client.request("GET", endpoint)
        if not isinstance(current, dict) or set(declared) - current.keys():
            raise ConfigurationError("Manager does not expose declared import settings")
        desired = merge(current, declared)
        if config["mode"] == "bootstrap" or desired == current:
            counts["unchanged"] += 1
        else:
            counts["updated"] += 1
            if not dry_run:
                client.request("PUT", endpoint, desired)
    # First, so that no failure below can leave a source on the home connection.
    counts["updated"] += apply_source_rules(client, prefix, config, dry_run=dry_run)
    untested = []
    for resource in config.get("resources", []):
        endpoint = resource["endpoint"]
        if endpoint not in allowed:
            raise ConfigurationError("Unsupported resource endpoint")
        if endpoint == "indexerproxy" and config["kind"] != "prowlarr":
            raise ConfigurationError("Indexer proxies are only supported by Prowlarr")
        if endpoint == "importlist" and config["kind"] == "prowlarr":
            raise ConfigurationError("Import lists are not supported by Prowlarr")
        match = resource["match"]
        if not match or not set(match).issubset({"name", "path", "label"}):
            raise ConfigurationError("A stable name, path or label is required")
        values = resolve_arr_lookups(
            client,
            prefix,
            merge(resource.get("values", {}), match),
            planned if dry_run else None,
            dependencies,
        )
        if "fields" in values:
            values["fields"] = named_fields(values["fields"])
        objects = client.request("GET", prefix + endpoint)
        if endpoint == "releaseprofile":
            values = release_profile_values(config["kind"], objects, values)
        candidates = objects
        for key, value in match.items():
            candidates = named_objects(candidates, endpoint, key, value)
        if len(candidates) > 1:
            raise ConfigurationError("Ambiguous resource identity")
        current = candidates[0] if candidates else None
        if current and config["mode"] == "bootstrap":
            counts["unchanged"] += 1
            continue
        if current and endpoint == "tag" and "label" in match:
            # Keep the stored spelling so a label's case never causes a rewrite.
            values["label"] = current["label"]
        if (
            current
            and "implementation" in values
            and current.get("implementation") != values["implementation"]
        ):
            raise ConfigurationError(
                "Existing provider implementation cannot be replaced"
            )
        template = current or (
            RELEASE_PROFILE_DEFAULTS if endpoint == "releaseprofile" else {}
        )
        if not current and "implementation" in values:
            schemas = client.request("GET", prefix + endpoint + "/schema")
            candidates = [
                schema
                for schema in schemas
                if schema.get("implementation") == values["implementation"]
            ]
            definition_file = values.get("fields", {}).get("definitionFile")
            if definition_file is not None:
                candidates = [
                    schema
                    for schema in candidates
                    if any(
                        field.get("name") == "definitionFile"
                        and field.get("value") == definition_file
                        for field in schema.get("fields", [])
                    )
                ]
            if len(candidates) != 1:
                raise ConfigurationError("Provider schema is missing or ambiguous")
            template = candidates[0]
        desired = merge(template, values)
        comparable = merge({}, desired)
        fingerprints = (
            mask_unchanged_secrets(endpoint, current, values, comparable, secret_state)
            if current
            else {}
        )
        if current == comparable:
            counts["unchanged"] += 1
        elif current:
            counts["updated"] += 1
            if not dry_run:
                try:
                    saved = save_resource(
                        client,
                        "PUT",
                        prefix + endpoint + "/" + str(current["id"]),
                        endpoint,
                        desired,
                    )
                except ConnectionTestError as error:
                    untested.append(str(error))
                    continue
                record_masked_secrets(
                    state_path, secret_state, endpoint, values, saved, fingerprints
                )
        else:
            counts["created"] += 1
            desired.pop("id", None)
            if not dry_run:
                try:
                    created = save_resource(
                        client, "POST", prefix + endpoint, endpoint, desired
                    )
                except ConnectionTestError as error:
                    untested.append(str(error))
                    continue
                record_masked_secrets(
                    state_path, secret_state, endpoint, values, created, {}
                )
            else:
                identity = match.get("name", match.get("label"))
                if identity is not None:
                    planned.add(planned_identity(endpoint, identity))
    if (counts["created"] or counts["updated"]) and not dry_run:
        counts["updated"] += apply_source_rules(client, prefix, config, dry_run=False)
    if untested:
        # The rest is in place. Another run tries these again.
        raise APIUnavailableError("; ".join(untested))
    if dependencies:
        counts["plannedDependencies"] = dependencies
    return counts
