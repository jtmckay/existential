# qmd-library: a second qmd, for reference text too big for the workspace's (Wikipedia
# from a Kiwix ZIM file), with its index on this host's disk and its embedding on the GPU.
# Upstream: https://github.com/tobi/qmd (MIT), installed from npm at a pinned version,
# as ai/qmd is. node-llama-cpp's CUDA build needs the CUDA runtime, which NVIDIA's apt
# repository has for Debian 12; the search container never loads it (QMD_FORCE_CPU).
# @openzim/libzim reads the ZIM file for zim-to-md.ts.
# The ZIM reader compiles a native addon: built in the full image, which has a compiler.
FROM docker.io/library/node:24.22.1-bookworm AS zim
WORKDIR /opt/zim
RUN npm install --no-save @openzim/libzim@4.7.0 && npm cache clean --force

FROM docker.io/library/node:24.22.1-bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl \
    && curl -fsSLo /tmp/keyring.deb https://developer.download.nvidia.com/compute/cuda/repos/debian12/x86_64/cuda-keyring_1.1-1_all.deb \
    && dpkg -i /tmp/keyring.deb && rm /tmp/keyring.deb \
    && apt-get update && apt-get install -y --no-install-recommends cuda-cudart-12-8 libcublas-12-8 \
    && rm -rf /var/lib/apt/lists/* \
    && npm install -g @tobilu/qmd@2.8.3 && npm cache clean --force
ENV LD_LIBRARY_PATH=/usr/local/cuda/lib64
COPY --from=zim /opt/zim /opt/zim
# Index, config and models live in /cache, for the server and `docker exec` alike.
ENV HOME=/cache XDG_CACHE_HOME=/cache XDG_CONFIG_HOME=/cache/config
COPY zim-to-md.ts /opt/zim/zim-to-md.ts
COPY --chmod=755 entrypoint.sh /entrypoint.sh
ENTRYPOINT ["/entrypoint.sh"]
