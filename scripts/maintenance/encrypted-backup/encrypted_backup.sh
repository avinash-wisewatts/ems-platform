#!/usr/bin/env bash
# Encrypted, read-only, point-in-time pg_dump of an EMS TimescaleDB container.
#
#   encrypted_backup.sh <recipient-public-key.asc> <output-dir>
#
# - Reads the database only (one exported REPEATABLE READ READ ONLY snapshot,
#   shared by the dump and the comparison manifest). Never writes to it.
# - The dump is encrypted to a public key while it is streamed: no plaintext
#   dump touches any disk, and this host cannot decrypt the result.
# - No credential is read from a file or printed: the container's own
#   POSTGRES_PASSWORD is used inside the container.
# - The manifest holds table names, row counts and timestamps only.
# - Refuses when space is short; stops itself below the reserve; on failure
#   removes only files it created.
set -Eeuo pipefail
umask 077

KEY="${1:?public key file}"; OUT="${2:?output directory}"
CONTAINER="${CONTAINER:-ems-timescaledb}"; DB="${DB_NAME:-ems}"; DBUSER="${DB_USER:-ems_admin}"
RESERVE=$(( 10 * 1024 ** 3 ))
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
BASE="${OUT}/ems_${STAMP}.dump.gpg"
PART="${BASE}.part"; MAN="${BASE}.manifest"; GLOB="${OUT}/ems_${STAMP}.globals.sql.gpg"; ERR="${BASE}.err"; DONE="${BASE}.done"
GNUPGHOME="$(mktemp -d)"; export GNUPGHOME
SNAPPID=""; WATCHPID=""; OK=0

free_bytes() { df -B1 --output=avail "${OUT}" | tail -1 | tr -d ' '; }
in_db() { docker exec -i "${CONTAINER}" sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" exec "$@"' sh "$@"; }
cleanup() {
    local rc=$?
    [[ -n "${WATCHPID}" ]] && kill "${WATCHPID}" 2>/dev/null || true
    { exec 8>&-; } 2>/dev/null || true
    [[ -n "${SNAPPID}" ]] && wait "${SNAPPID}" 2>/dev/null || true
    rm -rf "${GNUPGHOME}"
    if [[ "${OK}" -ne 1 ]]; then
        docker exec "${CONTAINER}" pkill -TERM -x pg_dump 2>/dev/null || true
        rm -f "${PART}" "${MAN}" "${GLOB}"
        echo "FAILED rc=${rc}; partial files removed (kept: ${ERR})" >&2
        [[ "${rc}" -ne 0 ]] || rc=1
    fi
    exit "${rc}"
}

[[ -d "${OUT}" && -w "${OUT}" ]] || { echo "ERROR: ${OUT} is not a writable directory"; rm -rf "${GNUPGHOME}"; exit 2; }
[[ "$(docker inspect -f '{{.State.Running}}' "${CONTAINER}")" == "true" ]] || { echo "ERROR: ${CONTAINER} is not running"; rm -rf "${GNUPGHOME}"; exit 2; }
if docker exec "${CONTAINER}" pgrep -x pg_dump >/dev/null; then echo "ERROR: another pg_dump is running"; rm -rf "${GNUPGHOME}"; exit 2; fi
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

SIZE="$(in_db psql -X -At -U "${DBUSER}" -d "${DB}" -c "SELECT pg_database_size(current_database())" </dev/null)"
NEED=$(( SIZE * 35 / 100 + RESERVE )); FREE="$(free_bytes)"
echo "start ${STAMP} db_bytes=${SIZE} free_bytes=${FREE} need_bytes=${NEED}"
(( FREE >= NEED )) || { echo "ERROR: not enough free space"; exit 1; }

gpg --batch --quiet --import "${KEY}" 2>/dev/null
FPR="$(gpg --batch --with-colons --list-keys | awk -F: '$1=="fpr"{print $10; exit}')"
[[ "${FPR}" =~ ^[0-9A-F]{40}$ ]] || { echo "ERROR: no usable public key"; exit 1; }
echo "recipient ${FPR}"

# --- one snapshot for the dump and the manifest -----------------------------
FIFO="${GNUPGHOME}/sql"; mkfifo "${FIFO}"
in_db psql -X -At -q -v ON_ERROR_STOP=1 -U "${DBUSER}" -d "${DB}" < "${FIFO}" > "${MAN}" 2> "${ERR}" &
SNAPPID=$!
exec 8> "${FIFO}"
cat >&8 <<'SQL'
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SELECT 'snapshot|' || pg_export_snapshot();
SQL
SNAP=""
for _ in $(seq 1 60); do
    SNAP="$(sed -n 's/^snapshot|//p' "${MAN}")"; [[ -n "${SNAP}" ]] && break; sleep 0.5
done
[[ -n "${SNAP}" ]] || { echo "ERROR: no snapshot exported"; exit 1; }

# --- space watchdog ---------------------------------------------------------
( exec 8>&-; while sleep 15; do
    if (( $(free_bytes) < RESERVE )); then
        echo "WATCHDOG: below the reserve, stopping pg_dump" >&2
        docker exec "${CONTAINER}" pkill -TERM -x pg_dump || true; exit
    fi
  done ) &
WATCHPID=$!

# --- dump -> encrypt (streamed) ---------------------------------------------
in_db nice -n 10 pg_dump -U "${DBUSER}" -d "${DB}" -Fc --compress="${COMPRESS:-zstd:3}" \
        --snapshot="${SNAP}" --lock-wait-timeout=60000 </dev/null 2>> "${ERR}" 8>&- \
    | tee >(sha256sum | cut -d' ' -f1 > "${GNUPGHOME}/plain.sha") \
    | nice -n 10 gpg --batch --quiet --trust-model always --recipient "${FPR}" \
        --cipher-algo AES256 --compress-algo none --encrypt > "${PART}" 2>> "${ERR}" 8>&-

# --- roles and grants of the cluster, without password hashes ---------------
in_db pg_dumpall -U "${DBUSER}" --globals-only --no-role-passwords </dev/null 2>> "${ERR}" 8>&-     | gpg --batch --quiet --trust-model always --recipient "${FPR}" --cipher-algo AES256 --encrypt > "${GLOB}" 2>> "${ERR}" 8>&-

# --- comparison manifest from the same snapshot (counts and timestamps) -------
WIN_END="$(date -u +%Y-%m-%dT00:00:00Z)"
{ echo "\set win_end '${WIN_END}'"; cat "$(dirname "$0")/manifest.sql"; echo "COMMIT;"; } >&8
exec 8>&-; wait "${SNAPPID}"; SNAPPID=""
grep -q '^end|ok$' "${MAN}" || { echo "ERROR: manifest incomplete"; exit 1; }

kill "${WATCHPID}" 2>/dev/null || true; WATCHPID=""
mv "${PART}" "${BASE}"
( cd "${OUT}"; sha256sum "$(basename "${BASE}")" "$(basename "${GLOB}")" > "$(basename "${BASE}").sha256" )
OK=1
{
    echo "started=${STAMP} finished=$(date -u +%Y%m%dT%H%M%SZ)"
    echo "file=${BASE} bytes=$(stat -c %s "${BASE}")"
    echo "cipher_sha256=$(head -1 "${BASE}.sha256" | cut -d' ' -f1)"
    echo "plain_sha256=$(cat "${GNUPGHOME}/plain.sha")"
    echo "recipient=${FPR} manifest_lines=$(wc -l < "${MAN}") free_bytes=$(free_bytes)"
} | tee "${DONE}"
