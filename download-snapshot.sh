#!/usr/bin/env bash

set -euo pipefail

NETWORK="${1:-${NETWORK:-}}"
DATADIR="${DATADIR:-./data}"
DB_PATH="${DATADIR}/db/mdbx.dat"
PROGRESS_MONITOR_PID=""
SNAPSHOT_TOTAL_SIZE=""

format_bytes() {
    local bytes="$1"

    if command -v numfmt >/dev/null 2>&1; then
        numfmt --to=iec-i --suffix=B "$bytes"
    else
        awk -v bytes="$bytes" '
            BEGIN {
                split("B KiB MiB GiB TiB PiB", units, " ")
                value = bytes
                unit = 1
                while (value >= 1024 && unit < 6) {
                    value /= 1024
                    unit++
                }
                if (unit == 1) {
                    printf "%.0f%s\n", value, units[unit]
                } else {
                    printf "%.1f%s\n", value, units[unit]
                }
            }
        '
    fi
}

start_progress_monitor() {
    (
        while true; do
            sleep 30
            SIZE="$(du -sh "$DATADIR" 2>/dev/null | awk '{print $1}')"
            if [[ -z "$SIZE" ]]; then
                SIZE="unknown"
            fi
            if [[ -n "$SNAPSHOT_TOTAL_SIZE" ]]; then
                echo "Snapshot restore in progress: ${DATADIR} is currently ${SIZE} of ${SNAPSHOT_TOTAL_SIZE}."
            else
                echo "Snapshot restore in progress: ${DATADIR} is currently ${SIZE}."
            fi
        done
    ) &
    PROGRESS_MONITOR_PID="$!"
}

stop_progress_monitor() {
    if [[ -n "${PROGRESS_MONITOR_PID:-}" ]]; then
        kill "$PROGRESS_MONITOR_PID" 2>/dev/null || true
        wait "$PROGRESS_MONITOR_PID" 2>/dev/null || true
        PROGRESS_MONITOR_PID=""
    fi
}

if [[ -z "$NETWORK" ]]; then
    echo "Usage: ./download-snapshot.sh <network-slug>"
    echo "Or set NETWORK in the environment."
    exit 1
fi

mkdir -p "$DATADIR"

if [[ -f "$DB_PATH" ]]; then
    echo "Snapshot restore skipped: ${DB_PATH} already exists."
    exit 0
fi

if [[ -z "${GCP_PROJECT:-}" && -f .env ]]; then
    GCP_PROJECT="$(
        awk -F= '/^GCP_PROJECT=/{print substr($0, index($0, "=") + 1); exit}' .env |
            sed -e 's/^["'\'']//; s/["'\'']$//'
    )"
fi

if [[ -z "${GCP_PROJECT:-}" ]] && command -v gcloud >/dev/null 2>&1; then
    GCP_PROJECT="$(gcloud config get-value project 2>/dev/null || true)"
    if [[ "$GCP_PROJECT" == "(unset)" ]]; then
        GCP_PROJECT=""
    fi
fi

if ! command -v gcloud >/dev/null 2>&1; then
    echo "Error: gcloud is required to restore requester-pays snapshots."
    echo "Install the Google Cloud CLI and configure billing."
    exit 1
fi

if [[ -z "${GCP_PROJECT:-}" ]]; then
    echo "Error: GCP_PROJECT is required to restore requester-pays snapshots."
    echo "Add GCP_PROJECT=<project-id> to .env, export it, or run: gcloud config set project <project-id>"
    exit 1
fi

if [[ -z "${NODE_MODE:-}" && -f .env ]]; then
    NODE_MODE="$(
        awk -F= '/^NODE_MODE=/{print substr($0, index($0, "=") + 1); exit}' .env |
            sed -e 's/^["'\'']//; s/["'\'']$//'
    )"
fi
NODE_MODE="${NODE_MODE:-archive}"
case "$NODE_MODE" in
    archive) SNAPSHOT_URL="gs://conduit-networks-snapshots/${NETWORK}/latest.tar" ;;
    full) SNAPSHOT_URL="gs://conduit-networks-snapshots/${NETWORK}/full/latest.tar" ;;
    *)
        echo "Error: NODE_MODE must be 'archive' or 'full', got '${NODE_MODE}'."
        exit 1
        ;;
esac

SNAPSHOT_TOTAL_BYTES="$(
    gcloud --billing-project="$GCP_PROJECT" storage objects describe "$SNAPSHOT_URL" --format="value(size)" 2>/dev/null || true
)"
if [[ "$NODE_MODE" == "full" && ! "$SNAPSHOT_TOTAL_BYTES" =~ ^[0-9]+$ ]]; then
    echo "Error: no full-node snapshot found at ${SNAPSHOT_URL}."
    echo "Full-node snapshots are not yet published for every network. Either:"
    echo "  - set SNAPSHOT_ENABLED=false to sync the full node from genesis, or"
    echo "  - set NODE_MODE=archive and rerun make setup."
    echo "If the object should exist, check GCP_PROJECT billing access."
    exit 1
fi
if [[ "$SNAPSHOT_TOTAL_BYTES" =~ ^[0-9]+$ ]]; then
    SNAPSHOT_TOTAL_SIZE="$(format_bytes "$SNAPSHOT_TOTAL_BYTES")"
fi

echo "Streaming snapshot from ${SNAPSHOT_URL} into ${DATADIR}..."
if [[ -n "$SNAPSHOT_TOTAL_SIZE" ]]; then
    echo "Snapshot size: ${SNAPSHOT_TOTAL_SIZE}."
fi
echo "Large database files may take a while to extract without additional output."
start_progress_monitor
trap stop_progress_monitor EXIT
trap 'stop_progress_monitor; exit 130' INT
trap 'stop_progress_monitor; exit 143' TERM
gcloud --billing-project="$GCP_PROJECT" storage cat "$SNAPSHOT_URL" |
    tar --no-same-owner --no-same-permissions -xf - -C "$DATADIR" --strip-components=1
stop_progress_monitor
trap - EXIT INT TERM

echo "Snapshot restore complete."
