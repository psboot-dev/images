#!/bin/bash
# What psboot publishes for its installers, by its digest: .github/psboot.sh runtime|partitioner. The runtime is the
# newest that speaks the method contract the ps5-install and psboot-install pinned here do. The owner is psboot-ps5.rev's.
set -euo pipefail
case "$1" in
runtime) image=psboot-install-runtime:contract-3 ;;
partitioner) image=psboot-partitioner:latest ;;
esac
IFS=/ read -r _ _ _ owner _ < "$(dirname "$0")/../build/ps5/psboot-ps5.rev"
image="ghcr.io/${owner,,}/$image"
digest="$(skopeo inspect --raw --retry-times 3 "docker://$image" | sha256sum | cut -d' ' -f1)"
echo "${image%:*}@sha256:$digest"
