#!/bin/bash
set -euo pipefail

image="${1:-docker.io/library/debian:trixie-slim}"
run=(podman run --rm --network=none)
host=$(uname -r)
native=$("${run[@]}" --runtime crun-chielo "$image" uname -r)
[[ "$native" == "$host" ]]

status=0
guest=$("${run[@]}" --runtime krun-chielo --annotation krun.cpus=2 \
  --annotation krun.ram_mib=128 --read-only \
  --workdir /tmp --env 'SAMPLE=hello world' "$image" sh -ec '
    test "$PWD" = /tmp
    test "$SAMPLE" = "hello world"
    test "$(nproc)" -eq 2
    # Allow for guest kernel overhead while ruling out the 1 GiB default.
    read -r key kib unit < /proc/meminfo
    test "$key" = MemTotal:
    test "$kib" -lt 262144
    uname -r
    exit 37
  ') || status=$?
printf 'crun %s, krun %s, guest exit %d\n' "$native" "$guest" "$status"
[[ $status -eq 37 && -n "$guest" && "$guest" != "$host" ]]

# An unchecked conversion to int would silently request one vCPU.
if output=$("${run[@]}" --runtime krun-chielo --annotation krun.cpus=4294967297 "$image" true 2>&1); then
  echo 'unexpectedly accepted an overflowing CPU count' >&2
  exit 1
fi
[[ "$output" == *"krun.cpus value out of range"* ]]
