---
sidebar_position: 4
---

# Host API

- Source: https://github.com/jtmckay/decree-go
- Container: `automation-host-api`, on the host's `:8801`, behind the fleet secret

The host's own API: [decree-go](../plugins/http.md), pulled as an image, in front of the
host's decree project (the checkout's `.decree`), as the [automation API](./api.md) is in
front of the workspace's. Its endpoints are `.decree/decree-go.yml`, the host's own, to which
each host plugin adds its own. It runs no work itself and writes nothing: a request becomes a
message through the [host daemon](../hosting/host-daemon.md)'s socket, and the host daemon
runs it.

Its one use so far is a GPU box's leases: another host's fleet lib asks it for the card
(`POST /gpu/<mode>/<client>`), and the box's `lease_gpu` carries the lease out. The controller
never runs it; its API is the [model gateway](../ai/model-gateway.md).

## Turn it on

On a GPU box:

```bash
./existential.sh run fleet api
```

That turns it on (`EXIST_IS_SERVICES_AUTOMATION_HOST_API=true`), writes its config once and
starts it. It is `restart: unless-stopped`, so it comes back with the container engine after a
reboot. Anywhere else, `./existential.sh service on automation-host-api`.

After a new fleet secret (`./existential.sh run fleet join`), it is recreated so it takes it.

## Check it

```bash
./existential.sh test automation      # /healthz, and a request without the secret refused
docker logs automation-host-api
```

Telemetry: none; it sends nothing anywhere.
