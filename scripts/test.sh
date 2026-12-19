#!/usr/bin/env bash
# The tests, as `make test' runs them: EMACS and its ARGs, each FILE
# loaded, then ERT's run of their tests, out of reach of the user's Emacs
# server.
#
#   scripts/test.sh EMACS [ARG...] -- FILE...
#
# Emacs puts a server's socket in a folder, XDG_RUNTIME_DIR's emacs/ (else
# TMPDIR's emacsUID/), where emacsclient looks for it. An Emacs that ever
# started a server stops, as it exits, the one its global `server-name'
# names there, and deletes its socket when it doesn't answer at once (an
# Emacs busy): in the user's folder, the user's. So the tests' Emacs runs
# with an XDG_RUNTIME_DIR and a TMPDIR of its own (in /tmp: a socket's path
# has at most about 104 characters), without EMACS_SOCKET_NAME, and the
# user's folders given as TEST_USER_SOCKET_DIRS (a colon between two). The
# user's socket there (`server') deleted or made anew by the end, the run
# fails, saying so.
# Exit status: 0 every test as expected, 1 not, or the user's socket changed.

set -o pipefail

case "${1:-}" in
  -h|--help) sed -n '2,/^$/{s/^# \{0,1\}//;p;}' "$0"; exit 0 ;;
esac

emacs=()
while [ $# -gt 0 ] && [ "$1" != -- ]; do emacs+=("$1"); shift; done
[ $# -gt 0 ] || { echo "test.sh: EMACS [ARG...] -- FILE..." >&2; exit 2; }
shift
loads=()
for file in "$@"; do loads+=(--load "$file"); done

# ====== THE USER'S EMACS SERVER ======

# Their socket folders, as Emacs finds them: TMPDIR's, and XDG_RUNTIME_DIR's
# (Emacs's first, when set).
user_dirs=${TMPDIR:-/tmp}
user_dirs=${user_dirs%/}/emacs$(id -u)
[ -z "${XDG_RUNTIME_DIR:-}" ] || user_dirs=$user_dirs:${XDG_RUNTIME_DIR%/}/emacs

inode() { ls -di "$1" 2>/dev/null | awk '{ print $1 }'; }

# Their sockets: "INODE FILE" each, `server' in each folder that has it.
user_sockets() {
  local IFS=: dir
  for dir in $user_dirs; do
    if [ -e "$dir/server" ]; then echo "$(inode "$dir/server") $dir/server"; fi
  done
}

# Those of BEFORE (`user_sockets' lines) still as they were; else each
# deleted or made anew said, status 1.
user_sockets_kept() {
  local status=0 was file now
  while read -r was file; do
    [ -n "$file" ] || continue
    now=$(inode "$file")
    if [ -z "$now" ]; then
      echo "test.sh: the run deleted your Emacs server's socket, $file (or your Emacs stopped its server meanwhile): M-x server-start makes it again" >&2
      status=1
    elif [ "$now" != "$was" ]; then
      echo "test.sh: the run made your Emacs server's socket anew, $file (or your Emacs started its server again meanwhile)" >&2
      status=1
    fi
  done <<EOF
$1
EOF
  return "$status"
}

# ====== THE RUN ======

before=$(user_sockets)
own=$(mktemp -d /tmp/agent-workflow-tests.XXXXXX) || exit 2
trap 'rm -rf "$own"' EXIT
mkdir "$own/tmp"
unset EMACS_SOCKET_NAME
XDG_RUNTIME_DIR=$own TMPDIR=$own/tmp/ TEST_USER_SOCKET_DIRS=$user_dirs \
  "${emacs[@]}" --eval '(setq ert-load-file-name "test-results")' "${loads[@]}" \
  -f ert-run-tests-batch-and-exit
status=$?
user_sockets_kept "$before" || status=1
exit "$status"
