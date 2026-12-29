# shellcheck shell=bash
# Usage: homelab-stage-widget-credentials DIRECTORY NAME...
# Copies systemd credentials into files Homepage can paste into quoted YAML.
directory=$1
shift
umask 077
for name in "$@"; do
  # Command substitution drops trailing newlines.
  value=$(<"$CREDENTIALS_DIRECTORY/$name")
  if [[ ! $value =~ ^[A-Za-z0-9._~+/=@:-]+$ ]]; then
    printf 'Widget credential %s contains characters Homepage cannot use safely; its widget will stay empty.\n' "$name" >&2
    value=unavailable
  fi
  printf '%s' "$value" >"$directory/$name"
done
