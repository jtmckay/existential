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

It has three uses. On a GPU box it serves the leases: another host's fleet lib asks it for the
card (`POST /gpu/<mode>/<client>`), and the box's `lease_gpu` carries the lease out. On the
controller it serves `fleet_registry`, what every host offers: each host's `report_host` sends
its offers (`POST /fleet/offer/<host>`) and every host reads them (`GET /fleet/offers`, a file
served with no run), through the controller's Caddy at `https://model-gateway.<domain>/fleet/`.
`run fleet controller` turns it on there. And on the controller it serves the [fleet
orders](../hosting/controller-and-workers.md#fleet-orders) every host fetches (`GET /fleet/orders`).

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
