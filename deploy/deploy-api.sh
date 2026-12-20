#!/usr/bin/env bash
#
# Run ON THE VM:  bash ~/src/MokaCo.HRMS/deploy/deploy-api.sh
#
# Builds the MokaCo.HRMS API from ~/src/MokaCo.HRMS, installs it under
# /opt/mokaco/api as a systemd service on 127.0.0.1:5078, and puts nginx in
# front of it on port 80. Safe to re-run: a second run is a redeploy (rebuild,
# reinstall, restart) and keeps the existing secrets in /etc/mokaco/api.env.
#
# It does NOT touch: sshd, the firewall, the account password, netplan, or
# Bitdefender. The only nginx change is adding the "mokaco" site and disabling
# the stock "default" placeholder page. The fingerprint terminals' /iclock part
# (sites-available/mokaco-default, set by terminals-forward.sh) is never written
# here: its position is shown, and nginx is not reloaded when that file is not in
# the position terminals-forward.sh last checked (its state file) or a run of it
# did not finish (the reload holds that script's lock on the nginx folder).
#
set -euo pipefail
SRC="$HOME/src/MokaCo.HRMS"
APP=/opt/mokaco/api
DATA=/var/lib/mokaco
ENVF=/etc/mokaco/api.env
DBENV=/etc/mokaco/db.env
WEBROOT=/var/www/mokaco-web
PORT=5078
SVC=mokaco-api
RUNAS=mokaco
NGINX_DIR=${NGINX_DIR:-/etc/nginx}        # another directory only for tests (tests/deploy/terminals-forward-test.sh)
TERMINALS_STATE=$NGINX_DIR/mokaco-terminals.state   # written by terminals-forward.sh
TF=$(dirname "${BASH_SOURCE[0]}")/terminals-forward.sh
[[ -f "$TF" ]] || TF="$SRC/deploy/terminals-forward.sh"
[[ -f "$TF" ]] || TF=""

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

# =============================================================================
# 0. Preflight — discover the box, stop on anything that needs a human decision
# =============================================================================
log "preflight"
[[ -d "$SRC" ]]        || die "source not found at $SRC — run sync-to-vm.sh on the laptop first"
sudo test -f "$DBENV"  || die "$DBENV missing — restore-db.sh did not finish"
sudo -n true 2>/dev/null && echo "    sudo: passwordless" || echo "    sudo: will prompt for your password"

if [[ -f "$HOME/SETUP_NOTES.md" ]]; then
  echo "    ---- SETUP_NOTES.md (passwords masked) ----"
  sed -E 's/([Pp]assword[^:=]*[:=] *).*/\1<redacted>/' "$HOME/SETUP_NOTES.md" | sed 's/^/    | /'
  echo "    -------------------------------------------"
fi

if ! dotnet --list-sdks 2>/dev/null | grep -q '^10\.'; then
  warn ".NET 10 SDK not present (runtime alone cannot build) — installing dotnet-sdk-10.0"
  sudo apt-get install -y -qq dotnet-sdk-10.0
fi
DOTNET=$(command -v dotnet) || die "dotnet not on PATH"
echo "    dotnet: $($DOTNET --version)   node: $(node -v 2>/dev/null || echo none)   nginx: $(nginx -v 2>&1 | cut -d/ -f2)"

command -v nginx >/dev/null || die "nginx is not installed"
# the sites this project adds itself (enable-https-ip.sh / enable-tls.sh, the website, the test
# subdomain, the sis stack handed to Caddy by share-ports-with-caddy.sh) are not "other sites"
others=$(ls "$NGINX_DIR/sites-enabled/" 2>/dev/null | grep -vE '^(default|mokaco|mokaco-default|mokaco-api|mokaco-test|mokanco-site|mokaco-sis)$' || true)
# Only a FIRST install writes the port-80 default_server site that could fight with them (section 6 keeps
# an existing /etc/nginx/sites-available/mokaco untouched), so on a redeploy they are listed, not a stop.
if [[ -n "$others" ]]; then
  if [[ -f "$NGINX_DIR/sites-available/mokaco" ]]; then
    echo "    other nginx sites on this box (left alone; the mokaco site is kept as it is): $(echo $others)"
  else
    die "nginx already serves other sites on this shared box: $others
     Adding a default_server for the API would fight with them. Show this to Reda before continuing."
  fi
fi
# A FIRST install writes a new mokaco site, which serves /iclock with the API on port 80's default. If
# terminals-forward.sh has moved the terminals (its state file), that would send them back to the HRMS
# without a word (or clash with mokaco-default): stop before anything changes.
terminals_pos=$(sed -n 's/^position=//p' "$TERMINALS_STATE" 2>/dev/null | tail -1 || true)
terminals_pending=$(sed -n 's/^pending=//p' "$TERMINALS_STATE" 2>/dev/null | tail -1 || true)
if [[ ! -f "$NGINX_DIR/sites-available/mokaco" && -n "$terminals_pending" ]]; then
  die "$NGINX_DIR/sites-available/mokaco is missing, and a run of terminals-forward.sh $terminals_pending did not finish
     ($TERMINALS_STATE). A new HRMS site could send /iclock elsewhere without a word: settle that first
     (terminals-forward.sh status). Nothing was changed."
fi
if [[ ! -f "$NGINX_DIR/sites-available/mokaco" && -n "$terminals_pos" && "$terminals_pos" != hrms ]]; then
  die "$NGINX_DIR/sites-available/mokaco is missing, and the terminals were set to \"$terminals_pos\" by terminals-forward.sh
     ($TERMINALS_STATE). A new HRMS site would send /iclock back to the HRMS with the API. Put the site back
     from its backup first, or run terminals-forward.sh back. Nothing was changed."
fi
[[ "$NGINX_DIR" == /etc/nginx ]] || echo "    nginx folder: $NGINX_DIR (a test folder)"

# On a redeploy the port is held by this service itself. Its process is "dotnet", so ss never shows
# the service's name: compare the listener's PID with the service's main PID instead.
listening=$(sudo ss -tlnp | grep ":$PORT " || true)
if [[ -n "$listening" ]]; then
  main_pid=$(systemctl show -p MainPID --value "$SVC" 2>/dev/null || true)
  pids=$(grep -o 'pid=[0-9]*' <<< "$listening" | cut -d= -f2 | sort -u || true)
  [[ -n "$pids" && "$pids" == "${main_pid:-0}" ]] \
    || die "something other than $SVC (main PID ${main_pid:-none}) is already listening on port $PORT: $listening"
  echo "    port $PORT: held by $SVC itself (PID $main_pid); it is restarted below"
fi

# =============================================================================
# 1. The reverse-proxy fix (commit bb201ff) — needed behind nginx
# =============================================================================
if grep -q 'UseForwardedHeaders' "$SRC/MokaCo.HRMS.API/Program.cs"; then
  log "ForwardedHeaders fix already present in Program.cs"
else
  log "applying forwarded-headers.patch"
  (cd "$SRC" && patch -p1 --forward < "$HOME/forwarded-headers.patch")
fi

# =============================================================================
# 2. Build
# =============================================================================
log "publishing the API (Release, framework-dependent)"
PUB=$(mktemp -d)
# The output goes to a file first: a quiet, SUCCESSFUL publish prints nothing, and `grep -v` over no
# lines exits 1, which pipefail turned into a silent stop of this whole script (1 Nov 2026).
if ! "$DOTNET" publish "$SRC/MokaCo.HRMS.API" -c Release -o "$PUB" --nologo -v q > "$PUB.log" 2>&1; then
  tail -25 "$PUB.log"
  die "dotnet publish failed (above); the running API is untouched"
fi
grep -vE '^\s*$' "$PUB.log" | tail -5 || true
rm -f "$PUB.log"
[[ -f "$PUB/MokaCo.HRMS.API.dll" ]] || die "publish produced no MokaCo.HRMS.API.dll"
echo "    $(ls "$PUB" | wc -l) files, $(du -sh "$PUB" | cut -f1)"

# =============================================================================
# 3. Service account, directories, files
# =============================================================================
if ! id -u "$RUNAS" >/dev/null 2>&1; then
  log "creating system user $RUNAS"
  sudo useradd --system --home-dir "$DATA" --shell /usr/sbin/nologin "$RUNAS"
fi

log "installing to $APP"
sudo mkdir -p "$APP" "$DATA/documents" /etc/mokaco "$WEBROOT"
sudo rsync -a --delete "$PUB/" "$APP/"
rm -rf "$PUB"
# mktemp -d makes the build folder mode 700 and rsync -a copies that onto $APP,
# which leaves the service user unable to cd into it (systemd: status=200/CHDIR).
# Set the permissions explicitly: owner root, group $RUNAS read-only, nobody else.
sudo chown -R root:"$RUNAS" "$APP"
sudo chmod 750 "$APP"
sudo chmod -R g+rX,o-rwx "$APP"

# uploaded documents live OUTSIDE the app directory so a redeploy never deletes
# them. Seed once from the source tree's App_Data if the target is still empty.
if [[ -z "$(sudo ls -A "$DATA/documents")" && -d "$SRC/MokaCo.HRMS.API/App_Data/documents" ]]; then
  log "seeding $DATA/documents from the source tree"
  sudo cp -a "$SRC/MokaCo.HRMS.API/App_Data/documents/." "$DATA/documents/"
fi
sudo chown -R "$RUNAS":"$RUNAS" "$DATA"
sudo chmod 750 "$DATA"

# =============================================================================
# 4. Environment — written ONCE; later runs keep it (that is where the JWT key
#    lives, and rotating it would log every user out)
# =============================================================================
if sudo test -f "$ENVF"; then
  log "keeping existing $ENVF"
else
  log "writing $ENVF (root-only)"
  JWT=$(openssl rand -base64 48 | tr -d '\n')
  {
    echo "ASPNETCORE_ENVIRONMENT=Production"
    echo "ASPNETCORE_URLS=http://127.0.0.1:$PORT"
    echo "DOTNET_PRINT_TELEMETRY_MESSAGE=false"
    echo "HOME=$DATA"
    echo "Storage__DocumentsPath=$DATA/documents"
    echo "Jwt__SecretKey=$JWT"
    sudo cat "$DBENV"
  } | sudo tee "$ENVF" >/dev/null
  sudo chmod 600 "$ENVF"
fi

# =============================================================================
# 5. systemd unit
# =============================================================================
log "installing $SVC.service"
sudo tee /etc/systemd/system/$SVC.service >/dev/null <<EOF
[Unit]
Description=MokaCo HRMS API
After=network-online.target mssql-server.service
Wants=network-online.target mssql-server.service

[Service]
Type=simple
User=$RUNAS
Group=$RUNAS
WorkingDirectory=$APP
EnvironmentFile=$ENVF
ExecStart=$DOTNET $APP/MokaCo.HRMS.API.dll
Restart=always
RestartSec=5
KillSignal=SIGINT
TimeoutStopSec=30
SyslogIdentifier=$SVC

# The app only ever writes under $DATA (documents, data-protection keys).
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=$DATA

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable "$SVC" >/dev/null 2>&1
since=$(date '+%Y-%m-%d %H:%M:%S')          # for the scripts check in step 7
sudo systemctl restart "$SVC"

# =============================================================================
# 6. nginx — site at /, API paths proxied, WebSockets for the hubs
# =============================================================================
log "configuring nginx"
# the Upgrade→Connection map must live in http{} scope, so it goes in conf.d
sudo tee "$NGINX_DIR/conf.d/mokaco-upgrade-map.conf" >/dev/null <<'EOF'
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}
EOF
# Real visitor address and scheme ($mokaco_client_ip, $mokaco_proto), used by every MokaCo site
# (this one, mokaco-default, mokaco-api, mokanco-site, the Google gate). The API keys its rate limits
# (sign-in, refresh, public booking, the gate) and the sign-in log on the address it is sent.
#
# CF-Connecting-IP and X-Forwarded-Proto are believed ONLY when the connection itself comes from a
# Cloudflare edge (QA3 SEC-4). Anybody can send those headers: trusted from everyone, a caller picks
# the address every limit counts. Not proxied by Cloudflare (the DNS points straight at the VM) ->
# the connection's own address and scheme, whatever the headers say; proxied -> the visitor's.
# The ranges are fetched from Cloudflare on every run; if that fails, the list built in below is used.
CF_BUILTIN=(
  # https://www.cloudflare.com/ips-v4 (unchanged since 2021)
  173.245.48.0/20 103.21.244.0/22 103.22.200.0/22 103.31.4.0/22 141.101.64.0/18 108.162.192.0/18
  190.93.240.0/20 188.114.96.0/20 197.234.240.0/22 198.41.128.0/17 162.158.0.0/15 104.16.0.0/13
  104.24.0.0/14 172.64.0.0/13 131.0.72.0/22
  # https://www.cloudflare.com/ips-v6
  2400:cb00::/32 2606:4700::/32 2803:f800::/32 2405:b500::/32 2405:8100::/32 2a06:98c0::/29
  2c0f:f248::/32
)
# Prints Cloudflare's current ranges, one per line, or nothing when the answer is not a plain list
# of at least 10 IPv4 and 5 IPv6 CIDRs (a captive portal, an error page, a cut transfer).
cloudflare_ranges_online() {
  local v4 v6
  v4=$(curl -fsS -m 10 https://www.cloudflare.com/ips-v4 2>/dev/null | tr -d '\r' | sed '/^[[:space:]]*$/d') || return 0
  v6=$(curl -fsS -m 10 https://www.cloudflare.com/ips-v6 2>/dev/null | tr -d '\r' | sed '/^[[:space:]]*$/d') || return 0
  grep -qvE '^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$' <<< "$v4" && return 0
  grep -qvE '^[0-9a-fA-F:]+:[0-9a-fA-F:]*/[0-9]{1,3}$' <<< "$v6" && return 0
  [[ $(wc -l <<< "$v4") -ge 10 && $(wc -l <<< "$v6") -ge 5 ]] || return 0
  printf '%s\n%s\n' "$v4" "$v6"
}
CF_RANGES=$(cloudflare_ranges_online)
if [[ -n "$CF_RANGES" ]]; then
  CF_SOURCE="fetched from www.cloudflare.com/ips-v4 and /ips-v6 on $(date -u +%F)"
else
  CF_RANGES=$(printf '%s\n' "${CF_BUILTIN[@]}")
  CF_SOURCE="the list built into deploy-api.sh (the fetch from www.cloudflare.com failed)"
fi
echo "    Cloudflare edge ranges: $(wc -l <<< "$CF_RANGES"), $CF_SOURCE"
{
  echo "# Written by deploy-api.sh (MokaCo.HRMS) on every run. Cloudflare ranges: $CF_SOURCE."
  echo "# CF-Connecting-IP / X-Forwarded-Proto count only from these addresses (QA3 SEC-4)."
  # shellcheck disable=SC2016   # nginx variables, written literally
  echo 'geo $mokaco_via_cloudflare {'
  echo '    default 0;'
  sed 's/^/    /; s/$/ 1;/' <<< "$CF_RANGES"
  echo '}'
  cat <<'EOF'
# From a Cloudflare edge: the visitor's address it reports (an address, nothing else); from anybody
# else: the connection's own address.
map "$mokaco_via_cloudflare:$http_cf_connecting_ip" $mokaco_client_ip {
    default                                   $remote_addr;
    "~^1:(?<mokaco_cf_ip>[0-9A-Fa-f:.]+)$"   $mokaco_cf_ip;
}
map "$mokaco_via_cloudflare:$http_x_forwarded_proto" $mokaco_proto {
    default   $scheme;
    "1:https" https;
    "1:http"  http;
}
EOF
} | sudo tee "$NGINX_DIR/conf.d/mokaco-client-ip.conf" >/dev/null

# THE SITE IS WRITTEN ON THE FIRST INSTALL ONLY. After it, enable-https-ip.sh / enable-tls.sh add
# HTTPS to it and enable-env-switch.sh the test switch; rewriting it here on every redeploy would wipe
# both (and the port-80 default_server below would clash with mokaco-default's).
if [[ -f "$NGINX_DIR/sites-available/mokaco" ]]; then
  log "keeping the existing nginx site $NGINX_DIR/sites-available/mokaco"
else
sudo tee "$NGINX_DIR/sites-available/mokaco" >/dev/null <<EOF
server {
    listen 80 default_server;
    server_name _;

    root $WEBROOT;
    index index.html;

    # employee document uploads go through /api/documents
    client_max_body_size 50m;

    # Everything the API owns. /hubs carries SignalR WebSockets, so the upgrade
    # headers and a long read timeout are required, not optional.
    location ~ ^/(api|hubs|iclock|health)(/|\$) {
        proxy_pass         http://127.0.0.1:$PORT;
        proxy_http_version 1.1;
        proxy_set_header   Host              \$host;
        proxy_set_header   X-Real-IP         \$remote_addr;
        proxy_set_header   X-Forwarded-For   \$mokaco_client_ip;
        proxy_set_header   X-Forwarded-Proto \$mokaco_proto;
        proxy_set_header   Upgrade           \$http_upgrade;
        proxy_set_header   Connection        \$connection_upgrade;
        proxy_read_timeout 3600s;
        proxy_buffering    off;
    }

    # Vite emits content-hashed files under /assets — cache them hard.
    location /assets/ {
        expires 1y;
        add_header Cache-Control "public, immutable";
        try_files \$uri =404;
    }

    # The React app: any other path is a client-side route.
    location / {
        try_files \$uri \$uri/ /index.html;
    }
}
EOF

# a holding page until the front end is built, so "/" is not a 403
if [[ ! -f "$WEBROOT/index.html" ]]; then
  sudo tee "$WEBROOT/index.html" >/dev/null <<'EOF'
<!doctype html><meta charset="utf-8"><title>MokaCo HRMS</title>
<body style="font-family:system-ui;margin:3rem"><h1>MokaCo HRMS</h1>
<p>API is deployed. The web app has not been built yet.</p>
<p><a href="/health">/health</a></p></body>
EOF
fi
sudo chown -R www-data:www-data "$WEBROOT"

fi

sudo ln -sf "$NGINX_DIR/sites-available/mokaco" "$NGINX_DIR/sites-enabled/mokaco"
sudo rm -f "$NGINX_DIR/sites-enabled/default"        # the stock "Welcome to nginx" page; file stays in sites-available
# The terminals' /iclock part is not this script's: it is only read. A reload loads every file as it is on
# disk, so when that file is not in the position terminals-forward.sh last checked, or a run of it did not
# finish, nginx is not reloaded here (the API is deployed all the same; nginx keeps what it loaded). Anything
# else (no state file above all) reloads as it always did. The check and the reload hold terminals-forward.sh's
# lock on the nginx folder, so a change of the terminals is never in the middle of them.
reload_nginx=1
exec 9<"$NGINX_DIR"
if ! flock -w "${TERMINALS_LOCK_WAIT:-120}" 9; then
  if [[ -f "$TERMINALS_STATE" ]]; then
    reload_nginx=0
    warn "a run of terminals-forward.sh or enable-tls.sh has held the lock on $NGINX_DIR for ${TERMINALS_LOCK_WAIT:-120} seconds:
     nginx is NOT reloaded by this run. Once it is over: bash ${TF:-$SRC/deploy/terminals-forward.sh} status, then sudo systemctl reload nginx"
  else
    warn "something has held the lock on $NGINX_DIR for ${TERMINALS_LOCK_WAIT:-120} seconds; no state file: the reload goes on as it always did"
  fi
fi
if [[ $reload_nginx == 1 && -n "$TF" ]]; then
  rc=0; terminals=$(NGINX_DIR="$NGINX_DIR" bash "$TF" reload-ok 2>&1 9<&-) || rc=$?
  case $rc in
    0) echo "    terminals (/iclock): $terminals" ;;
    3) reload_nginx=0
       warn "terminals (/iclock): $terminals"
       warn "nginx is NOT reloaded by this run: the terminals' site file is not in the position terminals-forward.sh checked.
     Run: bash $TF status" ;;
    *) warn "terminals (/iclock): the check could not be made ($terminals); the reload goes on as it always did" ;;
  esac
elif [[ $reload_nginx == 1 && -f "$TERMINALS_STATE" ]]; then
  reload_nginx=0
  warn "terminals-forward.sh is not beside this script nor in $SRC/deploy, so the terminals' position cannot be
     checked: nginx is NOT reloaded by this run."
fi
sudo nginx -t
if [[ $reload_nginx == 1 ]]; then sudo systemctl reload nginx 9<&-; fi
exec 9<&-

# =============================================================================
# 7. Verify
# =============================================================================
log "verifying"
sleep 4
echo "--- service:"; systemctl is-active "$SVC" | sed 's/^/    /'
echo "--- Kestrel direct   :"; curl -s -m 5 "http://127.0.0.1:$PORT/health" | sed 's/^/    /'; echo
BASE=http://127.0.0.1
curl -sk -o /dev/null -m 5 https://127.0.0.1/ && BASE=https://127.0.0.1   # port 80 only redirects since HTTPS
echo "--- through nginx    :"; curl -sk -m 5 "$BASE/health" | sed 's/^/    /'; echo
echo "--- login endpoint answers (400/401 = alive, it just needs a body):"
echo "    HTTP $(curl -sk -o /dev/null -w '%{http_code}' -m 5 -X POST "$BASE/api/auth/login" -H 'Content-Type: application/json' -d '{}')"
echo "--- last log lines:"; sudo journalctl -u "$SVC" -n 15 --no-pager -o cat | sed 's/^/    /'

# QA3 deploy guard: the API names every docs/NN_*.sql it calls that the database lacks, and /health says
# "schema":"behind" until they are applied. Production is not stopped for it - the scripts are applied by hand and
# no restart is needed after - but it is said here, loudly, with the list.
health=$(curl -s -m 10 "http://127.0.0.1:$PORT/health" || true)
if grep -q '"schema":"behind"' <<< "$health"; then
  echo
  echo "!!! WARNING: the database lacks scripts this API calls; their features fail until they are applied:"
  sudo journalctl -u "$SVC" --since "$since" --no-pager -o cat | grep -o 'DATABASE SCRIPTS NOT APPLIED: [^ ]*\( [^ ]*\)*\.sql' \
    | tail -n 1 | sed 's/^/    /' || true
  echo "!!! Apply each, in number order: sqlcmd -C -I -b -S 127.0.0.1 -U <login> -d MokaCo_HRMS -i docs/NN_....sql"
  echo
elif grep -q '"schema":"unknown"' <<< "$health"; then
  echo "!!! WARNING: the API could not check the database's scripts (the journal says why)."
fi

if systemctl is-active --quiet "$SVC" && curl -skf -m 5 "$BASE/health" >/dev/null; then
  cat <<EOF

API is up. From your laptop (tunnel up):  http://82.146.175.34/health

Day to day:
  sudo systemctl status $SVC          sudo journalctl -u $SVC -f
  bash ~/src/MokaCo.HRMS/deploy/deploy-api.sh   (redeploy after a new sync)

Next: the front end.
EOF
else
  die "the service is not healthy — the journal lines above say why"
fi
