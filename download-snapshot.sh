#!/usr/bin/env bash

set -euo pipefail

NETWORK="${1:-${NETWORK:-}}"
DATADIR="${DATADIR:-./data}"
DB_PATH="${DATADIR}/db/mdbx.dat"
PROGRESS_MONITOR_PID=""
SNAPSHOT_TOTAL_SIZE=""
RESTORE_DIR=""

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
            SIZE="$(du -sh "$RESTORE_DIR" 2>/dev/null | awk '{print $1}')"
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

cleanup() {
    local status=$?
    trap - EXIT INT TERM
    stop_progress_monitor
    if [[ -n "$RESTORE_DIR" ]]; then
        rm -rf -- "$RESTORE_DIR"
    fi
    exit "$status"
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

# Never merge a new restore with an incomplete or unrelated data directory.
if [[ -n "$(find "$DATADIR" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
    echo "Error: ${DATADIR} is not empty and has no restored database."
    echo "Move or remove its contents before restoring a snapshot."
    exit 1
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

SNAPSHOT_URL="gs://conduit-networks-snapshots/${NETWORK}/latest.tar"
SNAPSHOT_METADATA="$(
    gcloud --billing-project="$GCP_PROJECT" storage objects describe "$SNAPSHOT_URL" \
        --raw --format='value(generation,size,crc32c)'
)"
IFS=$'\t' read -r SNAPSHOT_GENERATION SNAPSHOT_TOTAL_BYTES SNAPSHOT_CRC32C <<< "$SNAPSHOT_METADATA"
if [[ ! "$SNAPSHOT_GENERATION" =~ ^[0-9]+$ || ! "$SNAPSHOT_TOTAL_BYTES" =~ ^[0-9]+$ || -z "$SNAPSHOT_CRC32C" ]]; then
    echo "Error: snapshot metadata must include generation, size and CRC32C."
    exit 1
fi
SNAPSHOT_TOTAL_SIZE="$(format_bytes "$SNAPSHOT_TOTAL_BYTES")"
SNAPSHOT_URL="${SNAPSHOT_URL}#${SNAPSHOT_GENERATION}"

# Extract beside the destination on the same filesystem, then rename after
# validation. No archive is saved and failed restores cannot satisfy DB_PATH.
RESTORE_DIR="$(mktemp -d "${DATADIR%/}.restore.XXXXXX")"
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

echo "Streaming snapshot from ${SNAPSHOT_URL} into ${DATADIR}..."
echo "Snapshot size: ${SNAPSHOT_TOTAL_SIZE}; expected CRC32C: ${SNAPSHOT_CRC32C}."
echo "Large database files may take a while to extract without additional output."
start_progress_monitor
if CLOUDSDK_STORAGE_CHECK_HASHES=always gcloud --billing-project="$GCP_PROJECT" storage cp --do-not-decompress "$SNAPSHOT_URL" - | {
    if tar --no-same-owner --no-same-permissions -xf - -C "$RESTORE_DIR" --strip-components=1; then
        # tar can stop at archive-end markers before the stream reaches EOF.
        # Drain trailing bytes so gcloud can validate the complete object.
        cat > /dev/null
    else
        exit "$?"
    fi
}; then
    echo "Snapshot download checksum verified."
else
    echo "Error: snapshot download, checksum validation or extraction failed."
    exit 1
fi
if [[ ! -f "$RESTORE_DIR/db/mdbx.dat" ]]; then
    echo "Error: snapshot does not contain the expected db/mdbx.dat database."
    exit 1
fi
stop_progress_monitor
rmdir -- "$DATADIR"
mv -- "$RESTORE_DIR" "$DATADIR"
RESTORE_DIR=""

echo "Snapshot restore complete."
