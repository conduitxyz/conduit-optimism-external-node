![Conduit](logo.png)

# Conduit Node

Conduit provides fully-managed, production-grade rollups on Ethereum. We highly recommend using a Conduit RPC for the fastest and most reliable experience, visit the [Conduit App](https://app.conduit.xyz/nodes) to create your very own RPC.

This repository contains the relevant Docker builds to run your own node on OP Stack networks deployed via Conduit using `op-reth` and `op-node`.

[![Website conduit.xyz](https://img.shields.io/website-up-down-green-red/https/conduit.xyz.svg)](https://conduit.xyz)
[![Status](https://img.shields.io/badge/status-up-green)](https://status.conduit.xyz/)
[![Blog](https://img.shields.io/badge/blog-up-green)](https://conduit.xyz/blog)
[![Docs](https://img.shields.io/badge/docs-up-green)](https://docs.conduit.xyz/overview)
[![Twitter Conduit](https://img.shields.io/twitter/follow/conduitxyz?style=social)](https://twitter.com/conduitxyz)

## Prerequisites

- Docker and Docker Compose
- `make`
- `jq`
- `curl` and `bc`
- Google Cloud CLI with `gcloud storage`, required when restoring snapshots

## Hardware Requirements

| Resource | Minimum | Recommended |
|----------|---------|-------------|
| CPU | 4 cores | 8+ cores |
| RAM | 16 GB | 32 GB |
| Storage (full mode) | 250 GB SSD | 500 GB+ NVMe SSD |
| Storage (archive mode) | 500 GB SSD | 1 TB+ NVMe SSD |

Disk use grows with chain history and activity. Size the disk to at least twice the snapshot you restore from; `make setup` prints the snapshot size. Full-node data is typically 2–5x smaller than archive data for the same chain.

## Node Mode

**The node runs `op-reth` with `op-node` in execution-layer sync mode.** Set `NODE_MODE` in `.env` **before** running `make setup`:

| `NODE_MODE` | `op-reth` config | Keeps | Snapshot |
|-------------|------------------|-------|----------|
| `archive` (default) | No pruning | All state history, transaction lookups and receipts | `<network-slug>/latest.tar` |
| `full` | `[prune]` section in `config/reth.toml` | The most recent 100,000 blocks of state history, transaction lookups and receipts | `<network-slug>/full/latest.tar` |

Full mode uses the same prune settings as Conduit's own full nodes: account and storage history, transaction lookups and receipts are kept for the latest 100,000 blocks, and sender recovery data is pruned. Blocks and transactions are kept for the whole chain.

**Choose `full`** if you need to follow the chain tip, serve current-state RPC (`eth_call` on `latest`, balances, sending transactions), and look up recent transactions, receipts and logs.

**Choose `archive`** if you need state at old blocks (`eth_call`, `eth_getBalance` or tracing against a historical block number), or receipts, logs and `eth_getTransactionByHash` older than 100,000 blocks.

`make setup` writes the prune settings into `config/reth.toml` based on `NODE_MODE`. Changing `NODE_MODE` later has no effect until you rerun `make setup`.

### Switching modes

A pruned database cannot be turned back into an archive one, and starting a full node from an archive snapshot is not supported. To switch, run `make clean`, change `NODE_MODE`, and run `make setup` again.

### Full-node snapshots

With `NODE_MODE=full` and `SNAPSHOT_ENABLED=true`, `make setup` restores `gs://conduit-networks-snapshots/<network-slug>/full/latest.tar`. Full-node snapshots are not yet published for every network. If none exists for your network, setup stops with an error. You can then either set `SNAPSHOT_ENABLED=false` and sync the full node from genesis (slower, and it needs L1 and DA to serve the full history), or run in archive mode.

### Closing a gap

If the node is stopped or falls behind, it catches up through its **execution
layer**, not its consensus layer; `op-node` v1.19.1 removed the request/response
CL sync client. That means `op-reth` needs an execution-layer peer to fetch the
missing range from.

`make setup` writes `config/reth.toml` with Conduit's EL peer for the network, and
the compose files pass it via `--config`. Nothing else here gives `op-reth` a
peer, so if that file has no entry, a node that falls behind can only re-derive
the gap from L1/DA: slow, and impossible on alt-DA networks once the data has
passed its retention window.

Two things worth knowing:

- **The peer retains a rolling window, not full history.** It closes gaps; it does
  not bootstrap a node from genesis. Start a fresh node from a snapshot
  (`SNAPSHOT_ENABLED=true`), then the peer keeps it current.
- **Not every network publishes one.** `make setup` says so if it does not, and
  writes an empty list. Following the chain tip is unaffected either way.

### Following the tip

`op-node` follows the chain tip over CL gossip from a single static peer
(`OP_NODE_P2P_STATIC`, written by `make setup`). On networks where Conduit's
EL peer is deployed, the same host serves both layers: CL gossip on 9222 and
the EL devp2p listener on 30303. There is no discovery network for external
nodes; the static peer is the only CL connectivity the node has.

## Image Versions

Default Docker image versions (can be overridden in `.env`):

| Variable | Default |
|----------|---------|
| `OP_RETH_IMAGE` | `ghcr.io/conduitxyz/conduit-op-reth` |
| `OP_RETH_VERSION` | `v2.5.1` |
| `OP_NODE_VERSION` | `v1.19.11` |
| `CELESTIA_DA_SERVER_VERSION` | `0.12.0` |
| `EIGENDA_PROXY_VERSION` | `2.7.0` |

All execution services use `${OP_RETH_IMAGE}:${OP_RETH_VERSION}`.

## Required Environment Variables

Before starting, configure these in your `.env` file:

| Variable | Description |
|----------|-------------|
| `OP_NODE_L1_ETH_RPC` | L1 Ethereum RPC URL |
| `OP_NODE_L1_BEACON` | L1 Beacon chain RPC URL |
| `L2_REMOTE_RPC` | Remote L2 RPC used by `make status` for sync comparison |
| `NODE_MODE` | `archive` (default) or `full`; set before `make setup`. See [Node Mode](#node-mode) |
| `GCP_PROJECT` | Google Cloud billing project used by `gcloud storage` for requester-pays snapshot downloads; defaults to the active `gcloud` project when unset |
| `RETH_HISTORICAL_RPC` | Optional pre-bedrock historical RPC for migration networks |
| `RETH_HISTORICAL_RPC_BLOCK` | Historical RPC cutoff block for Ronin (`55577500`) and Saigon (`45528550`); used with `RETH_HISTORICAL_RPC` |

**Note:** `L2_REMOTE_RPC` is automatically set by `make setup`. For production usage, create an API key in the [Conduit application](https://app.conduit.xyz/nodes) and append it to the URL:
```
L2_REMOTE_RPC=https://rpc-<network-slug>.t.conduit.xyz/<api-key>
```

**Note:** For migration networks, if the node needs pre-bedrock historical data, set `RETH_HISTORICAL_RPC` to an RPC endpoint that can serve it and uncomment the `--rollup.historicalrpc=${RETH_HISTORICAL_RPC}` line in the applicable Compose file. For Ronin and Saigon, also set `RETH_HISTORICAL_RPC_BLOCK` and uncomment the `--rollup.historicalrpc.block=${RETH_HISTORICAL_RPC_BLOCK}` line. Leave these lines commented for other chains.

#### Important 
Snapshot restores stream from a requester-pays Google Cloud Storage bucket into `./data`. Set `GCP_PROJECT` in `.env`, export it, or configure an active `gcloud` project before enabling `SNAPSHOT_ENABLED=true`. The authenticated Google Cloud account also needs the `roles/serviceusage.serviceUsageConsumer` role on the billing project used for requester-pays requests ([GCP docs](https://docs.cloud.google.com/storage/docs/requester-pays#requirements)).




### Optional Environment Variables (if ALT DA is enabled)

#### Celestia DA Specific

| Variable | Description |
|----------|-------------|
| `CELESTIA_RPC` | Celestia RPC endpoint |
| `CELESTIA_AUTH_TOKEN` | Celestia authentication token (optional) |
| `CELESTIA_NAMESPACE` | Celestia namespace |

#### EigenDA Specific (V2)

| Variable | Description |
|----------|-------------|
| `EIGENDA_PROXY_EIGENDA_V2_NETWORK` | EigenDA V2 network (`mainnet` or `sepolia_testnet`) |
| `EIGENDA_PROXY_EIGENDA_V2_CERT_VERIFIER_ROUTER_OR_IMMUTABLE_VERIFIER_ADDR` | V2 cert verifier/router address |
| `EIGENDA_PROXY_STORAGE_BACKENDS_TO_ENABLE` | Storage backend (set to `V2`) |
| `EIGENDA_PROXY_STORAGE_DISPERSAL_BACKEND` | Dispersal backend (set to `V2`) |
| `EIGENDA_PROXY_EIGENDA_V2_DISPERSER_RPC` | V2 disperser RPC endpoint |

## Quick Start

### 1. Configure Environment

```bash
cp .env.example .env
```

Edit `.env` with the required variables listed above.

### 2. Setup and Run

**Standard OP Stack chains:**
```bash
make setup NETWORK=<network-slug>
make up
```

**Celestia (Alt DA) chains:**
```bash
make setup NETWORK=<network-slug> ALTDA=celestia
make up ALTDA=celestia
```

**EigenDA (Alt DA) chains:**
```bash
make setup NETWORK=<network-slug> ALTDA=eigenda
make up ALTDA=eigenda
```

### 3. Monitor and Manage

```bash
make status    # Show sync progress
make logs      # Show container logs
make down      # Stop containers (add ALTDA=celestia/eigenda if enabled)
make clean     # Stop and remove all data (add ALTDA=celestia/eigenda if enabled)
```

## Make Commands

| Command | Description |
|---------|-------------|
| `make setup NETWORK=<slug>` | Download config and optionally restore a snapshot into `./data` |
| `make setup NETWORK=<slug> ALTDA=celestia` | Download config for Celestia DA chains |
| `make setup NETWORK=<slug> ALTDA=eigenda` | Download config for EigenDA chains |
| `make init` | Compatibility target; `op-reth` initializes on first start |
| `make up` | Start containers (add `ALTDA=celestia/eigenda` if using Alt DA) |
| `make down` | Stop containers (add `ALTDA=celestia/eigenda` if using Alt DA) |
| `make logs` | Show container logs |
| `make status` | Show sync progress |
| `make clean` | Stop and remove all data (add `ALTDA=celestia/eigenda` if using Alt DA) |

## Configuration Files

| File | Description |
|------|-------------|
| `Makefile` | Make commands for setup and management |
| `docker-compose.yml` | Standard OP Stack configuration |
| `docker-compose.celestia.yml` | Celestia DA configuration |
| `docker-compose.eigenda.yaml` | EigenDA configuration |
| `.env.example` | Environment variable template |
| `download-config.sh` | Downloads rollup.json/genesis.json and updates `op-reth`/`op-node` env vars |
| `download-snapshot.sh` | Restores the Conduit archive or full-node snapshot (per `NODE_MODE`) into `./data` when enabled during setup |
| `sync-status.sh` | Monitors node sync progress |

## Data Storage

Node data is stored in `./data/`

## Disclaimer

THE NODE SOFTWARE AND SMART CONTRACTS CONTAINED HEREIN ARE FURNISHED AS IS, WHERE IS, WITH ALL FAULTS AND WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF MERCHANTABILITY, NON- INFRINGEMENT, OR FITNESS FOR ANY PARTICULAR PURPOSE. IN PARTICULAR, THERE IS NO REPRESENTATION OR WARRANTY THAT THE NODE SOFTWARE AND SMART CONTRACTS WILL PROTECT YOUR ASSETS — OR THE ASSETS OF THE USERS OF YOUR APPLICATION — FROM THEFT, HACKING, CYBER ATTACK, OR OTHER FORM OF LOSS OR DEVALUATION.
