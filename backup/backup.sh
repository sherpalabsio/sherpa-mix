#!/usr/bin/env bash
# Nightly copy of the database and all audio to the NAS on the home network.
# Runs on the server from the deploy user's crontab. See README "Backup".
set -euo pipefail
cd ~/sherpa_mix_backup

app=$(docker ps --quiet --filter label=service=sherpa_mix --filter label=role=web | head -1)
snapshot=sherpa_mix-$(date +%F).sqlite3

# A plain copy of a database in use can be broken; SQLite's own backup is safe.
docker exec "$app" python -c "
import sqlite3
copy = sqlite3.connect('/tmp/backup.sqlite3')
sqlite3.connect('/data/sherpa_mix.sqlite3').backup(copy)
assert copy.execute('pragma integrity_check').fetchone() == ('ok',)
"
docker cp --quiet "$app:/tmp/backup.sqlite3" "$snapshot"
docker exec "$app" rm /tmp/backup.sqlite3

nas() {
  docker run --rm --user root -v sherpa_mix_data:/data:ro -v "$PWD:/backup:ro" \
    -v "$HOME/.ssh/sherpa_mix_nas_backup:/key:ro" rclone/rclone:1.69.1 \
    --config /backup/rclone.conf --stats-one-line --stats 1h -v "$@"
}

# "copy" never deletes: audio removed in the app stays on the NAS.
nas copy "/backup/$snapshot" nas:/sherpa_mix_backups/db
nas copy /data/audio nas:/sherpa_mix_backups/audio --exclude '*.{part,ytdl,parts.txt}' --exclude '*.{loud,cut,hook,trim,tmp}.*'
nas copy /data/library nas:/sherpa_mix_backups/library --exclude '*.tmp.jpg'
nas delete nas:/sherpa_mix_backups/db --min-age 90d

rm "$snapshot"
echo "$(date -Is) backup done"
