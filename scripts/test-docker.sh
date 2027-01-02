#!/usr/bin/env bash
# Where `make test' runs the tests: on a Mac with Docker running, in a Linux
# container, where programs start faster; anywhere else, right here. With
# TESTS_ON=docker, in a container wherever it is, or not at all.
#
#   scripts/test-docker.sh scripts/test.sh EMACS [ARG...] -- FILE...
#
# The same file in agent-ui, agent-workflow, agent-workspace and
# agent-workspace-telegram.
#
# On Linux (GitHub's runs too), the command is run as it is. On a Mac, in a
# container, with the same output and exit status; and on the Mac itself, a
# line saying so, when Docker isn't installed or isn't running (it has 10 s
# to answer), or when EMACS isn't plain `emacs': one of the Mac's own.
# TESTS_ON=local runs it on the Mac on purpose. A test that fails in Docker
# is a failure, not run again on the Mac; an image that doesn't build too.
#
# TESTS_ON=docker: in a container, on Linux too. Without Docker, it says why
# and exits with 1, the command not run; an EMACS of your own is refused (2),
# as the container has its own.
#
# The image: TESTS_IMAGE if it's set; else the newest doom-config-tests
# there (the tests' image of the maintainer's Emacs config, which has all
# this one has); else scripts/test.Dockerfile's, built the first time (in two
# minutes or so: it compiles Emacs) and when that file changes, its tag a
# hash of it.
#
# In the container:
# - The checkout is a copy at the same path, in memory: the tests write in
#   it, never in yours. Its .deps/, its git folder and the load-path's
#   folders outside it (AGENT_UI, AGENT_WORKSPACE, DEPS) are yours,
#   read-only, at their own paths.
# - The temp folder is in memory too, at the path of one made on the Mac,
#   where a failed run's logs are copied: the path the run prints is there.
# - JOBS and TEST_STOP_SECONDS are passed on, and the file of the tests'
#   times (TEST_TIMES, or .test-times) is yours, in its folder.
# - On Linux the command runs as you, not as root: what it reads and writes of
#   yours is there as its owner's. As root in a Docker that is itself yours
#   (rootless, or Docker Desktop), where root there is you.
#
# Stopped (TERM, INT, HUP), it exits with 130, its container removed; killed
# with no time to do so (KILL), a watcher removes it.

set -o pipefail

say() { echo "test-docker.sh: $*" >&2; }

case "${1:-}" in
  -h|--help) sed -n '2,/^$/{s/^# \{0,1\}//;p;}' "$0"; exit 0 ;;
esac
[ $# -gt 1 ] || { echo "test-docker.sh: COMMAND EMACS [ARG...] -- FILE..." >&2; exit 2; }
case "${TESTS_ON:-}" in
  ''|local|docker) ;;
  *) say "TESTS_ON=$TESTS_ON: local, docker, or not set"; exit 2 ;;
esac
system=$(uname -s)
if [ "${TESTS_ON:-}" = docker ]; then
  asked=1 otherwise=''
  [ "$2" = emacs ] || { say "TESTS_ON=docker with EMACS=$2: one or the other, the container has its own Emacs"; exit 2; }
elif [ "$system" != Darwin ] || [ "${TESTS_ON:-}" = local ]; then
  exec "$@"
else
  asked='' otherwise='; TESTS_ON=local: on the Mac'
fi

# No container, WHY: the command run on the Mac, unless Docker was asked for.
here() {
  [ -z "$asked" ] || { say "$1, and TESTS_ON=docker asks for it: no test is run"; exit 1; }
  say "$1: the tests run on the Mac"
  shift
  exec "$@"
}

[ "$2" = emacs ] || here "EMACS=$2" "$@"
command -v docker >/dev/null 2>&1 || here "Docker isn't installed" "$@"
# Docker Desktop starting, or stuck, answers nothing: not waited for longer.
docker version --format '{{.Server.Version}}' </dev/null >/dev/null 2>&1 &
pid=$!
began=$SECONDS
while kill -0 "$pid" 2>/dev/null && [ $((SECONDS - began)) -le 10 ]; do sleep 0.1; done
kill "$pid" 2>/dev/null
wait "$pid" 2>/dev/null || here "Docker isn't running" "$@"

# ====== THE IMAGE ======

sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi; }

scripts=$(cd "$(dirname "$0")" && pwd)
image=${TESTS_IMAGE:-}
if [ -z "$image" ]; then
  tag=$(docker image ls --format '{{.Tag}}' doom-config-tests 2>/dev/null | grep -xE '[0-9a-f]{12}' | head -n 1)
  [ -z "$tag" ] || image=doom-config-tests:$tag
fi
if [ -z "$image" ]; then
  image=agent-emacs-tests:$(sha256 <"$scripts/test.Dockerfile" | cut -c1-12)
  if ! docker image inspect "$image" >/dev/null 2>&1; then
    say "building the tests' image, $image (two minutes or so)"
    # In the background, and waited for: a signal ends the build at once.
    docker build -t "$image" - <"$scripts/test.Dockerfile" >&2 &
    pid=$!
    trap 'kill "$pid" 2>/dev/null; exit 130' INT TERM HUP
    wait "$pid" || { say "the image didn't build${otherwise:+ (TESTS_ON=local runs the tests on the Mac)}"; exit 1; }
    trap - INT TERM HUP
  fi
fi

# ====== THE CONTAINER ======

root=$PWD
tmp=${TMPDIR:-/tmp}
out=$(mktemp -d "${tmp%/}/agent-tests.XXXXXX") || exit 2
name=agent-tests-$$-${out##*.}

# Root there, but on Linux, where a folder mounted keeps its owner: you.
owner='' user=()
if [ "$system" = Linux ] && [ "$(id -u)" != 0 ]; then
  case $(docker info --format '{{.OperatingSystem}} {{.SecurityOptions}}' 2>/dev/null) in
    *rootless*|*'Docker Desktop'*) ;;
    *)
      owner=,uid=$(id -u),gid=$(id -g)
      # A home of its own: Emacs writes one's files as ~/..., the tests' in /tmp.
      user=(--user "$(id -u):$(id -g)" --tmpfs "/tests/home:rw,exec,mode=1777" -e HOME=/tests/home) ;;
  esac
fi

# /tmp first: a folder below it is mounted in it. Root is refused what a
# file's mode refuses, as the Mac's user is (tests of unreadable folders).
# Git takes any repository, whoever owns it: the mounted ones aren't root's.
args=(--rm --init --name "$name" --workdir "$root"
      --cap-drop DAC_OVERRIDE --cap-drop DAC_READ_SEARCH
      --tmpfs '/tmp:rw,exec,mode=1777,size=4096m'
      --tmpfs "$out:rw,exec,mode=1777,size=4096m"
      --tmpfs "$root:rw,exec,size=2048m$owner" ${user[@]+"${user[@]}"}
      -v "$root:/tests/checkout:ro" -v "$out:/tests/out"
      -e "TMPDIR=$out" -e "TESTS_OUT=$out"
      -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e 'GIT_CONFIG_VALUE_0=*')

# FOLDER mounted read-only at PATH (default: its own), once.
mounted=:
mount() {
  local at=${2:-$1}
  case $mounted in *":$at:"*) return 0 ;; esac
  mounted=$mounted$at:
  args+=(-v "$1:$at:ro")
}

# A worktree's git folder is another checkout's: a file here names it.
if git_dir=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then mount "$git_dir"; fi
# Its dependencies: links to other checkouts, some, so each at its place. Those
# sent to a remote machine are in a hidden folder there.
for dep in .deps/*/ .deps/.[!.]*/; do
  dep=${dep%/}
  [ -d "$dep" ] && mount "$(cd "$dep" && pwd -P)" "$root/$dep"
done
# The load-path's folders outside the checkout.
last=''
for arg in "$@"; do
  [ "$arg" != -- ] || break
  if [ "$last" = -L ] && [ -d "$arg" ]; then
    dir=$(cd "$arg" && pwd)
    case $dir/ in "$root"/*) ;; *) mount "$dir" ;; esac
  fi
  last=$arg
done

# The times' file by its folder: a run writes it aside, then moves it there.
times=${TEST_TIMES:-.test-times}
mkdir -p "$(dirname "$times")"
args+=(-v "$(cd "$(dirname "$times")" && pwd):/tests/times" -e "TEST_TIMES=/tests/times/$(basename "$times")")
for var in JOBS TEST_STOP_SECONDS; do
  [ -z "${!var:-}" ] || args+=(-e "$var=${!var}")
done

# The container gone, whenever it's asked: `docker run' stopped as it starts
# one may leave it made a moment later. Seen gone, not only asked: what stops a
# command on a remote machine stops the docker commands run here too.
remove() {
  local tries found seen=''
  for tries in 1 2 3 4 5 6 7 8 9 10; do
    [ "$tries" = 1 ] || sleep 0.2
    found=$(docker ps -aq --filter "name=^$name\$" 2>/dev/null) || continue
    if [ -n "$found" ]; then
      seen=1
      docker rm -f "$name" >/dev/null 2>&1
    elif [ -n "$seen" ]; then
      return
    fi
  done
}

client=''
# shellcheck disable=SC2329 # run by the trap below
stop() {
  trap '' INT TERM HUP
  if [ -n "$client" ]; then
    kill "$client" 2>/dev/null
    remove
    wait "$client" 2>/dev/null
  fi
  rm -rf "$out"
  say "stopped"
  exit 130
}
trap stop INT TERM HUP

# Killed, this script runs no trap: a watcher, no job of its own (forked
# twice), removes the container once it's gone.
self=$$
(
  ( trap '' INT TERM HUP
    while kill -0 "$self" 2>/dev/null && [ -d "$out" ] && [ ! -e "$out/.over" ]; do sleep 1; done
    if [ -d "$out" ] && [ ! -e "$out/.over" ]; then
      remove
      rm -rf "$out"
    fi
  ) </dev/null >/dev/null 2>&1 &
)

say "in Docker ($image$otherwise)"
# The checkout copied (its .deps/ and git folder are mounted, a worktree's
# .git, a file, is copied), then the command; failed, what it left in the
# temp folder copied to yours.
# shellcheck disable=SC2016 # expanded in the container
docker run "${args[@]}" "$image" bash -c '
  tar -C /tests/checkout --exclude=./.deps $([ ! -d /tests/checkout/.git ] || echo --exclude=./.git) -cf - . |
    tar --no-same-owner -xf - || exit 125
  "$@"
  status=$?
  [ "$status" = 0 ] || cp -R "$TESTS_OUT/." /tests/out/ 2>/dev/null
  exit "$status"' tests "$@" </dev/null &
client=$!
wait "$client"
status=$?
: >"$out/.over"
if [ "$status" -ge 125 ]; then
  say "the container didn't run the tests to their end (exit status $status)"
  remove
fi
# Kept when it has a failed run's logs (.over with it: the watcher's sign).
[ "$status" != 0 ] && [ "$(ls -A "$out")" != .over ] || rm -rf "$out"
exit "$status"
