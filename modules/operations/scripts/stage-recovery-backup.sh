# shellcheck shell=bash
# Exit status 4 means the work finished but a unit did not restart. The units are
# named in the journal, and they must not cost this host its backup.
run_recovery() {
  local status=0
  @recovery@ "$@" || status=$?
  [ "$status" -eq 0 ] || [ "$status" -eq 4 ]
}
run_recovery cleanup @inventory@ @lib_escapeShellArg_staging@
run_recovery stage @inventory@ @lib_escapeShellArg_staging@ @databaseConfig@
