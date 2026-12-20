#!/usr/bin/env bash
# A test of deploy/deploy-site.sh (the public website: a full run, --status and --switch sis|hrms) against a throwaway
# nginx folder, with a REAL nginx on high ports of the loopback (nginx -t, reloads and the requests through it) and
# stand-ins for everything else: sudo (runs the command, refuses a write outside this test's folder), systemctl
# (only "reload nginx", which reloads the test's nginx), certbot (never needed: the invented names do not resolve),
# npm (a two-page build), and four small web servers that play the HRMS API, the HRMS's test API, the live SIS (https,
# answers only for its own name, like its Caddy) and SIS's testing site (http). No server, no real data: every name,
# address and number here is invented (example.test).
#   bash tests/deploy/deploy-site-test.sh                     (DEPLOY_SITE_TEST_KEEP=1 keeps its folder to look at)
#   SIS_REPO=<a SIS checkout> bash tests/deploy/deploy-site-test.sh   also runs SIS's own read-only checker,
#                                                             deploy/booking-site.sh check, against the result
# Needs bash, nginx (nginx-light is enough), node, curl, flock, openssl and python3. Run it as root (nginx's test
# instance and the website's folder ownership); it listens on the loopback only.
# What it proves: each position and back, a second switch that changes nothing, a refused file put back (a real
# nginx refusal, nginx already refusing, a target that does not answer, a reload that fails, a session that drops at
# the reload, nginx refusing the file put back), a run killed between writing the file and the reload caught by the next
# one (--status, --switch, a full run), a half-switched file and a missing path refused, a full run after a switch
# keeping SIS, the state file (one that contradicts itself refused), the pay page's bank host (every host the HRMS
# accepts, a refused one never replaced by itself), the lock file shared by root and another user, the test copy of the
# website on its own file (its first-run line without SITE_NAME refused), and that nothing else in the nginx folder
# ever changes.
# shellcheck disable=SC2016   # nginx variables and the checks are written literally on purpose
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$(cd "$HERE/../../deploy" && pwd)/deploy-site.sh"
for tool in node curl flock openssl python3; do command -v "$tool" >/dev/null || { echo "\"$tool\" is not installed here."; exit 2; }; done
NGINX_BIN=${NGINX_BIN:-$(command -v nginx || echo /usr/sbin/nginx)}
[ -x "$NGINX_BIN" ] || { echo "nginx is not installed here (apt-get install nginx-light)."; exit 2; }
[ "$(id -u)" = 0 ] || { echo "Run this as root (the test's nginx and the website's folder ownership)."; exit 2; }
T="$(mktemp -d "${TMPDIR:-/tmp}/deploy-site-test.XXXXXX")" || { echo "No temporary folder."; exit 2; }
T="$(cd "$T" && pwd -P)"
[ "${#T}" -gt 20 ] || { echo "The temporary folder's path is not usable: \"$T\"."; exit 2; }
chmod 755 "$T"
N="$T/nginx"
PIDS=()
finish() {
  local pid
  [ ! -f "$N/nginx.pid" ] || "$NGINX_BIN" -p "$N/" -c "$N/nginx.conf" -e "$N/error.log" -s stop 2>/dev/null || true
  for pid in "${PIDS[@]}"; do kill "$pid" 2>/dev/null || true; done
  if [ -n "${DEPLOY_SITE_TEST_KEEP:-}" ]; then echo "Kept: $T"; else rm -rf -- "$T"; fi
}
trap finish EXIT
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY='*' no_proxy='*'

passed=0 failed=0 skipped=0 OUT="" RC=0
ok()   { passed=$((passed + 1)); printf '  ok    %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; printf '%s\n' "$OUT" | tail -n 25 | sed 's/^/        /'; }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
# all <conditions>: each one eval'd in a subshell without pipefail, so "curl ... | grep -q" means what it says
all() { local c; for c in "$@"; do ( set +o pipefail; eval "$c" ) || { echo "        (not true: $c)"; return 1; }; done; }
says() { grep -qF -- "$1" <<< "$OUT"; }
says_not() { ! grep -qF -- "$1" <<< "$OUT"; }
code() { [ "$RC" = "$1" ]; }
calls() { cat "$T/calls.log" 2>/dev/null; }
sum() { sha256sum < "$1" | cut -d' ' -f1; }

# ------------------------------------------------------------------------------------------------ ports and stand-ins
read -r HTTPS_P HTTP_P HRMS_P HRMST_P SIS_P SIST_P DEAD_P < <(node -e '
  const net = require("net"); const out = []; const servers = [];
  const next = () => { if (out.length === 7) { servers.forEach(s => s.close()); console.log(out.join(" ")); return; }
    const s = net.createServer(); servers.push(s); s.listen(0, "127.0.0.1", () => { out.push(s.address().port); next(); }); };
  next();')
[[ "$HTTPS_P" =~ ^[0-9]+$ && "$DEAD_P" =~ ^[0-9]+$ ]] || { echo "No free ports were found."; exit 2; }
mkdir -p "$T/bin" "$T/ctl" "$T/tmp" "$T/run" "$T/www" "$T/home/src/mokanco-lb" "$T/certs" \
         "$N/conf.d" "$N/sites-available" "$N/sites-enabled" "$N/tmp"
: > "$T/calls.log"

# a certificate for the stand-ins of SIS's own nginx sites and of SIS's web server
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -keyout "$T/certs/sis.key" -out "$T/certs/sis.crt" \
  -subj "/CN=sis.example.test" -addext "subjectAltName=DNS:sis.example.test,DNS:test.sis.example.test,DNS:app.example.test" 2>/dev/null

# the upstreams: they answer every path with what they saw (Host, Origin, X-Forwarded-For, TLS name, upgrade)
cat > "$T/upstream.mjs" <<'EOF'
import http from 'node:http';
import https from 'node:https';
import fs from 'node:fs';
const [, , kind, port, ctl, certs] = process.argv;
const own = { sis: 'sis.example.test', sistest: 'test.sis.example.test' }[kind];   // SIS answers only for its own name
const seen = (req) => ({ who: kind, method: req.method, url: req.url, host: (req.headers.host || '').replace(/:\d+$/, ''),
  origin: req.headers.origin || '', xff: req.headers['x-forwarded-for'] || '', upgrade: req.headers.upgrade || '',
  connection: req.headers.connection || '', sni: req.socket.servername || '' });
const handler = (req, res) => {
  let bytes = 0;
  req.on('data', (c) => { bytes += c.length; });
  req.on('end', () => {
    const s = { ...seen(req), bytes };
    fs.appendFileSync(`${ctl}/requests.log`, JSON.stringify(s) + '\n');
    if (own && s.host !== own) { res.writeHead(421, { 'Content-Type': 'application/json' }); res.end(JSON.stringify({ ...s, error: 'NOT SIS NAME' })); return; }
    const h = { 'Content-Type': 'application/json' };
    if (own) h['X-Served-By'] = 'sis';
    res.writeHead(200, h); res.end(JSON.stringify(s));
  });
};
const server = kind === 'sis'
  ? https.createServer({ key: fs.readFileSync(`${certs}/sis.key`), cert: fs.readFileSync(`${certs}/sis.crt`) }, handler)
  : http.createServer(handler);
server.on('upgrade', (req, socket) => {
  const s = seen(req);
  fs.appendFileSync(`${ctl}/requests.log`, JSON.stringify(s) + '\n');
  socket.end(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nX-Seen: ${JSON.stringify(s)}\r\n\r\n`);
});
server.listen(Number(port), '127.0.0.1');
EOF
for spec in "hrms $HRMS_P" "hrmstest $HRMST_P" "sis $SIS_P" "sistest $SIST_P"; do
  # shellcheck disable=SC2086
  set -- $spec
  node "$T/upstream.mjs" "$1" "$2" "$T/ctl" "$T/certs" & PIDS+=("$!")
done
for p in "$HRMS_P" "$HRMST_P" "$SIST_P"; do
  for _ in $(seq 1 50); do curl -fsS -m 1 "http://127.0.0.1:$p/health" >/dev/null 2>&1 && break; sleep 0.1; done
done
for _ in $(seq 1 50); do curl -ksS -m 1 -H 'Host: sis.example.test' "https://127.0.0.1:$SIS_P/health" >/dev/null 2>&1 && break; sleep 0.1; done
: > "$T/ctl/requests.log"

# sudo: runs the command as it is (this test runs as root), and refuses a write anywhere outside this test's folder
# (an absolute path among its arguments; openssl's -subj /CN=... is a name, not a path)
cat > "$T/bin/sudo" <<EOF
#!/usr/bin/env bash
printf 'sudo %s\n' "\$*" >> "$T/calls.log"
case "\$1" in
  tee|cp|mv|rm|ln|mkdir|chmod|chown|install|openssl|touch)
    for a in "\$@"; do
      case "\$a" in /CN=*) ;; /*) case "\$a" in "$T"/*) ;; *) echo "OUTSIDE THE TEST FOLDER: \$*" >> "$T/calls.log"; echo "sudo (test): refused, \$a is outside the test folder" >&2; exit 1 ;; esac ;; esac
    done ;;
esac
exec "\$@"
EOF
# nginx: the real one, on this test's folder; ctl/nginx-refuses makes -t and -T fail as if another site were broken,
# ctl/nginx-refuses-from <n> from the n-th -t or -T on (counted in ctl/nginx-calls)
cat > "$T/bin/nginx" <<EOF
#!/usr/bin/env bash
printf 'nginx %s\n' "\$*" >> "$T/calls.log"
if [ -f "$T/ctl/nginx-refuses" ]; then
  case " \$* " in *" -t "*|*" -T "*) echo 'nginx: [emerg] an invented error in another site (test)' >&2; exit 1 ;; esac
fi
if [ -f "$T/ctl/nginx-refuses-from" ]; then
  case " \$* " in *" -t "*|*" -T "*)
    n=\$(( \$(cat "$T/ctl/nginx-calls" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "$T/ctl/nginx-calls"
    [ "\$n" -lt "\$(cat "$T/ctl/nginx-refuses-from")" ] || { echo 'nginx: [emerg] an invented error in another site (test)' >&2; exit 1; } ;;
  esac
fi
exec "$NGINX_BIN" -p "$N/" -c "$N/nginx.conf" -e "$N/error.log" "\$@"
EOF
# systemctl: only "reload nginx"; ctl/reload-fails refuses it (nginx.service not active), ctl/hup-at-reload drops the
# session just as the reload is asked for (SIGHUP to the script, once; the reload does not happen)
cat > "$T/bin/systemctl" <<EOF
#!/usr/bin/env bash
printf 'systemctl %s\n' "\$*" >> "$T/calls.log"
[ "\$*" = "reload nginx" ] || { echo "NOT A RELOAD: systemctl \$*" >> "$T/calls.log"; exit 1; }
if [ -f "$T/ctl/reload-fails" ]; then echo "nginx.service is not active, cannot reload. (test)" >&2; exit 1; fi
if [ -f "$T/ctl/hup-at-reload" ]; then rm -f "$T/ctl/hup-at-reload"; kill -HUP "\$PPID"; exit 1; fi
exec "$NGINX_BIN" -p "$N/" -c "$N/nginx.conf" -e "$N/error.log" -s reload
EOF
printf '#!/usr/bin/env bash\necho "RAN certbot $*" >> "%s/calls.log"\nexit 1\n' "$T" > "$T/bin/certbot"
cat > "$T/bin/npm" <<EOF
#!/usr/bin/env bash
printf 'npm %s\n' "\$*" >> "$T/calls.log"
case "\$*" in
  ci*) echo "added 0 packages (test)" ;;
  "run build") mkdir -p dist/pay dist/_astro
    printf '<html><body>rooms <script>const api = "%s";</script></body></html>\n' "\$PUBLIC_BOOKING_API" > dist/index.html
    echo '<html><body>our story</body></html>' > dist/our-story.html
    echo '<html><body>pay</body></html>' > dist/pay/index.html
    echo '<html><body>not found</body></html>' > dist/404.html ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$T/bin/"*
echo '{"name":"invented-site","private":true}' > "$T/home/src/mokanco-lb/package.json"

# ------------------------------------------------------------------------------------------------ the nginx folder
cat > "$N/nginx.conf" <<EOF
pid $N/nginx.pid;
error_log $N/error.log;
events { worker_connections 64; }
http {
    access_log $N/access.log;
    client_body_temp_path $N/tmp/body;
    proxy_temp_path       $N/tmp/proxy;
    fastcgi_temp_path     $N/tmp/fastcgi;
    uwsgi_temp_path       $N/tmp/uwsgi;
    scgi_temp_path        $N/tmp/scgi;
    include $N/conf.d/*.conf;
    include $N/sites-enabled/*;
}
EOF
# what deploy-api.sh writes (its shape; an invented "Cloudflare" range, and 127.0.0.2 playing a Cloudflare edge)
cat > "$N/conf.d/mokaco-client-ip.conf" <<'EOF'
# Written by deploy-api.sh (MokaCo.HRMS) on every run. (A stand-in of the test.)
geo $mokaco_via_cloudflare {
    default 0;
    198.51.100.0/24 1;
    127.0.0.2/32 1;
}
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
echo 'map $http_upgrade $connection_upgrade { default upgrade; "" close; }' > "$N/conf.d/upgrade.conf"
# the HRMS's own app (nobody may touch it)
cat > "$N/sites-available/app" <<EOF
server {
    listen $HTTPS_P ssl;
    server_name app.example.test;
    ssl_certificate     $T/certs/sis.crt;
    ssl_certificate_key $T/certs/sis.key;
    location ~ ^/(api|hubs|iclock|health)(/|\$) { proxy_pass http://127.0.0.1:$HRMS_P; proxy_set_header Host \$host; }
}
EOF
# the live SIS's names handed to its web server over https (the shape share-ports-with-caddy.sh writes)
cat > "$N/sites-available/sis-live" <<EOF
# Written by deploy/share-ports-with-caddy.sh (a stand-in of the test)
server {
    listen $HTTP_P;
    server_name sis.example.test;
    location / {
        proxy_pass http://127.0.0.1:$DEAD_P;
    }
}
server {
    listen $HTTPS_P ssl;
    server_name sis.example.test;
    ssl_certificate     $T/certs/sis.crt;
    ssl_certificate_key $T/certs/sis.key;
    location / {
        proxy_pass https://127.0.0.1:$SIS_P;
        proxy_ssl_server_name on;
        proxy_ssl_name \$host;
        proxy_http_version 1.1;
        proxy_set_header Host              \$host;
        proxy_set_header X-Forwarded-For   \$mokaco_client_ip;
    }
}
EOF
# SIS's testing site behind nginx in plain http (the shape SIS's install.sh --behind-nginx writes, after certbot)
cat > "$N/sites-available/sis-testing" <<EOF
# Made by SIS deploy/install.sh: test.sis.example.test -> SIS (a stand-in of the test)
server {
    listen $HTTP_P;
    server_name test.sis.example.test;
    location / {
        proxy_pass http://127.0.0.1:$SIST_P;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-For \$remote_addr;
    }
    listen $HTTPS_P ssl; # managed by Certbot
    ssl_certificate     $T/certs/sis.crt;
    ssl_certificate_key $T/certs/sis.key;
}
EOF
for s in app sis-live sis-testing; do ln -s "$N/sites-available/$s" "$N/sites-enabled/$s"; done
"$NGINX_BIN" -p "$N/" -c "$N/nginx.conf" -e "$N/error.log" -t 2>/dev/null || { echo "The test's nginx folder is refused by nginx:"; "$NGINX_BIN" -p "$N/" -c "$N/nginx.conf" -e "$N/error.log" -t; exit 2; }
"$NGINX_BIN" -p "$N/" -c "$N/nginx.conf" -e "$N/error.log" || { echo "The test's nginx did not start."; exit 2; }
for _ in $(seq 1 50); do [ -s "$N/nginx.pid" ] && [ -n "$(pgrep -P "$(cat "$N/nginx.pid")")" ] && break; sleep 0.1; done
STEADY=$(pgrep -P "$(cat "$N/nginx.pid")" | wc -l)

# what must never change: the other sites and nginx's own files
others_print() { (cd "$N" && for f in nginx.conf conf.d/* sites-available/app sites-available/sis-live sites-available/sis-testing sites-enabled/app sites-enabled/sis-live sites-enabled/sis-testing; do printf '%s %s %s\n' "$f" "$(readlink "$f" || true)" "$(sum "$f")"; done); }
OTHERS_BEFORE="$(others_print)"

# ------------------------------------------------------------------------------------------------ running the script
LIVE="$N/sites-available/mokanco-site"
STATE="$T/state/mokanco-site.booking-target"
TLIVE="$N/sites-available/rooms-test"
TSTATE="$T/state/rooms-test.booking-target"
# workers: the test nginx's worker processes now. A reload returns at once and the old workers keep answering for a
# moment, so after a run that reloaded, the checks wait until every worker from before has gone (a real nginx does the
# same in milliseconds; the script itself waits for the side it switched to)
workers() { pgrep -P "$(cat "$N/nginx.pid" 2>/dev/null || echo 0)" 2>/dev/null | sort | tr '\n' ' '; }
settle() {   # until no worker from before is left and only as many workers run as when nginx started
  local before="$1" _ pid now gone
  for _ in $(seq 1 50); do
    now=$(workers) gone=1
    for pid in $before; do if [[ " $now " == *" $pid "* ]]; then gone=0; fi; done
    [ "$gone" = 1 ] && [ "$(wc -w <<< "$now")" = "$STEADY" ] && return 0
    sleep 0.1
  done
}
# ds <arguments>: the live website (SITE_NAME left to its default); any VAR=value before it reaches the script
ds() {
  local before; before=$(workers)
  : > "$T/calls.log"
  OUT="$(cd "$T" && PATH="$T/bin:$PATH" HOME="$T/home" TMPDIR="$T/tmp" NGINX_DIR="$N" \
    SITE_HTTPS_PORT="$HTTPS_P" SITE_HTTP_PORT="$HTTP_P" TLS_DIR="$T/tls" LE_DIR="$T/le" ACME_DIR="$T/acme" \
    SITE_ROOT="${SITE_ROOT:-$T/www/mokanco-site}" SITE_STATE="${SITE_STATE:-$STATE}" SITE_LOCK="${SITE_LOCK:-$T/run/mokanco-site.lock}" \
    SITE_HOST="${SITE_HOST-rooms.example.test}" bash "$SCRIPT" "$@" 2>&1 < /dev/null)"; RC=$?
  if calls | grep -q '^systemctl reload nginx$'; then settle "$before"; fi
}
# tds <arguments>: the test copy of the website, on its own file, folder, state and lock
tds() {
  SITE_NAME=rooms-test SITE_ROOT="$T/www/rooms-test" SITE_STATE="$TSTATE" SITE_LOCK="$T/run/rooms-test.lock" \
    SITE_HOST="${SITE_HOST-test-rooms.example.test}" ds "$@"
}
quiet() { ! calls | grep -qE '^RAN certbot|NOT A RELOAD|OUTSIDE THE TEST FOLDER'; }
reloads() { calls | grep -c '^systemctl reload nginx$' || true; }
# ask <host> <path> [curl arguments]: through the test's nginx, as a browser of the website would
ask() { local h="$1" p="$2"; shift 2; curl -sk -m 5 --resolve "$h:$HTTPS_P:127.0.0.1" "$@" "https://$h:$HTTPS_P$p"; }
seen() { ask "$@" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(" ".join("%s=%s" % (k, d.get(k, "")) for k in ("who","host","origin","xff","sni")))' 2>/dev/null; }
hub() { ask "$1" /hubs/booking/negotiate --http1.1 -H 'Connection: Upgrade' -H 'Upgrade: websocket' -D - -o /dev/null | tr -d '\r' | grep -E '^(HTTP|X-Seen)' | tr '\n' ' '; }
feedback() { head -c "$2" /dev/zero | tr '\0' 'a' | ask "$1" /api/public/feedback -X POST -H 'Content-Type: application/json' --data-binary @- -o /dev/null -w '%{http_code}'; }
only_target_lines_differ() {   # the copy and the file differ only in proxy_pass, Host and proxy_ssl lines
  diff "$1" "$2" | grep -E '^[<>]' | grep -vE '^[<>] +(proxy_pass|proxy_set_header +Host|proxy_ssl_server_name|proxy_ssl_name) ' | grep -q . && return 1
  diff -q "$1" "$2" >/dev/null && return 1
  return 0
}
state_says() { grep -qxF -- "$1" "${2:-$STATE}"; }
answered_by() { [ "$(seen "${2:-rooms.example.test}" /api/public/booking/catalog | cut -d" " -f1)" = "who=$1" ]; }
reload_by_hand() { local before; before=$(workers); "$NGINX_BIN" -p "$N/" -c "$N/nginx.conf" -e "$N/error.log" -s reload 2>/dev/null; settle "$before"; }

# ------------------------------------------------------------------------------------------------ the command line
echo "The command line"
ds --switch
check "--switch without a side is refused" all 'code 1' 'says "--switch takes sis or hrms"' 'says "Nothing was changed."'
ds --switch both
check "--switch takes sis or hrms only" all 'code 1' 'says "--switch takes sis or hrms"'
ds now
check "an unknown word is refused" all 'code 1' 'says "usage: bash"'
ds --status
check "--status before the website exists: said, exit code 3" all 'code 3' 'says "There is no site file $LIVE"'
SITE_CONFIRM=rooms.example.test ds --switch sis
check "--switch before the website exists: refused" all 'code 1' 'says "There is no site file $LIVE"' '[ ! -e "$LIVE" ]'
PAY_BANK_HOST=https://pay.example.test ds
check "PAY_BANK_HOST must be a Mastercard gateway host" all 'code 1' 'says "PAY_BANK_HOST must be the bank'"'"'s gateway host alone"' '! calls | grep -q "^npm"'
PAY_BANK_HOST=https://bank.gateway.mastercard.com/checkout ds
check "PAY_BANK_HOST takes the host alone, no path" all 'code 1' 'says "PAY_BANK_HOST must be"'
SIS_UPSTREAM=https://127.0.0.1:8443/api ds --status
check "SIS_UPSTREAM takes no path" all 'code 1' 'says "SIS_UPSTREAM must be a scheme, an address and a port"'
SITE_HOST="" tds
check "the test copy needs its own name on its first run" all 'code 1' 'says "rooms-test is not the live website'"'"'s site file: give its own name"' '! calls | grep -q "^npm"'

# ------------------------------------------------------------------------------------------------ a first full run
echo "A first full run of the live website (stand-ins: rooms.example.test, the HRMS on $HRMS_P)"
HRMS_API_PORT=$HRMS_P ds
check "the full run builds, publishes and writes its site" all 'code 0' '[ -f "$LIVE" ]' '[ "$(readlink "$N/sites-enabled/mokanco-site")" = "$LIVE" ]' \
  '[ -f "$T/www/mokanco-site/index.html" ]' 'says "booking paths: the HRMS (http://127.0.0.1:$HRMS_P) (from a first install)"' quiet
check "the state file says the HRMS (the five lines booking-site.sh shows first)" all 'state_says target=hrms' 'state_says "proxy_pass=http://127.0.0.1:$HRMS_P"' \
  'state_says "host=\$host"' 'state_says "hrms_proxy_pass=http://127.0.0.1:$HRMS_P"' 'sed -n 4p "$STATE" | grep -q "^site=https://rooms.example.test (nginx site file $LIVE)$"' \
  '[ "$(sed -n 5p "$STATE" | cut -c1-8)" = "written=" ]'
check "the website answers through nginx (/learn, /, /pay/ with the bank's test host)" all \
  '[ "$(ask rooms.example.test /learn -o /dev/null -w "%{http_code}")" = 301 ]' '[ "$(ask rooms.example.test / -o /dev/null -w "%{http_code}")" = 200 ]' \
  'ask rooms.example.test /pay/ -D - -o /dev/null | grep -q "frame-src https://test-bobsal.gateway.mastercard.com;"'
check "the three paths reach the HRMS with the website's Host, its Origin and the visitor's address" all \
  '[ "$(seen rooms.example.test /api/public/booking/catalog)" = "who=hrms host=rooms.example.test origin=https://rooms.example.test xff=127.0.0.1 sni=" ]' \
  '[ "$(feedback rooms.example.test 100)" = 200 ]' 'tail -n 1 "$T/ctl/requests.log" | grep -q "\"who\":\"hrms\",\"method\":\"POST\",\"url\":\"/api/public/feedback\""' \
  'hub rooms.example.test | grep -q "101 .*\"who\":\"hrms\".*\"upgrade\":\"websocket\",\"connection\":\"upgrade\""'
check "the feedback path keeps its 16k body limit" all '[ "$(feedback rooms.example.test 20000)" = 413 ]'
cp -p "$LIVE" "$T/first-run.site"
ds --status
check "--status: all three at the HRMS, the state agrees, the HRMS answers" all 'code 0' 'says "=> all three go to the HRMS (http://127.0.0.1:$HRMS_P)."' \
  'says "it agrees with the site file"' 'says "the website'"'"'s catalogue: answered by the HRMS (HTTP 200"' 'says "Nothing was changed."' '[ "$(reloads)" = 0 ]'

# ------------------------------------------------------------------------------------------------ to SIS and again
echo "To SIS (SIS's name handed to its web server over https, as share-ports-with-caddy.sh does)"
SIS_DOMAIN=sis.example.test ds --switch sis
check "without a terminal the website's name must be given: refused, nothing changed" all 'code 1' 'says "--switch asks for the website'"'"'s name in a terminal"' \
  '[ "$(sum "$LIVE")" = "$(sum "$T/first-run.site")" ]' '[ "$(reloads)" = 0 ]'
SIS_DOMAIN=sis.example.test SITE_CONFIRM=rooms.example.com ds --switch sis
check "a wrong name: cancelled, nothing changed" all 'code 1' 'says "Cancelled: \"rooms.example.com\" is not rooms.example.test. Nothing was changed."' \
  '[ "$(sum "$LIVE")" = "$(sum "$T/first-run.site")" ]'
SIS_DOMAIN=sis.example.test SITE_CONFIRM=rooms.example.test ds --switch sis
check "the switch: SIS's address is where nginx sends SIS's name (the https site)" all 'code 0' \
  'says "after: they go to SIS (https://127.0.0.1:$SIS_P as sis.example.test), TLS name sis.example.test"' \
  'says "(SIS'"'"'s address: what nginx sends sis.example.test to (its https site, $N/sites-enabled/sis-live))"' 'says "switched: the three booking paths of https://rooms.example.test now go to SIS"' quiet \
  'says "From SIS:  sudo env BOOKING_SITE_STATE=$STATE bash /opt/sis/SIS_Backend/deploy/booking-site.sh check --expect sis"' \
  'says_not "reads every enabled site"'
check "the previous file is kept as .before-switch, and only proxy_pass, Host and the TLS name changed" all \
  '[ "$(sum "$LIVE.before-switch")" = "$(sum "$T/first-run.site")" ]' 'only_target_lines_differ "$LIVE.before-switch" "$LIVE"' \
  '[ "$(grep -c "proxy_pass         https://127.0.0.1:$SIS_P;\|proxy_pass           https://127.0.0.1:$SIS_P;" "$LIVE")" = 3 ]' \
  '[ "$(grep -c "proxy_ssl_name     sis.example.test;\|proxy_ssl_name       sis.example.test;" "$LIVE")" = 3 ]' 'says "The lines that changed"'
check "nginx -t, one reload, the website answers, the catalogue was answered by SIS" all '[ "$(reloads)" = 1 ]' 'calls | grep -q "^nginx -t$"' \
  'says "https://rooms.example.test/learn answers 301; the catalogue was answered by SIS (X-Served-By: sis, HTTP 200)"'
check "the three paths reach SIS with Host sis.example.test, SIS's TLS name, the website's Origin, the visitor's address" all \
  '[ "$(seen rooms.example.test /api/public/booking/catalog)" = "who=sis host=sis.example.test origin=https://rooms.example.test xff=127.0.0.1 sni=sis.example.test" ]' \
  'ask rooms.example.test /api/public/booking/catalog -D - -o /dev/null | tr -d "\r" | grep -qix "X-Served-By: sis"' \
  '[ "$(feedback rooms.example.test 100)" = 200 ]' 'tail -n 1 "$T/ctl/requests.log" | grep -q "\"who\":\"sis\",\"method\":\"POST\",\"url\":\"/api/public/feedback\""' \
  'hub rooms.example.test | grep -q "101 .*\"who\":\"sis\".*\"upgrade\":\"websocket\",\"connection\":\"upgrade\""' \
  '[ "$(feedback rooms.example.test 20000)" = 413 ]'
check "SIS counts the guest's own address: a visitor's own X-Forwarded-For or CF-Connecting-IP is not believed, a Cloudflare edge's is" all \
  '[ "$(seen rooms.example.test /api/public/booking/catalog -H "X-Forwarded-For: 203.0.113.9" -H "CF-Connecting-IP: 203.0.113.9" | cut -d" " -f4)" = xff=127.0.0.1 ]' \
  '[ "$(seen rooms.example.test /api/public/booking/catalog --interface 127.0.0.2 -H "CF-Connecting-IP: 203.0.113.9" | cut -d" " -f4)" = xff=203.0.113.9 ]'
check "WebSocket upgrade, the 3600 s read timeout, the 16k limit, Origin and X-Forwarded-For are as they were" all \
  '[ "$(grep -c "proxy_read_timeout 3600s;" "$LIVE")" = 1 ]' '[ "$(grep -c "client_max_body_size 16k;" "$LIVE")" = 1 ]' \
  '[ "$(grep -c "Origin            https://rooms.example.test;" "$LIVE")" = 3 ]' '[ "$(grep -c "X-Forwarded-For   \$mokaco_client_ip;" "$LIVE")" = 3 ]' \
  'grep -q "Connection        \$connection_upgrade;" "$LIVE"'
check "the state file says SIS and remembers the HRMS's address" all 'state_says target=sis' 'state_says "proxy_pass=https://127.0.0.1:$SIS_P"' \
  'state_says host=sis.example.test' 'state_says "hrms_proxy_pass=http://127.0.0.1:$HRMS_P"' 'state_says sis_host=sis.example.test'
cp -p "$LIVE" "$T/switched.site"; cp -p "$LIVE.before-switch" "$T/switched.copy"; cp -p "$STATE" "$T/switched.state"
SITE_CONFIRM=rooms.example.test ds --switch sis
check "the same switch again: nothing changes, and it says so (SIS's name remembered)" all 'code 0' 'says "already go to SIS (https://127.0.0.1:$SIS_P as sis.example.test): nothing to change"' \
  'says "Nothing was changed in nginx."' '[ "$(sum "$LIVE")" = "$(sum "$T/switched.site")" ]' '[ "$(sum "$LIVE.before-switch")" = "$(sum "$T/switched.copy")" ]' \
  '[ "$(sum "$STATE")" = "$(sum "$T/switched.state")" ]' '[ "$(reloads)" = 0 ]' '! calls | grep -qE "^sudo (cp|mv|ln|tee|rm|chmod) "'
ds --status
check "--status after the switch: SIS, the state agrees, the copy is named, SIS answers" all 'code 0' \
  'says "=> all three go to SIS (https://127.0.0.1:$SIS_P as sis.example.test)."' 'says "it agrees with the site file"' \
  'says "the copy kept by the last switch: $LIVE.before-switch"' 'says "answered by SIS (X-Served-By: sis, HTTP 200)"'

# ------------------------------------------------------------------------------------------------ a full run keeps SIS
echo "A full run after the switch"
ds
check "a full run reads the state file and keeps SIS: the file comes out exactly as the switch wrote it (tested, reloaded)" all 'code 0' \
  'says "booking paths: SIS (https://127.0.0.1:$SIS_P as sis.example.test) (from the state file $STATE)"' \
  'says "the site file is already exactly this: nginx -t and a reload all the same"' '[ "$(reloads)" = 1 ]' '[ "$(sum "$LIVE")" = "$(sum "$T/switched.site")" ]' \
  '[ "$(sum "$STATE")" = "$(sum "$T/switched.state")" ]' 'calls | grep -q "^npm run build$"' 'says "Booking: the website'"'"'s three paths go to SIS"' quiet
check "... and the paths still reach SIS" all '[ "$(seen rooms.example.test /api/public/booking/catalog)" = "who=sis host=sis.example.test origin=https://rooms.example.test xff=127.0.0.1 sni=sis.example.test" ]'
HRMS_API_PORT=5078 ds
check "a full run refuses an HRMS_API_PORT other than the HRMS address the state file keeps, before building" all 'code 1' \
  'says "HRMS_API_PORT=5078, but the HRMS address the paths of $LIVE go back to is http://127.0.0.1:$HRMS_P (the state file):"' \
  'says "SITE_NAME=<its site file>"' '! calls | grep -q "^npm"' '[ "$(sum "$LIVE")" = "$(sum "$T/switched.site")" ]' '[ "$(sum "$STATE")" = "$(sum "$T/switched.state")" ]'
SIS_DOMAIN=test.sis.example.test ds
check "... and a SIS_DOMAIN other than the SIS the paths go to" all 'code 1' \
  'says "SIS_DOMAIN=test.sis.example.test, but the booking paths of $LIVE go to SIS as sis.example.test"' '! calls | grep -q "^npm"'
HRMS_API_PORT=$HRMS_P SIS_DOMAIN=sis.example.test SIS_UPSTREAM=https://127.0.0.1:$SIS_P ds
check "the values the site already uses are accepted (SIS_UPSTREAM is not used by a full run, and it says so)" all 'code 0' \
  'says "SIS_UPSTREAM is not used by a full run"' '[ "$(sum "$LIVE")" = "$(sum "$T/switched.site")" ]'

echo "The pay page's bank host"
PAY_BANK_HOST=https://live-bank.gateway.mastercard.com ds
check "PAY_BANK_HOST is written into the pay page's rules, and only there" all 'code 0' 'says "pay page: https://live-bank.gateway.mastercard.com (PAY_BANK_HOST)"' \
  'ask rooms.example.test /pay/ -D - -o /dev/null | grep -q "script-src '"'"'self'"'"' https://live-bank.gateway.mastercard.com; connect-src '"'"'self'"'"' https://rooms.example.test https://live-bank.gateway.mastercard.com; frame-src https://live-bank.gateway.mastercard.com;"' \
  '! grep -q test-bobsal "$LIVE"' 'only_target_lines_differ "$T/switched.site" "$LIVE" || [ "$(diff "$T/switched.site" "$LIVE" | grep -c "^>")" = 1 ]' \
  'state_says target=sis' '[ "$(seen rooms.example.test /api/public/booking/catalog | cut -d" " -f1)" = who=sis ]'
ds
check "a later full run without it keeps the host the site file has" all 'code 0' 'says "pay page: https://live-bank.gateway.mastercard.com (kept from the site file)"' \
  'grep -q "frame-src https://live-bank.gateway.mastercard.com;" "$LIVE"'
ds --status
check "--status names the pay page's bank host" says "the pay page (/pay/) may load the bank's host https://live-bank.gateway.mastercard.com"
PAY_BANK_HOST=https://AP-Gateway.mastercard.com/ ds
check "PAY_BANK_HOST takes the hosts the HRMS's gateway settings take (ap-gateway), written as the HRMS saves them" all 'code 0' \
  'says "pay page: https://ap-gateway.mastercard.com (PAY_BANK_HOST)"' 'grep -q "frame-src https://ap-gateway.mastercard.com;" "$LIVE"'
ds
check "... and a later full run keeps that host (never the test host in its place)" all 'code 0' \
  'says "pay page: https://ap-gateway.mastercard.com (kept from the site file)"' 'grep -q "frame-src https://ap-gateway.mastercard.com;" "$LIVE"' '! grep -q test-bobsal "$LIVE"'
PAY_BANK_HOST=https://evilgateway.mastercard.com ds
check "a host the HRMS refuses is refused (evilgateway.mastercard.com)" all 'code 1' 'says "PAY_BANK_HOST must be the bank'"'"'s gateway host alone"' '! calls | grep -q "^npm"'
PAY_BANK_HOST=https://gateway.mastercard.com.example.test ds
check "... and gateway.mastercard.com.<another name>" all 'code 1' 'says "PAY_BANK_HOST must be the bank'"'"'s gateway host alone"'
cp -p "$LIVE" "$T/pay.site"
sed -i 's#https://ap-gateway.mastercard.com#https://pay.example.test#g' "$LIVE"
ds
check "a site file whose pay page loads a host the HRMS refuses: a full run stops, and never puts another host there by itself" all 'code 1' \
  'says "The pay page of $LIVE may load https://pay.example.test, which is not the bank'"'"'s gateway host"' '! calls | grep -q "^npm"' \
  'grep -q "frame-src https://pay.example.test;" "$LIVE"'
ds --status
check "--status says that host is not one the HRMS accepts" says "may load the bank's host https://pay.example.test (NOT a bank gateway host the HRMS accepts"
cp -p "$T/pay.site" "$LIVE"
PAY_BANK_HOST=https://test-bobsal.gateway.mastercard.com ds
check "... and it goes back to the test host the same way" all 'code 0' '[ "$(sum "$LIVE")" = "$(sum "$T/switched.site")" ]'

# ------------------------------------------------------------------------------------------------ SIS's own checker
SIS_D=""
if [ -n "${SIS_REPO:-}" ] && [ -f "$SIS_REPO/deploy/booking-site.sh" ]; then
  SIS_D="$T/sis/SIS_Backend/deploy"
  mkdir -p "$SIS_D/sql" "$T/sisbin" "$T/sisrun"
  cp "$SIS_REPO/deploy/lib.sh" "$SIS_D/"
  cp "$SIS_REPO/deploy/sql/booking-site-check.sql" "$SIS_D/sql/"
  sed -e "s#^LOCK_DIR=/run\$#LOCK_DIR=$T/sisrun#" "$SIS_REPO/deploy/booking-site.sh" > "$SIS_D/booking-site.sh"
  printf 'COMPOSE_PROJECT_NAME=sis\nSIS_ENVIRONMENT=production\nSIS_DB_NAME=SIS\nSIS_DOMAIN=sis.example.test\nSIS_BEHIND_NGINX=1\nSIS_HTTP_PORT=%s\nSIS_HTTPS_PORT=%s\nSIS_TRUSTED_PROXIES=private_ranges\n' \
    "$DEAD_P" "$SIS_P" > "$SIS_D/.env"
  # docker: SQL Server "stopped" (the nginx part is what is checked here); curl: the invented website name to the loopback
  printf '#!/usr/bin/env bash\nexit 0\n' > "$T/sisbin/docker"
  cat > "$T/sisbin/curl" <<EOF
#!/usr/bin/env bash
exec $(command -v curl) -k --noproxy '*' --resolve "rooms.example.test:$HTTPS_P:127.0.0.1" "\$@"
EOF
  chmod +x "$T/sisbin/"*
fi
sis_check() {   # sis_check <arguments of booking-site.sh check>
  OUT="$(PATH="$T/sisbin:$PATH" NGINX_DIR="$N" HRMS_PORT="$HRMS_P" BOOKING_SITE_STATE="$STATE" bash "$SIS_D/booking-site.sh" check "$@" 2>&1)"; RC=$?
}
if [ -n "$SIS_D" ]; then
  echo "SIS's checker (deploy/booking-site.sh check, read only) after the switch"
  sis_check --site "https://rooms.example.test:$HTTPS_P" --expect sis
  check "booking-site.sh: all three go to SIS under SIS's name, answered by SIS, --expect sis met" all 'code 0' \
    'says "forwards to https://127.0.0.1:$SIS_P (SIS (this copy))"' 'says "sends Host sis.example.test"' 'says_not "NOT SIS'"'"'S NAME"' \
    'says "=> all of them go to SIS (this copy)."' 'says "answered by SIS (X-Served-By: sis; HTTP 200 for the catalogue)"' \
    'says "Result: the website is answered by SIS."' 'says "mokanco-site.before-switch, of "'
  check "booking-site.sh prints the state file's first lines" all 'says "The switch step'"'"'s state file $STATE"' 'says "      target=sis"' \
    'says "      proxy_pass=https://127.0.0.1:$SIS_P"' 'says "      host=sis.example.test"'
  printf '%s\n' "$OUT" > "$T/sis-check-after-switch.txt"
else
  skipped=$((skipped + 2)); echo "  skip  SIS's checker (set SIS_REPO=<a SIS checkout> to run it)"
fi

# ------------------------------------------------------------------------------------------------ the way back
echo "The way back"
SITE_CONFIRM=rooms.example.test ds --switch hrms
check "back to the HRMS (its address remembered by the state file), the copy kept, one reload" all 'code 0' \
  'says "after: they go to the HRMS (http://127.0.0.1:$HRMS_P)"' 'says "the catalogue was answered by the HRMS (HTTP 200"' '[ "$(reloads)" = 1 ]' \
  '[ "$(sum "$LIVE.before-switch")" = "$(sum "$T/switched.site")" ]' 'only_target_lines_differ "$LIVE.before-switch" "$LIVE"' quiet
check "there and back gives the first file again, byte for byte (no TLS lines left)" all '[ "$(sum "$LIVE")" = "$(sum "$T/first-run.site")" ]' '! grep -q proxy_ssl "$LIVE"'
check "the three paths reach the HRMS again" all \
  '[ "$(seen rooms.example.test /api/public/booking/catalog)" = "who=hrms host=rooms.example.test origin=https://rooms.example.test xff=127.0.0.1 sni=" ]' \
  'hub rooms.example.test | grep -q "101 .*\"who\":\"hrms\""' '[ "$(feedback rooms.example.test 100)" = 200 ]'
check "the state file says the HRMS and still remembers SIS's name" all 'state_says target=hrms' 'state_says "proxy_pass=http://127.0.0.1:$HRMS_P"' 'state_says sis_host=sis.example.test'
SITE_CONFIRM=rooms.example.test ds --switch hrms
check "back again: nothing changes, and it says so" all 'code 0' 'says "already go to the HRMS (http://127.0.0.1:$HRMS_P): nothing to change"' '[ "$(reloads)" = 0 ]' '! calls | grep -qE "^sudo (cp|mv|ln|tee|rm|chmod) "'
if [ -n "$SIS_D" ]; then
  sis_check --site "https://rooms.example.test:$HTTPS_P" --expect hrms
  check "booking-site.sh after the way back: all three go to the HRMS, answered by the HRMS, --expect hrms met" all 'code 0' \
    'says "forwards to http://127.0.0.1:$HRMS_P (the HRMS)"' 'says "=> all of them go to the HRMS."' 'says "answered by the HRMS (HTTP 200 for the catalogue, without X-Served-By: sis)"' \
    'says "Result: the website is answered by the HRMS."' 'says "      target=hrms"'
  printf '%s\n' "$OUT" > "$T/sis-check-after-back.txt"
  sis_check --site "https://rooms.example.test:$HTTPS_P" --expect sis
  check "booking-site.sh --expect sis after the way back: exit code 3" code 3
else
  skipped=$((skipped + 2))
fi

# ------------------------------------------------------------------------------------------------ refusals put back
echo "A refused file is put back; nginx is reloaded only after a good test"
cp -p "$LIVE" "$T/hrms.site"; cp -p "$STATE" "$T/hrms.state"
SIS_UPSTREAM=https://no-such-host.invalid:8443 SITE_CONFIRM=rooms.example.test ds --switch sis
check "nginx refuses the new file (a name it cannot resolve): the previous file is back, no reload" all 'code 1' \
  'says "host not found in upstream \"no-such-host.invalid\""' 'says "nginx refused the new site file (above). The previous file is back"' \
  '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]' '[ "$(reloads)" = 0 ]' '[ "$(sum "$STATE")" = "$(sum "$T/hrms.state")" ]' \
  '[ "$(seen rooms.example.test /api/public/booking/catalog | cut -d" " -f1)" = who=hrms ]'
touch "$T/ctl/nginx-refuses"; SITE_CONFIRM=rooms.example.test ds --switch sis; rm -f "$T/ctl/nginx-refuses"
check "nginx already refusing before any change (another site): refused, the file untouched" all 'code 1' \
  'says "nginx already refuses its configuration (above), before any change by this script"' '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]' '[ "$(reloads)" = 0 ]'
SIS_UPSTREAM=http://127.0.0.1:$DEAD_P SITE_CONFIRM=rooms.example.test ds --switch sis
check "a target that does not answer: tested, reloaded, then put back and reloaded again" all 'code 1' \
  'says "the website'"'"'s catalogue was NOT ANSWERED (HTTP 502: the target does not answer)"' 'says "so the previous file is back: the three paths go to the HRMS"' \
  '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]' '[ "$(reloads)" = 2 ]' '[ "$(sum "$STATE")" = "$(sum "$T/hrms.state")" ]' \
  '[ "$(seen rooms.example.test /api/public/booking/catalog | cut -d" " -f1)" = who=hrms ]'
touch "$T/ctl/nginx-refuses"; ds; rm -f "$T/ctl/nginx-refuses"
check "a full run while nginx refuses: stops before building, nothing changed" all 'code 1' 'says "nginx already refuses its configuration"' \
  '! calls | grep -q "^npm"' '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]'
exec 8> "$T/run/mokanco-site.lock"; flock 8
SITE_CONFIRM=rooms.example.test SIS_DOMAIN=sis.example.test ds --switch sis
exec 8>&-
check "a second run at the same time is refused (the lock)" all 'code 1' 'says "Another deploy-site.sh run for the site mokanco-site is running. Nothing was changed."' \
  '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]'
mkdir -p "$T/lockdir"; chmod 1777 "$T/lockdir"   # as /run/lock
SITE_LOCK="$T/lockdir/fresh.lock" SITE_CONFIRM=rooms.example.com ds --switch sis
check "a lock file is made only when absent, open to every user (0666)" all 'code 1' 'says "Cancelled"' '[ "$(stat -c %a "$T/lockdir/fresh.lock")" = 666 ]'
: > "$T/lockdir/root.lock"; chmod 644 "$T/lockdir/root.lock"   # as an earlier root run left it
if command -v setpriv >/dev/null; then
  # another user (nobody): its run gets past the lock and stops at the next step, nginx -t (it cannot read the test's keys)
  OUT="$(cd "$T/lockdir" && setpriv --reuid=65534 --regid=65534 --clear-groups env PATH="$T/bin:$PATH" HOME="$T/lockdir" TMPDIR="$T/lockdir" \
    NGINX_DIR="$N" SITE_STATE="$STATE" SITE_LOCK="$T/lockdir/root.lock" SITE_HOST=rooms.example.test SITE_CONFIRM=rooms.example.test \
    bash "$SCRIPT" --switch sis 2>&1 < /dev/null)"; RC=$?
  check "another user's run is not stopped by a root run's 0644 lock file (it is opened for reading only)" all 'code 1' \
    'says_not "could not be opened"' 'says_not "Another deploy-site.sh run"' 'says "nginx already refuses its configuration"' '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]'
else
  skipped=$((skipped + 1)); echo "  skip  another user's run and the lock file (setpriv is not installed)"
fi

echo "A reload that fails or is stopped: the previous file is put back, said in words"
touch "$T/ctl/reload-fails"; SITE_CONFIRM=rooms.example.test ds --switch sis; rm -f "$T/ctl/reload-fails"
check "systemctl reload refused: said in words, the previous file put back, the state file unchanged, the HRMS still answers" all 'code 1' \
  'says "nginx.service is not active"' 'says "systemctl reload nginx failed (above): putting the previous file back"' \
  'says "and nginx accepts it, but systemctl reload nginx failed again"' 'says "The state file $STATE was not changed."' \
  '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]' '[ "$(sum "$STATE")" = "$(sum "$T/hrms.state")" ]' 'answered_by hrms'
touch "$T/ctl/hup-at-reload"; SITE_CONFIRM=rooms.example.test ds --switch sis; rm -f "$T/ctl/hup-at-reload"
check "the session drops at the reload: the previous file is put back on the way out, nothing left half done" all 'code 129' \
  'says "stopped (HUP) while the new site file was in place and not yet checked: putting the previous file back"' \
  'says "The previous file is back ($LIVE.before-switch is the same), nginx accepted it and was reloaded."' \
  '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]' '[ "$(sum "$STATE")" = "$(sum "$T/hrms.state")" ]' 'answered_by hrms'
echo 3 > "$T/ctl/nginx-refuses-from"; rm -f "$T/ctl/nginx-calls"
SIS_UPSTREAM=http://127.0.0.1:$DEAD_P SITE_CONFIRM=rooms.example.test ds --switch sis
rm -f "$T/ctl/nginx-refuses-from" "$T/ctl/nginx-calls"
check "nginx refuses the file put back: it says what nginx serves now, never \"as before\"" all 'code 1' \
  'says "IS BACK BUT NGINX REFUSES IT NOW (above): nginx was not reloaded again and keeps"' 'says "serving the new file (the reload above went through)"' \
  'says_not "as before"' 'says "The state file $STATE was not changed."' '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]' '[ "$(sum "$STATE")" = "$(sum "$T/hrms.state")" ]'
reload_by_hand
check "... (the file on disk is the previous one: a reload by hand brings the HRMS back)" answered_by hrms
touch "$T/ctl/reload-fails"; PAY_BANK_HOST=https://live-bank.gateway.mastercard.com ds; rm -f "$T/ctl/reload-fails"
check "a full run whose reload fails: the previous site file is back, and it says the new build IS published (not \"nothing changed\")" all 'code 1' \
  'says "systemctl reload nginx failed (above)"' 'says "The new build IS published in $T/www/mokanco-site"' 'says_not "Nothing was changed"' \
  'calls | grep -q "^npm run build$"' '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]' '! grep -q live-bank "$LIVE"'

echo "A run killed between writing the file and the reload: the next run notices and reloads"
# what it leaves: the switched file on disk, its copy, nginx not reloaded (the HRMS answers), the state file not written
cp -p "$T/hrms.site" "$LIVE.before-switch"; cp -p "$T/switched.site" "$LIVE"
ds --status
check "--status: the file says SIS, the HRMS answers, the state file says the HRMS: exit code 3, the reason said" all 'code 3' \
  'says "IT DISAGREES WITH THE SITE FILE"' 'says "the website'"'"'s catalogue: answered by the HRMS"' 'says "NOT BY SIS, where the file sends it: nginx has not loaded the file"'
ds
check "a full run stops (the state file and the site file disagree), before building" all 'code 1' 'says "something else wrote the file"' '! calls | grep -q "^npm"' '[ "$(reloads)" = 0 ]'
SITE_CONFIRM=rooms.example.test ds --switch sis
check "--switch sis to the file already there: the name asked, nginx -t, a reload, SIS answers, then the state file" all 'code 0' \
  'says "nginx has not loaded the file"' 'says "now:   nginx still serves what it had before the file was written"' 'calls | grep -q "^nginx -t$"' '[ "$(reloads)" = 1 ]' \
  'says "before the reload the catalogue was answered by the HRMS"' 'says "now it is answered by SIS (X-Served-By: sis"' '[ "$(sum "$LIVE")" = "$(sum "$T/switched.site")" ]' \
  'state_says target=sis' 'state_says "hrms_proxy_pass=http://127.0.0.1:$HRMS_P"' 'answered_by sis' quiet
# the same with the state file written too: file and state file say SIS, nginx serves the HRMS file
cp -p "$T/hrms.site" "$LIVE"; reload_by_hand; cp -p "$T/switched.site" "$LIVE"
ds --status
check "--status: file and state file agree on SIS, but the HRMS answers the catalogue: exit code 3" all 'code 3' 'says "it agrees with the site file"' \
  'says "NOT BY SIS, where the file sends it: nginx has not loaded the file"'
ds
check "a full run whose site file is already exactly as it writes it tests and reloads nginx all the same: SIS answers" all 'code 0' \
  'says "the site file is already exactly this: nginx -t and a reload all the same"' 'says "before this reload the catalogue was answered by the HRMS"' \
  '[ "$(reloads)" = 1 ]' '[ "$(sum "$LIVE")" = "$(sum "$T/switched.site")" ]' 'answered_by sis'
ds --status
check "--status agrees again, exit code 0" all 'code 0' 'says "answered by SIS"'
SITE_CONFIRM=rooms.example.test ds --switch hrms
check "back to the HRMS" all 'code 0' '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]' 'answered_by hrms'
cp -p "$STATE" "$T/hrms.state"
# a file already at a SIS that does not answer, not loaded: after the reload SIS does not answer, so the copy goes back
sed "s#proxy_pass\( *\)http://127.0.0.1:$HRMS_P;#proxy_pass\1http://127.0.0.1:$DEAD_P;#; s#proxy_set_header\( *\)Host\( *\)\$host;#proxy_set_header\1Host\2sis.example.test;#" \
  "$T/hrms.site" > "$T/dead-sis.site"
cp -p "$T/hrms.site" "$LIVE.before-switch"; cp "$T/dead-sis.site" "$LIVE"
SIS_UPSTREAM=http://127.0.0.1:$DEAD_P SITE_CONFIRM=rooms.example.test ds --switch sis
check "... and when that side does not answer after the reload, the copy (where nginx sent them before) is put back" all 'code 1' \
  'says "putting back $LIVE.before-switch (its paths go to the HRMS, as nginx served them before this reload)"' \
  'says "so the copy the last switch kept is back: the three paths go to the HRMS (http://127.0.0.1:$HRMS_P) as before"' '[ "$(reloads)" = 2 ]' \
  '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]' '[ "$(sum "$STATE")" = "$(sum "$T/hrms.state")" ]' 'answered_by hrms'

# ------------------------------------------------------------------------------------------------ half, missing, disagreeing
echo "Half switched, a path missing, a site file the state file does not know"
python3 - "$LIVE" "$SIS_P" <<'PY'
import sys
p, port = sys.argv[1], sys.argv[2]
s = open(p).read()
a = s.index('location = /api/public/feedback')
b = s.index('proxy_pass', a)
e = s.index(';', b)
open(p, 'w').write(s[:b] + 'proxy_pass           https://127.0.0.1:' + port + s[e:])
PY
cp -p "$LIVE" "$T/half.site"
ds --status
check "--status says HALF SWITCHED, exit code 3" all 'code 3' 'says "=> HALF SWITCHED: the paths go to different places."'
SITE_CONFIRM=rooms.example.test ds --switch sis
check "--switch sis refuses a half-switched file with a sentence, and changes nothing" all 'code 1' \
  'says "HALF SWITCHED: the three booking paths of $LIVE do not go to one place"' 'says "This script never guesses"' \
  '[ "$(sum "$LIVE")" = "$(sum "$T/half.site")" ]' '[ "$(reloads)" = 0 ]'
SITE_CONFIRM=rooms.example.test ds --switch hrms
check "--switch hrms refuses it the same way" all 'code 1' 'says "HALF SWITCHED"' '[ "$(sum "$LIVE")" = "$(sum "$T/half.site")" ]'
ds
check "a full run refuses it too, before building" all 'code 1' 'says "HALF SWITCHED"' '! calls | grep -q "^npm"' '[ "$(sum "$LIVE")" = "$(sum "$T/half.site")" ]'
if [ -n "$SIS_D" ]; then
  sis_check --site "https://rooms.example.test:$HTTPS_P"
  check "booking-site.sh says HALF SWITCHED for the same file" all 'code 0' 'says "HALF SWITCHED: the paths of this site go to different systems (HRMS SIS)"'
else skipped=$((skipped + 1)); fi
cp -p "$T/hrms.site" "$LIVE"
python3 - "$LIVE" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
s2 = re.sub(r'\n    location = /api/public/feedback \{.*?\n    \}\n', '\n', s, flags=re.S)
assert s2 != s
open(p, 'w').write(s2)
PY
cp -p "$LIVE" "$T/missing.site"
SITE_CONFIRM=rooms.example.test SIS_DOMAIN=sis.example.test ds --switch sis
check "a path missing (an old file without the feedback path): --switch refused, told to run a full deploy" all 'code 1' \
  'says "A PATH IS MISSING in $LIVE: = /api/public/feedback. Run a full deploy first"' '[ "$(sum "$LIVE")" = "$(sum "$T/missing.site")" ]'
ds --status
check "--status says the path is missing, exit code 3" all 'code 3' 'says "A PATH IS MISSING: = /api/public/feedback"'
ds
check "a full run writes the missing path where the others go" all 'code 0' '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]' \
  'says "+    location = /api/public/feedback {"' '[ "$(feedback rooms.example.test 100)" = 200 ]' '[ -f "$LIVE.before-deploy" ]'
sed -i "s#proxy_pass\( *\)http://127.0.0.1:$HRMS_P;#proxy_pass\1https://127.0.0.1:$SIS_P;#; s#proxy_set_header\( *\)Host\( *\)\$host;#proxy_set_header\1Host\2sis.example.test;#" "$LIVE"
cp -p "$LIVE" "$T/other-writer.site"
ds
check "the site file says SIS but the state file says the HRMS (an old copy wrote it): a full run stops" all 'code 1' \
  'says "The state file $STATE says the booking paths go to the HRMS (http://127.0.0.1:$HRMS_P)"' 'says "something else wrote the file"' \
  '! calls | grep -q "^npm"' '[ "$(sum "$LIVE")" = "$(sum "$T/other-writer.site")" ]'
ds --status
check "--status says they disagree, exit code 3" all 'code 3' 'says "IT DISAGREES WITH THE SITE FILE"'
SITE_CONFIRM=rooms.example.test ds --switch hrms
check "--switch decides: back to the HRMS, the file as a full run writes it" all 'code 0' '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]' \
  '[ "$(seen rooms.example.test /api/public/booking/catalog | cut -d" " -f1)" = who=hrms ]'
cp -p "$STATE" "$T/good.state"
sed -i "s#^proxy_pass=.*#proxy_pass=https://127.0.0.1:$SIS_P#; s#^host=.*#host=sis.example.test#" "$STATE"   # target=hrms kept
ds --status
check "a state file whose target= contradicts its proxy_pass= and host=: --status says so, exit code 3" all 'code 3' \
  'says "says target=hrms, but its proxy_pass= and host= go to SIS (https://127.0.0.1:$SIS_P as sis.example.test)"'
ds
check "... and a full run refuses it before building" all 'code 1' 'says "says target=hrms, but its proxy_pass= and host= go to SIS"' '! calls | grep -q "^npm"'
cp -p "$T/good.state" "$STATE"
cp -p "$LIVE" "$T/origin.site"
sed -i '0,/Origin            https:\/\/rooms.example.test;/s//Origin            https:\/\/other.example.test;/' "$LIVE"
ds --status
check "--status on locations that do not send one Origin: said, exit code 3 (1 is for a refused command line)" all 'code 3' 'says "do not send one Origin https://<the website>"'
cp -p "$T/origin.site" "$LIVE"

# ------------------------------------------------------------------------------------------------ the test copy of the website
echo "The test copy of the website (its own file; SIS's testing site in plain http behind nginx)"
cp -p "$STATE" "$T/hrms.state"
# shellcheck disable=SC2034   # read by a check (eval'd)
WWW_SUM=$(sum "$T/www/mokanco-site/index.html")
SITE_HOST=test-rooms.example.test SITE_WWW=none HRMS_API_PORT=$HRMST_P ds
check "the test copy's first-run line without SITE_NAME: refused before building, the live website untouched" all 'code 1' \
  'says "This run is for the website test-rooms.example.test (SITE_HOST), but the site file $LIVE"' 'says "SITE_NAME=mokanco-site-test SITE_HOST=test-rooms.example.test"' \
  '! calls | grep -q "^npm"' '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]' '[ "$(sum "$STATE")" = "$(sum "$T/hrms.state")" ]' \
  '[ "$(sum "$T/www/mokanco-site/index.html")" = "$WWW_SUM" ]' '[ ! -e "$TLIVE" ]'
tds
check "its first run needs the HRMS API it goes to (never the live one by default)" all 'code 1' 'says "HRMS_API_PORT=5079 for the HRMS'"'"'s test API"' '[ ! -e "$TLIVE" ]'
SITE_HOST=rooms.example.test HRMS_API_PORT=$HRMST_P tds
check "the live website's name for the test copy: refused (two sites for one name)" all 'code 1' 'says "Another nginx file already serves rooms.example.test"' \
  'says "$N/sites-enabled/mokanco-site"' '! calls | grep -q "^npm"' '[ ! -e "$TLIVE" ]'
SITE_WWW=none HRMS_API_PORT=$HRMST_P tds
check "the test copy: its own site file, folder, certificate and state file; no www name" all 'code 0' '[ -f "$TLIVE" ]' \
  '[ "$(readlink "$N/sites-enabled/rooms-test")" = "$TLIVE" ]' '[ -f "$T/www/rooms-test/index.html" ]' '[ -f "$T/tls/rooms-test.crt" ]' \
  '! grep -q "www\." "$TLIVE"' 'state_says target=hrms "$TSTATE"' 'state_says "proxy_pass=http://127.0.0.1:$HRMST_P" "$TSTATE"' \
  '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]' '[ "$(sum "$STATE")" = "$(sum "$T/hrms.state")" ]'
check "its paths reach the HRMS's test API with its own Host and Origin" all \
  '[ "$(seen test-rooms.example.test /api/public/booking/catalog)" = "who=hrmstest host=test-rooms.example.test origin=https://test-rooms.example.test xff=127.0.0.1 sni=" ]'
cp -p "$TLIVE" "$T/test-first.site"
SITE_HOST="" tds
check "a later full run of the test copy takes its names from its site file (no SITE_HOST, no SITE_WWW): the file unchanged" all 'code 0' \
  'says "the website'"'"'s names, from its site file: test-rooms.example.test (no www name)"' '[ "$(sum "$TLIVE")" = "$(sum "$T/test-first.site")" ]' \
  'state_says "proxy_pass=http://127.0.0.1:$HRMST_P" "$TSTATE"' 'answered_by hrmstest test-rooms.example.test'
HRMS_API_PORT=$HRMS_P tds
check "... and it refuses the live HRMS API's port for the test copy, before building" all 'code 1' \
  'says "HRMS_API_PORT=$HRMS_P, but the booking paths of $TLIVE go to http://127.0.0.1:$HRMST_P"' '! calls | grep -q "^npm"' '[ "$(sum "$TLIVE")" = "$(sum "$T/test-first.site")" ]'
SITE_CONFIRM=test-rooms.example.test tds --switch sis
check "the test copy's first switch needs SIS's name (never the live SIS by default)" all 'code 1' 'says "say which SIS it goes to, SIS_DOMAIN=<SIS'"'"'s name>"'
SIS_DOMAIN=sis.example.test tds --switch sis
check "the test website towards the live SIS: a warning, then the name asked (refused here)" all 'code 1' 'says "do not look like the same kind of copy"' \
  '[ "$(sum "$TLIVE")" = "$(sum "$T/test-first.site")" ]'
SIS_DOMAIN=test.sis.example.test SITE_CONFIRM=test-rooms.example.test tds --switch sis
check "the test copy to SIS's testing site: http, so no TLS lines; the live website untouched" all 'code 0' \
  'says "after: they go to SIS (http://127.0.0.1:$SIST_P as test.sis.example.test)"' 'says "what nginx sends test.sis.example.test to (its https site, $N/sites-enabled/sis-testing)"' \
  '! grep -q proxy_ssl "$TLIVE"' 'only_target_lines_differ "$TLIVE.before-switch" "$TLIVE"' '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]' \
  'state_says target=sis "$TSTATE"' 'state_says "hrms_proxy_pass=http://127.0.0.1:$HRMST_P" "$TSTATE"' \
  'says "From SIS:  sudo env BOOKING_SITE_STATE=$TSTATE bash /opt/sis-test/SIS_Backend/deploy/booking-site.sh check --expect sis"' \
  'says "(SIS'"'"'s check reads every enabled site, the live website'"'"'s too: for this copy alone, read its lines for $TLIVE.)"'
check "its three paths reach SIS's testing site with its name and the test website's Origin; the live site still the HRMS" all \
  '[ "$(seen test-rooms.example.test /api/public/booking/catalog)" = "who=sistest host=test.sis.example.test origin=https://test-rooms.example.test xff=127.0.0.1 sni=" ]' \
  'hub test-rooms.example.test | grep -q "101 .*\"who\":\"sistest\""' '[ "$(feedback test-rooms.example.test 100)" = 200 ]' \
  '[ "$(seen rooms.example.test /api/public/booking/catalog | cut -d" " -f1)" = who=hrms ]'
SITE_CONFIRM=test-rooms.example.test tds --switch hrms
check "the test copy back to the HRMS's test API (remembered), byte for byte as before" all 'code 0' 'says "after: they go to the HRMS (http://127.0.0.1:$HRMST_P)"' \
  '[ "$(sum "$TLIVE")" = "$(sum "$T/test-first.site")" ]' '[ "$(seen test-rooms.example.test /api/public/booking/catalog | cut -d" " -f1)" = who=hrmstest ]'
SIS_DOMAIN=test.sis.example.test ds --switch sis
check "the live website towards SIS's testing site: the warning is shown before the name is asked" all 'code 1' \
  'says "the website rooms.example.test and SIS'"'"'s name test.sis.example.test do not look like the same kind of copy"' '[ "$(sum "$LIVE")" = "$(sum "$T/hrms.site")" ]'

# ------------------------------------------------------------------------------------------------ nothing else
echo "Nothing else"
check "the other sites, nginx.conf and conf.d are byte for byte as they were" [ "$(others_print)" = "$OTHERS_BEFORE" ]
check "the test's nginx is still running and accepts its configuration" bash -c '"$1" -p "$2/" -c "$2/nginx.conf" -e "$2/error.log" -t 2>/dev/null && kill -0 "$(cat "$2/nginx.pid")"' _ "$NGINX_BIN" "$N"
check "no file was left in sites-enabled but the links of the sites" bash -c '[ "$(ls "$1/sites-enabled" | tr "\n" " ")" = "app mokanco-site rooms-test sis-live sis-testing " ]' _ "$N"

echo
echo "$passed passed, $failed failed${skipped:+, $skipped skipped}"
[ "$failed" -eq 0 ]
