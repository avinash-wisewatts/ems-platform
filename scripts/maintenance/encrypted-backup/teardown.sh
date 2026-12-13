#!/usr/bin/env bash
# Destroys a restore copy: stop PostgreSQL, unmount, close LUKS, detach, wipe key.
su-exec postgres pg_ctl -D /secure/pgdata stop -m fast >/dev/null 2>&1 || true
umount /secure 2>/dev/null || true
cryptsetup close emsrestore 2>/dev/null || true
losetup -D; rm -rf /keys/* /disk/v.img
[ -e /dev/mapper/emsrestore ] && echo "STILL OPEN" || echo "teardown complete: mapping closed, key and image removed"
