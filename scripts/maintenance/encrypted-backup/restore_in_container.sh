#!/usr/bin/env bash
# args: dump.gpg  private-key  dbname  size
set -Eeuo pipefail
DUMP=$1; KEY=$2; DB=$3; SIZE=$4; TSV=${5:?timescaledb version of the source, e.g. 2.28.2}
modprobe dm_crypt
truncate -s "$SIZE" /disk/v.img
dd if=/dev/urandom of=/keys/luks bs=64 count=1 status=none     # key lives only in tmpfs
LOOP=$(losetup -f --show /disk/v.img)
cryptsetup luksFormat -q --type luks2 --pbkdf pbkdf2 "$LOOP" /keys/luks
cryptsetup open --key-file /keys/luks "$LOOP" emsrestore
mkfs.ext4 -q /dev/mapper/emsrestore; mkdir -p /secure; mount /dev/mapper/emsrestore /secure
export GNUPGHOME=/keys/g; mkdir -m 700 $GNUPGHOME; gpg --batch --quiet --import "$KEY"
install -d -o postgres -g postgres -m 700 /secure/pgdata; export PGDATA=/secure/pgdata
su-exec postgres initdb -U ems_admin --auth=trust -E UTF8 --locale=en_US.utf8 >/dev/null 2>&1 || su-exec postgres initdb -U ems_admin --auth=trust -E UTF8 >/dev/null
cat >> $PGDATA/postgresql.conf <<C
shared_preload_libraries='timescaledb'
timescaledb.max_background_workers=0
timescaledb.telemetry_level=off
listen_addresses=''
shared_buffers=1500MB
maintenance_work_mem=768MB
fsync=off
synchronous_commit=off
full_page_writes=off
max_wal_size=8GB
max_locks_per_transaction=512
timezone='Asia/Kolkata'
C
mkdir -p /var/run/postgresql; chown postgres /var/run/postgresql
su-exec postgres pg_ctl -w -D $PGDATA -l $PGDATA/pg.log start >/dev/null
gpg --batch --quiet --decrypt "${1/.dump.gpg/.globals.sql.gpg}" | grep -v "ROLE ems_admin" | psql -X -q -v ON_ERROR_STOP=1 -U ems_admin -d postgres
psql -X -q -U ems_admin -d postgres -c "CREATE DATABASE $DB"
psql -X -q -U ems_admin -d $DB -c "CREATE EXTENSION IF NOT EXISTS timescaledb VERSION '$TSV'" -c "SELECT timescaledb_pre_restore()" >/dev/null
# Copy the ciphertext into the encrypted volume first: large reads through a
# Docker Desktop bind mount can fail part-way (gpg then reports a bad tag).
cp "$DUMP" /secure/in.dump.gpg; sha256sum /secure/in.dump.gpg | cut -d' ' -f1 > /keys/cipher.sha
echo "cipher sha256 $(cat /keys/cipher.sha)"
DUMP=/secure/in.dump.gpg
date -u +"restore start %FT%TZ"
set +e
gpg --batch --quiet --decrypt "$DUMP" | tee >(sha256sum | cut -d' ' -f1 > /keys/plain.sha) | pg_restore -U ems_admin -d $DB 2> /secure/restore.err
echo "pipe rc: ${PIPESTATUS[*]}"; set -e
date -u +"restore end %FT%TZ"
echo "restore errors: $(grep -c 'error:' /secure/restore.err || true)"; { grep 'error:' /secure/restore.err || true; } | cut -c1-220 | sort | uniq -c | head
psql -X -At -q -U ems_admin -d $DB -c "SELECT timescaledb_post_restore()" -c "ANALYZE" >/dev/null; echo post_restore done
echo "plain sha256 $(cat /keys/plain.sha)"; rm -rf /keys/g
df -h /secure | tail -1
