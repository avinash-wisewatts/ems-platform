#!/usr/bin/env bash
# args: manifest db -> compares the restored copy with the backup's manifest
set -Eeuo pipefail
MAN=$1; DB=$2; WIN=$(sed -n 's/^window|//p' "$MAN")
{ echo "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;"; echo "\set win_end '$WIN'"; cat /w/manifest.sql; echo "COMMIT;"; } \
  | psql -X -At -q -v ON_ERROR_STOP=1 -U ems_admin -d "$DB" > /secure/restored.manifest
grep -vE '^(snapshot|time)\|' "$MAN" | sort > /secure/a; grep -vE '^(snapshot|time)\|' /secure/restored.manifest | sort > /secure/b
echo "manifest lines: backup $(wc -l < /secure/a), restored $(wc -l < /secure/b)"
if diff /secure/a /secure/b > /secure/d; then echo "MANIFEST MATCH"; else echo "MANIFEST DIFFERS:"; head -40 /secure/d; fi
