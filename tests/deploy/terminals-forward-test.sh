#!/usr/bin/env bash
# tests/deploy/terminals-forward-test.sh - a test of deploy/terminals-forward.sh (where the fingerprint terminals' pushes,
# /iclock, go) and of the two HRMS scripts that must keep its position (deploy-api.sh and enable-tls.sh), with no server.
# Everything is in one throwaway folder: an nginx folder as the server has it (the HRMS's sites written by deploy-api.sh and
# enable-tls.sh themselves, the website's site, the site share-ports-with-caddy.sh writes for SIS), the real nginx on free
# high ports of the loopback with a prefix of its own (never the system's nginx), small stand-in servers that play the HRMS,
# SIS (https, with the headers of its Caddy), SIS's testing site, Caddy's http port (it only redirects) and the website, and
# stand-ins for sudo, systemctl, dotnet, certbot, getent, ss, journalctl, useradd, chown, rsync and curl's outside calls.
# Every name, address, serial number and punch is invented; there is no password anywhere.
#
# What it proves: each position and back, each run twice (the second changes nothing, once port 80 answers so); sis only
# after switch, copy never after switch; a file nginx -t refuses is put back (and a put-back nginx -t refuses is said
# loudly); a check that fails after the reload puts the file back; a copy that does not arrive puts the file back; an
# /iclock part the step does not recognise, a site file of its own in sites-enabled, a server block brought in by an include
# and an include in the terminals' block are refused; back --from-backup; an address that is a name (localhost) is refused;
# the checks before a change refuse a SIS that only redirects, is down or does not know its name; deploy-api.sh and
# enable-tls.sh (full and HSTS only, from the repository and from a copy in ~) keep the position, and stop or skip their
# reload when the file no longer agrees, and with no state file write and reload exactly as they always did; the lock they
# share; the state file. An interrupted run: killed at its reload (the state file says pending=, status, deploy-api.sh and
# enable-tls.sh see it, the run's own position settles it), a kill (TERM) puts the file back, a lost session (the terminal
# hangs up) does not stop the run, and a kill at the put-back's reload. nginx answering in another position than the file
# (status, and the run that finds it). With the real nginx: which side answers in each position, that the copy arrives with
# its whole body (about 300 KB of invented punches) and without a terminal's own forwarding headers, that nginx's copy log
# names each copy, and that a copy target that is dead or slow does not slow the answer the terminal gets, for one request and
# for two on one connection (and, as a control, that it would without the "keepalive_timeout 0" line), while a terminal that
# reads until the server closes waits about the copy's 1 second. With SIS_REPO=<a SIS_Backend checkout> it also runs SIS's
# read-only deploy/terminals-site.sh status against the same folder in each position and shows what it says.
#
#   bash tests/deploy/terminals-forward-test.sh                       (TERMINALS_TEST_KEEP=1 keeps its folder to look at)
#   SIS_REPO=/path/to/SIS_Backend bash tests/deploy/terminals-forward-test.sh
# Needs bash, nginx (nginx-light is enough; it need not be running, and the system's nginx is never touched), python3, curl,
# openssl and flock. About three minutes.
# shellcheck disable=SC2016,SC2034   # nginx variables written literally; variables read by the checks (eval)
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
TF="$REPO/deploy/terminals-forward.sh"
for tool in python3 curl openssl flock; do command -v "$tool" >/dev/null || { echo "\"$tool\" is not installed here."; exit 2; }; done
NGINX_BIN=/usr/sbin/nginx
[[ -x "$NGINX_BIN" ]] || NGINX_BIN=$(command -v nginx || true)
[[ -n "$NGINX_BIN" && -x "$NGINX_BIN" ]] || { echo "nginx is not installed here (apt-get install nginx-light; it need not run)."; exit 2; }
REAL_CURL=$(command -v curl)
[[ -f "$TF" ]] || { echo "$TF not found."; exit 2; }
if [[ -n "${SIS_REPO:-}" ]]; then
  [[ -f "$SIS_REPO/deploy/terminals-site.sh" && -f "$SIS_REPO/deploy/lib.sh" ]] || { echo "SIS_REPO=$SIS_REPO has no deploy/terminals-site.sh."; exit 2; }
  SIS_REPO="$(cd "$SIS_REPO" && pwd)"
fi

# Everything this test writes is under one new folder of its own.
T="$(mktemp -d "${TMPDIR:-/tmp}/terminals-forward-test.XXXXXX")" || T=""
case "$T" in */terminals-forward-test.??????) [[ -d "$T" && -O "$T" ]] || T="" ;; *) T="" ;; esac
[[ -n "$T" ]] || { echo "No temporary folder of this test's own could be made."; exit 2; }
T="$(cd "$T" && pwd -P)"
N="$T/nginx" L="$T/live" CTL="$T/ctl" LOGS="$T/logs" ROOT="$T/root" CERT="$T/cert" BIN="$T/bin" BIN2="$T/bin2" BIN3="$T/bin3"
mkdir -p "$N/sites-available" "$N/sites-enabled" "$N/conf.d" "$CTL" "$LOGS" "$ROOT" "$CERT" "$BIN" "$BIN2" "$BIN3" \
         "$T/tmp" "$T/pids" "$T/home/src/MokaCo.HRMS/MokaCo.HRMS.API" "$T/home/src/MokaCo.HRMS/deploy" "$ROOT/etc/mokaco" \
         "$ROOT/etc/systemd/system"
: > "$LOGS/calls.log"

finish() {
  # only what this test started, by its process ids: the stand-in servers and the test's own nginx
  local f
  for f in "$T"/pids/*; do [[ -f "$f" ]] && kill "$(cat "$f")" 2>/dev/null; done
  if [[ -s "$L/nginx.pid" ]]; then
    "$NGINX_BIN" -p "$L" -c "$L/nginx.conf" -s stop 2>/dev/null || kill "$(cat "$L/nginx.pid")" 2>/dev/null
  fi
  if [[ -n "${TERMINALS_TEST_KEEP:-}" ]]; then echo "Kept: $T"; else rm -rf -- "$T"; fi
}
trap finish EXIT
# the loopback is asked directly, never through a proxy of the machine the test runs on
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY='*' no_proxy='*'

# free ports of the loopback: nginx's 80 and 443, the stand-ins, and one nobody listens on
read -r P80 P443 HRMS_P SIS_P TEST_P REDIR_P WEB_P DEAD_P < <(python3 -I -c '
import socket
s = [socket.socket() for _ in range(8)]
for x in s: x.bind(("127.0.0.1", 0))
print(" ".join(str(x.getsockname()[1]) for x in s))
for x in s: x.close()')
[[ "$DEAD_P" =~ ^[0-9]+$ ]] || { echo "No free ports were found."; exit 2; }
IP=82.146.175.34              # the server's address as the scripts know it (only a Host header here; nothing is sent to it)
TDB=SIS_TESTING_INVENTED      # the testing site's database key (invented)

cat > "$T/env.sh" <<EOF
T=$T N=$N L=$L CTL=$CTL LOGS=$LOGS ROOT=$ROOT CERT=$CERT NGINX_BIN=$NGINX_BIN REAL_CURL=$REAL_CURL REPO=$REPO
P80=$P80 P443=$P443 HRMS_P=$HRMS_P SIS_P=$SIS_P TEST_P=$TEST_P REDIR_P=$REDIR_P WEB_P=$WEB_P DEAD_P=$DEAD_P
export T N L CTL LOGS ROOT CERT P80 P443 HRMS_P DEAD_P
EOF

passed=0 failed=0 OUT="" RC=0
ok()   { passed=$((passed + 1)); printf '  ok    %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"; printf '%s\n' "$OUT" | tail -n 25 | sed 's/^/        /'; }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
note() { printf '  ..    %s\n' "$1"; }
says() { grep -qF -- "$1" <<< "$OUT"; }
says_not() { ! grep -qF -- "$1" <<< "$OUT"; }
code() { [[ "$RC" == "$1" ]]; }
all() { local c; for c in "$@"; do eval "$c" || return 1; done; }
section() { printf '\n%s\n' "$1"; }

# ------------------------------------------------------------------------------------------------ the test certificate
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=hrms.test" -keyout "$CERT/test.key" -out "$CERT/test.crt" \
  -addext "subjectAltName=DNS:hrms.test,DNS:api.test,DNS:site.test,DNS:sis.test,DNS:sis-testing.test" >/dev/null 2>&1 \
  || { echo "openssl could not make the test certificate."; exit 2; }

# ------------------------------------------------------------------------------------------------ the stand-in servers
# hrms: the HRMS API (http); sis: SIS's Caddy (https, its name only, its headers); sistest: SIS's testing site behind nginx
# (http); redirect: Caddy's http port in share-ports mode (it only redirects); web: the website. Each /iclock request is
# written to logs/<role>.log with its body's length and sha256 and the headers that matter. $CTL/<role>-delay slows a role.
cat > "$T/standin.py" <<'EOF'
import hashlib, http.server, json, os, ssl, sys, threading, time, urllib.parse
role, port = sys.argv[1], int(sys.argv[2])
CTL, LOGS, CERT = os.environ['CTL'], os.environ['LOGS'], os.environ['CERT']
NAME = {'sis': 'sis.test', 'sistest': 'sis-testing.test'}.get(role)
CADDY = [('Strict-Transport-Security', 'max-age=31536000'), ('X-Content-Type-Options', 'nosniff'), ('X-Frame-Options', 'DENY'),
         ('Referrer-Policy', 'strict-origin-when-cross-origin'), ('Permissions-Policy', 'camera=()'),
         ('Content-Security-Policy', "default-src 'self'")]
lock = threading.Lock()


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class H(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    server_version, sys_version = 'standin', ''

    def log_message(self, *a):
        pass

    def answer(self, code, text, ctype='text/plain', extra=()):
        body = text.encode()
        self.send_response(code)
        if ctype:
            self.send_header('Content-Type', ctype)
        for k, v in extra:
            self.send_header(k, v)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        if self.command != 'HEAD':
            try:
                self.wfile.write(body)
            except OSError:
                pass

    def go(self):
        n, data = int(self.headers.get('Content-Length') or 0), b''
        while len(data) < n:
            chunk = self.rfile.read(n - len(data))
            if not chunk:
                break
            data += chunk
        try:
            delay = float(open(os.path.join(CTL, role + '-delay')).read().strip() or 0)
        except (OSError, ValueError):
            delay = 0
        if delay:
            time.sleep(delay)
        u = urllib.parse.urlsplit(self.path)
        host = (self.headers.get('Host') or '').split(':')[0]
        if role == 'redirect':
            return self.answer(308, '', None, [('Location', 'https://%s%s' % (host, self.path))])
        if role == 'web':
            if os.path.exists(os.path.join(CTL, 'website-down')):
                return self.answer(503, 'down for the test')
            return self.answer(200, '<!doctype html><title>the website</title>', 'text/html')
        extra = CADDY if NAME else []
        if NAME and host != NAME:
            return self.answer(404, '', None, extra)
        if u.path.startswith('/iclock'):
            sn = urllib.parse.parse_qs(u.query).get('SN', [''])[0]
            rec = {'role': role, 'at': time.time(), 'method': self.command, 'path': u.path, 'sn': sn, 'len': len(data),
                   'sha': hashlib.sha256(data).hexdigest(), 'host': host, 'db': self.headers.get('X-SIS-Database'),
                   'xff': self.headers.get('X-Forwarded-For'), 'sni': getattr(self.connection, 'mokaco_sni', None),
                   'xfh': self.headers.get('X-Forwarded-Host'), 'xfp': self.headers.get('X-Forwarded-Proto'),
                   'fwd': self.headers.get('Forwarded'), 'xri': self.headers.get('X-Real-IP')}
            with lock, open(os.path.join(LOGS, role + '.log'), 'a') as fh:
                fh.write(json.dumps(rec, sort_keys=True) + '\n')
            ctype = 'text/plain; charset=utf-8' if NAME else 'text/plain'
            if sn == 'TEST-SN-0001':
                return self.answer(200, 'OK', ctype, extra)
            return self.answer(403, 'Unknown or inactive device.', ctype, extra)
        if u.path == '/health':
            if role == 'hrms':
                return self.answer(200, '{"status":"ok","schema":"ok"}', 'application/json')
            return self.answer(200, '{"status":"Healthy"}', 'application/json; charset=utf-8', extra)
        if role == 'hrms' and u.path == '/api/auth/login':
            return self.answer(400, '{"error":"invented"}', 'application/json')
        if role == 'hrms':
            return self.answer(200, '<!doctype html><title>HRMS</title>', 'text/html')
        return self.answer(404, '', None, extra)

    do_GET = do_POST = do_HEAD = go


srv = Server(('127.0.0.1', port), H)
if role == 'sis':
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(os.path.join(CERT, 'test.crt'), os.path.join(CERT, 'test.key'))

    def sni(sock, name, c):
        if name != NAME:
            return ssl.ALERT_DESCRIPTION_UNRECOGNIZED_NAME      # Caddy has no certificate for another name
        try:
            sock.mokaco_sni = name
        except AttributeError:
            pass
    ctx.sni_callback = sni
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
srv.serve_forever()
EOF
declare -A PORT_OF=([hrms]=$HRMS_P [sis]=$SIS_P [sistest]=$TEST_P [redirect]=$REDIR_P [web]=$WEB_P)
start_standin() {   # start_standin <role>: started in the background, waited for
  local role=$1 port=${PORT_OF[$1]} i
  CTL=$CTL LOGS=$LOGS CERT=$CERT python3 -I "$T/standin.py" "$role" "$port" >> "$LOGS/$role.out" 2>&1 &
  echo $! > "$T/pids/$role"
  for i in $(seq 1 50); do
    python3 -I -c 'import socket,sys; socket.create_connection(("127.0.0.1", int(sys.argv[1])), 0.2)' "$port" 2>/dev/null && return 0
    sleep 0.1
  done
  echo "The stand-in $role did not start (logs/$role.out)."; exit 2
}
stop_standin() {   # stop_standin <role>: by its process id
  local pid; pid=$(cat "$T/pids/$1"); kill "$pid" 2>/dev/null; rm -f "$T/pids/$1"
  while kill -0 "$pid" 2>/dev/null; do sleep 0.05; done
}
for r in hrms sis sistest redirect web; do start_standin "$r"; done

# ------------------------------------------------------------------------------------------------ the live nginx folder
# The real nginx reads a copy of the test folder: listen 80/443 on the two free ports of the loopback, the HRMS's
# 127.0.0.1:5078 on its stand-in, /var/www in the test folder, its own pid, logs and temporary folders. $CTL/without-mirror
# makes nginx refuse the copy line for real (an unknown directive); $CTL/drop-keepalive-0 is the control of the timing test;
# $CTL/copy-goes-nowhere sends the copy to a port nobody listens on.
cat > "$T/build-live.py" <<'EOF'
import glob, os, re, shutil, sys
E = os.environ
N, DST, CTL, ROOT = E['N'], sys.argv[1], E['CTL'], E['ROOT']
for d in ('conf.d', 'sites-enabled'):
    shutil.rmtree(os.path.join(DST, d), ignore_errors=True)
    os.makedirs(os.path.join(DST, d))
for t in ('body', 'proxy', 'fastcgi', 'uwsgi', 'scgi'):
    os.makedirs(os.path.join(DST, 'tmp', t), exist_ok=True)


def fix(text):
    text = re.sub(r'(\blisten\s+)80\b', r'\g<1>127.0.0.1:%s' % E['P80'], text)
    text = re.sub(r'(\blisten\s+)443\b', r'\g<1>127.0.0.1:%s' % E['P443'], text)
    text = text.replace('127.0.0.1:5078', '127.0.0.1:%s' % E['HRMS_P']).replace(' /var/www/', ' %s/var/www/' % ROOT)
    if os.path.exists(os.path.join(CTL, 'without-mirror')):
        text = re.sub(r'\bmirror(\s+/)', r'mirror_not_known\1', text)
    if os.path.exists(os.path.join(CTL, 'drop-keepalive-0')):
        text = re.sub(r'(?m)^\s*keepalive_timeout\s+0;\s*$', '', text)
    if os.path.exists(os.path.join(CTL, 'copy-goes-nowhere')):
        text = re.sub(r'(proxy_pass\s+https?://)[0-9.]+:[0-9]+(\$request_uri;)', r'\g<1>127.0.0.1:%s\2' % E['DEAD_P'], text)
    return text


for sub, pat in (('conf.d', '*.conf'), ('sites-enabled', '*')):
    for f in sorted(glob.glob(os.path.join(N, sub, pat))):
        if os.path.isfile(f):
            with open(f) as fh:
                t = fh.read()
            with open(os.path.join(DST, sub, os.path.basename(f)), 'w') as fh:
                fh.write(fix(t))
user = 'user root;\n' if os.geteuid() == 0 else ''
with open(os.path.join(DST, 'nginx.conf'), 'w') as fh:
    fh.write('''%sworker_processes 1;
pid %s/nginx.pid;
error_log %s/error.log info;
events { worker_connections 512; }
http {
    access_log %s/access.log;
    client_body_temp_path %s/tmp/body; proxy_temp_path %s/tmp/proxy; fastcgi_temp_path %s/tmp/fastcgi;
    uwsgi_temp_path %s/tmp/uwsgi; scgi_temp_path %s/tmp/scgi;
    server_names_hash_bucket_size 64;
    include %s/conf.d/*.conf;
    include %s/sites-enabled/*;
}
''' % ((user,) + (DST,) * 10))
EOF

# ------------------------------------------------------------------------------------------------ stand-ins
# bin: what terminals-forward.sh calls (sudo, nginx, systemctl). bin2: also what deploy-api.sh and enable-tls.sh call.
cat > "$BIN/sudo" <<'EOF'
#!/usr/bin/env bash
# stand-in sudo: drops its options, maps the system folders deploy-api.sh writes into the test folder, and refuses any
# other path outside the test folder (nothing outside it is ever written)
. "$(dirname "$0")/../env.sh"
while [[ "${1:-}" == -* ]]; do shift; done
args=()
for a in "$@"; do
  case "$a" in /opt/mokaco*|/var/lib/mokaco*|/etc/mokaco*|/etc/systemd/system*|/var/www*) a="$ROOT$a" ;; esac
  if [[ "$a" == /* && "$a" != "$T"* && "$a" != /dev/null && "$a" != /usr/* && "$a" != /bin/* && "$a" != "$REPO"/deploy/* ]]; then
    echo "stand-in sudo: refused $a (outside the test folder)" | tee -a "$LOGS/calls.log" >&2; exit 97
  fi
  args+=("$a")
done
echo "sudo ${args[*]}" >> "$LOGS/calls.log"
exec "${args[@]}"
EOF
cat > "$BIN/nginx" <<'EOF'
#!/usr/bin/env bash
# stand-in nginx: nginx -t is the real nginx's, on a live copy of the test folder. $CTL/nginx-t-fails-from <n>: from the
# n-th nginx -t on (counted in $CTL/nginx-t-count), it fails.
. "$(dirname "$0")/../env.sh"
case "${1:-}" in
  -v|-V) exec "$NGINX_BIN" "$@" ;;
  -t) if [[ -f "$CTL/nginx-t-fails-from" ]]; then
        n=$(( $(cat "$CTL/nginx-t-count" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$CTL/nginx-t-count"
        if [[ $n -ge $(cat "$CTL/nginx-t-fails-from") ]]; then echo "nginx: [emerg] refused by the test (stand-in)" >&2; exit 1; fi
      fi
      python3 -I "$T/build-live.py" "$T/live-t" || exit 1
      exec "$NGINX_BIN" -t -p "$T/live-t" -c "$T/live-t/nginx.conf" ;;
  *) echo "stand-in nginx: only -t, -v and -V here (got: $*)" >&2; exit 2 ;;
esac
EOF
cat > "$BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
# stand-in systemctl: reload/restart/start nginx = the real nginx on the live copy (started when not running); the rest
# answers as a healthy server does. $CTL/break-website-on-reload makes the website stand-in fail after the next reload.
# The interruptions of a run (its process is the parent here: the stand-in sudo execs): $CTL/kill-at-reload <n> kills it
# outright (KILL) at the n-th reload from now, before nginx reloads; $CTL/term-at-reload sends it TERM, then reloads;
# $CTL/hangup-at-reload makes $CTL/hangup-now (the test's terminal then hangs up) and waits a second, then reloads.
. "$(dirname "$0")/../env.sh"
if [[ "${1:-} ${2:-}" == "reload nginx" ]]; then
  if [[ -f "$CTL/kill-at-reload" ]]; then
    n=$(cat "$CTL/kill-at-reload")
    if [[ ${n:-1} -le 1 ]]; then rm -f "$CTL/kill-at-reload"; echo "killed at reload" >> "$LOGS/interruptions.log"; kill -KILL "$PPID"; exit 1; fi
    echo $((n - 1)) > "$CTL/kill-at-reload"
  fi
  if [[ -f "$CTL/term-at-reload" ]]; then rm -f "$CTL/term-at-reload"; echo "TERM at reload" >> "$LOGS/interruptions.log"; kill -TERM "$PPID"; fi
  if [[ -f "$CTL/hangup-at-reload" ]]; then rm -f "$CTL/hangup-at-reload"; : > "$CTL/hangup-now"; sleep 1; fi
fi
echo "systemctl $*" >> "$LOGS/calls.log"
case "${1:-}" in
  reload|restart|start)
    [[ "${2:-}" == nginx ]] || exit 0
    if [[ -f "$CTL/break-website-on-reload" ]]; then rm -f "$CTL/break-website-on-reload"; : > "$CTL/website-down"; fi
    python3 -I "$T/build-live.py" "$L" || exit 1
    if [[ -s "$L/nginx.pid" ]] && kill -0 "$(cat "$L/nginx.pid")" 2>/dev/null; then
      "$NGINX_BIN" -p "$L" -c "$L/nginx.conf" -s reload 2>> "$LOGS/nginx-ctl.log" || exit 1
    else
      "$NGINX_BIN" -p "$L" -c "$L/nginx.conf" 2>> "$LOGS/nginx-ctl.log" || exit 1
    fi
    sleep 0.4 ;;
  is-active) [[ " $* " == *" --quiet "* ]] || echo active ;;
  show) echo 0 ;;
esac
exit 0
EOF
cat > "$BIN2/curl" <<'EOF'
#!/usr/bin/env bash
# stand-in curl for deploy-api.sh, enable-tls.sh and SIS's status: the invented names and the server's own addresses go to
# the test's nginx and stand-ins; nothing goes outside (Cloudflare's list: as if offline). The test certificate is not checked.
. "$(dirname "$0")/../env.sh"
args=(--noproxy '*' -k)
for h in hrms.test api.test sis.test sis-testing.test site.test; do
  args+=(--connect-to "$h:443:127.0.0.1:$P443" --connect-to "$h:80:127.0.0.1:$P80")
done
for a in "$@"; do
  case "$a" in
    https://www.cloudflare.com/*) exit 6 ;;
    http://127.0.0.1:5078|http://127.0.0.1:5078/*) a="http://127.0.0.1:$HRMS_P${a#http://127.0.0.1:5078}" ;;
    https://127.0.0.1|https://127.0.0.1/*) a="https://127.0.0.1:$P443${a#https://127.0.0.1}" ;;
    http://127.0.0.1|http://127.0.0.1/*) a="http://127.0.0.1:$P80${a#http://127.0.0.1}" ;;
    http://*|https://*) [[ "$a" =~ ^https?://(127\.0\.0\.1|localhost|[a-z-]+\.test)(:|/|$) ]] || { echo "stand-in curl: not here: $a" >&2; exit 6; } ;;
  esac
  args+=("$a")
done
exec "$REAL_CURL" "${args[@]}"
EOF
cat > "$BIN2/dotnet" <<'EOF'
#!/usr/bin/env bash
# stand-in dotnet: a "publish" that writes an invented dll
. "$(dirname "$0")/../env.sh"
echo "dotnet $*" >> "$LOGS/calls.log"
case "${1:-}" in
  --list-sdks) echo "10.0.100 [/usr/lib/dotnet/sdk]" ;;
  --version) echo "10.0.100" ;;
  publish) out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && out=$2; shift; done
           mkdir -p "$out" && echo "invented" > "$out/MokaCo.HRMS.API.dll" ;;
esac
EOF
cat > "$BIN2/getent" <<'EOF'
#!/usr/bin/env bash
# stand-in getent: the invented names resolve to the server's address
case "${2:-}" in hrms.test|api.test) echo "82.146.175.34   $2" ;; *) exit 2 ;; esac
EOF
cat > "$BIN2/certbot" <<'EOF'
#!/usr/bin/env bash
# stand-in certbot --nginx --redirect: each name's port-80 block of the HRMS's sites becomes HTTPS (the test certificate)
# and gets certbot's redirect block beside it; a name that already has HTTPS is left as it is
. "$(dirname "$0")/../env.sh"
echo "certbot $*" >> "$LOGS/calls.log"
python3 -I "$T/certbot.py" "$@"
EOF
cat > "$T/certbot.py" <<'EOF'
import os, sys
N, CERT = os.environ['N'], os.environ['CERT']
names = [sys.argv[i + 1] for i, a in enumerate(sys.argv) if a == '-d']
for site in ('mokaco', 'mokaco-api'):
    f = os.path.join(N, 'sites-available', site)
    if not os.path.isfile(f):
        continue
    lines = open(f).read().split('\n')
    changed = False
    for d in names:
        blocks, i = [], 0
        while i < len(lines):
            if lines[i] == 'server {':
                j = i
                while lines[j] != '}':
                    j += 1
                blocks.append((i, j)); i = j + 1
            else:
                i += 1
        mine = [(a, b) for a, b in blocks if '    server_name %s;' % d in lines[a:b + 1]]
        if not mine or any(l.strip().startswith('listen 443') for a, b in mine for l in lines[a:b + 1]):
            continue
        a, b = mine[0]
        k = next((n for n in range(a, b + 1) if lines[n] == '    listen 80;'), None)
        if k is None:
            continue
        lines[k:k + 1] = ['    listen 443 ssl; # managed by Certbot',
                          '    ssl_certificate %s/test.crt; # managed by Certbot' % CERT,
                          '    ssl_certificate_key %s/test.key; # managed by Certbot' % CERT]
        while lines and lines[-1] == '':
            lines.pop()
        lines += ['', 'server {', '    if ($host = %s) {' % d, '        return 301 https://$host$request_uri;',
                  '    } # managed by Certbot', '', '', '    listen 80;', '    server_name %s;' % d,
                  '    return 404; # managed by Certbot', '}', '']
        changed = True
    if changed:
        open(f, 'w').write('\n'.join(lines))
print('Congratulations! (stand-in certbot)')
EOF
printf '#!/usr/bin/env bash\necho "State Recv-Q Send-Q Local Address:Port Peer Address:Port Process"\n' > "$BIN2/ss"
printf '#!/usr/bin/env bash\nexit 0\n' > "$BIN2/journalctl"
cat > "$BIN2/rsync" <<'EOF'
#!/usr/bin/env bash
# stand-in rsync -a --delete <from>/ <to>/ (deploy-api.sh's one use)
[[ "$1" == -a && "$2" == --delete && $# == 4 ]] || { echo "stand-in rsync: only -a --delete <from>/ <to>/" >&2; exit 2; }
mkdir -p "$4" && find "$4" -mindepth 1 -delete && cp -a "$3/." "$4/"
EOF
printf '#!/usr/bin/env bash\n. "$(dirname "$0")/../env.sh"\necho "useradd $*" >> "$LOGS/calls.log"\n' > "$BIN2/useradd"
printf '#!/usr/bin/env bash\n. "$(dirname "$0")/../env.sh"\necho "chown $*" >> "$LOGS/calls.log"\n' > "$BIN2/chown"
# bin3: for SIS's status script only (root, and no Docker here)
printf '#!/usr/bin/env bash\nif [[ "$*" == -u ]]; then echo 0; else exec /usr/bin/id "$@"; fi\n' > "$BIN3/id"
printf '#!/usr/bin/env bash\necho "docker: not on this test machine (stand-in)" >&2\nexit 1\n' > "$BIN3/docker"
chmod +x "$BIN"/* "$BIN2"/* "$BIN3"/*

# a terminal for a run, that hangs up as a lost ssh session does: the run is the session leader of a new pseudo-terminal;
# when <flag> appears the terminal is closed (the kernel sends the run SIGHUP and its output can no longer be written)
cat > "$T/hangup.py" <<'EOF'
import os, pty, select, sys, time
flag, out = sys.argv[1], sys.argv[2]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[3], sys.argv[3:])
seen, closed, status = b'', False, 0
while True:
    if not closed and os.path.exists(flag):
        os.close(fd); closed = True
    if closed:
        done, status = os.waitpid(pid, os.WNOHANG)
        if done:
            break
        time.sleep(0.1)
        continue
    r, _, _ = select.select([fd], [], [], 0.1)
    if r:
        try:
            d = os.read(fd, 65536)
        except OSError:
            d = b''
        if not d:
            done, status = os.waitpid(pid, 0)
            break
        seen += d
open(out, 'wb').write(seen)
print('hung-up' if closed else 'not-hung-up', os.waitstatus_to_exitcode(status))
EOF

# the HRMS's source as deploy-api.sh expects it (invented), and its database settings (no password)
echo 'app.UseForwardedHeaders(); // invented for the test' > "$T/home/src/MokaCo.HRMS/MokaCo.HRMS.API/Program.cs"
echo 'ConnectionStrings__MokaCo=Server=127.0.0.1;Database=MokaCo_Invented;Integrated Security=true' > "$ROOT/etc/mokaco/db.env"
# a copy of enable-tls.sh in ~ (how Reda has run it), with terminals-forward.sh in ~/src/MokaCo.HRMS/deploy
cp "$REPO/deploy/enable-tls.sh" "$T/home/enable-tls.sh"
cp "$TF" "$T/home/src/MokaCo.HRMS/deploy/terminals-forward.sh"

# ------------------------------------------------------------------------------------------------ the other sites
# nginx's stock page (deploy-api.sh disables it), the website, and SIS's site as share-ports-with-caddy.sh writes it
cat > "$N/sites-available/default" <<'EOF'
server {
    listen 80 default_server;
    root /var/www/html;
    server_name _;
}
EOF
cat > "$N/sites-available/mokanco-site" <<EOF
# the website (invented for the test)
server {
    listen 443 ssl;
    server_name site.test;
    ssl_certificate     $CERT/test.crt;
    ssl_certificate_key $CERT/test.key;
    location / { proxy_pass http://127.0.0.1:$WEB_P; }
}
server {
    listen 80;
    server_name site.test;
    return 301 https://\$host\$request_uri;
}
EOF
cat > "$N/sites-available/mokaco-sis" <<EOF
# Written by deploy/share-ports-with-caddy.sh (here with the test's names and ports).
server {
    listen 80;
    server_name sis.test sis-testing.test;
    location / {
        proxy_pass http://127.0.0.1:$REDIR_P;
        proxy_set_header Host              \$host;
    }
}
server {
    listen 443 ssl http2;
    server_name sis.test;
    ssl_certificate     $CERT/test.crt;
    ssl_certificate_key $CERT/test.key;
    location / {
        proxy_pass https://127.0.0.1:$SIS_P;
        proxy_ssl_server_name on;
        proxy_ssl_name \$host;
        proxy_set_header Host              \$host;
    }
}
EOF
ln -s "$N/sites-available/default" "$N/sites-enabled/default"   # the website and SIS came after the HRMS (section A)
SITES0=$(cd "$N" && sha256sum sites-available/mokanco-site sites-available/mokaco-sis)

# SIS's read-only status, from a copy of its two scripts, with a deploy/.env as production's (invented values)
if [[ -n "${SIS_REPO:-}" ]]; then
  mkdir -p "$T/sis/deploy"
  cp "$SIS_REPO/deploy/lib.sh" "$SIS_REPO/deploy/terminals-site.sh" "$T/sis/deploy/"
  printf 'COMPOSE_PROJECT_NAME=sis\nSIS_ENVIRONMENT=production\nSIS_DB_NAME=SIS\nSIS_DOMAIN=sis.test\nSIS_TLS=acme\n' > "$T/sis/deploy/.env"
fi

# ------------------------------------------------------------------------------------------------ how the scripts are run
strip() { sed 's/\x1b\[[0-9;]*m//g'; }
tf() {   # tf [VAR=value...] <command...>: terminals-forward.sh against the test folder; sets OUT and RC
  local envs=()
  while [[ "${1:-}" == *=* ]]; do envs+=("$1"); shift; done
  env HOME="$T/home" PATH="$BIN:$PATH" TMPDIR="$T/tmp" NGINX_DIR="$N" SERVER_IP=$IP HRMS_HOST=hrms.test SITE_HOST=site.test \
      CHECK_HTTP_PORT="$P80" CHECK_HTTPS_PORT="$P443" CHECK_HRMS_API="http://127.0.0.1:$HRMS_P" SETTLE=0.3 \
      COPY_LOG="$LOGS/copy.log" COPY_WAIT=1.5 ERROR_LOG="$L/error.log" "${envs[@]}" bash "$TF" "$@" > "$T/out.txt" 2>&1; RC=$?
  OUT=$(strip < "$T/out.txt")
}
tf_hangup() {   # tf_hangup [VAR=value...] <command...>: as tf, in a terminal that hangs up at the run's reload; sets OUT, RC, HUNG
  local envs=()
  while [[ "${1:-}" == *=* ]]; do envs+=("$1"); shift; done
  rm -f "$CTL/hangup-now"; : > "$CTL/hangup-at-reload"
  HUNG=$(python3 -I "$T/hangup.py" "$CTL/hangup-now" "$T/out.txt" env HOME="$T/home" PATH="$BIN:$PATH" TMPDIR="$T/tmp" \
      NGINX_DIR="$N" SERVER_IP=$IP HRMS_HOST=hrms.test SITE_HOST=site.test CHECK_HTTP_PORT="$P80" CHECK_HTTPS_PORT="$P443" \
      CHECK_HRMS_API="http://127.0.0.1:$HRMS_P" SETTLE=0.3 COPY_LOG="$LOGS/copy.log" COPY_WAIT=1.5 ERROR_LOG="$L/error.log" \
      "${envs[@]}" bash "$TF" "$@")
  RC=${HUNG##* }; HUNG=${HUNG% *}
  OUT=$(strip < "$T/out.txt")
  rm -f "$CTL/hangup-now" "$CTL/hangup-at-reload"
}
run() {   # run [VAR=value...] <script>: deploy-api.sh or enable-tls.sh against the test folder; sets OUT and RC
  local envs=()
  while [[ "${1:-}" == *=* ]]; do envs+=("$1"); shift; done
  env HOME="$T/home" PATH="$BIN2:$BIN:$PATH" TMPDIR="$T/tmp" NGINX_DIR="$N" HRMS_HOST=hrms.test API_HOST=api.test \
      "${envs[@]}" bash "$@" > "$T/out.txt" 2>&1; RC=$?
  OUT=$(strip < "$T/out.txt")
}
sis_status() {   # sis_status [VAR=value...]: SIS's read-only status on a copy of its two scripts; sets OUT and RC
  local envs=()
  while [[ "${1:-}" == *=* ]]; do envs+=("$1"); shift; done
  env PATH="$BIN3:$BIN2:$BIN:$PATH" TMPDIR="$T/tmp" NGINX_DIR="$N" HRMS_PORT=5078 "${envs[@]}" \
      bash "$T/sis/deploy/terminals-site.sh" status > "$T/out.txt" 2>&1; RC=$?
  OUT=$(strip < "$T/out.txt")
}
DEFAULT="$N/sites-available/mokaco-default"
STATE="$N/mokaco-terminals.state"
KEPT="$N/mokaco-terminals-backups"
snap() {   # every file and link of the nginx folder with its checksum
  (cd "$N" && find . \( -type f -o -type l \) | sort | while read -r f; do
     if [[ -L "$f" ]]; then echo "$f -> $(readlink "$f")"; else echo "$f $(sha256sum < "$f" | cut -c1-16)"; fi
   done)
}
others() {   # the checksums of everything but the terminals' file, the state file and the folder of copies
  snap | grep -vE '^\./(sites-available/mokaco-default |mokaco-terminals\.state |mokaco-terminals-backups/)'
}
same_snap() { [[ "$(snap)" == "$1" ]]; }
reloads() { grep -c '^systemctl reload nginx' "$LOGS/calls.log"; }
called() { grep -c -- "$1" "$LOGS/calls.log"; }
state_is() { [[ "$(sed -n 's/^position=//p' "$STATE" 2>/dev/null)" == "$1" ]]; }
pending_is() { [[ "$(sed -n 's/^pending=//p' "$STATE" 2>/dev/null)" == "$1" ]]; }
backups() { find "$KEPT" -name 'mokaco-default.before-terminals-*' 2>/dev/null | wc -l; }
# shellcheck disable=SC2012   # the names are the script's own (no odd characters); the newest by time
newest_backup() { ls -1t "$KEPT"/mokaco-default.before-terminals-* | head -1; }
nothing_beside() {   # no copy and no file of the step's own in the folders nginx reads, or beside the site file
  [[ -z "$(find "$N/sites-available" "$N/sites-enabled" "$N/conf.d" \( -name '*before-terminals*' -o -name '*terminals-forward*' \) -print -quit)" ]]
}
eof_after() {   # eof_after <SN> <body file>: a terminal that reads until the server closes: "<answer s> <close s> <code>"
  python3 -I -c '
import socket, sys, time
port, ip, sn, f = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
body = open(f, "rb").read()
req = ("POST /iclock/cdata?SN=%s&table=ATTLOG HTTP/1.1\r\nHost: %s\r\nContent-Type: text/plain\r\nContent-Length: %d\r\n\r\n"
       % (sn, ip, len(body))).encode() + body
s = socket.create_connection(("127.0.0.1", port)); t0 = time.time(); s.sendall(req); s.settimeout(30)
buf, first, code = b"", None, "000"
while True:
    try:
        c = s.recv(65536)
    except socket.timeout:
        break
    if not c:
        break
    buf += c
    if first is None and b"\r\n\r\n" in buf:
        first, code = time.time() - t0, buf.split(b" ")[1].decode()
print("%.3f %.3f %s" % (first if first is not None else -1, time.time() - t0, code))' "$P80" "$IP" "$1" "$2"
}
sha() { sha256sum < "$1" | cut -d' ' -f1; }

make_body() {   # make_body <tag>: about 300 KB of invented punches in $T/body-<tag>.txt; prints its sha256
  python3 -I -c '
import sys
tag = sys.argv[1]
lines = ["9%03d\t2026-12-%02d %02d:%02d:00\t0\t1\t0\t0\t0" % (i % 40, 1 + i % 28, 6 + i % 14, i % 60) for i in range(9000)]
open(sys.argv[2], "w").write("\n".join(["9999\t%s" % tag] + lines) + "\n")' "$1" "$T/body-$1.txt"
  sha "$T/body-$1.txt"
}
push() {   # push <SN> <body file> [curl args]: as a terminal pushes, to port 80 of the bare address; PUSH_CODE PUSH_TIME PUSH_BODY
  local out
  out=$("$REAL_CURL" -s --noproxy '*' -o "$T/push.out" -D "$T/push.h" -w '%{http_code} %{time_total}' -m 20 \
        -H "Host: $IP" -H 'Content-Type: text/plain' -H 'Expect:' --data-binary @"$2" "${@:3}" \
        "http://127.0.0.1:$P80/iclock/cdata?SN=$1&table=ATTLOG&Stamp=9999") || true
  PUSH_CODE=${out%% *} PUSH_TIME=${out#* } PUSH_BODY=$(cat "$T/push.out" 2>/dev/null)
}
two_pushes() {   # two pushes on one connection, as a terminal that keeps it open: "code time connects" per request
  local u="http://127.0.0.1:$P80/iclock/cdata?SN=$1&table=ATTLOG" w='%{http_code} %{time_total} %{num_connects}\n'
  "$REAL_CURL" -s --noproxy '*' -m 20 -o /dev/null -w "$w" -H "Host: $IP" -H 'Expect:' --data-binary @"$2" "$u" \
    --next -s --noproxy '*' -m 20 -o /dev/null -w "$w" -H "Host: $IP" -H 'Expect:' --data-binary @"$2" "$u" || true
}
rec() {   # rec <role> <sha> <field>: the field of that stand-in's last record of this body (empty when none)
  python3 -I -c '
import json, sys
f, sha, field = sys.argv[1:4]
v = ""
try:
    for line in open(f):
        r = json.loads(line)
        if r["sha"] == sha:
            v = r.get(field)
            v = "" if v is None else v
except OSError:
    pass
print(v)' "$LOGS/$1.log" "$2" "$3"
}
got() {   # got <role> <sha>: that stand-in received this body (waits up to 4 seconds)
  local i; for i in $(seq 1 40); do [[ -n "$(rec "$1" "$2" sha)" ]] && return 0; sleep 0.1; done; return 1
}
not_got() { sleep 2.5; [[ -z "$(rec "$1" "$2" sha)" ]]; }
fast() { python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) < 1.0 else 1)' "$1"; }
slower_than() { python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) >= float(sys.argv[2]) else 1)' "$1" "$2"; }
outside_same() {   # outside_same <file> <original>: the file is the original but for its /iclock part
  python3 -I -c '
import re, sys
new, old = open(sys.argv[1]).read().split("\n"), open(sys.argv[2]).read().split("\n")
b = next(i for i, l in enumerate(new) if re.match(r"\s*# mokaco-terminals: \w+ begin", l))
e = next(i for i, l in enumerate(new) if re.match(r"\s*# mokaco-terminals: \w+ end", l))
ob = old.index("    location /iclock {")
oe = next(i for i in range(ob, len(old)) if old[i] == "    }")
sys.exit(0 if new[:b] == old[:ob] and new[e + 1:] == old[oe + 1:] else 1)' "$1" "$2"
}
SIS_STATUS_SHOWN=""
show_sis_status() {   # show_sis_status <position> [VAR=value...]: SIS's status, kept for the report and checked
  [[ -n "${SIS_REPO:-}" ]] || return 0
  local pos=$1; shift
  sis_status "$@"
  { echo "---- SIS's terminals-site.sh status, position $pos${1:+ ($*)}:"; sed 's/^/    /' <<< "$OUT"; } >> "$T/sis-status.txt"
  SIS_STATUS_SHOWN+=" $pos"
  check "SIS's status reads the folder in position $pos${1:+ ($*)} (exit 0, the HRMS's terminals file listed)" \
    all 'code 0' "says \"$DEFAULT\"" 'says "location /iclock"'
}

# ================================================================================================================
section "A. The server's nginx as it is today, made by the HRMS's own scripts"
run "$REPO/deploy/deploy-api.sh"
check "deploy-api.sh (first install) runs and writes the mokaco site with /iclock in the API's location" \
  all 'code 0' "grep -qF 'location ~ ^/(api|hubs|iclock|health)(/|\$)' '$N/sites-available/mokaco'" \
      'says "terminals (/iclock): no terminals part yet (a first install"' '[[ $(reloads) == 1 ]]'
check "nginx runs and answers the HRMS's health on port 80" \
  bash -c '[[ "$("$1" -s --noproxy "*" -m 5 "http://127.0.0.1:$2/health")" == *schema* ]]' _ "$REAL_CURL" "$P80"
for s in mokanco-site mokaco-sis; do ln -s "$N/sites-available/$s" "$N/sites-enabled/$s"; done   # the website, SIS
run "$REPO/deploy/enable-tls.sh"
cat > "$T/expected-default" <<'EOF'
server {
    listen 80 default_server;
    server_name _;

    location /iclock {
        proxy_pass         http://127.0.0.1:5078;
        proxy_http_version 1.1;
        proxy_set_header   Host              $host;
        proxy_set_header   X-Forwarded-For   $mokaco_client_ip;
        proxy_set_header   X-Forwarded-Proto $mokaco_proto;
    }

    location / {
        return 301 https://hrms.test$request_uri;
    }
}
EOF
check "enable-tls.sh (full, no state file) writes mokaco-default byte for byte as it always did, and reloads as it did (3 times)" \
  all 'code 0' 'says "precondition 3/3"' "cmp -s '$DEFAULT' '$T/expected-default'" '[[ $(called "^certbot") == 1 ]]' \
      '[[ $(reloads) == 4 ]]'
cp "$DEFAULT" "$T/orig-default"
check "HTTPS answers for the HRMS's name, the bare address redirects, the website answers" \
  bash -c '[[ "$("$1" -sk --noproxy "*" -m 5 --connect-to hrms.test:443:127.0.0.1:$2 https://hrms.test/health)" == *schema* &&
            "$("$1" -s --noproxy "*" -m 5 -o /dev/null -w "%{http_code} %{redirect_url}" -H "Host: $4" http://127.0.0.1:$3/)" == "301 https://hrms.test/" &&
            "$("$1" -sk --noproxy "*" -m 5 -o /dev/null -w "%{http_code}" --connect-to site.test:443:127.0.0.1:$2 https://site.test/)" == 200 ]]' \
  _ "$REAL_CURL" "$P443" "$P80" "$IP"
S0=$(snap); R0=$(reloads)
run HSTS_ONLY=1 "$REPO/deploy/enable-tls.sh"
check "enable-tls.sh HSTS only, no state file: nothing new written, one reload, as it always did" \
  all 'code 0' "same_snap \"\$S0\"" '[[ $(reloads) == $((R0 + 1)) ]]' 'says "terminals (/iclock): hrms - the HRMS answers"'
R0=$(reloads)
run "$REPO/deploy/deploy-api.sh"
check "deploy-api.sh (a redeploy), no state file: nothing written in nginx's folder, one reload, as it always did" \
  all 'code 0' "same_snap \"\$S0\"" '[[ $(reloads) == $((R0 + 1)) ]]' 'says "API is up."'
B0=$(make_body a0); push TEST-SN-0001 "$T/body-a0.txt"
check "today: a push on port 80 is answered OK by the HRMS (and SIS gets nothing)" \
  all '[[ $PUSH_CODE == 200 && $PUSH_BODY == OK ]]' "got hrms $B0" "not_got sis $B0" "[[ -z \$(rec sistest $B0 sha) ]]"
OTHERS=$(others)
show_sis_status hrms

# ================================================================================================================
section "B. status (read only)"
S0=$(snap); R0=$(reloads)
tf status
check "status: the terminals' file and block, position hrms, no state file yet, the API's /iclock listed as not theirs" \
  all 'code 0' "says 'their site file: $DEFAULT (enabled as $N/sites-enabled/mokaco-default), server block at line 1'" \
      'says "position: hrms - the HRMS answers the terminals alone"' 'says "none yet"' \
      'says "also naming /iclock, not the terminals"' "says '$N/sites-available/mokaco line'"
tf status --brief
check "status --brief: one line, exit 0" all 'code 0' '[[ $(wc -l <<< "$OUT") == 1 ]]' 'says "hrms - the HRMS answers"'
check "status changed nothing and reloaded nothing" all "same_snap \"\$S0\"" '[[ $(reloads) == "$R0" ]]'
tf part
check "part (for enable-tls.sh) prints the HRMS's own part when there is no state file" \
  all 'code 0' "[[ \"\$OUT\" == \"\$(sed -n '5,11p' '$T/expected-default')\" ]]"

# ================================================================================================================
section "C. Refusals before any change (position hrms)"
S0=$(snap); R0=$(reloads)
unchanged() { same_snap "$S0" && [[ $(reloads) == "$R0" ]] && [[ ! -e "$STATE" ]]; }
tf copy
check "copy without the testing site's name and address: refused" all 'code 1' 'says "say where, once"' 'says "Nothing was changed."' unchanged
tf switch
check "switch without SIS's name: refused" all 'code 1' 'says "switch needs the name SIS answers to"' unchanged
tf SIS_NAME=sis.test SIS_LOCAL="https://127.0.0.1:$SIS_P" sis
check "sis from hrms: refused (it follows switch)" all 'code 1' 'says "copy of the punches; it follows switch"' unchanged
tf SIS_NAME=sis.test SIS_LOCAL="http://127.0.0.1:$REDIR_P" switch
check "switch to Caddy's http port (it only redirects): refused, saying why" \
  all 'code 1' 'says "answered 308 (a redirect to https://sis.test/iclock/cdata"' 'says "a terminal does not follow redirects"' unchanged
tf SIS_NAME=sis.test SIS_LOCAL="https://127.0.0.1:$DEAD_P" switch
check "switch to a SIS that does not answer: refused" all 'code 1' "says 'nothing answers at https://127.0.0.1:$DEAD_P for sis.test'" unchanged
tf SIS_NAME=other.test SIS_LOCAL="https://127.0.0.1:$SIS_P" switch
check "switch with a name SIS does not have: refused" all 'code 1' "says 'terminal door (other.test at https://127.0.0.1:$SIS_P) is not ready'" unchanged
tf SIS_NAME=sis.test SIS_LOCAL="https://sis.example:8443" switch
check "an address that is not a local address and port: refused" all 'code 1' 'says "is not of the form http(s)://<IPv4 address, such as 127.0.0.1>:<port>"' unchanged
tf TESTING_NAME=sis-testing.test TESTING_LOCAL="http://localhost:$TEST_P" TESTING_DATABASE=$TDB copy
check "a name (localhost) for the address: refused (nginx would need a resolver for it; the copy would never arrive)" \
  all 'code 1' 'says "a name such as localhost would need a resolver in nginx"' unchanged
tf TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" 'TESTING_DATABASE=a;b' copy
check "a database key with other characters: refused" all 'code 1' 'says "is not a database key"' unchanged
tf CHECK_HRMS_API="http://127.0.0.1:$DEAD_P" TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" copy
check "copy while the HRMS's door does not answer: refused" all 'code 1' 'says "answered 000 to an invented terminal, not 403"' unchanged
flock "$N" sleep 3 & LOCKER=$!
sleep 0.3
tf TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" copy
check "a second run while one is going on: refused" all 'code 1' 'says "another run of terminals-forward.sh, enable-tls.sh or deploy-api.sh is going on"' unchanged
wait "$LOCKER"
: > "$CTL/without-mirror"
tf TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" TESTING_DATABASE=$TDB copy
rm -f "$CTL/without-mirror"
check "a file nginx -t refuses (for real: an unknown directive): put back, nothing reloaded, no state file" \
  all 'code 1' 'says "nginx -t refused the new /iclock part"' 'says "the previous file is back"' \
      "cmp -s '$DEFAULT' '$T/orig-default'" '[[ $(reloads) == "$R0" ]]' '[[ ! -e "$STATE" ]]' '[[ $(backups) == 1 ]]' \
      "[[ \"\$(others)\" == \"\$OTHERS\" ]]"
check "the copy kept, and the run's own log, are in $KEPT (a folder nginx never reads), nothing beside the site file" \
  all nothing_beside '[[ -f "$(newest_backup)" ]]' '[[ $(ls "$KEPT"/terminals-forward-*.log | wc -l) == 1 ]]' \
      'grep -q "nginx -t refused the new /iclock part" "$KEPT"/terminals-forward-*.log'
B1=$(make_body c1); push TEST-SN-0001 "$T/body-c1.txt"
check "after the refusal the HRMS still answers alone" all '[[ $PUSH_CODE == 200 ]]' "got hrms $B1" "not_got sistest $B1"
R0=$(reloads); : > "$CTL/copy-goes-nowhere"
tf TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" TESTING_DATABASE=$TDB copy
rm -f "$CTL/copy-goes-nowhere"
check "a copy that does not arrive (nginx sends it to a port nobody listens on): put back, reloaded, no state file" \
  all 'code 1' 'says "the copy of that request did not arrive as it should: a copy went out and was answered 502, not 403"' \
      "says \"nginx's error log: \"" 'says "_mokaco_iclock_copy"' "cmp -s '$DEFAULT' '$T/orig-default'" \
      '[[ $(reloads) == $((R0 + 2)) ]]' '[[ ! -e "$STATE" ]]' "[[ \"\$(others)\" == \"\$OTHERS\" ]]"

# ================================================================================================================
section "D. copy: the HRMS answers, SIS's testing site gets a copy"
R0=$(reloads); K0=$(backups)
tf TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" TESTING_DATABASE=$TDB copy
check "copy: done, the checks before and after, 403 from the HRMS through port 80, one reload" \
  all 'code 0' 'says "done: copy."' 'says "403 from HRMS, as it should"' "says 's health (https://hrms.test/health): 200'" \
      'says "the website (https://site.test/): 200"' "says 's health (sis-testing.test at http://127.0.0.1:$TEST_P): 200'" \
      '[[ $(reloads) == $((R0 + 1)) ]]' 'state_is copy' '! grep -q "^pending=" "$STATE"'
check "copy: the check's own request was copied to the testing site and answered 403 there (nginx's copy log)" \
  all "says 'the copy of that request: it reached SIS (sis-testing.test at http://127.0.0.1:$TEST_P), which answered 403'" \
      'grep -q "\" 403 [0-9-]* \"[^\"]*\" \"mokaco-terminals-check-" "$LOGS/copy.log"'
check "copy: it says what changed (the diff) and keeps the previous file" \
  all 'says "+        mirror                /_mokaco_iclock_copy;"' 'says "To go back: bash"' '[[ $(backups) == $((K0 + 1)) ]]' \
      "cmp -s \"\$(newest_backup)\" '$T/orig-default'" nothing_beside
check "copy: only the /iclock part of mokaco-default changed; every other file is as it was" \
  all "outside_same '$DEFAULT' '$T/orig-default'" "[[ \"\$(others)\" == \"\$OTHERS\" ]]"
FWD=(-H 'X-Forwarded-Host: elsewhere.test' -H 'Forwarded: for=192.0.2.7;host=elsewhere.test' -H 'X-Real-IP: 192.0.2.7' -H 'X-Forwarded-Proto: https')
B2=$(make_body d2); push TEST-SN-0001 "$T/body-d2.txt" -H 'X-SIS-Database: SOMEONE_ELSE' "${FWD[@]}"
check "copy, live: the HRMS answers the push (OK)" all '[[ $PUSH_CODE == 200 && $PUSH_BODY == OK ]]' "got hrms $B2" \
  '! grep -qi "^strict-transport-security" "$T/push.h"'
check "copy, live: the testing site gets the whole body ($(wc -c < "$T/body-d2.txt") bytes), its name and its database key" \
  all "got sistest $B2" "[[ \$(rec sistest $B2 len) == $(wc -c < "$T/body-d2.txt") ]]" "[[ \$(rec sistest $B2 host) == sis-testing.test ]]" \
      "[[ \$(rec sistest $B2 db) == $TDB ]]" "[[ \$(rec sistest $B2 xff) == 127.0.0.1 ]]" "[[ -z \$(rec sis $B2 sha) ]]"
check "copy, live: a terminal's own X-Forwarded-Host, Forwarded and X-Real-IP never reach SIS; X-Forwarded-Proto is http" \
  all "[[ -z \$(rec sistest $B2 xfh) && -z \$(rec sistest $B2 fwd) && -z \$(rec sistest $B2 xri) ]]" "[[ \$(rec sistest $B2 xfp) == http ]]"
push UNKNOWN-SN-0002 "$T/body-d2.txt"
check "copy, live: an unknown terminal still gets the HRMS's 403" all '[[ $PUSH_CODE == 403 && $PUSH_BODY == "Unknown or inactive device." ]]'
S0=$(snap); R0=$(reloads)
tf copy
check "copy again: nothing changed, no copy kept, no reload (the names were saved), once port 80 answers so" \
  all 'code 0' 'says "already copy: nothing changed (no copy, no reload); port 80: 403 from HRMS; a copy went out and was answered 403"' \
      "same_snap \"\$S0\"" '[[ $(reloads) == "$R0" ]]'
tf TERMINALS_EUID=1000 copy
check "a run by a user who is not root goes on as root through sudo (a lost session cannot stop it at a sudo), its settings with it" \
  all 'code 0' 'says "already copy: nothing changed"' "same_snap \"\$S0\"" \
      "grep -q '^sudo env .*COPY_LOG=$LOGS/copy.log .*NGINX_DIR=$N .*TERMINALS_AS_ROOT=1 MOKACO_CALLER_HOME=$T/home bash $TF copy\$' '$LOGS/calls.log'"
tf status
check "status in copy" all 'code 0' "says 'position: copy - the HRMS answers the terminals; SIS (sis-testing.test at http://127.0.0.1:$TEST_P, database $TDB) gets a copy of every request'"
show_sis_status copy

note "timing in copy (the copy goes to the testing site):"
echo 10 > "$CTL/sistest-delay"
make_body d3 > /dev/null; push TEST-SN-0001 "$T/body-d3.txt"
check "copy target 10 s slow: the terminal's answer takes ${PUSH_TIME}s, and the connection is closed after it" \
  all '[[ $PUSH_CODE == 200 ]]' "fast $PUSH_TIME" 'grep -qi "^connection: close" "$T/push.h"'
EOF_T=$(eof_after TEST-SN-0001 "$T/body-d3.txt")
check "copy target 10 s slow, a terminal that reads until the server closes: answered at once, closed after the copy's 1 second ($EOF_T)" \
  python3 -I -c 'import sys; a, c, code = sys.argv[1].split(); sys.exit(0 if code == "200" and float(a) < 1.0 and 0.8 <= float(c) < 2.5 else 1)' "$EOF_T"
TWO=$(two_pushes UNKNOWN-SN-0003 "$T/body-d3.txt")
check "copy target 10 s slow, two requests on one connection: $(tr '\n' ';' <<< "$TWO") (each answered at once, the second on a new connection)" \
  all "[[ \$(awk '\$1 == 403 && \$2 < 1.0 && \$3 == 1' <<< \"\$TWO\" | wc -l) == 2 ]]"
: > "$CTL/drop-keepalive-0"; bash "$BIN/systemctl" reload nginx; rm -f "$CTL/drop-keepalive-0"
TWO=$(two_pushes UNKNOWN-SN-0004 "$T/body-d3.txt")
check "control, the same without \"keepalive_timeout 0\": the second request waits for the copy ($(tr '\n' ';' <<< "$TWO"))" \
  all "slower_than \"\$(sed -n '2p' <<< \"\$TWO\" | cut -d' ' -f2)\" 0.8"
bash "$BIN/systemctl" reload nginx
rm -f "$CTL/sistest-delay"; sleep 2.2
stop_standin sistest
B4=$(make_body d4); push TEST-SN-0001 "$T/body-d4.txt"
check "copy target down: the terminal's answer takes ${PUSH_TIME}s (OK from the HRMS)" all '[[ $PUSH_CODE == 200 ]]' "fast $PUSH_TIME" "got hrms $B4"
TWO=$(two_pushes UNKNOWN-SN-0005 "$T/body-d4.txt")
check "copy target down, two requests on one connection: $(tr '\n' ';' <<< "$TWO")" \
  all "[[ \$(awk '\$1 == 403 && \$2 < 1.0' <<< \"\$TWO\" | wc -l) == 2 ]]"
start_standin sistest

# ================================================================================================================
section "E. A check that fails after the reload puts the file back"
cp "$DEFAULT" "$T/copy-default"; R0=$(reloads)
: > "$CTL/break-website-on-reload"
tf SIS_NAME=sis.test SIS_LOCAL="https://127.0.0.1:$SIS_P" switch
check "switch while the website breaks at the reload: the previous file (copy) is back, reloaded, the state file unchanged" \
  all 'code 1' 'says "the website (https://site.test/): 503 (DOES NOT ANSWER AS IT SHOULD)"' \
      'says "a check that passed before fails now: website: putting the previous file back"' \
      "cmp -s '$DEFAULT' '$T/copy-default'" '[[ $(reloads) == $((R0 + 2)) ]]' 'state_is copy' '! grep -q "^pending=" "$STATE"' \
      'says "nginx answers as the file put back says (copy)"'
rm -f "$CTL/website-down"
B5=$(make_body e5); push TEST-SN-0001 "$T/body-e5.txt"
check "after the put back the HRMS answers again, the testing site gets the copy" all '[[ $PUSH_CODE == 200 ]]' "got hrms $B5" "got sistest $B5" "not_got sis $B5"

# ================================================================================================================
section "F. switch: SIS answers, the HRMS gets a copy"
R0=$(reloads)
tf SIS_NAME=sis.test SIS_LOCAL="https://127.0.0.1:$SIS_P" switch
check "switch: done, 403 from SIS through port 80, one reload" \
  all 'code 0' 'says "done: switch."' 'says "403 from SIS, as it should"' '[[ $(reloads) == $((R0 + 1)) ]]' 'state_is switch'
check "switch: only the /iclock part changed; every other file is as it was" \
  all "outside_same '$DEFAULT' '$T/orig-default'" "[[ \"\$(others)\" == \"\$OTHERS\" ]]"
cp "$DEFAULT" "$T/switch-default"
S0=$(snap); R0=$(reloads)
tf TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" copy
check "copy after switch: refused (SIS production would stop getting the punches; back first)" \
  all 'code 1' 'says "copy after switch would send the terminals back to the HRMS"' 'says "run back first"' \
      "same_snap \"\$S0\"" '[[ $(reloads) == "$R0" ]]'
check "the state file: readable by everyone, one key a line, both targets kept, nothing secret" \
  all '[[ $(stat -c %a "$STATE") == 644 ]]' 'state_is switch' \
      "grep -qx 'answers=SIS https://127.0.0.1:$SIS_P sis.test' '$STATE'" "grep -qx 'copy_to=HRMS http://127.0.0.1:5078' '$STATE'" \
      "grep -qx 'previous=copy' '$STATE'" "grep -qx 'file=$DEFAULT' '$STATE'" "grep -qx 'sis_name=sis.test' '$STATE'" \
      "grep -qx 'testing_local=http://127.0.0.1:$TEST_P' '$STATE'" "grep -qx 'testing_database=$TDB' '$STATE'" \
      "! grep -qiE 'password|secret|token' '$STATE'" "[[ \$(grep -vcE '^(#|[a-z_]+=)' '$STATE') == 0 ]]"
B6=$(make_body f6); push TEST-SN-0001 "$T/body-f6.txt" -H 'X-SIS-Database: SOMEONE_ELSE' "${FWD[@]}"
check "switch, live: SIS answers the push (OK, with its own headers)" \
  all '[[ $PUSH_CODE == 200 && $PUSH_BODY == OK ]]' "got sis $B6" 'grep -qi "^strict-transport-security" "$T/push.h"'
check "switch, live: SIS gets the whole body by its name over https, no database header (not even the terminal's own)" \
  all "[[ \$(rec sis $B6 len) == $(wc -c < "$T/body-f6.txt") ]]" "[[ \$(rec sis $B6 sni) == sis.test ]]" \
      "[[ \$(rec sis $B6 host) == sis.test ]]" "[[ -z \$(rec sis $B6 db) ]]" "[[ \$(rec sis $B6 xff) == 127.0.0.1 ]]"
check "switch, live: a terminal's own X-Forwarded-Host, Forwarded and X-Real-IP never reach SIS; X-Forwarded-Proto is http" \
  all "[[ -z \$(rec sis $B6 xfh) && -z \$(rec sis $B6 fwd) && -z \$(rec sis $B6 xri) ]]" "[[ \$(rec sis $B6 xfp) == http ]]"
check "switch, live: the HRMS gets the copy with the whole body" all "got hrms $B6" "[[ \$(rec hrms $B6 len) == $(wc -c < "$T/body-f6.txt") ]]" \
  "[[ \$(rec hrms $B6 host) == $IP ]]" "[[ -z \$(rec sistest $B6 sha) ]]"
S0=$(snap); R0=$(reloads)
tf switch
check "switch again: nothing changed, no reload" all 'code 0' 'says "already switch: nothing changed (no copy, no reload)"' "same_snap \"\$S0\"" '[[ $(reloads) == "$R0" ]]'
tf status --brief
check "status --brief in switch" all 'code 0' "says 'switch - SIS (sis.test at https://127.0.0.1:$SIS_P) answers the terminals; the HRMS gets a copy'"
show_sis_status switch
[[ -z "${SIS_REPO:-}" ]] || show_sis_status "switch" "SIS_HTTPS_PORT=$SIS_P"

note "timing in switch (the copy goes to the HRMS):"
echo 10 > "$CTL/hrms-delay"
B7=$(make_body f7); push TEST-SN-0001 "$T/body-f7.txt"
check "copy target (the HRMS) 10 s slow: the terminal's answer takes ${PUSH_TIME}s" all '[[ $PUSH_CODE == 200 ]]' "fast $PUSH_TIME" "got sis $B7"
TWO=$(two_pushes UNKNOWN-SN-0006 "$T/body-f7.txt")
check "the HRMS 10 s slow, two requests on one connection: $(tr '\n' ';' <<< "$TWO")" \
  all "[[ \$(awk '\$1 == 403 && \$2 < 1.0 && \$3 == 1' <<< \"\$TWO\" | wc -l) == 2 ]]"
rm -f "$CTL/hrms-delay"; sleep 2.2
stop_standin hrms
B8=$(make_body f8); push TEST-SN-0001 "$T/body-f8.txt"
check "copy target (the HRMS) down: the terminal's answer takes ${PUSH_TIME}s (OK from SIS)" all '[[ $PUSH_CODE == 200 ]]' "fast $PUSH_TIME" "got sis $B8"
TWO=$(two_pushes UNKNOWN-SN-0007 "$T/body-f8.txt")
check "the HRMS down, two requests on one connection: $(tr '\n' ';' <<< "$TWO")" all "[[ \$(awk '\$1 == 403 && \$2 < 1.0' <<< \"\$TWO\" | wc -l) == 2 ]]"
start_standin hrms

# ================================================================================================================
section "G. deploy-api.sh and enable-tls.sh keep the position (switch)"
SUM=$(sha "$DEFAULT"); R0=$(reloads); C0=$(called '^certbot')
run "$REPO/deploy/enable-tls.sh"
check "enable-tls.sh (full) after switch: the terminals' part kept, byte for byte" \
  all 'code 0' 'says "kept as terminals-forward.sh set it: switch"' '[[ $(sha "$DEFAULT") == "$SUM" ]]' \
      'says "terminals (/iclock)  -> switch - SIS"' '[[ $(called "^certbot") == $((C0 + 1)) ]]'
tf status --brief
check "after enable-tls.sh: still switch, and SIS answers" all 'code 0' 'says "switch - "'
B9=$(make_body g9); push TEST-SN-0001 "$T/body-g9.txt"
check "after enable-tls.sh, live: SIS answers, the HRMS gets the copy" all '[[ $PUSH_CODE == 200 ]]' "got sis $B9" "got hrms $B9"
run "$T/home/enable-tls.sh"
check "enable-tls.sh from a copy in ~ (finds ~/src/MokaCo.HRMS/deploy/terminals-forward.sh): kept, and it says to run the synced one" \
  all 'code 0' 'says "kept as terminals-forward.sh set it: switch"' '[[ $(sha "$DEFAULT") == "$SUM" ]]' \
      'says "outside the repository: the one to run is"' 'says "An old copy like this one may know nothing of the terminals'"'"' position"'
R0=$(reloads)
run HSTS_ONLY=1 "$REPO/deploy/enable-tls.sh"
check "enable-tls.sh HSTS only: says the position, reloads" all 'code 0' 'says "terminals (/iclock): switch - SIS"' '[[ $(reloads) == $((R0 + 1)) ]]' \
  '[[ $(sha "$DEFAULT") == "$SUM" ]]'
R0=$(reloads)
run "$REPO/deploy/deploy-api.sh"
check "deploy-api.sh (a redeploy) after switch: says the position, reloads, the part kept" \
  all 'code 0' 'says "terminals (/iclock): switch - SIS"' '[[ $(reloads) == $((R0 + 1)) ]]' '[[ $(sha "$DEFAULT") == "$SUM" ]]'
B10=$(make_body g10); push TEST-SN-0001 "$T/body-g10.txt"
check "after deploy-api.sh, live: SIS answers" all '[[ $PUSH_CODE == 200 ]]' "got sis $B10"

note "the lock on the nginx folder (a run of terminals-forward.sh holds it):"
R0=$(reloads); C0=$(called '^certbot'); S0=$(snap)
: > "$CTL/hold-lock"
flock "$N" bash -c 'while [[ -e "$1" ]]; do sleep 0.1; done' _ "$CTL/hold-lock" & LOCKER=$!
sleep 0.3
run TERMINALS_LOCK_WAIT=1 "$REPO/deploy/deploy-api.sh"
check "deploy-api.sh while the lock is held past its wait: deployed, nginx not reloaded, it says why" \
  all 'code 0' 'says "has held the lock on"' 'says "nginx is NOT reloaded by this run"' '[[ $(reloads) == "$R0" ]]'
run TERMINALS_LOCK_WAIT=1 "$REPO/deploy/enable-tls.sh"
check "enable-tls.sh while the lock is held past its wait: stops before any change" \
  all 'code 1' 'says "has held the lock on"' 'says "Nothing was changed"' "same_snap \"\$S0\"" '[[ $(called "^certbot") == "$C0" ]]' \
      '[[ $(reloads) == "$R0" ]]'
( sleep 2; rm -f "$CTL/hold-lock" ) &
run HSTS_ONLY=1 "$REPO/deploy/enable-tls.sh"
check "enable-tls.sh HSTS only waits for the lock, then reloads" all 'code 0' '[[ $(reloads) == $((R0 + 1)) ]]' '! kill -0 $LOCKER 2>/dev/null'
wait "$LOCKER" || true

note "what does not stop a reload: another site that hides which site answers, a line of the state file it does not know:"
printf 'server {\n    listen 80;\n    server_name ~^pattern\\.test$;\n    return 404;\n}\n' > "$N/sites-available/pattern"
ln -s "$N/sites-available/pattern" "$N/sites-enabled/pattern"
tf reload-ok
check "reload-ok with a pattern server_name elsewhere: the terminals' file read on its own (switch), exit 0" \
  all 'code 0' 'says "switch - SIS"' 'says "which site answers the terminals cannot be told"'
R0=$(reloads); run "$REPO/deploy/deploy-api.sh"
check "deploy-api.sh then reloads as before, with the note" all 'code 0' '[[ $(reloads) == $((R0 + 1)) ]]' 'says "which site answers the terminals cannot be told"'
rm -f "$N/sites-enabled/pattern" "$N/sites-available/pattern"
cp "$STATE" "$T/state-switch"; echo 'note=written by hand' >> "$STATE"
tf reload-ok
check "reload-ok with a key of the state file it does not know: exit 0, with a note" all 'code 0' 'says "switch - SIS"' 'says "the key \"note\" is not understood"'
tf status
check "status with that key: refused (the state file is not changed by hand)" all 'code 1' 'says "the key \"note\" is not understood"'
cp "$T/state-switch" "$STATE"

note "the file changed by hand since the switch:"
sed -i 's/proxy_read_timeout    1s;/proxy_read_timeout    30s;/' "$DEFAULT"
R0=$(reloads); C0=$(called '^certbot'); S0=$(snap)
tf status
check "status: not read with certainty (the part was changed by hand), exit 3, and how to go on" \
  all 'code 3' 'says "NOT READ WITH CERTAINTY: the part terminals-forward.sh wrote (switch) was changed by hand since"' \
      'says "To go on: bash"' 'says "back --from-backup"' "says 'or put that copy back as it is (position copy): sudo cp '"
run "$REPO/deploy/enable-tls.sh"
check "enable-tls.sh (full) stops before any change: no site touched, no certbot, no reload" \
  all 'code 1' 'says "the terminals were set to switch by terminals-forward.sh"' 'says "Nothing was changed."' \
      "same_snap \"\$S0\"" '[[ $(called "^certbot") == "$C0" && $(reloads) == "$R0" ]]'
run HSTS_ONLY=1 "$REPO/deploy/enable-tls.sh"
check "enable-tls.sh HSTS only: does its step but does not reload" all 'code 0' 'says "nginx is NOT reloaded by this run"' '[[ $(reloads) == "$R0" ]]'
run "$REPO/deploy/deploy-api.sh"
check "deploy-api.sh: the API is deployed, nginx is not reloaded, it says why" \
  all 'code 0' 'says "nginx is NOT reloaded by this run"' 'says "API is up."' '[[ $(reloads) == "$R0" ]]'
S0=$(snap)
tf switch
check "switch on that file: refused, with back --from-backup and the exact command to put the newest copy back" \
  all 'code 1' 'says "cannot be read with certainty"' 'says "back --from-backup (the HRMS alone"' \
      "says 'by hand: sudo cp $KEPT/mokaco-default.before-terminals-'" 'says "&& sudo nginx -t && sudo systemctl reload nginx"' "same_snap \"\$S0\""
tf back
check "back on that file: refused too" all 'code 1' 'says "cannot be read with certainty"' "same_snap \"\$S0\""
cp "$T/switch-default" "$DEFAULT"
tf status --brief
check "the file put back by hand: switch again" all 'code 0' 'says "switch - "'

note "deploy-api.sh with the mokaco site missing while the terminals are on SIS:"
mv "$N/sites-available/mokaco" "$T/mokaco-aside"; S0=$(snap); P0=$(called '^dotnet publish')
run "$REPO/deploy/deploy-api.sh"
check "deploy-api.sh refuses a first install while the terminals are switched, before any change" \
  all 'code 1' 'says "the terminals were set to \"switch\" by terminals-forward.sh"' "same_snap \"\$S0\"" '[[ $(called "^dotnet publish") == "$P0" ]]'
mv "$T/mokaco-aside" "$N/sites-available/mokaco"

# ================================================================================================================
section "H. sis: SIS alone"
R0=$(reloads)
tf sis
check "sis (SIS's name from the state file): done, 403 from SIS, one reload" \
  all 'code 0' 'says "done: sis."' 'says "403 from SIS, as it should"' '[[ $(reloads) == $((R0 + 1)) ]]' 'state_is sis' \
      "outside_same '$DEFAULT' '$T/orig-default'" "[[ \"\$(others)\" == \"\$OTHERS\" ]]"
B11=$(make_body h11); push TEST-SN-0001 "$T/body-h11.txt"
check "sis, live: SIS answers, the HRMS gets nothing" all '[[ $PUSH_CODE == 200 ]]' "got sis $B11" "not_got hrms $B11"
S0=$(snap); R0=$(reloads)
tf sis
check "sis again: nothing changed" all 'code 0' 'says "already sis: nothing changed"' "same_snap \"\$S0\"" '[[ $(reloads) == "$R0" ]]'
tf status
check "status in sis" all 'code 0' 'says "answers the terminals alone; the HRMS gets nothing"'
show_sis_status sis

# ================================================================================================================
section "I. back: the HRMS alone, as before"
R0=$(reloads)
tf back
check "back: done, 403 from the HRMS, one reload, the file byte for byte as enable-tls.sh wrote it" \
  all 'code 0' 'says "done: hrms."' 'says "403 from HRMS, as it should"' '[[ $(reloads) == $((R0 + 1)) ]]' 'state_is hrms' \
      "cmp -s '$DEFAULT' '$T/orig-default'" "[[ \"\$(others)\" == \"\$OTHERS\" ]]" "grep -qx 'previous=sis' '$STATE'"
B12=$(make_body i12); push TEST-SN-0001 "$T/body-i12.txt"
check "back, live: the HRMS answers, SIS and its testing site get nothing" all '[[ $PUSH_CODE == 200 ]]' "got hrms $B12" "not_got sis $B12" "[[ -z \$(rec sistest $B12 sha) ]]"
S0=$(snap); R0=$(reloads)
tf back
check "back again: nothing changed" all 'code 0' 'says "already hrms: nothing changed"' "same_snap \"\$S0\"" '[[ $(reloads) == "$R0" ]]'
tf status
check "status after back: hrms, the state file says hrms (before: sis)" all 'code 0' 'says "position: hrms"' 'says "(before: sis)"'
show_sis_status hrms-again
run "$REPO/deploy/enable-tls.sh"
check "enable-tls.sh after back: mokaco-default as it always was" all 'code 0' "cmp -s '$DEFAULT' '$T/orig-default'"

# ================================================================================================================
section "J. An /iclock part it does not recognise is refused"
cp "$T/orig-default" "$DEFAULT"
sed -i 's/^        proxy_http_version 1.1;$/        proxy_http_version 1.1;\n        proxy_read_timeout 30s;/' "$DEFAULT"
S0=$(snap)
tf status
check "a hand-edited HRMS part: status says so, exit 3" all 'code 3' 'says "is not the one enable-tls.sh writes today"' 'says "the lines naming iclock there:"'
tf copy
check "a hand-edited HRMS part: copy refused (and told how to go on)" \
  all 'code 1' 'says "cannot be read with certainty"' 'says "or run enable-tls.sh"' 'says "back --from-backup"' "same_snap \"\$S0\""
R0=$(reloads)
tf back --from-backup
check "back --from-backup: the HRMS's own part made from the newest copy that reads, with every check, one reload" \
  all 'code 0' 'says "made from: "' 'says "done: hrms."' "cmp -s '$DEFAULT' '$T/orig-default'" '[[ $(reloads) == $((R0 + 1)) ]]' \
      'state_is hrms' '! grep -q "^pending=" "$STATE"'
tf back --from-backup
check "back --from-backup on a file that reads: refused" all 'code 1' 'says "reads with certainty (position hrms): run back without --from-backup"'
sed -i 's/^        proxy_http_version 1.1;$/        proxy_http_version 1.1;\n        proxy_read_timeout 30s;/' "$DEFAULT"
run "$REPO/deploy/enable-tls.sh"
check "enable-tls.sh (state hrms) writes the HRMS's own part over it, as the hint says" all 'code 0' "cmp -s '$DEFAULT' '$T/orig-default'"
sed -i 's#^    location /iclock {$#    location ~ ^/iclock {#' "$DEFAULT"; S0=$(snap)
tf TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" copy
check "a regular-expression location: refused" all 'code 1' 'says "its /iclock part is \"location ~ ^/iclock\", not the one enable-tls.sh writes"' "same_snap \"\$S0\""
cp "$T/orig-default" "$DEFAULT"
printf 'server {\n    listen 80 default_server;\n    server_name extra.test;\n}\n' > "$N/sites-available/extra"
ln -s "$N/sites-available/extra" "$N/sites-enabled/extra"
tf status
check "two default sites for port 80: refused (which one answers is not guessed)" all 'code 3' 'says "2 sites claim the bare address on port 80"'
printf 'server {\n    listen %s:80;\n    server_name extra.test;\n}\n' "$IP" > "$N/sites-available/extra"
tf status
check "a site on port 80 of the server's address only: refused" all 'code 3' 'says "listens on port 80 of one address only"'
rm -f "$N/sites-enabled/extra" "$N/sites-available/extra"

note "server blocks brought in by an include, and a site file of its own in sites-enabled:"
mkdir -p "$N/snippets-test"
printf 'server {\n    listen 80;\n    server_name %s;\n    return 418;\n}\n' "$IP" > "$N/snippets-test/by-address.conf"
printf 'include /etc/nginx/snippets-test/by-address.conf;\n' > "$N/sites-available/extra"
ln -s "$N/sites-available/extra" "$N/sites-enabled/extra"
tf status
check "a server for the bare address brought in by an include (from a site file): seen, refused" \
  all 'code 3' "says '$N/snippets-test/by-address.conf'" 'says "that is not an HRMS site file"'
rm -f "$N/sites-enabled/extra" "$N/sites-available/extra"
printf 'include snippets-test/*.conf;\n' > "$N/conf.d/zz-test.conf"
sed -i "s/server_name $IP;/server_name other.test;/; s/listen 80;/listen 80 default_server;/" "$N/snippets-test/by-address.conf"
tf status
check "a second default server for port 80 brought in by an include (relative to the nginx folder, from conf.d): seen, refused" \
  all 'code 3' 'says "2 sites claim the bare address on port 80"' "says '$N/snippets-test/by-address.conf'"
rm -f "$N/conf.d/zz-test.conf"
printf '# invented\n' > "$N/snippets-test/more.conf"
sed -i 's#^    server_name _;$#    server_name _;\n    include /etc/nginx/snippets-test/more.conf;#' "$DEFAULT"; S0=$(snap)
tf status
check "an include inside the terminals' server block: not read with certainty" all 'code 3' 'says "its server block includes another file"'
tf TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" copy
check "and copy on it: refused" all 'code 1' 'says "includes another file"' "same_snap \"\$S0\""
cp "$T/orig-default" "$DEFAULT"; rm -rf "$N/snippets-test"
rm "$N/sites-enabled/mokaco-default"; cp "$DEFAULT" "$N/sites-enabled/mokaco-default"; S0=$(snap)
tf status
check "mokaco-default enabled as a file of its own (not a link): status says so, exit 3" all 'code 3' 'says "a file of its own in sites-enabled"'
tf TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" copy
check "and copy: refused; no copy or new file written into sites-enabled" all 'code 1' 'says "a file of its own in sites-enabled"' "same_snap \"\$S0\"" nothing_beside
rm "$N/sites-enabled/mokaco-default"; ln -s "$DEFAULT" "$N/sites-enabled/mokaco-default"

note "the state file removed while the file is in copy:"
tf copy
cp "$STATE" "$T/state-copy"; rm -f "$STATE"; S0=$(snap); C0=$(called '^certbot')
tf status --brief
check "status --brief: DIFFERS (no state file), exit 3" all 'code 3' 'says "DIFFERS: the site file is in position copy, but there is no state file"'
run "$REPO/deploy/enable-tls.sh"
check "enable-tls.sh stops before any change (it would have moved the terminals without a word)" \
  all 'code 1' 'says "settle it first"' "same_snap \"\$S0\"" '[[ $(called "^certbot") == "$C0" ]]'
tf SIS_NAME=sis.test switch
check "switch: refused until the file's position is recorded" all 'code 1' 'says "Settle that first"' "same_snap \"\$S0\""
R0=$(reloads)
tf copy
check "copy then loads the file as it is, with every check, before it records anything (one reload)" \
  all 'code 0' 'says "the file is loaded as it is"' 'says "done: copy."' '[[ $(reloads) == $((R0 + 1)) ]]' 'state_is copy' \
      '! grep -q "^pending=" "$STATE"'
tf back
check "and back" all 'code 0' 'state_is hrms' "cmp -s '$DEFAULT' '$T/orig-default'"

# ================================================================================================================
section "L. An interrupted run, and nginx answering otherwise than the file"
T_COPY=(TESTING_NAME=sis-testing.test "TESTING_LOCAL=http://127.0.0.1:$TEST_P" "TESTING_DATABASE=$TDB")
R0=$(reloads); echo 1 > "$CTL/kill-at-reload"
tf "${T_COPY[@]}" copy
rm -f "$CTL/kill-at-reload"
check "copy killed outright at its reload: the file in copy, the state file still hrms with pending=copy, nginx not reloaded" \
  all 'code 137' "grep -q 'mokaco-terminals: copy begin' '$DEFAULT'" 'state_is hrms' 'pending_is copy' '[[ $(reloads) == "$R0" ]]'
B13=$(make_body l13); push TEST-SN-0001 "$T/body-l13.txt"
check "nginx still answers as before: the HRMS answers, the testing site gets nothing" all '[[ $PUSH_CODE == 200 ]]' "got hrms $B13" "not_got sistest $B13"
tf status
check "status: the unfinished run, and that nginx does not answer as the file says (exit 3)" \
  all 'code 3' 'says "!!! AN UNFINISHED RUN: terminals-forward.sh copy began"' \
      'says "!!! NGINX DOES NOT ANSWER AS THE FILE (copy) SAYS: no copy goes out"' 'says "To settle it: bash"'
tf status --brief
check "status --brief: UNFINISHED, exit 3" all 'code 3' 'says "UNFINISHED: a run of terminals-forward.sh copy began"'
tf reload-ok
check "reload-ok: exit 3" all 'code 3' 'says "UNFINISHED"'
run "$REPO/deploy/deploy-api.sh"
check "deploy-api.sh: deployed, nginx not reloaded (it would load a file nobody checked)" \
  all 'code 0' 'says "nginx is NOT reloaded by this run"' '[[ $(reloads) == "$R0" ]]'
run HSTS_ONLY=1 "$REPO/deploy/enable-tls.sh"
check "enable-tls.sh HSTS only: not reloaded either" all 'code 0' 'says "nginx is NOT reloaded by this run"' '[[ $(reloads) == "$R0" ]]'
S0=$(snap); C0=$(called '^certbot')
run "$REPO/deploy/enable-tls.sh"
check "enable-tls.sh (full): stops before any change" \
  all 'code 1' 'says "did not finish"' 'says "Nothing was changed."' "same_snap \"\$S0\"" '[[ $(called "^certbot") == "$C0" ]]'
mv "$N/sites-available/mokaco" "$T/mokaco-aside"; S0=$(snap)
run "$REPO/deploy/deploy-api.sh"
check "deploy-api.sh refuses a first install while a run is unfinished" all 'code 1' 'says "a run of terminals-forward.sh copy did not finish"' "same_snap \"\$S0\""
mv "$T/mokaco-aside" "$N/sites-available/mokaco"; S0=$(snap)
tf SIS_NAME=sis.test SIS_LOCAL="https://127.0.0.1:$SIS_P" switch
check "switch: refused until it is settled" all 'code 1' 'says "Settle that first"' "same_snap \"\$S0\""
tf "${T_COPY[@]}" copy
check "copy again settles it: the file loaded as it is (one reload), every check, then recorded" \
  all 'code 0' 'says "the file is loaded as it is"' 'says "done: copy."' '[[ $(reloads) == $((R0 + 1)) ]]' 'state_is copy' \
      '! grep -q "^pending=" "$STATE"' "grep -qx 'previous=hrms' '$STATE'"
B14=$(make_body l14); push TEST-SN-0001 "$T/body-l14.txt"
check "and now the testing site gets the copy" all '[[ $PUSH_CODE == 200 ]]' "got hrms $B14" "got sistest $B14"

cp "$DEFAULT" "$T/copy-now"; R0=$(reloads); : > "$CTL/term-at-reload"
tf back
rm -f "$CTL/term-at-reload"
check "back stopped by TERM at its reload: the previous file (copy) put back and loaded, the state file as it was, exit 143" \
  all 'code 143' 'says "stopped (TERM)"' 'says "nginx answers as the file put back says (copy)"' "cmp -s '$DEFAULT' '$T/copy-now'" \
      'state_is copy' '! grep -q "^pending=" "$STATE"' '[[ $(reloads) == $((R0 + 2)) ]]'
B15=$(make_body l15); push TEST-SN-0001 "$T/body-l15.txt"
check "after it: the HRMS answers, the testing site gets the copy" all '[[ $PUSH_CODE == 200 ]]' "got hrms $B15" "got sistest $B15"

R0=$(reloads)
tf_hangup back
rm -f "$CTL/hangup-at-reload" "$CTL/hangup-now"
check "back while the session is lost at its reload ($HUNG): the run goes on to its end, exit 0, its own log kept" \
  all '[[ $HUNG == hung-up ]]' 'code 0' 'state_is hrms' '! grep -q "^pending=" "$STATE"' "cmp -s '$DEFAULT' '$T/orig-default'" \
      '[[ $(reloads) == $((R0 + 1)) ]]' 'grep -q "done: hrms." "$(ls -1t "$KEPT"/terminals-forward-*.log | head -1)"'
B16=$(make_body l16); push TEST-SN-0001 "$T/body-l16.txt"
check "after it: the HRMS alone" all '[[ $PUSH_CODE == 200 ]]' "got hrms $B16" "not_got sistest $B16"

R0=$(reloads); : > "$CTL/break-website-on-reload"; echo 2 > "$CTL/kill-at-reload"
tf "${T_COPY[@]}" copy
rm -f "$CTL/website-down" "$CTL/kill-at-reload"
check "copy whose check fails, killed at the put-back's reload: the file back in hrms, pending=copy (nginx loaded copy)" \
  all 'code 137' "cmp -s '$DEFAULT' '$T/orig-default'" 'state_is hrms' 'pending_is copy' '[[ $(reloads) == $((R0 + 1)) ]]'
tf status
check "status: nginx answers otherwise than the file (a copy goes out), exit 3" \
  all 'code 3' 'says "!!! NGINX DOES NOT ANSWER AS THE FILE (hrms) SAYS: a copy goes out"' 'says "(nginx answers as copy)"'
tf back
check "back settles it: the file loaded as it is, one reload, recorded" \
  all 'code 0' 'says "the file is loaded as it is"' 'says "done: hrms."' '[[ $(reloads) == $((R0 + 2)) ]]' 'state_is hrms' \
      '! grep -q "^pending=" "$STATE"'
B17=$(make_body l17); push TEST-SN-0001 "$T/body-l17.txt"
check "after it: the HRMS alone" all '[[ $PUSH_CODE == 200 ]]' "got hrms $B17" "not_got sistest $B17"

note "nginx answers otherwise than the file and the state file, which agree:"
tf "${T_COPY[@]}" copy
cp "$DEFAULT" "$T/copy-now"; cp "$T/orig-default" "$DEFAULT"; bash "$BIN/systemctl" reload nginx; cp "$T/copy-now" "$DEFAULT"
R0=$(reloads)
tf status
check "status: in copy, but nginx sends no copy: exit 3" all 'code 3' 'says "!!! NGINX DOES NOT ANSWER AS THE FILE (copy) SAYS: no copy goes out"'
tf copy
check "copy: not \"already\": nothing changed in nginx, the state file says pending=copy, exit 3" \
  all 'code 3' 'says "but nginx does not answer so"' 'pending_is copy' 'state_is copy' '[[ $(reloads) == "$R0" ]]'
tf copy
check "copy once more: the file loaded as it is, every check, recorded" \
  all 'code 0' 'says "the file is loaded as it is"' 'says "done: copy."' '[[ $(reloads) == $((R0 + 1)) ]]' '! grep -q "^pending=" "$STATE"'

R0=$(reloads); echo 2 > "$CTL/nginx-t-fails-from"; rm -f "$CTL/nginx-t-count"
tf back
rm -f "$CTL/nginx-t-fails-from" "$CTL/nginx-t-count"
check "nginx -t refuses the new file and the previous one put back too: said loudly, pending kept, nothing reloaded" \
  all 'code 1' 'says "!!! NGINX -T FAILS WITH THE PREVIOUS FILE PUT BACK"' 'says "a restart or a reboot would leave it DOWN"' \
      "cmp -s '$DEFAULT' '$T/copy-now'" 'state_is copy' 'pending_is hrms' '[[ $(reloads) == "$R0" ]]'
tf back
check "back then settles it" all 'code 0' 'says "done: hrms."' 'state_is hrms' '! grep -q "^pending=" "$STATE"' "cmp -s '$DEFAULT' '$T/orig-default'"

note "a pending run's target is kept, so that status knows its door whatever nginx loaded:"
sed -i 's/^sis_local=.*/sis_local=/; s/^sis_name=.*/sis_name=/' "$STATE"; R0=$(reloads)
: > "$CTL/break-website-on-reload"; echo 2 > "$CTL/kill-at-reload"
tf SIS_NAME=sis.test SIS_LOCAL="https://127.0.0.1:$SIS_P" switch
rm -f "$CTL/website-down" "$CTL/kill-at-reload"
check "switch whose check fails, killed at the put-back's reload: the file back in hrms, pending=switch, SIS's name kept" \
  all 'code 137' "cmp -s '$DEFAULT' '$T/orig-default'" 'state_is hrms' 'pending_is switch' "grep -qx 'sis_name=sis.test' '$STATE'" \
      '[[ $(reloads) == $((R0 + 1)) ]]'
tf status
check "status: SIS answers through port 80 (its door known from the pending run's names), not as the file says: exit 3" \
  all 'code 3' 'says "!!! NGINX DOES NOT ANSWER AS THE FILE (hrms) SAYS: SIS answers, not HRMS; a copy goes out"' 'says "(nginx answers as switch)"'
tf back
check "back settles it: the HRMS alone again" \
  all 'code 0' 'says "done: hrms."' 'state_is hrms' '! grep -q "^pending=" "$STATE"' "cmp -s '$DEFAULT' '$T/orig-default'"
B18=$(make_body l18); push TEST-SN-0001 "$T/body-l18.txt"
check "after it: the HRMS alone" all '[[ $PUSH_CODE == 200 ]]' "got hrms $B18" "not_got sis $B18"

cp "$T/home/enable-tls.sh" "$T/home-enable-tls"; grep -v 'terminals-forward' "$T/home-enable-tls" > "$T/home/enable-tls.sh"
tf status
check "an old ~/enable-tls.sh (it knows nothing of the terminals' position): status warns" \
  all 'code 0' "says '$T/home/enable-tls.sh is an old copy that knows nothing of the terminals'"
cp "$T/home-enable-tls" "$T/home/enable-tls.sh"

# ================================================================================================================
section "K. Nothing outside the test folder; the stand-ins' calls"
check "no stand-in sudo call was refused for a path outside the test folder" bash -c '! grep -rq "refused .* (outside the test folder)" "$1"' _ "$LOGS"
check "nginx was never restarted, only reloaded" bash -c '! grep -q "^systemctl restart nginx" "$1/calls.log"' _ "$LOGS"
check "the website's and SIS's site files are as the test wrote them" \
  bash -c '[[ "$(cd "$1" && sha256sum sites-available/mokanco-site sites-available/mokaco-sis)" == "$2" ]]' _ "$N" "$SITES0"
note "the copies kept: $(backups) ($KEPT/mokaco-default.before-terminals-<time>), and $(find "$KEPT" -name 'terminals-forward-*.log' | wc -l) runs' own logs"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
if [[ -s "$T/sis-status.txt" ]]; then printf '\n'; cat "$T/sis-status.txt"; fi
[[ "$failed" == 0 ]]
