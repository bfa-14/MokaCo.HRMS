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
# What it proves: each position and back, each run twice (the second changes nothing); sis only after switch; a file nginx -t
# refuses is put back; a check that fails after the reload puts the file back; an /iclock part the step does not recognise is
# refused; the checks before a change refuse a SIS that only redirects, is down or does not know its name; deploy-api.sh and
# enable-tls.sh (full and HSTS only, from the repository and from a copy in ~) keep the position, and stop or skip their
# reload when the file no longer agrees; the state file. With the real nginx: which side answers in each position, that the
# copy arrives with its whole body (about 300 KB of invented punches), and that a copy target that is dead or slow does not
# slow the answer the terminal gets, for one request and for two on one connection (and, as a control, that it would without
# the "keepalive_timeout 0" line). With SIS_REPO=<a SIS_Backend checkout> it also runs SIS's read-only
# deploy/terminals-site.sh status against the same folder in each position and shows what it says.
#
#   bash tests/deploy/terminals-forward-test.sh                       (TERMINALS_TEST_KEEP=1 keeps its folder to look at)
#   SIS_REPO=/path/to/SIS_Backend bash tests/deploy/terminals-forward-test.sh
# Needs bash, nginx (nginx-light is enough; it need not be running, and the system's nginx is never touched), python3, curl,
# openssl and flock. About a minute and a half.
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
T=$T N=$N L=$L CTL=$CTL LOGS=$LOGS ROOT=$ROOT CERT=$CERT NGINX_BIN=$NGINX_BIN REAL_CURL=$REAL_CURL
P80=$P80 P443=$P443 HRMS_P=$HRMS_P SIS_P=$SIS_P TEST_P=$TEST_P REDIR_P=$REDIR_P WEB_P=$WEB_P
export T N L CTL LOGS ROOT CERT P80 P443 HRMS_P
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
                   'xff': self.headers.get('X-Forwarded-For'), 'sni': getattr(self.connection, 'mokaco_sni', None)}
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
# makes nginx refuse the copy line for real (an unknown directive); $CTL/drop-keepalive-0 is the control of the timing test.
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
  if [[ "$a" == /* && "$a" != "$T"* && "$a" != /dev/null && "$a" != /usr/* && "$a" != /bin/* ]]; then
    echo "stand-in sudo: refused $a (outside the test folder)" | tee -a "$LOGS/calls.log" >&2; exit 97
  fi
  args+=("$a")
done
echo "sudo ${args[*]}" >> "$LOGS/calls.log"
exec "${args[@]}"
EOF
cat > "$BIN/nginx" <<'EOF'
#!/usr/bin/env bash
# stand-in nginx: nginx -t is the real nginx's, on a live copy of the test folder
. "$(dirname "$0")/../env.sh"
case "${1:-}" in
  -v|-V) exec "$NGINX_BIN" "$@" ;;
  -t) python3 -I "$T/build-live.py" "$T/live-t" || exit 1
      exec "$NGINX_BIN" -t -p "$T/live-t" -c "$T/live-t/nginx.conf" ;;
  *) echo "stand-in nginx: only -t, -v and -V here (got: $*)" >&2; exit 2 ;;
esac
EOF
cat > "$BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
# stand-in systemctl: reload/restart/start nginx = the real nginx on the live copy (started when not running); the rest
# answers as a healthy server does. $CTL/break-website-on-reload makes the website stand-in fail after the next reload.
. "$(dirname "$0")/../env.sh"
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
  env PATH="$BIN:$PATH" TMPDIR="$T/tmp" NGINX_DIR="$N" SERVER_IP=$IP HRMS_HOST=hrms.test SITE_HOST=site.test \
      CHECK_HTTP_PORT="$P80" CHECK_HTTPS_PORT="$P443" CHECK_HRMS_API="http://127.0.0.1:$HRMS_P" SETTLE=0.3 \
      "${envs[@]}" bash "$TF" "$@" > "$T/out.txt" 2>&1; RC=$?
  OUT=$(strip < "$T/out.txt")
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
snap() {   # every file and link of the nginx folder with its checksum
  (cd "$N" && find . \( -type f -o -type l \) | sort | while read -r f; do
     if [[ -L "$f" ]]; then echo "$f -> $(readlink "$f")"; else echo "$f $(sha256sum < "$f" | cut -c1-16)"; fi
   done)
}
others() {   # the checksums of everything but the terminals' file, its copies and the state file
  snap | grep -vE '^\./(sites-available/mokaco-default( |\.before-terminals-)|mokaco-terminals\.state )'
}
same_snap() { [[ "$(snap)" == "$1" ]]; }
reloads() { grep -c '^systemctl reload nginx' "$LOGS/calls.log"; }
called() { grep -c -- "$1" "$LOGS/calls.log"; }
state_is() { [[ "$(sed -n 's/^position=//p' "$STATE" 2>/dev/null)" == "$1" ]]; }
backups() { find "$N/sites-available" -name 'mokaco-default.before-terminals-*' | wc -l; }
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
      'says "terminals (/iclock): NOT READ"' '[[ $(reloads) == 1 ]]'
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
check "enable-tls.sh (full, no state file) writes mokaco-default byte for byte as it always did" \
  all 'code 0' 'says "precondition 3/3"' "cmp -s '$DEFAULT' '$T/expected-default'" '[[ $(called "^certbot") == 1 ]]'
cp "$DEFAULT" "$T/orig-default"
check "HTTPS answers for the HRMS's name, the bare address redirects, the website answers" \
  bash -c '[[ "$("$1" -sk --noproxy "*" -m 5 --connect-to hrms.test:443:127.0.0.1:$2 https://hrms.test/health)" == *schema* &&
            "$("$1" -s --noproxy "*" -m 5 -o /dev/null -w "%{http_code} %{redirect_url}" -H "Host: $4" http://127.0.0.1:$3/)" == "301 https://hrms.test/" &&
            "$("$1" -sk --noproxy "*" -m 5 -o /dev/null -w "%{http_code}" --connect-to site.test:443:127.0.0.1:$2 https://site.test/)" == 200 ]]' \
  _ "$REAL_CURL" "$P443" "$P80" "$IP"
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
check "an address that is not a local address and port: refused" all 'code 1' 'says "is not of the form http(s)://<IPv4 address or localhost>:<port>"' unchanged
tf TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" 'TESTING_DATABASE=a;b' copy
check "a database key with other characters: refused" all 'code 1' 'says "is not a database key"' unchanged
tf CHECK_HRMS_API="http://127.0.0.1:$DEAD_P" TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" copy
check "copy while the HRMS's door does not answer: refused" all 'code 1' 'says "answered 000 to an invented terminal, not 403"' unchanged
flock "$N" sleep 3 & LOCKER=$!
sleep 0.3
tf TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" copy
check "a second run while one is going on: refused" all 'code 1' 'says "another run of terminals-forward.sh is going on"' unchanged
wait "$LOCKER"
: > "$CTL/without-mirror"
tf TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" TESTING_DATABASE=$TDB copy
rm -f "$CTL/without-mirror"
check "a file nginx -t refuses (for real: an unknown directive): put back, nothing reloaded, no state file" \
  all 'code 1' 'says "nginx -t refused the new /iclock part"' 'says "the previous file is back"' \
      "cmp -s '$DEFAULT' '$T/orig-default'" '[[ $(reloads) == "$R0" ]]' '[[ ! -e "$STATE" ]]' '[[ $(backups) == 1 ]]' \
      "[[ \"\$(others)\" == \"\$OTHERS\" ]]"
B1=$(make_body c1); push TEST-SN-0001 "$T/body-c1.txt"
check "after the refusal the HRMS still answers alone" all '[[ $PUSH_CODE == 200 ]]' "got hrms $B1" "not_got sistest $B1"

# ================================================================================================================
section "D. copy: the HRMS answers, SIS's testing site gets a copy"
R0=$(reloads)
tf TESTING_NAME=sis-testing.test TESTING_LOCAL="http://127.0.0.1:$TEST_P" TESTING_DATABASE=$TDB copy
check "copy: done, the checks before and after, 403 from the HRMS through port 80, one reload" \
  all 'code 0' 'says "done: copy."' 'says "403 from HRMS, as it should"' "says 's health (https://hrms.test/health): 200'" \
      'says "the website (https://site.test/): 200"' "says 's health (sis-testing.test at http://127.0.0.1:$TEST_P): 200'" \
      '[[ $(reloads) == $((R0 + 1)) ]]' 'state_is copy'
check "copy: it says what changed (the diff) and keeps the previous file" \
  all 'says "+        mirror                /_mokaco_iclock_copy;"' 'says "To go back: bash"' '[[ $(backups) == 2 ]]' \
      "cmp -s \"\$(ls -1t '$DEFAULT'.before-terminals-* | head -1)\" '$T/orig-default'"
check "copy: only the /iclock part of mokaco-default changed; every other file is as it was" \
  all "outside_same '$DEFAULT' '$T/orig-default'" "[[ \"\$(others)\" == \"\$OTHERS\" ]]"
B2=$(make_body d2); push TEST-SN-0001 "$T/body-d2.txt" -H 'X-SIS-Database: SOMEONE_ELSE'
check "copy, live: the HRMS answers the push (OK)" all '[[ $PUSH_CODE == 200 && $PUSH_BODY == OK ]]' "got hrms $B2" \
  '! grep -qi "^strict-transport-security" "$T/push.h"'
check "copy, live: the testing site gets the whole body ($(wc -c < "$T/body-d2.txt") bytes), its name and its database key" \
  all "got sistest $B2" "[[ \$(rec sistest $B2 len) == $(wc -c < "$T/body-d2.txt") ]]" "[[ \$(rec sistest $B2 host) == sis-testing.test ]]" \
      "[[ \$(rec sistest $B2 db) == $TDB ]]" "[[ \$(rec sistest $B2 xff) == 127.0.0.1 ]]" "[[ -z \$(rec sis $B2 sha) ]]"
push UNKNOWN-SN-0002 "$T/body-d2.txt"
check "copy, live: an unknown terminal still gets the HRMS's 403" all '[[ $PUSH_CODE == 403 && $PUSH_BODY == "Unknown or inactive device." ]]'
S0=$(snap); R0=$(reloads)
tf copy
check "copy again: nothing changed, no copy kept, no reload (the names were saved)" \
  all 'code 0' 'says "already copy: nothing changed (no copy, no reload)"' "same_snap \"\$S0\"" '[[ $(reloads) == "$R0" ]]'
tf status
check "status in copy" all 'code 0' "says 'position: copy - the HRMS answers the terminals; SIS (sis-testing.test at http://127.0.0.1:$TEST_P, database $TDB) gets a copy of every request'"
show_sis_status copy

note "timing in copy (the copy goes to the testing site):"
echo 10 > "$CTL/sistest-delay"
make_body d3 > /dev/null; push TEST-SN-0001 "$T/body-d3.txt"
check "copy target 10 s slow: the terminal's answer takes ${PUSH_TIME}s, and the connection is closed after it" \
  all '[[ $PUSH_CODE == 200 ]]' "fast $PUSH_TIME" 'grep -qi "^connection: close" "$T/push.h"'
TWO=$(two_pushes UNKNOWN-SN-0003 "$T/body-d3.txt")
check "copy target 10 s slow, two requests on one connection: $(tr '\n' ';' <<< "$TWO") (each answered at once, the second on a new connection)" \
  all "[[ \$(awk '\$1 == 403 && \$2 < 1.0 && \$3 == 1' <<< \"\$TWO\" | wc -l) == 2 ]]"
: > "$CTL/drop-keepalive-0"; bash "$BIN/systemctl" reload nginx; rm -f "$CTL/drop-keepalive-0"
TWO=$(two_pushes UNKNOWN-SN-0004 "$T/body-d3.txt")
check "control, the same without \"keepalive_timeout 0\": the second request waits for the copy ($(tr '\n' ';' <<< "$TWO"))" \
  all "slower_than \"\$(sed -n '2p' <<< \"\$TWO\" | cut -d' ' -f2)\" 1.5"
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
      "cmp -s '$DEFAULT' '$T/copy-default'" '[[ $(reloads) == $((R0 + 2)) ]]' 'state_is copy'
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
check "the state file: readable by everyone, one key a line, both targets kept, nothing secret" \
  all '[[ $(stat -c %a "$STATE") == 644 ]]' 'state_is switch' \
      "grep -qx 'answers=SIS https://127.0.0.1:$SIS_P sis.test' '$STATE'" "grep -qx 'copy_to=HRMS http://127.0.0.1:5078' '$STATE'" \
      "grep -qx 'previous=copy' '$STATE'" "grep -qx 'file=$DEFAULT' '$STATE'" "grep -qx 'sis_name=sis.test' '$STATE'" \
      "grep -qx 'testing_local=http://127.0.0.1:$TEST_P' '$STATE'" "grep -qx 'testing_database=$TDB' '$STATE'" \
      "! grep -qiE 'password|secret|token' '$STATE'" "[[ \$(grep -vcE '^(#|[a-z_]+=)' '$STATE') == 0 ]]"
B6=$(make_body f6); push TEST-SN-0001 "$T/body-f6.txt" -H 'X-SIS-Database: SOMEONE_ELSE'
check "switch, live: SIS answers the push (OK, with its own headers)" \
  all '[[ $PUSH_CODE == 200 && $PUSH_BODY == OK ]]' "got sis $B6" 'grep -qi "^strict-transport-security" "$T/push.h"'
check "switch, live: SIS gets the whole body by its name over https, no database header (not even the terminal's own)" \
  all "[[ \$(rec sis $B6 len) == $(wc -c < "$T/body-f6.txt") ]]" "[[ \$(rec sis $B6 sni) == sis.test ]]" \
      "[[ \$(rec sis $B6 host) == sis.test ]]" "[[ -z \$(rec sis $B6 db) ]]" "[[ \$(rec sis $B6 xff) == 127.0.0.1 ]]"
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
check "enable-tls.sh from a copy in ~ (finds ~/src/MokaCo.HRMS/deploy/terminals-forward.sh): kept" \
  all 'code 0' 'says "kept as terminals-forward.sh set it: switch"' '[[ $(sha "$DEFAULT") == "$SUM" ]]'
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

note "the file changed by hand since the switch:"
sed -i 's/proxy_read_timeout    2s;/proxy_read_timeout    30s;/' "$DEFAULT"
R0=$(reloads); C0=$(called '^certbot'); S0=$(snap)
tf status
check "status: not read with certainty (the part was changed by hand), exit 3" \
  all 'code 3' 'says "NOT READ WITH CERTAINTY: the part terminals-forward.sh wrote (switch) was changed by hand since"'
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
check "switch on that file: refused (put the copy back by hand)" all 'code 1' 'says "cannot be read with certainty"' 'says "put the newest copy back by hand"' "same_snap \"\$S0\""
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
check "a hand-edited HRMS part: copy refused (and told how to go on)" all 'code 1' 'says "cannot be read with certainty"' 'says "or run enable-tls.sh"' "same_snap \"\$S0\""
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
check "copy records the file's position: nothing changed in nginx, the state file written" \
  all 'code 0' 'says "already copy in nginx: nothing changed there; the state file"' '[[ $(reloads) == "$R0" ]]' 'state_is copy'
tf back
check "and back" all 'code 0' 'state_is hrms' "cmp -s '$DEFAULT' '$T/orig-default'"

# ================================================================================================================
section "K. Nothing outside the test folder; the stand-ins' calls"
check "no stand-in sudo call was refused for a path outside the test folder" bash -c '! grep -rq "refused .* (outside the test folder)" "$1"' _ "$LOGS"
check "nginx was never restarted, only reloaded" bash -c '! grep -q "^systemctl restart nginx" "$1/calls.log"' _ "$LOGS"
check "the website's and SIS's site files are as the test wrote them" \
  bash -c '[[ "$(cd "$1" && sha256sum sites-available/mokanco-site sites-available/mokaco-sis)" == "$2" ]]' _ "$N" "$SITES0"
note "the copies kept: $(backups) (sites-available/mokaco-default.before-terminals-<time>)"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
if [[ -s "$T/sis-status.txt" ]]; then printf '\n'; cat "$T/sis-status.txt"; fi
[[ "$failed" == 0 ]]
