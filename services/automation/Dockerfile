FROM docker.io/library/debian:bookworm-slim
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
ARG DECREE_TAG=v0.6.4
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
# The host's container engine, for automation-host, which reaches it through its socket
# (entrypoint.sh puts the matching client on PATH): podman-remote and podman-compose for
# podman, the same versions the stack's hosts run (podman-compose's labels must match the
# ones that made the containers); the docker CLI and its compose plugin for docker.
#   podman          https://github.com/containers/podman/releases/download/v<V>/shasums
#   podman-compose  https://pypi.org/pypi/podman-compose/<V>/json (the wheel's sha256)
#   docker          https://download.docker.com/linux/static/stable/x86_64/docker-<V>.tgz (sha256 of it)
#   docker compose  https://github.com/docker/compose/releases/download/v<V>/docker-compose-linux-x86_64.sha256
ARG PODMAN_VERSION=6.1.3
ARG PODMAN_SHA256=23ee4f71873810a864389b78ffe0d7536296432bb96d0c2acfbbfc7d50ee9c1b
ARG PODMAN_COMPOSE_VERSION=1.6.0
ARG PODMAN_COMPOSE_SHA256=98e48af25d44c10ecef948163bfcca002e32aa8bbb7e66593fbd4faff7270c30
ARG DOCKER_VERSION=29.10.2
ARG DOCKER_SHA256=6813af07af22b513006ef8c5a06ce9de8e19342274fdd300999ebd11ef5501d9
ARG DOCKER_COMPOSE_VERSION=5.8.1
ARG DOCKER_COMPOSE_SHA256=cf2713394ca63900da5d00e0be12045634cea93a504e1ab2f2ae24eed7f2d359
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        poppler-utils curl jq dnsutils xz-utils fzf rsync openssh-client \
        postgresql-client default-mysql-client sqlite3 gnupg ca-certificates \
        git python3 python3-yaml python3-dotenv tmux \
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
    && mkdir -p /usr/local/lib/exist/podman /usr/local/lib/exist/docker /usr/local/lib/docker/cli-plugins \
    && curl -fsSL "https://github.com/containers/podman/releases/download/v${PODMAN_VERSION}/podman-remote-static-linux_amd64.tar.gz" \
        -o /tmp/podman.tgz \
    && echo "${PODMAN_SHA256}  /tmp/podman.tgz" | sha256sum -c - \
    && tar -xzf /tmp/podman.tgz -C /tmp \
    && install -m 0755 /tmp/bin/podman-remote-static-linux_amd64 /usr/local/lib/exist/podman/podman \
    && rm -rf /tmp/podman.tgz /tmp/bin \
    && curl -fsSL "https://files.pythonhosted.org/packages/py3/p/podman-compose/podman_compose-${PODMAN_COMPOSE_VERSION}-py3-none-any.whl" \
        -o /tmp/podman_compose.whl \
    && echo "${PODMAN_COMPOSE_SHA256}  /tmp/podman_compose.whl" | sha256sum -c - \
    && python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extract("podman_compose.py", sys.argv[2])' \
        /tmp/podman_compose.whl /usr/local/lib/exist/podman \
    && printf '#!/usr/bin/python3\nimport sys\nsys.path.insert(0, "/usr/local/lib/exist/podman")\nfrom podman_compose import main\nsys.exit(main())\n' \
        > /usr/local/lib/exist/podman/podman-compose \
    && chmod 0755 /usr/local/lib/exist/podman/podman-compose \
    && rm /tmp/podman_compose.whl \
    && curl -fsSL "https://download.docker.com/linux/static/stable/x86_64/docker-${DOCKER_VERSION}.tgz" -o /tmp/docker.tgz \
    && echo "${DOCKER_SHA256}  /tmp/docker.tgz" | sha256sum -c - \
    && tar -xzf /tmp/docker.tgz -C /tmp docker/docker \
    && install -m 0755 /tmp/docker/docker /usr/local/lib/exist/docker/docker \
    && rm -rf /tmp/docker.tgz /tmp/docker \
    && curl -fsSL "https://github.com/docker/compose/releases/download/v${DOCKER_COMPOSE_VERSION}/docker-compose-linux-x86_64" \
        -o /usr/local/lib/docker/cli-plugins/docker-compose \
    && echo "${DOCKER_COMPOSE_SHA256}  /usr/local/lib/docker/cli-plugins/docker-compose" | sha256sum -c - \
    && chmod 0755 /usr/local/lib/docker/cli-plugins/docker-compose \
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
# The host engine's client, linked here by entrypoint.sh (whichever socket is mounted), so a
# `docker exec` shell finds it too. World-writable for the same reason as above.
RUN mkdir -p /usr/local/lib/exist/bin && chmod 0777 /usr/local/lib/exist/bin
ENV PATH=/usr/local/lib/exist/bin:$PATH
# `podman compose` is podman-compose, which made the stack's containers: left to choose, it
# takes the docker compose plugin, which does not know them and fails on their names.
ENV PODMAN_COMPOSE_PROVIDER=/usr/local/lib/exist/podman/podman-compose PODMAN_COMPOSE_WARNING_LOGS=false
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
# dies with "not inside a decree project": automation-host from the checkout (its
# working_dir), automation from /workspace.
WORKDIR /work
# Liveness for the no-network decree daemons (automation, automation-host).
# After entrypoint.sh `exec decree daemon`, a process named "decree" runs: PID 1, or
# the init's child under compose's `init: true`. A stale or mis-built image (no
# ENTRYPOINT → base CMD "bash") fails this check, and so does a dead daemon — both
# surface as (unhealthy) in `docker ps`.
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
    CMD grep -qsx decree /proc/[0-9]*/comm || exit 1
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
