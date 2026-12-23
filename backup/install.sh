#!/usr/bin/env bash
# Puts the backup on the server and schedules it for 03:45 every night. Safe to run again.
set -euo pipefail
cd "$(dirname "$0")"
server=deploy@$SHERPA_MIX_SERVER
key=${SHERPA_MIX_SSH_KEY/#\~/$HOME}

ssh -i "$key" "$server" mkdir -p sherpa_mix_backup
scp -q -i "$key" backup.sh rclone.conf "$server:sherpa_mix_backup/"
ssh -i "$key" "$server" '
  cd sherpa_mix_backup
  chmod +x backup.sh
  echo "host = '"$SHERPA_MIX_NAS"'" >> rclone.conf
  [ -s nas_known_hosts ] || ssh-keyscan '"$SHERPA_MIX_NAS"' > nas_known_hosts 2>/dev/null
  { crontab -l 2>/dev/null | grep -v sherpa_mix_backup || true
    echo "45 3 * * * ~/sherpa_mix_backup/backup.sh >> ~/sherpa_mix_backup/backup.log 2>&1"; } | crontab -
  crontab -l'
