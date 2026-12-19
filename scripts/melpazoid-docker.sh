#!/usr/bin/env bash
# Docker as melpazoid's Makefile runs it ($(DOCKER)), set by
# scripts/melpazoid.sh. melpazoid builds its image with --quiet: a build
# failing said which step failed, not how ("failed to solve"). Its image
# built here with Docker's own output in a log instead, shown when the build
# fails (its end), then built again: its steps download (Ubuntu's packages,
# Emacs's source from mirrors.kernel.org, MELPA's packages, Agent UI from
# this machine) and a download fails at times. Its last try failing, so does the run. Docker's other
# commands run as they are.
#
#   DOCKER=scripts/melpazoid-docker.sh make -C MELPAZOID image
#
# MELPAZOID_DOCKER (default docker) is the Docker run; MELPAZOID_BUILD_TRIES
# (default 3) how many times the image is built at most, and
# MELPAZOID_BUILD_WAIT (default 30) the seconds before the second try, twice
# that before the third...

set -euo pipefail

docker=${MELPAZOID_DOCKER:-docker}
[ "${1:-}" = build ] || exec "$docker" "$@"
shift

# Its output Docker's own in a log, whatever melpazoid asked: once built,
# the image's ID printed, as --quiet prints it, or else the log.
quiet=false
args=()
for arg in "$@"; do
  case $arg in
    -q|--quiet) quiet=true ;;
    --progress=*) ;;
    *) args+=("$arg") ;;
  esac
done

log=$(mktemp "${TMPDIR:-/tmp}/melpazoid-image.XXXXXX")
id="$log.id"
tries=${MELPAZOID_BUILD_TRIES:-3}
wait=${MELPAZOID_BUILD_WAIT:-30}
try=1
while :; do
  status=0
  "$docker" build --progress=plain --iidfile "$id" "${args[@]}" >"$log" 2>&1 || status=$?
  if [ "$status" = 0 ]; then
    if [ "$quiet" = true ]; then
      cat "$id"
      echo
    else
      cat "$log"
    fi
    rm -f "$log" "$id"
    exit 0
  fi
  {
    echo "melpazoid's image: its build failed (try $try of $tries, exit $status); Docker's output, its end:"
    tail -n 150 "$log"
    echo "(all of it: $log)"
  } >&2
  [ "$try" -lt "$tries" ] || exit "$status"
  echo "melpazoid's image: built again in $((wait * try)) s" >&2
  sleep $((wait * try))
  try=$((try + 1))
done
