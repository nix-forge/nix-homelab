# shellcheck shell=bash
# The first start on a slow machine can take minutes; the unit allows five.
for attempt in $(seq 1 270); do
  if curl --fail --silent --max-time 5 \
    http://127.0.0.1:@toString_cfg_backendPort@/api/health/ready >/dev/null; then
    exit 0
  fi
  if [ "$attempt" -lt 270 ]; then
    sleep 1
  fi
done
printf '%s\n' 'Maintainerr did not become ready after 270 readiness attempts.' >&2
exit 1
