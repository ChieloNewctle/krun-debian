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

cid=$(podman run -d --network=none --read-only --runtime krun-chielo "$image" sh -ec '
  trap "exit 42" TERM
  trap "touch /tmp/usr1" USR1
  touch /tmp/ready
  while :; do sleep 0.1; done
')
trap 'podman rm -f "$cid" >/dev/null' EXIT

status=0
output=$(printf 'from stdin\n' | podman exec -i -w /tmp -e 'SAMPLE=hello world' "$cid" sh -ec '
  test "$PWD" = /tmp
  test "$SAMPLE" = "hello world"
  read -r line
  test "$line" = "from stdin"
  uname -r
  exit 23
') || status=$?
[[ $status -eq 23 && "$output" == "$guest" ]]
podman exec -u 1234:2345 "$cid" sh -ec 'test "$(id -u):$(id -g)" = 1234:2345'
podman exec -t "$cid" sh -ec 'test -t 0 && test -t 1'

wait_for_file() {
  podman exec "$cid" timeout 5 sh -c 'until test -e "$1"; do sleep 0.1; done' sh "$1"
}
wait_for_file /tmp/ready
podman kill --signal USR1 "$cid" >/dev/null
wait_for_file /tmp/usr1
podman stop --time 5 "$cid" >/dev/null
[[ $(podman inspect -f '{{.State.ExitCode}}' "$cid") == 42 ]]
