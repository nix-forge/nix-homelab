# shellcheck shell=bash
umask 0077
target=@lib_escapeShellArg_generatedCredentialsFile@
password_file=@lib_escapeShellArg_generatedPasswordFile@
partial="$target.partial.$$"
trap 'rm -f "$partial"' EXIT
if ! test -s "$target"; then
  password="$(openssl rand -hex 32)"
  printf 'ADMIN_USERNAME=admin\nADMIN_PASSWORD=%s\n' "$password" >"$partial"
  chmod 0400 "$partial"
  mv "$partial" "$target"
fi
# The password alone, for homelab-credentials.
sed -n 's/^ADMIN_PASSWORD=//p' "$target" >"$partial"
chmod 0400 "$partial"
mv "$partial" "$password_file"
