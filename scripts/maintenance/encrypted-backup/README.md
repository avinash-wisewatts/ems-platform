# Encrypted production backup and isolated restore test

Reviewed 2026-12-12 for the alerts and reports release. Replaces nothing:
`/opt/ems-platform/scripts/safe_production_backup.sh` (unencrypted) is left
as it is.

## Backup (production host, `emsadmin`)

`encrypted_backup.sh <public-key.asc> <output-dir>` with `manifest.sql` beside it.

- One exported `REPEATABLE READ READ ONLY` snapshot serves the dump and a
  comparison manifest (table names, row counts, timestamps; no data).
- `pg_dump -Fc --compress=zstd:3` is piped straight into `gpg --encrypt` to a
  public key (AES-256): no plaintext touches the disk, and the host cannot
  decrypt it. Roles come from `pg_dumpall --globals-only --no-role-passwords`,
  also encrypted.
- Uses the container's own `POSTGRES_PASSWORD`; prints no secret.
- Refuses unless free space >= 35 % of the database + 10 GiB; a watchdog
  stops `pg_dump` below 10 GiB; on any failure it removes only its own files.
- Writes `.sha256` (ciphertext), `.done` (sizes, both checksums, recipient)
  and `.manifest`, all mode 600 in a mode-700 directory.

Run outside the exclusive-lock jobs (retention / compression), detached:
`setsid nohup ./encrypted_backup.sh key.asc <dir> > <dir>/run.log 2>&1 &`.

## Restore test (an isolated machine with Docker)

Run: `restore_in_container.sh <dump.gpg> <private-key> <db> <volume-size> <timescaledb-version>`.
Pass the **source's** TimescaleDB version (`2.28.2` on production in December
2026): the image ships several, and `CREATE EXTENSION` would otherwise pick the
newest and the catalog restore fails. The ciphertext is copied into the
encrypted volume and checksummed before decryption, because large reads through
a Docker Desktop bind mount can fail part-way (gpg then reports a bad tag and
nothing is trusted).

`restore_compose.yaml` runs the production database image, privileged for
dm-crypt, with **no network**. `restore_in_container.sh` creates a LUKS2
volume (loop device with direct I/O, so the backing file is not cached twice)
whose random key exists only in a tmpfs, decrypts the dump to a file inside
that volume and refuses to restore unless the plaintext checksum equals
`EXPECT_PLAIN`. It then restores in four steps (TimescaleDB `pre_restore` /
`post_restore`, background jobs disabled): pre-data; TimescaleDB catalog and
chunk data in dump order, one stream (catalog tables have foreign keys between
them, and a parallel load rejected their rows); remaining data with
`JOBS` (default 4) parallel jobs; post-data in parallel. A single-stream restore
of the 33 GB production dump stalled for over 20 h on a 16 GB workstation; the
four-step restore took 18 min. `verify_restore.sh` re-runs the
manifest on the copy and diffs it. The manifest counts ordinary tables only
when they are under 256 MB, so a table bloated on the source but compact after
restore appears as an extra line in the copy; check any such line. `teardown.sh` closes the volume, deletes
the image file and the key: the copy is then unrecoverable.

The private key must never be on the production host.
