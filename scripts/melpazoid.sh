#!/usr/bin/env bash
# melpazoid <https://github.com/riscy/melpazoid>: the checks MELPA's reviewers
# run on a recipe (its build, package-lint, byte-compile, checkdoc, and its
# own), in a container with the newest Emacs, as `make melpazoid` and CI run
# them.
#
# Agent UI, which Agent workflow is built on, isn't on MELPA yet: melpazoid
# would leave it out of its image, and nothing of Agent workflow compiles
# without it. So it's installed there, from AGENT_UI (a working copy,
# default .deps/agent-ui, `make deps' clones it): made into a package's tar,
# served to the image's build over HTTP for the time it takes, installed
# with package.el in a step of its own, after MELPA's packages (its
# Package-Requires, Agent UI's too). Docker keeps MELPA's step from a run to
# the next while they and melpazoid stay the same (a day at most: melpazoid
# dates it), and Agent UI's while its files do. Gone once Agent UI is on
# MELPA.
#
#   scripts/melpazoid.sh
#
# Needs Docker, python3 and git. MELPAZOID (default .deps/melpazoid) is
# melpazoid's clone (cloned if it isn't there); AGENT_UI_HOST, how the build
# reaches this machine (default: host.docker.internal on macOS, the bridge's
# 172.17.0.1 on Linux); AGENT_UI_PORT, the port it's served on (8765).
# WARN_IS_ERROR (default true): a warning fails the run too.

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
DEPS=${DEPS_DIR:-$ROOT/.deps}
MELPAZOID=${MELPAZOID:-$DEPS/melpazoid}
AGENT_UI=${AGENT_UI:-$DEPS/agent-ui}
PORT=${AGENT_UI_PORT:-8765}
if [ -z "${AGENT_UI_HOST:-}" ]; then
  if [ "$(uname)" = Darwin ]; then AGENT_UI_HOST=host.docker.internal; else AGENT_UI_HOST=172.17.0.1; fi
fi
RECIPE=${RECIPE:-'(agent-workflow :fetcher github :repo "smyrgeorge/agent-workflow" :files (:defaults "bin" "skills" "starters"))'}

case "${1:-}" in
  -h|--help) sed -n '2,/^$/{s/^# \{0,1\}//;p;}' "$0"; exit 0 ;;
esac
command -v docker >/dev/null || { echo "melpazoid.sh: needs Docker" >&2; exit 2; }
command -v python3 >/dev/null || { echo "melpazoid.sh: needs python3" >&2; exit 2; }
[ -f "$AGENT_UI/agent-ui.el" ] || { echo "melpazoid.sh: no Agent UI in $AGENT_UI: make deps" >&2; exit 2; }
[ -d "$MELPAZOID" ] || git clone --depth 1 https://github.com/riscy/melpazoid "$MELPAZOID"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/agent-workflow-melpazoid.XXXXXXXXXX")
server=
cleanup() { [ -n "$server" ] && kill "$server" 2>/dev/null; rm -rf "$tmp"; }
trap cleanup EXIT

# Agent UI as package.el installs a multi-file package: NAME-VERSION/ with
# its NAME-pkg.el, in a tar.
version=$(sed -n 's/^;; Version: *//p' "$AGENT_UI/agent-ui.el" | head -1)
requires=$(sed -n 's/^;; Package-Requires: *//p' "$AGENT_UI/agent-ui.el" | head -1)
pkg="agent-ui-$version"
mkdir -p "$tmp/$pkg"
cp "$AGENT_UI"/agent-ui*.el "$tmp/$pkg/"
rm -f "$tmp/$pkg/agent-ui-autoloads.el"
for dir in bin skills assets; do
  [ -d "$AGENT_UI/$dir" ] && cp -R "$AGENT_UI/$dir" "$tmp/$pkg/"
done
printf '(define-package "agent-ui" "%s" "A canvas where coding agents show their work" (quote %s))\n' \
  "$version" "$requires" >"$tmp/$pkg/agent-ui-pkg.el"
(cd "$tmp" && tar -cf "$pkg.tar" "$pkg")
# Its hash in its step's script, so that Docker's cache keeps no Agent UI
# older than the working copy's: of its files, not of the tar, whose times
# change each run.
hash=$(cd "$tmp" && { find "$pkg" -type f -exec shasum -a 256 {} +; find "$pkg" -type f -perm -u+x; } |
  LC_ALL=C sort | shasum -a 256 | cut -c1-12)

# melpazoid built from a copy of its own, whose Dockerfile installs Agent UI
# in a step after MELPA's packages (_requirements.el): a change of Agent UI
# doesn't redo them.
mkdir "$tmp/melpazoid"
cp -R "$MELPAZOID/Makefile" "$MELPAZOID/docker" "$MELPAZOID/melpazoid" "$tmp/melpazoid/"
after='RUN emacs --script $WORKSPACE/_requirements.el'
awk -v after="$after" '
  { print }
  $0 == after {
    print "COPY _agent-ui.el $WORKSPACE"
    print "RUN emacs --script $WORKSPACE/_agent-ui.el"
    found = 1
  }
  END { exit !found }' "$MELPAZOID/docker/Dockerfile" >"$tmp/melpazoid/docker/Dockerfile" ||
  { echo "melpazoid.sh: no '$after' in melpazoid's Dockerfile to install Agent UI after" >&2; exit 2; }
# The copy's Dockerfile also gets Emacs's source from another mirror when
# mirrors.kernel.org fails: from GitHub's runners it often doesn't answer
# (curl giving up after 135 s) or breaks off, and tar then fails the image's
# build. Each mirror tried thrice, 20 s at most to connect. melpazoid's
# download changed: its own kept, said.
python3 - "$tmp/melpazoid/docker/Dockerfile" <<'EOF'
import sys
path = sys.argv[1]
old = 'curl -fsSL https://mirrors.kernel.org/gnu/emacs/emacs-${EMACS_VERSION}.tar.gz | tar -xz -C /tmp'
new = ('for mirror in https://mirrors.kernel.org/gnu https://ftpmirror.gnu.org https://ftp.gnu.org/gnu; do'
       ' curl -fsSL --connect-timeout 20 --retry 2 --retry-all-errors -o /tmp/emacs.tar.gz'
       ' "$mirror/emacs/emacs-${EMACS_VERSION}.tar.gz" && break; done'
       ' && tar -xzf /tmp/emacs.tar.gz -C /tmp')
with open(path, encoding='utf-8') as f:
    text = f.read()
if old in text:
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text.replace(old, new, 1))
else:
    print("melpazoid.sh: melpazoid's Dockerfile gets Emacs's source another way: its own kept", file=sys.stderr)
EOF
cat >"$tmp/melpazoid/_agent-ui.el" <<EOF
;; Agent UI, after MELPA's packages (_requirements.el): its
;; Package-Requires are there already.
(setq load-file-name nil)
(require 'package)
(add-to-list 'package-archives '("melpa" . "http://melpa.org/packages/"))
(package-initialize)
(setq package-install-upgrade-built-in t)
(message "Installing agent-ui $version from its working copy ($hash)")
(let ((tar (make-temp-file "agent-ui" nil ".tar")))
  (url-copy-file "http://$AGENT_UI_HOST:$PORT/$pkg.tar" tar t)
  (package-install-file tar))
EOF

# melpazoid run as its Makefile runs it, its image's setup (_requirements.el)
# installing Agent UI's Package-Requires with the package's.
cat >"$tmp/run.py" <<EOF
import os, sys
from pathlib import Path
sys.path.insert(0, os.path.join(os.getcwd(), 'melpazoid'))
import melpazoid
written = melpazoid._write_requirements
def with_agent_ui(name, files):
    written(name, [*files, Path('$tmp/$pkg/agent-ui.el')])
melpazoid._write_requirements = with_agent_ui
# Its entry point: main() now (no arguments: RECIPE and LOCAL_REPO from the
# environment, as before), _main() in its older versions.
sys.argv = sys.argv[:1]
(getattr(melpazoid, 'main', None) or melpazoid._main)()
sys.exit(melpazoid._return_code())
EOF

(cd "$tmp" && exec python3 -m http.server "$PORT" --bind 0.0.0.0 >/dev/null 2>&1) &
server=$!
sleep 1

# PYTHONHASHSEED: melpazoid writes Package-Requires from a set, in another
# order each run otherwise, and Docker would redo MELPA's step each time.
# Its Docker through scripts/melpazoid-docker.sh: a failing build of its
# image shows Docker's output and is tried again (a DOCKER given, podman, is
# the one it runs).
docker=${DOCKER:-docker}
cd "$tmp/melpazoid"
LOCAL_REPO="$ROOT" RECIPE="$RECIPE" EXIST_OK=${EXIST_OK:-false} WARN_IS_ERROR=${WARN_IS_ERROR:-true} \
  MELPAZOID_DOCKER="$docker" DOCKER="$ROOT/scripts/melpazoid-docker.sh" \
  PYTHONHASHSEED=0 python3 "$tmp/run.py"
