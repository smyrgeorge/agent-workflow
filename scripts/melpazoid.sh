#!/usr/bin/env bash
# melpazoid <https://github.com/riscy/melpazoid>: the checks MELPA's reviewers
# run on a recipe (its build, package-lint, byte-compile, checkdoc, and its
# own), in a container with the newest Emacs, as `make melpazoid` and CI run
# them.
#
# Agent UI, which Agent workflow is built on, isn't on MELPA yet: melpazoid
# would leave it out of its image, and nothing of Agent workflow compiles
# without it. So it's installed there first, from AGENT_UI (a working copy,
# default .deps/agent-ui, `make deps' clones it): made into a package's tar,
# served to the image's build over HTTP for the time it takes, installed
# with package.el before the rest of Package-Requires (from MELPA). Gone
# once Agent UI is on MELPA.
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
# Its hash in the image's setup: Docker's cache keeps no Agent UI older than
# the working copy's.
hash=$(shasum -a 256 "$tmp/$pkg.tar" | cut -c1-12)

(cd "$tmp" && exec python3 -m http.server "$PORT" --bind 0.0.0.0 >/dev/null 2>&1) &
server=$!
sleep 1

# melpazoid run as its Makefile runs it, its image's setup (_requirements.el)
# installing Agent UI first.
cat >"$tmp/run.py" <<EOF
import os, sys
sys.path.insert(0, os.path.join(os.getcwd(), 'melpazoid'))
import melpazoid
written = melpazoid._write_requirements
def with_agent_ui(name, files):
    written(name, files)
    with open('_requirements.el', encoding='utf-8') as f:
        text = f.read()
    install = (
        '\n(message "Installing agent-ui $version from its working copy ($hash)")\n'
        '(let ((tar (make-temp-file "agent-ui" nil ".tar")))\n'
        '  (url-copy-file "http://$AGENT_UI_HOST:$PORT/$pkg.tar" tar t)\n'
        '  (package-install-file tar))\n'
    )
    marker = "(package-install 'package-lint)\n"
    with open('_requirements.el', 'w', encoding='utf-8') as f:
        f.write(text.replace(marker, marker + install, 1))
melpazoid._write_requirements = with_agent_ui
# Its entry point: main() now (no arguments: RECIPE and LOCAL_REPO from the
# environment, as before), _main() in its older versions.
sys.argv = sys.argv[:1]
(getattr(melpazoid, 'main', None) or melpazoid._main)()
sys.exit(melpazoid._return_code())
EOF

cd "$MELPAZOID"
LOCAL_REPO="$ROOT" RECIPE="$RECIPE" EXIST_OK=${EXIST_OK:-false} WARN_IS_ERROR=${WARN_IS_ERROR:-true} \
  python3 "$tmp/run.py"
