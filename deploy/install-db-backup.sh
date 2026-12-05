#!/usr/bin/env bash
#
# Run ON THE VM:  bash ~/install-db-backup.sh
#
# Installs a nightly full backup of MokaCo_HRMS (SETUP_NOTES.md: "the booking
# ledger will live here — it needs one before go-live").
#
#   02:30 UTC daily  ->  /var/opt/mssql/backup/MokaCo_HRMS_<date>.bak
#                        checksummed, then RESTORE VERIFYONLY (not compressed:
#                        SQL Server Express refuses BACKUP ... WITH COMPRESSION)
#   a copy of the newest file in /var/backups/mokaco/ that the `user` account
#   can read WITHOUT sudo, so it can be pulled off the box:
#       rsync -avP mokanco-vm:/var/backups/mokaco/ ~/mokanco-backups/
#   14 days kept on the VM. A backup on the same disk as the database is not a
#   disaster-recovery plan — pull the copies somewhere else regularly: NOTHING
#   here sends them off the VM.
#   v3: also the employee documents (Documents page), files on disk that the
#   database backup does not hold: /var/backups/mokaco/documents_<date>.tar.gz,
#   made only when a document was added, changed or removed since the last copy;
#   copies older than 14 days are removed, never the newest.
#
# Uses the mokaco_api login from /etc/mokaco/db.env (db_owner may back up).
# Safe to re-run. Runs a first backup immediately so you see it work.
#
set -euo pipefail
log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

sudo test -f /etc/mokaco/db.env || die "/etc/mokaco/db.env missing — restore-db.sh has not been run"
[[ -x /opt/mssql-tools18/bin/sqlcmd ]] || die "sqlcmd not found at /opt/mssql-tools18/bin/sqlcmd"

# --- the backup program ---------------------------------------------------------
log "installing /usr/local/sbin/mokaco-db-backup"
sudo tee /usr/local/sbin/mokaco-db-backup >/dev/null <<'EOF'
#!/usr/bin/env bash
# mokaco-db-backup v3
# Nightly full backup of MokaCo_HRMS, then a copy of the employee documents when they changed.
# Run by mokaco-db-backup.timer as root.
# Not compressed: SQL Server Express (production's edition) refuses WITH COMPRESSION (Msg 1844).
set -euo pipefail
DB=MokaCo_HRMS
DIR=/var/opt/mssql/backup
SHARE=/var/backups/mokaco
KEEP_DAYS=14
SQLCMD=/opt/mssql-tools18/bin/sqlcmd

# credentials: the API's own login, parsed from the root-only env file
cs=$(grep '^ConnectionStrings__MokaCo=' /etc/mokaco/db.env | cut -d= -f2-)
user=$(sed -E 's/.*User Id=([^;]+);.*/\1/' <<<"$cs")
pass=$(sed -E 's/.*Password=([^;]+);.*/\1/' <<<"$cs")
export SQLCMDPASSWORD="$pass"

stamp=$(date -u +%Y%m%d_%H%M)
file="$DIR/${DB}_${stamp}.bak"
mkdir -p "$DIR"; chown mssql:mssql "$DIR"

echo "backup -> $file"
"$SQLCMD" -S localhost -U "$user" -C -b -Q \
  "BACKUP DATABASE [$DB] TO DISK='$file' WITH INIT, CHECKSUM, STATS=25"
"$SQLCMD" -S localhost -U "$user" -C -b -Q \
  "RESTORE VERIFYONLY FROM DISK='$file' WITH CHECKSUM"
echo "verified: $(du -h "$file" | cut -f1)"

# a copy the shared 'user' account can read without sudo, for pulling off-box
mkdir -p "$SHARE"; chown root:user "$SHARE"; chmod 750 "$SHARE"
cp "$file" "$SHARE/"; chown root:user "$SHARE/$(basename "$file")"; chmod 640 "$SHARE/$(basename "$file")"

# retention, both places
find "$DIR"   -name "${DB}_*.bak" -mtime +$KEEP_DAYS -delete
find "$SHARE" -name "${DB}_*.bak" -mtime +$KEEP_DAYS -delete
echo "kept: $(ls "$DIR"/${DB}_*.bak | wc -l) backups in $DIR"

# --- the employee documents (v3): files on disk, not in the database backup -------------
# The API's folder (deploy-api.sh writes Storage__DocumentsPath into /etc/mokaco/api.env).
DOCS=$(grep '^Storage__DocumentsPath=' /etc/mokaco/api.env 2>/dev/null | cut -d= -f2- || true)
DOCS=${DOCS:-/var/lib/mokaco/documents}
rm -f "$SHARE"/.documents_*.part                  # a copy a crash left half-written
if [[ ! -d "$DOCS" ]]; then
  echo "documents: no folder $DOCS, nothing to copy"
else
  # what is there: every file's path, size and time. The same as last time: no new copy.
  print=$(cd "$DOCS" && find . -type f -printf '%P %s %T@\n' | LC_ALL=C sort | sha256sum | cut -d' ' -f1)
  last=$({ ls -1 "$SHARE"/documents_*.tar.gz 2>/dev/null || true; } | sort -r | head -n 1)   # newest by the date in its name
  files=$(find "$DOCS" -type f | wc -l)
  if [[ -n "$last" && -f "$SHARE/documents.sha256" && "$(cat "$SHARE/documents.sha256")" == "$print" ]]; then
    echo "documents: $files files, unchanged since $(basename "$last")"
  else
    part="$SHARE/.documents_${stamp}.part"
    rc=0
    tar -czf "$part" -C "$(dirname "$DOCS")" "$(basename "$DOCS")" || rc=$?
    # 1 = a file changed while it was read (an upload at that moment): the copy is still good
    [[ $rc -le 1 ]] || { rm -f "$part"; echo "documents: tar failed ($rc)" >&2; exit 1; }
    gzip -t "$part"
    out="$SHARE/documents_${stamp}.tar.gz"
    mv "$part" "$out"; chown root:user "$out"; chmod 640 "$out"
    echo "$print" > "$SHARE/documents.sha256"; chown root:user "$SHARE/documents.sha256"; chmod 640 "$SHARE/documents.sha256"
    echo "documents: $files files -> $(basename "$out") ($(du -h "$out" | cut -f1))"
  fi
  # retention: copies older than KEEP_DAYS go, never the newest
  { ls -1 "$SHARE"/documents_*.tar.gz 2>/dev/null || true; } | sort -r | tail -n +2 | while read -r f; do
    if [[ -n "$(find "$f" -mtime +$KEEP_DAYS)" ]]; then rm -f "$f"; fi
  done
  echo "kept: $({ ls "$SHARE"/documents_*.tar.gz 2>/dev/null || true; } | wc -l) document copies in $SHARE"
fi
EOF
sudo chmod 750 /usr/local/sbin/mokaco-db-backup

# --- service + timer ----------------------------------------------------------------
log "installing mokaco-db-backup.service + .timer (daily 02:30 UTC)"
sudo tee /etc/systemd/system/mokaco-db-backup.service >/dev/null <<'EOF'
[Unit]
Description=Nightly full backup of MokaCo_HRMS
After=mssql-server.service
Requires=mssql-server.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/mokaco-db-backup
SyslogIdentifier=mokaco-db-backup
EOF

sudo tee /etc/systemd/system/mokaco-db-backup.timer >/dev/null <<'EOF'
[Unit]
Description=Run the MokaCo_HRMS backup every night

[Timer]
OnCalendar=*-*-* 02:30:00 UTC
Persistent=true
RandomizedDelaySec=300

[Install]
WantedBy=timers.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable --now mokaco-db-backup.timer >/dev/null 2>&1

# --- first run, right now, so the mechanism is proven ---------------------------------
log "running the first backup now"
sudo systemctl start mokaco-db-backup.service
sudo journalctl -u mokaco-db-backup -n 8 --no-pager -o cat | sed 's/^/    /'
echo
log "schedule"
systemctl list-timers mokaco-db-backup.timer --no-pager | sed 's/^/    /'
echo
echo "Nothing sends these off the VM. Pull copies (database and documents) to your laptop regularly (no sudo needed):"
echo "    rsync -avP mokanco-vm:/var/backups/mokaco/ ~/mokanco-backups/"
