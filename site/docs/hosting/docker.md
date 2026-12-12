---
service: hosting/docker-daemon
sidebar_position: 3
---

# Docker

- Source: https://github.com/moby/moby
- License: [Apache 2.0](https://www.apache.org/licenses/LICENSE-2.0)
- Alternatives: Podman, Kubernetes, k3s

Install using the [official Docker guide](https://docs.docker.com/engine/install/ubuntu/) (NOT via Snap).

## Network

`docker compose up` creates the `exist` network and owns it: never create it by hand. It is a
plain single-host bridge network, not an overlay, and not encrypted.

## Privileged Port Error

To allow binding to ports like 80 without root, add to `/etc/sysctl.conf`:

```
net.ipv4.ip_unprivileged_port_start=80
```

Apply immediately:

```bash
sudo sysctl -w net.ipv4.ip_unprivileged_port_start=80
```

## Log Rotation

Every container of the stack already has its log capped (3 × 10 MB, written into each service by
`./existential.sh`). For other containers on the host, `hosting/docker-daemon/daemon.json` sets
Docker's default to 50 MB × 3 files:

```bash
./existential.sh run docker-daemon log-rotation
```

It merges into any existing `/etc/docker/daemon.json` (an NVIDIA host keeps its `runtimes`
block) and then offers to restart the daemon — the log settings only apply to containers
created after the restart.
