# The image `make test' runs the tests in on a Mac (scripts/test-docker.sh
# builds it, and says when it uses another): Debian with Emacs built from
# GNU's release, as Debian's is older, and the programs the tests run. The
# same file in agent-ui, agent-workflow, agent-workspace and
# agent-workspace-telegram, so one image does for the four.
#
# Emacs has X and the image libraries (tests read a drawing's size), no
# toolkit: a graphical frame isn't opened. What's downloaded is pinned, its
# sha256 checked: a version and its sums change together.
FROM debian:trixie-slim AS emacs
ARG EMACS_VERSION=31.1
ARG EMACS_SHA256=1da5790d9580c81932b5bf700633114468da7b3412d69faa767daebf974f4586
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential pkg-config curl ca-certificates xz-utils libx11-dev libxpm-dev libxft-dev \
      libpng-dev libjpeg-dev libgif-dev libtiff-dev libwebp-dev librsvg2-dev libcairo2-dev \
      libharfbuzz-dev libgnutls28-dev libxml2-dev libncurses-dev libsqlite3-dev libgmp-dev \
      libtree-sitter-dev zlib1g-dev
RUN set -e; \
    for mirror in https://ftpmirror.gnu.org https://ftp.gnu.org/gnu https://mirrors.kernel.org/gnu; do \
      curl -fsSL --connect-timeout 20 --retry 2 --retry-all-errors -o /tmp/emacs.tar.xz \
        "$mirror/emacs/emacs-$EMACS_VERSION.tar.xz" && break; \
    done; \
    echo "$EMACS_SHA256  /tmp/emacs.tar.xz" | sha256sum -c -; \
    tar -xf /tmp/emacs.tar.xz -C /tmp; cd "/tmp/emacs-$EMACS_VERSION"; \
    ./configure --prefix=/usr/local --with-x-toolkit=no --with-cairo --with-rsvg --with-webp \
      --with-tree-sitter --with-sqlite3 --with-modules --with-native-compilation=no; \
    make -j"$(nproc)"; make install

FROM debian:trixie-slim
ENV LANG=C.UTF-8 LC_ALL=C.UTF-8 HOME=/root
RUN apt-get update && apt-get install -y --no-install-recommends \
      bash ca-certificates curl git jq librsvg2-bin lsof make nodejs perl procps python3 \
      libx11-6 libsm6 libice6 libxpm4 libxft2 libxrender1 libxfixes3 libxi6 libxinerama1 libxrandr2 libxext6 \
      libpng16-16t64 libjpeg62-turbo libgif7 libtiff6 libwebp7 libwebpdemux2 librsvg2-2 libcairo2 \
      libharfbuzz0b libgnutls30t64 libxml2 libncurses6 libsqlite3-0 libgmp10 libtree-sitter0.22 zlib1g \
    && rm -rf /var/lib/apt/lists/*
# Beads (agent-workspace's issues).
ARG BD_VERSION=1.4.2
RUN set -e; arch=$(dpkg --print-architecture); \
    case $arch in \
      amd64) sum=14b7d8edd3c45a1799f45bdfdfcf1a57dd85a83ec05432d9bcc8f4eb434d676b ;; \
      arm64) sum=984bb87255cba294343b22cc2e783531edf2e08842a1eb4b5568313dd80f3318 ;; \
      *) echo "no bd for $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 5 --retry-delay 5 --retry-all-errors -o /tmp/bd.tar.gz \
      "https://github.com/gastownhall/beads/releases/download/v$BD_VERSION/beads_${BD_VERSION}_linux_$arch.tar.gz"; \
    echo "$sum  /tmp/bd.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/bd.tar.gz -C /tmp; \
    install "$(find /tmp -name bd -type f | head -1)" /usr/local/bin/bd; rm -rf /tmp/*; bd --version
COPY --from=emacs /usr/local /usr/local
# Every library it needs is there.
RUN ! ldd /usr/local/bin/emacs | grep 'not found' && emacs --batch -Q --eval '(princ (emacs-version))'
