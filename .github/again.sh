#!/bin/bash
# Runs podman <arguments...> as root, up to three times, 20 minutes each: a registry may drop a layer midway, or stop
# answering, and podman then gives up or waits for ever.
set -uo pipefail
for wait in 20 60 0; do
  sudo timeout 20m podman "$@" && exit
  status=$?
  [ "$wait" = 0 ] || { echo "::warning::podman $1 failed ($status), again in $wait s"; sleep "$wait"; }
done
exit "$status"
