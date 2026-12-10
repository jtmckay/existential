FROM debian:bookworm-slim
# Third-party binaries installed as root. Each is pinned to a version AND
# verified against a checksum recorded here, because a version alone only says
# what we asked for, not what we got. Bumping any of these means bumping its
# checksum in the same commit — get it from the vendor:
#   rclone  https://github.com/rclone/rclone/releases/download/v<V>/SHA256SUMS
#   yq      https://github.com/mikefarah/yq/releases/download/v<V>/checksums
#   node    https://nodejs.org/dist/v<V>/SHASUMS256.txt
#
# ARG, not ENV, and that is load-bearing: rclone reads every RCLONE_* variable in
# its environment as a flag override, so a persisted `RCLONE_VERSION=1.75.1`
# lands on its boolean --version flag and every rclone call in the container
# dies with "invalid argument for --version". ARG is build-scope only, so
# nothing leaks into the running container. None of these is needed at runtime.
ARG NODE_VERSION=24.22.1
ARG NODE_SHA256=6c172a9ab6718f7b801fb5a7bd486af2ee5e32758086a04b84fcce2aa77095e6
ARG RCLONE_VERSION=1.75.1
ARG RCLONE_SHA256=09c9f7606ed9e31eecc1eec26a89992cf2931a8d2d1a5f0ae2bb1c11630ffb15
ARG YQ_VERSION=4.44.3
ARG YQ_SHA256=a2c097180dd884a8d50c956ee16a9cec070f30a7947cf4ebf87d5f36213e9ed7
# Pinned by tag: bump it deliberately, with decree-go's (docker-compose.exist.yml) on the same minor. The
# release's own install.sh fetches its static binary and checks its sha256.
ARG DECREE_TAG=v0.6.3
# Claude Code, which `ai` in lib/ai.sh calls: machines that need an agent
# use it (lib/agent.sh). Pinned, and its updater is off below, so a
# run never changes the CLI under it; bump it here.
ARG CLAUDE_CODE_VERSION=2.1.310
# pi (pi.dev), the agent on the stack's own chat model: machines reach it through
# lib/pi.sh, and code-server's terminal shares this image. Pinned,
# --ignore-scripts like its own install docs, and nothing updates it at runtime.
ARG PI_VERSION=1.4.0
# opencode, the other agent code-server's terminal ships, on the stack's model.
ARG OPENCODE_VERSION=1.19.6
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        poppler-utils curl jq dnsutils xz-utils fzf rsync openssh-client \
        postgresql-client default-mysql-client sqlite3 gnupg ca-certificates \
        git python3 tmux \
    && curl -fsSL "https://github.com/rclone/rclone/releases/download/v${RCLONE_VERSION}/rclone-v${RCLONE_VERSION}-linux-amd64.deb" \
        -o /tmp/rclone.deb \
    && echo "${RCLONE_SHA256}  /tmp/rclone.deb" | sha256sum -c - \
    && dpkg -i /tmp/rclone.deb \
    && rm /tmp/rclone.deb \
    && curl -fsSL https://www.mongodb.org/static/pgp/server-7.0.asc \
        | gpg --dearmor -o /usr/share/keyrings/mongodb-org-7.0.gpg \
    && echo "deb [signed-by=/usr/share/keyrings/mongodb-org-7.0.gpg] https://repo.mongodb.org/apt/debian bookworm/mongodb-org/7.0 main" \
        > /etc/apt/sources.list.d/mongodb-org-7.0.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends mongodb-database-tools \
    && apt-get autoremove -y \
    && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL "https://github.com/mikefarah/yq/releases/download/v${YQ_VERSION}/yq_linux_amd64" \
        -o /usr/local/bin/yq \
    && echo "${YQ_SHA256}  /usr/local/bin/yq" | sha256sum -c - \
    && chmod +x /usr/local/bin/yq \
    && curl -fsSL "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" \
        -o /tmp/node.tar.xz \
    && echo "${NODE_SHA256}  /tmp/node.tar.xz" | sha256sum -c - \
    && tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1 \
    && rm /tmp/node.tar.xz \
    && npm install -g npm@11.16.0 \
    && npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
    && npm install -g --ignore-scripts "@earendil-works/pi-coding-agent@${PI_VERSION}" \
    && npm install -g "opencode-ai@${OPENCODE_VERSION}" \
    && curl -fsSL "https://github.com/jtmckay/decree/releases/download/${DECREE_TAG}/install.sh" \
        -o /tmp/decree-install.sh \
    && XDG_BIN_HOME=/usr/local/bin sh /tmp/decree-install.sh "${DECREE_TAG}" \
    && rm /tmp/decree-install.sh \
    && rm -rf /var/lib/apt/lists/*
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml /opt/decree/
# Reproducible, integrity-checked install via pnpm (version pinned by package.json's
# packageManager field, provisioned by corepack). The committed pnpm-lock.yaml pins the
# full tree; --frozen-lockfile fails the build if package.json drifts from it. pnpm runs
# NO dependency build scripts except the allowlist in pnpm-workspace.yaml's
# `allowBuilds` (better-sqlite3, esbuild) — pnpm 11 reads that setting there, not
# from a "pnpm" field in package.json. Closes the install-script supply-chain
# hole that `npm install` left open. node-linker=hoisted (.npmrc) keeps the
# flat node_modules layout that NODE_PATH below relies on.
RUN cd /opt/decree \
    && corepack enable \
    && pnpm install --frozen-lockfile --prod
ENV NODE_PATH=/opt/decree/node_modules
ENV PATH=/opt/decree/node_modules/.bin:$PATH
# code-server's entrypoint installs claude and opencode at runtime via `npm i -g`
# (the decree daemons install nothing — they reach models over HTTP). That
# container runs as the dynamic host user (EXIST_PUID — any
# uid), but the image's default HOME (/root) and global prefix (/usr/local) are
# root-owned, so npm's cache and install both fail with EACCES. Point HOME, the
# npm cache, and the npm global prefix at a world-writable dir (0777, since the
# uid:gid is not known at build time) and put its bin on PATH. Placed after the
# build's root-run npm/pnpm steps so only the runtime install uses these paths.
# Claude Code sends nothing it does not need to: no telemetry, error reports or
# self-update. code-server passes its own copy the first two.
ENV DISABLE_TELEMETRY=1 DISABLE_ERROR_REPORTING=1 DISABLE_AUTOUPDATER=1
ENV HOME=/home/decree \
    NPM_CONFIG_CACHE=/home/decree/.npm \
    NPM_CONFIG_PREFIX=/home/decree/.npm-global
ENV PATH=/home/decree/.npm-global/bin:$PATH
RUN mkdir -p /home/decree/.npm /home/decree/.npm-global \
    && chmod -R 0777 /home/decree
# /etc/passwd has no entry for EXIST_PUID (unknown at build time, same reason
# as the 0777 above) — OpenSSH's getpwuid() lookup hard-refuses to run at all
# without one ("No user exists for uid N"), which breaks notes-pull's
# ssh/rsync path entirely. World-writable so entrypoint.sh (already running
# as the non-root runtime uid by then, never root) can append its own line.
RUN chmod 0666 /etc/passwd
# /etc/profile unconditionally overwrites PATH for non-root login shells
# (code-server's integrated terminal launches one), dropping the npm-global
# dir set above. profile.d runs after that reset, so re-prepend it there too.
RUN printf 'PATH=/home/decree/.npm-global/bin:/opt/decree/node_modules/.bin:$PATH\nexport PATH\n' \
    > /etc/profile.d/npm-global.sh
# `tmx` for every login shell (code-server's terminal, `bash -lc`), from the one copy
# services.md points at.
COPY tmx.sh /etc/profile.d/tmx.sh
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
# What runs beside the daemon (entrypoint.sh), part of the image, not of a project.
COPY file-handlers.ts attention-notify.sh /usr/local/lib/exist/
RUN chmod +x /usr/local/bin/entrypoint.sh
# A daemon service runs from the folder holding its .decree/ (no DECREE_DIR), or it
# dies with "not inside a decree project": automation-backup from /work,
# automation from /workspace (its working_dir).
WORKDIR /work
# Liveness for the no-network decree daemons (automation, automation-backup).
# After entrypoint.sh `exec decree daemon`, PID 1's comm is "decree". A stale
# or mis-built image (no ENTRYPOINT → base CMD "bash") fails this check, and a
# dead daemon stops being PID 1 — both surface as (unhealthy) in `docker ps`.
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
    CMD grep -q decree /proc/1/comm || exit 1
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
