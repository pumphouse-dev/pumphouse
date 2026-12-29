# Costs

This records what the installation costs while idle, and what a change costs. It uses the [estimates in the spec](changes/0000/spec.md#expected-monthly-cost) as its starting point.

**Still open:** a full day of idle billing data. The figures below come from what each pod requested on 2026-12-29 and Google's list prices for `us-central1` on the same day, read from the Cloud Billing catalog. Compare them with the billing report once the installation has been idle for a day, and record the result [here](#a-day-of-idle-billing).

## Idle, with one preview awake

A month is 730 hours. Autopilot charges for what pods request, not for what they use.

| Item | Requested | Memory in use | Per month |
| ---- | --------- | ------------- | --------- |
| Tunnel (`cloudflared`) | 0.05 CPU, 128 MiB | 20 MiB | $2.08 |
| Router (Caddy) | 0.05 CPU, 128 MiB | 19 MiB | $2.08 |
| App, on Spot | 0.1 CPU, 512 MiB | 197 MiB | $1.55 |
| Controller, on Spot | 0.05 CPU, 256 MiB | 131 MiB | $0.76 |
| Outbound proxy, on Spot | 0.05 CPU, 128 MiB | 20 MiB | $0.62 |
| One preview, standing in for a production site | 0.05 CPU, 256 MiB | 63 MiB (Python) | $2.56 |
| Node addresses: two standard and one Spot | | | $5.48 |
| Database disk, 10 GB | | | $1.00 |
| Signing key, secrets, stored images, and state | 0.45 GB of images | | Less than $1 |
| Network traffic to the internet | | | About $0, because the first GiB is free |
| Cluster management | | | $73, covered by the monthly credit |
| **Total** | | | **About $17** |

This is under the limit of $25. Node addresses are the largest item that the spec's table leaves out. Each node has one, and the pods need three nodes: a standard one, a Spot one, and one for gVisor. The first standard address is free. If the pods spread over more nodes, each adds up to $3.65.

## Work

| Item | Cost |
| ---- | ---- |
| Open preview, per day | $0.08 |
| Sandbox, per hour | $0.02 |
| Runner, per hour | $0.01 |
| Gemini, for the Python sample from intent to preview | $0.91 |
| Gemini, for the TypeScript sample from intent to preview | $1.19 |

The TypeScript change includes one rejected intent, and the Python change one extra build plan. Code took most of the cost in both: $0.57 and $0.83.

## A day of idle billing

Not recorded yet. In the Google Cloud console, open **Billing → Reports**, filter to the project, and group by SKU for one full idle day. Multiply by 30.4, and leave out the cluster fee that the credit covers.
