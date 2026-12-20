#!/usr/bin/env bash
#
# deploy/terminals-forward.sh — where the fingerprint terminals' pushes (/iclock) go: the HRMS, SIS, or one of
# them with a copy to the other. Run ON THE VM, by Reda, with the owner's OK, each time:
#
#   bash ~/src/MokaCo.HRMS/deploy/terminals-forward.sh status    # read only: where /iclock goes, what nginx answers
#   TESTING_NAME=<SIS testing's name> TESTING_LOCAL=http://127.0.0.1:<its port> TESTING_DATABASE=<database> \
#     bash ~/src/MokaCo.HRMS/deploy/terminals-forward.sh copy    # the HRMS answers, SIS's testing site gets a copy
#   SIS_NAME=<SIS's name> \
#     bash ~/src/MokaCo.HRMS/deploy/terminals-forward.sh switch  # SIS answers, the HRMS gets a copy
#   bash ~/src/MokaCo.HRMS/deploy/terminals-forward.sh sis       # SIS alone (only after switch; the HRMS retires)
#   bash ~/src/MokaCo.HRMS/deploy/terminals-forward.sh back      # the HRMS alone, as before any switch
#   bash ~/src/MokaCo.HRMS/deploy/terminals-forward.sh back --from-backup   # the same, made from the newest copy
#                                                                # kept, when the file was changed by hand
#
# The names and addresses are typed once: each is saved in the state file (below) and used again by later runs.
# SIS's plan: docs/plans/ERP_ATTENDANCE_PLAN.md A8 and 7.6 in the SIS repository. Nothing is changed on a terminal.
#
# WHAT IT CHANGES. Only the /iclock part of the one HRMS site file the terminals use: nginx's default site for port
# 80, which answers the server's bare address (enable-tls.sh writes it: sites-available/mokaco-default), its state
# file and its folder of copies ($NGINX_DIR/mokaco-terminals-backups: outside conf.d and sites-enabled, so nginx
# never reads it). Not the redirect beside it, not the HRMS's pages or API, not the website's site, not SIS's sites,
# never sshd, the firewall, netplan, the Bitdefender agent, the shared account or Docker. A file it cannot read with
# certainty (an /iclock part it did not write and that is not enable-tls.sh's own, a site file that is not a link
# from sites-enabled to sites-available, a server block that includes other files) is refused, never guessed.
#
# HOW A CHANGE GOES. Checks first (nginx -t, the terminal door of each system involved, the HRMS's health and
# sign-in page, the website, SIS's health). Then the state file says pending=<position> (a run under way), the file
# is copied into the folder of copies, the new file is written beside the old one and moved over it (never half
# written), and nginx -t runs: refused -> the copy is put back and it stops. Accepted -> a reload (never a restart:
# open connections are kept). Then the same checks again; /iclock/cdata with an invented terminal on port 80 must be
# answered 403 by the system that should answer, and in copy and switch nginx's copy log must show that the copy of
# that same request reached the other system and was answered 403 there. Any check that passed before and fails
# now -> the copy is put back, nginx -t must accept it (said loudly when not), a reload, and it says what port 80
# answers then. Only after every check does the state file say the new position (pending= goes).
#
# AN INTERRUPTED RUN. A lost session (the terminal hangs up) does not stop a run: it goes on to the end (a change
# started by the shared account runs as root through one sudo, so no later sudo waits for a password), and what it
# says is also kept in the folder of copies (terminals-forward-<time>-<pid>.log). Ctrl-C or a kill puts the previous file
# back (with a reload when nginx may have loaded the new one). A run killed outright leaves pending= in the state
# file: status then says so and what port 80 really answers, deploy-api.sh and enable-tls.sh do not reload nginx,
# and only the file's own position again (it loads the file as it is, with every check, before it records anything)
# or back settles it. A position it already has changes nothing and says so, once port 80 answers that way. `sis`
# is refused unless the position is `switch`; `copy` is refused from `switch` and `sis` (SIS production would stop
# getting the punches: run back first, if that is really meant).
#
# THE COPY. nginx's mirror: every request (with its whole body, the punches) also goes to the other system, whose
# answer is thrown away. The terminal gets its answer at once; the copy gives up after 1 second to connect, to send
# and to answer, and the terminal's connection is closed after each answer, so a slow or dead copy target never
# holds up its next request. A terminal that reads until the server closes the connection waits for the copy, up
# to those limits (about 1 second in the test with a copy target that never answers; to be measured with a real
# terminal in the copy rehearsal). Each copy and the answer it got is a line of nginx's copy log ($COPY_LOG): that
# is how the checks know the copy arrives. A copy can be lost (the other side was restarting); each system refuses
# a punch it already has, so the top-up of ERP_ATTENDANCE_PLAN.md 7.6 counts nothing twice.
#
# HOW SIS IS REACHED. SIS's Caddy listens on the loopback only (share-ports-with-caddy.sh: 127.0.0.1:8080 http,
# 127.0.0.1:8443 https). Caddy picks SIS's site by its name, so the name is sent as the Host and, over https, as
# the TLS name (a terminal cannot do TLS; nginx does it for it). When Caddy serves the name over https, its http
# port only redirects (a terminal does not follow redirects): the default is therefore https://127.0.0.1:8443.
# A SIS installed "behind nginx" serves plain http on its own port: give SIS_LOCAL=http://127.0.0.1:<port>. An
# address is an IPv4 address (127.0.0.1), never a name such as localhost: nginx would need a resolver for it, and
# the copy would never arrive. The checks say which one answers. X-SIS-Database (which database a push goes to:
# SIS's testing site only) is always set or cleared here, and so are a terminal's own X-Forwarded-Host, Forwarded
# and X-Real-IP (cleared) and X-Forwarded-Proto (http, as the terminal came): Caddy believes such headers only from
# a trusted proxy, and nginx is one.
#
# Settings (environment; each saved in the state file once a change succeeds, or while a run of it is unfinished):
#   SIS_NAME, SIS_LOCAL (default https://127.0.0.1:8443), SIS_DATABASE (default none)    for switch and sis
#   TESTING_NAME, TESTING_LOCAL, TESTING_DATABASE                                         for copy (SIS's testing site)
# Checks (production's values by default): HRMS_HOST (hrms.mokanco.com.lb), SITE_HOST (mokanco.com.lb; empty: the
# website is not checked), SERVER_IP (82.146.175.34), CHECK_HTTP_PORT / CHECK_HTTPS_PORT (80 / 443), CHECK_HRMS_API
# (http://127.0.0.1:5078), SETTLE (seconds after a reload, 2), COPY_WAIT (seconds to wait for the copy's log line,
# 3.5), COPY_LOG (/var/log/nginx/mokaco-terminals-copy.log, written into a new copy part), ERROR_LOG (nginx's,
# /var/log/nginx/error.log: its last line about the copy is shown when the copy does not arrive). NGINX_DIR
# (default /etc/nginx) and TERMINALS_PORT (default 80) are for the test only (tests/deploy/terminals-forward-test.sh,
# with stand-ins for sudo, nginx and systemctl).
#
# THE STATE FILE: $NGINX_DIR/mokaco-terminals.state (/etc/nginx/mokaco-terminals.state), readable by everyone, one
# "key=value" a line, nothing secret: position= (hrms|copy|switch|sis: the last position checked and recorded),
# answers=, copy_to=, file=, previous=, set_at=, the settings above, and only while a run is unfinished or was
# interrupted pending= (the position it was making) and pending_at=. nginx never reads it (it is outside conf.d and
# sites-enabled). deploy-api.sh and enable-tls.sh read it to keep the position on a later run; SIS's
# terminals-site.sh can read it the same way:
#   sed -n 's/^position=//p' "${NGINX_DIR:-/etc/nginx}/mokaco-terminals.state"      # none: the HRMS alone
#
# Used by enable-tls.sh and deploy-api.sh (not by hand), under the same lock on the nginx folder as a change:
#   terminals-forward.sh part            prints the /iclock part to write: the state file's position, read back from
#                                        the file (no state file, or hrms: the HRMS's own); refuses when they disagree
#                                        or a run is unfinished
#   terminals-forward.sh reload-ok       one line; exit 3 when a reload would load an /iclock part that was not
#                                        checked (a run unfinished, or the file not in the state file's position),
#                                        else 0 (no state file: always 0, the reload is as it always was)
#   terminals-forward.sh status --brief  one line; exit code 0 when the file is in the state file's position and
#                                        port 80 answers that way
#
set -euo pipefail
NGINX_DIR=${NGINX_DIR:-/etc/nginx}
STATE=$NGINX_DIR/mokaco-terminals.state
BACKUPS=$NGINX_DIR/mokaco-terminals-backups
TERMINALS_PORT=${TERMINALS_PORT:-80}
SERVER_IP=${SERVER_IP:-82.146.175.34}
HRMS_API=127.0.0.1:5078                            # the HRMS API, as deploy-api.sh and enable-tls.sh write it
HRMS_HOST=${HRMS_HOST:-hrms.mokanco.com.lb}
SITE_HOST=${SITE_HOST-mokanco.com.lb}
CHECK_HTTP_PORT=${CHECK_HTTP_PORT:-80}
CHECK_HTTPS_PORT=${CHECK_HTTPS_PORT:-443}
CHECK_HRMS_API=${CHECK_HRMS_API:-http://$HRMS_API}
SETTLE=${SETTLE:-2}
COPY_WAIT=${COPY_WAIT:-3.5}
COPY_LOG=${COPY_LOG:-/var/log/nginx/mokaco-terminals-copy.log}
ERROR_LOG=${ERROR_LOG:-/var/log/nginx/error.log}
PROBE_SN=MOKACO-SWITCH-CHECK                       # an invented terminal: every system refuses it with 403
SIS_LOCAL_DEFAULT=https://127.0.0.1:8443
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
STAMP=$(date +%Y%m%d-%H%M%S)
PROBE_UA=mokaco-terminals-check-$STAMP-$$          # this run's requests, as nginx's copy log names them
PROBE_N=0 CUR_UA=$PROBE_UA                         # each request of the probe its own: $PROBE_UA-<n>

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }
refuse() { die "$* Nothing was changed."; }

usage() { sed -n '3,14p' "$SELF" | sed 's/^# \{0,1\}//'; }
ARGS=("$@")
cmd=${1:-}
case "$cmd" in
  status|copy|switch|sis|back|part|reload-ok) ;;
  -h|--help|help|'') usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac
BRIEF=0 FROM_BACKUP=0
if [[ "$cmd" == status && "${2:-}" == --brief ]]; then BRIEF=1; shift; fi
if [[ "$cmd" == back && "${2:-}" == --from-backup ]]; then FROM_BACKUP=1; shift; fi
[[ $# -eq 1 ]] || { usage >&2; exit 2; }

[[ -d "$NGINX_DIR" ]] || die "$NGINX_DIR not found (NGINX_DIR names the nginx folder)."
command -v python3 >/dev/null || die "python3 is not installed (it reads the nginx files)."
[[ "$TERMINALS_PORT" =~ ^[0-9]{1,5}$ && "$CHECK_HTTP_PORT" =~ ^[0-9]{1,5}$ && "$CHECK_HTTPS_PORT" =~ ^[0-9]{1,5}$ ]] \
  || die "TERMINALS_PORT, CHECK_HTTP_PORT and CHECK_HTTPS_PORT must be port numbers."
[[ "$SERVER_IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || die "SERVER_IP must be an IPv4 address."
[[ "$SETTLE" =~ ^[0-9]+(\.[0-9]+)?$ && "$COPY_WAIT" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "SETTLE and COPY_WAIT must be numbers of seconds."

TMP=$(mktemp -d)
PHASE=idle          # a change: idle, pending (the state file says so, the file is untouched), written (the file
                    # was written: it may not be what nginx loaded), loaded (a file loaded as it is), finished
RELOAD_STARTED=0 TEE_PID='' RUNLOG_KEEP=0
trap 'on_exit' EXIT

# --------------------------------------------------------------------------------------------------------------
# The nginx files: read (which site and server block answer the bare address on port 80, and its /iclock part),
# the part of each position, and the file with a new part. Brace-, comment- and quote-aware, as nginx reads them;
# the files are those nginx.conf's http block includes (conf.d/*.conf and sites-enabled/* when there is none), and
# what they include in turn.
# --------------------------------------------------------------------------------------------------------------
PY=$(cat <<'PY'
import glob, os, re, sys

NGX = os.environ['NGINX_DIR']
PORT = os.environ['TERMINALS_PORT']
IP = os.environ['SERVER_IP']
HRMS_API = os.environ['HRMS_API']
COPY_LOC = '/_mokaco_iclock_copy'
HRMS_SITES = ('mokaco-default', 'mokaco')
MARK = re.compile(r'^#\s*mokaco-terminals:\s*(copy|switch|sis)\s+(begin|end)\b')
URL = re.compile(r'^(http|https)://([0-9]{1,3}(?:\.[0-9]{1,3}){3}):([0-9]{1,5})$')
NAME = re.compile(r'^(?=.{1,253}$)[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$')
DB = re.compile(r'^[A-Za-z0-9_-]{1,64}$')
LOG = re.compile(r'^/[A-Za-z0-9._/-]{1,200}\.log$')


class Bad(Exception):
    pass


def scan(lines):
    """Blocks and statements with their lines; whole-line comments per block."""
    root = {'kind': 'block', 'words': [], 'first': -1, 'open': -1, 'last': len(lines), 'items': [], 'comments': []}
    stack = [root]
    words, word, inword, quote, first = [], '', False, None, None
    for n, line in enumerate(lines):
        i = 0
        while i < len(line):
            c = line[i]
            if quote:
                if c == '\\' and i + 1 < len(line):
                    word += line[i:i + 2]; i += 2; continue
                if c == quote:
                    quote = None
                else:
                    word += c
                i += 1; continue
            if c in ' \t\r':
                if inword:
                    words.append(word); word = ''; inword = False
                i += 1; continue
            if c == '#' and not inword:
                if not words and line[:i].strip() == '':
                    stack[-1]['comments'].append((n, line[i:].rstrip()))
                break
            if c == '$' and line[i + 1:i + 2] == '{':
                j = line.find('}', i)
                if j < 0:
                    raise Bad('line %d: a "${" without "}"' % (n + 1))
                word += line[i:j + 1]; inword = True
                first = n if first is None else first
                i = j + 1; continue
            if c in '"\'' and not inword:
                quote = c; inword = True
                first = n if first is None else first
                i += 1; continue
            if c in '{};':
                if inword:
                    words.append(word); word = ''; inword = False
                if c == '{':
                    stack.append({'kind': 'block', 'words': words, 'first': n if first is None else first, 'open': n,
                                  'items': [], 'comments': []})
                elif c == '}':
                    if words:
                        raise Bad('line %d: a statement without ";" before "}"' % (n + 1))
                    if len(stack) == 1:
                        raise Bad('line %d: a "}" too many' % (n + 1))
                    block = stack.pop(); block['last'] = n
                    stack[-1]['items'].append(block)
                else:
                    stack[-1]['items'].append({'kind': 'stmt', 'words': words, 'first': n if first is None else first, 'last': n})
                words, first = [], None
                i += 1; continue
            word += c; inword = True
            first = n if first is None else first
            i += 1
        if quote:
            word += '\n'
        elif inword:
            words.append(word); word = ''; inword = False
    if quote or words or len(stack) != 1:
        raise Bad('the braces or quotes do not balance')
    return root


def canon(items):
    out = []
    for it in items:
        w = tuple(x if x != '' else '""' for x in it['words'])
        out.append(('stmt', w) if it['kind'] == 'stmt' else ('block', w, canon(it['items'])))
    return out


def stmts(items, name):
    return [s for s in items if s['kind'] == 'stmt' and s['words'][:1] == [name]]


def names_iclock(items):
    """A location (at any depth) whose path names iclock."""
    for it in items:
        if it['kind'] == 'block':
            if it['words'][:1] == ['location'] and any('iclock' in w for w in it['words'][1:]):
                return True
            if names_iclock(it['items']):
                return True
    return False


# ---------------------------------------------------------------------------------------- the part of a position
def render(pos, url='', host='', db='', log=''):
    I, J = '    ', '        '
    hrms = [J + 'proxy_pass         http://%s;' % HRMS_API,
            J + 'proxy_http_version 1.1;',
            J + 'proxy_set_header   Host              $host;',
            J + 'proxy_set_header   X-Forwarded-For   $mokaco_client_ip;',
            J + 'proxy_set_header   X-Forwarded-Proto $mokaco_proto;']
    if pos == 'hrms':                       # exactly what enable-tls.sh has always written
        return [I + 'location /iclock {'] + hrms + [I + '}']

    def sis(uri):
        out = [J + 'proxy_pass            %s%s;' % (url, uri),
               J + 'proxy_http_version    1.1;',
               J + 'proxy_set_header      Host              %s;' % host,
               J + 'proxy_set_header      X-SIS-Database    %s;' % (db or '""'),
               J + 'proxy_set_header      X-Forwarded-For   $remote_addr;',
               J + 'proxy_set_header      X-Forwarded-Proto http;',
               J + 'proxy_set_header      X-Forwarded-Host  "";',
               J + 'proxy_set_header      Forwarded         "";',
               J + 'proxy_set_header      X-Real-IP         "";']
        if url.startswith('https://'):
            out += [J + 'proxy_ssl_server_name on;', J + 'proxy_ssl_name        %s;' % host]
        return out
    mirror = [J + '# Every request is also sent to the copy below. The terminal gets its answer at once; the connection',
              J + '# is closed after each answer, so a slow copy never holds up its next request.',
              J + 'mirror                %s;' % COPY_LOC,
              J + 'mirror_request_body   on;',
              J + 'keepalive_timeout     0;']
    limits = [J + 'proxy_connect_timeout 1s;',
              J + 'proxy_send_timeout    1s;',
              J + 'proxy_read_timeout    1s;',
              J + '# Each copy and the answer it got, one line a request: how terminals-forward.sh knows it arrives.',
              J + 'log_subrequest        on;',
              J + 'access_log            %s combined;' % log]
    where = '%s at %s%s' % (host, url, ', database %s' % db if db else '')
    head = [I + '# mokaco-terminals: %s begin. Written by MokaCo.HRMS deploy/terminals-forward.sh; change it only' % pos,
            I + '# with that script (status, copy, switch, sis, back). Earlier files: the folder of copies status names.']
    if pos == 'copy':
        body = [I + '# The HRMS answers the terminals; SIS (%s) gets a copy of every request.' % where,
                I + 'location /iclock {'] + hrms + mirror + [I + '}',
                I + 'location = %s {' % COPY_LOC, J + 'internal;'] + sis('$request_uri') + limits + [I + '}']
    elif pos == 'switch':
        body = [I + '# SIS (%s) answers the terminals; the HRMS gets a copy of every request.' % where,
                I + 'location /iclock {'] + sis('') + mirror + [I + '}',
                I + 'location = %s {' % COPY_LOC, J + 'internal;',
                J + 'proxy_pass            http://%s$request_uri;' % HRMS_API,
                J + 'proxy_http_version    1.1;',
                J + 'proxy_set_header      Host              $host;',
                J + 'proxy_set_header      X-Forwarded-For   $mokaco_client_ip;',
                J + 'proxy_set_header      X-Forwarded-Proto $mokaco_proto;'] + limits + [I + '}']
    elif pos == 'sis':
        body = [I + '# SIS (%s) answers the terminals alone; the HRMS gets nothing.' % where,
                I + 'location /iclock {'] + sis('') + [I + '}']
    else:
        raise Bad('unknown position %s' % pos)
    return head + body + [I + '# mokaco-terminals: %s end' % pos]


def check_target(pos, url, host, db, log):
    m = URL.match(url)
    if not m or not (0 < int(m.group(3)) < 65536) or any(int(x) > 255 for x in m.group(2).split('.')):
        raise Bad('the address %s is not of the form http(s)://<IPv4 address, such as 127.0.0.1>:<port> (a name such '
                  'as localhost would need a resolver in nginx: the copy would never arrive)' % url)
    if not NAME.match(host):
        raise Bad('the name %s is not a host name' % host)
    if db and not DB.match(db):
        raise Bad('the database %s is not a database key (letters, digits, - and _)' % db)
    if pos in ('copy', 'switch') and (not LOG.match(log) or '/../' in log or '/./' in log or '//' in log):
        raise Bad('the copy log %s is not a plain absolute path ending in .log' % log)


def target_of(pos, items):
    """The SIS address, name and database a part of ours names (copy: its copy; switch and sis: who answers), and
    the copy log of its copy location."""
    main = [b for b in items if b['kind'] == 'block' and b['words'] == ['location', '/iclock']]
    copy = [b for b in items if b['kind'] == 'block' and b['words'] == ['location', '=', COPY_LOC]]
    if len(main) != 1 or len(copy) > 1:
        raise Bad('it does not hold one "location /iclock"')
    if pos in ('copy', 'switch') and not copy:
        raise Bad('its copy location is missing')
    block = copy[0] if pos == 'copy' else main[0]

    def value(blk, *head):
        found = [s['words'][-1] for s in blk['items'] if s['kind'] == 'stmt'
                 and s['words'][:len(head)] == list(head) and len(s['words']) == len(head) + 1]
        if len(found) != 1:
            raise Bad('it does not name %s once' % ' '.join(head))
        return found[0]
    url = value(block, 'proxy_pass')
    if pos == 'copy':
        if not url.endswith('$request_uri'):
            raise Bad('its copy does not pass the request as it came')
        url = url[:-len('$request_uri')]
    host, db = value(block, 'proxy_set_header', 'Host'), value(block, 'proxy_set_header', 'X-SIS-Database')
    log = ''
    if copy:
        logs = [s['words'] for s in stmts(copy[0]['items'], 'access_log')]
        if len(logs) != 1 or len(logs[0]) != 3 or logs[0][2] != 'combined':
            raise Bad('its copy location does not name its copy log once')
        log = logs[0][1]
    check_target(pos, url, host, db, log)
    return url, host, db, log


# ------------------------------------------------------------------------------------- which server block, which part
def listen_of(words):
    addr, flags = words[0], words[1:]
    default = 'default_server' in flags or 'default' in flags
    if addr.startswith('unix:') or addr.startswith('['):
        return None                          # a socket, or IPv6: not how a terminal reaches the server
    m = re.fullmatch(r'(?:(.+):)?([0-9]+)', addr)
    if m:
        return (m.group(1) or '*', m.group(2), default)
    return (addr, '80', default)


def ngx_path(p):
    """An include's path as nginx reads it: relative to the nginx folder; /etc/nginx/ is NGINX_DIR (for the test)."""
    if not p.startswith('/'):
        return os.path.join(NGX, p)
    if NGX != '/etc/nginx' and (p == '/etc/nginx' or p.startswith('/etc/nginx/')):
        return NGX + p[len('/etc/nginx'):]
    return p


def load(path):
    real = os.path.realpath(path)
    try:
        with open(real, 'rb') as fh:
            lines = fh.read().decode('utf-8', 'surrogateescape').split('\n')
    except OSError as e:
        raise Bad('%s cannot be read (%s)' % (real, e.strerror))
    try:
        return real, lines, scan(lines)
    except Bad as e:
        raise Bad('%s cannot be read: %s' % (real, e))


def included(pattern):
    p = ngx_path(pattern)
    if any(c in p for c in '*?['):
        return [f for f in sorted(glob.glob(p)) if os.path.isfile(f)]
    if not os.path.isfile(p):
        raise Bad('an include names %s, which is not there' % p)
    return [p]


def http_items(items, src, depth=0):
    """The statements and blocks of the http context, includes followed; each top-level one with its file."""
    out = []
    for it in items:
        if it['kind'] == 'stmt' and it['words'][:1] == ['include'] and len(it['words']) == 2:
            if depth > 8:
                raise Bad('includes nested too deep (%s)' % src[1])
            for f in included(it['words'][1]):
                real, lines, tree = load(f)
                out += http_items(tree['items'], (f, real, lines), depth + 1)
        else:
            out.append((it, src))
    return out


def server_items(block):
    """A server block's own statements with what its includes bring in (listen, server_name, locations)."""
    out, missing = [], []
    for it in block['items']:
        if it['kind'] == 'stmt' and it['words'][:1] == ['include'] and len(it['words']) == 2:
            try:
                for f in included(it['words'][1]):
                    out += load(f)[2]['items']
            except Bad as e:
                missing.append(str(e))       # certbot's options-ssl-nginx.conf may be root's only: see below
        else:
            out.append(it)
    if missing and not stmts(out, 'listen'):
        raise Bad('a server block with no listen of its own includes what cannot be read (%s)' % '; '.join(missing))
    return out


def find():
    conf = os.path.join(NGX, 'nginx.conf')
    if os.path.isfile(conf):
        real, lines, tree = load(conf)
        https = [b for b in tree['items'] if b['kind'] == 'block' and b['words'] == ['http']]
        if len(https) != 1:
            raise Bad('%s does not hold one http block' % real)
        items = http_items(https[0]['items'], (conf, real, lines))
    else:                                    # a folder without nginx.conf (the test): what Ubuntu's includes
        top = [{'kind': 'stmt', 'words': ['include', os.path.join(NGX, 'conf.d', '*.conf')]},
               {'kind': 'stmt', 'words': ['include', os.path.join(NGX, 'sites-enabled', '*')]}]
        items = http_items(top, (NGX, NGX, []))
    servers, others, specific, guess = [], [], [], []
    for b, (f, real, lines) in items:
        if b['kind'] != 'block' or b['words'] != ['server']:
            continue
        own = server_items(b)
        on = [l for l in (listen_of(s['words'][1:]) for s in stmts(own, 'listen') if len(s['words']) > 1) if l and l[1] == PORT]
        names = [w for s in stmts(own, 'server_name') for w in s['words'][1:]]
        if names_iclock(own):
            others.append((real, b, names))
        if not on:
            continue
        if any(l[0] not in ('*', '0.0.0.0') for l in on):
            specific.append(real)
        for n in names:
            if n.startswith('~') or ('*' in n and re.fullmatch(re.escape(n).replace(r'\*', '.*'), IP)):
                guess.append('%s (server_name %s)' % (real, n))
        servers.append({'file': f, 'real': real, 'lines': lines, 'block': b, 'names': names,
                        'default': any(l[2] for l in on), 'includes': len(own) != len(b['items']) or bool(stmts(b['items'], 'include'))})
    if specific:
        raise Bad('a site listens on port %s of one address only (%s): which site answers the terminals cannot be told '
                  'with certainty' % (PORT, ', '.join(sorted(set(specific)))))
    if guess:
        raise Bad('a site on port %s has a server name with a pattern (%s): which site answers the terminals cannot be '
                  'told with certainty' % (PORT, ', '.join(guess)))
    exact = [s for s in servers if IP in s['names']]
    chosen = exact or [s for s in servers if s['default']]
    if not servers:
        raise Bad('no enabled site listens on port %s: the terminals get no answer from nginx' % PORT)
    if len(chosen) != 1:
        if not chosen:
            raise Bad('no site is the default for port %s (listen %s default_server): nginx would answer the terminals '
                      'with the first site it reads, which this step does not guess' % (PORT, PORT))
        raise Bad('%d sites claim the bare address on port %s (%s)' % (len(chosen), PORT, ', '.join(s['real'] for s in chosen)))
    return chosen[0], [o for o in others if o[1] is not chosen[0]['block']]


def one_file(path):
    """The port-80 default server block of one file (a copy kept, or the state file's file), read on its own."""
    real, lines, tree = load(path)
    found = []
    for b in tree['items']:
        if b['kind'] == 'block' and b['words'] == ['server']:
            on = [l for l in (listen_of(s['words'][1:]) for s in stmts(b['items'], 'listen') if len(s['words']) > 1)
                  if l and l[1] == PORT and l[2]]
            if on:
                found.append(b)
    if len(found) != 1:
        raise Bad('%s does not hold one default server block for port %s' % (real, PORT))
    return {'file': path, 'real': real, 'lines': lines, 'block': found[0], 'names': [],
            'includes': bool(stmts(found[0]['items'], 'include'))}


def part_of(server):
    """(position, first line, last line, url, host, db, log) of the terminals' /iclock part, or Bad."""
    lines, block = server['lines'], server['block']
    if server['includes']:
        raise Bad('its server block includes another file: what that brings in is not read with certainty')
    marks = [(n, MARK.match(t)) for n, t in block['comments'] if 'mokaco-terminals' in t]
    raw = [n for n in range(block['open'], block['last'] + 1) if 'mokaco-terminals:' in lines[n].split('#', 1)[-1]
           and '#' in lines[n]]
    if marks or raw:
        if len(marks) != 2 or len(raw) != 2 or not all(m for _, m in marks) or marks[0][1].group(2) != 'begin' \
                or marks[1][1].group(2) != 'end' or marks[0][1].group(1) != marks[1][1].group(1):
            raise Bad('its "mokaco-terminals" begin and end lines are not one pair')
        pos, b, e = marks[0][1].group(1), marks[0][0], marks[1][0]
        inside = [it for it in block['items'] if b < it['first'] and it['last'] < e]
        if any(it['first'] < b < it['last'] or it['first'] < e < it['last'] for it in block['items']):
            raise Bad('its "mokaco-terminals" lines are inside a block')
        rest = [it for it in block['items'] if it not in inside]
        if any(names_iclock([it]) for it in rest):
            raise Bad('it names /iclock also outside the part terminals-forward.sh wrote')
        try:
            url, host, db, log = target_of(pos, inside)
            same = canon(scan(render(pos, url, host, db, log))['items']) == canon(inside)
        except Bad as e:
            raise Bad('the part terminals-forward.sh wrote was changed by hand since (%s)' % e)
        if not same:
            raise Bad('the part terminals-forward.sh wrote (%s) was changed by hand since' % pos)
        return pos, b, e, url, host, db, log
    locs = [it for it in block['items'] if it['kind'] == 'block' and names_iclock([it])]
    if not locs:
        raise Bad('its server block has no /iclock part (the terminals get the redirect)')
    if len(locs) > 1:
        raise Bad('its server block names /iclock in %d places' % len(locs))
    loc = locs[0]
    if loc['words'] != ['location', '/iclock']:
        if any(re.search(r'\b(api|hubs|health)\b', w) for w in loc['words'][1:]):
            raise Bad('/iclock is served there together with the API (%s): this step changes only an /iclock part of '
                      'its own, as enable-tls.sh writes it in sites-available/mokaco-default' % ' '.join(loc['words']))
        raise Bad('its /iclock part is "%s", not the one enable-tls.sh writes' % ' '.join(loc['words']))
    if canon(loc['items']) != canon(scan(render('hrms'))['items'][0]['items']):
        raise Bad('its /iclock part is not the one enable-tls.sh writes today (it may be from an older version, or '
                  'edited by hand)')
    if not lines[loc['first']].strip().startswith('location') or lines[loc['last']].strip() != '}':
        raise Bad('its /iclock part shares a line with something else')
    return 'hrms', loc['first'], loc['last'], '', '', '', ''


def kv(k, v):
    print('%s=%s' % (k, str(v).replace('\n', ' ')))


def main():
    mode, args = sys.argv[1], sys.argv[2:]
    if mode == 'render':
        pos, url, host, db, log = args[:5]
        if pos != 'hrms':
            check_target(pos, url, host, db, log)
        print('\n'.join(render(pos, url, host, db, log)))
        return
    try:
        if mode in ('read-file', 'write-file'):
            server, others = one_file(args[0]), []
            args = args[1:]
        else:
            server, others = find()
    except Bad as e:
        kv('ok', 0); kv('reason', e); return
    for real, b, names in others:
        kv('other', '%s line %d (server %s)' % (real, b['first'] + 1, ' '.join(names) or '_'))
    kv('file', server['real'])
    kv('enabled', server['file'])
    kv('block_line', server['block']['first'] + 1)
    site, where = os.path.basename(server['real']), os.path.dirname(server['real'])
    if mode not in ('read-file', 'write-file'):
        if site not in HRMS_SITES or where not in (os.path.join(NGX, 'sites-available'), os.path.join(NGX, 'sites-enabled')):
            kv('ok', 0); kv('reason', 'that is not an HRMS site file (this step changes only the HRMS\'s own '
                                      'mokaco-default)'); return
        if where != os.path.join(NGX, 'sites-available'):
            kv('ok', 0); kv('reason', 'it is a file of its own in sites-enabled, not a link to sites-available/%s: a '
                                      'copy or a new file beside it would be read by nginx too (enable-tls.sh makes '
                                      'it the link again)' % site); return
    try:
        pos, first, last, url, host, db, log = part_of(server)
    except Bad as e:
        kv('ok', 0); kv('reason', e)
        blk = server['block']
        for n in range(blk['first'], blk['last'] + 1):
            if 'iclock' in server['lines'][n]:
                kv('found', '%d: %s' % (n + 1, server['lines'][n].rstrip()))
        return
    kv('position', pos); kv('first', first + 1); kv('last', last + 1)
    kv('url', url); kv('host', host); kv('db', db); kv('log', log)
    if mode in ('write', 'write-file'):
        new = render(*args[0:5])
        out = server['lines'][:first] + new + server['lines'][last + 1:]
        with open(args[5], 'wb') as fh:
            fh.write('\n'.join(out).encode('utf-8', 'surrogateescape'))
        # the new file must read back as exactly what was asked, or it is not written at all
        try:
            back = part_of(one_file(args[5]))
        except Bad as e:
            kv('ok', 0); kv('reason', 'the new file would not read back with certainty (%s)' % e); return
        if back[0] != args[0] or tuple(back[3:7]) != tuple(args[1:5]):
            kv('ok', 0); kv('reason', 'the new file would read back as %s, not %s' % (back[0], args[0])); return
    kv('ok', 1)


main()
PY
)

py() { NGINX_DIR="$NGINX_DIR" TERMINALS_PORT="$TERMINALS_PORT" SERVER_IP="$SERVER_IP" HRMS_API="$HRMS_API" python3 -I -c "$PY" "$@"; }

# read_file [read | read-file <file> | write <pos> <url> <host> <db> <log> <out> | write-file <file> <pos> ... <out>]:
# sets F_OK, F_REASON, F_FILE, F_ENABLED, F_BLOCK, F_POS, F_URL, F_HOST, F_DB, F_LOG, F_FIRST, F_LAST, F_OTHERS
# (lines), F_FOUND (lines)
read_file() {
  local out k v
  F_OK=0 F_REASON='' F_FILE='' F_ENABLED='' F_BLOCK='' F_POS='' F_URL='' F_HOST='' F_DB='' F_LOG='' F_FIRST='' F_LAST=''
  F_OTHERS='' F_FOUND=''
  out=$(py "${@:-read}") || die "reading the nginx files failed (above)."
  while IFS= read -r line; do
    k=${line%%=*} v=${line#*=}
    case "$k" in
      ok) F_OK=$v ;;            reason) F_REASON=$v ;;     file) F_FILE=$v ;;      enabled) F_ENABLED=$v ;;
      block_line) F_BLOCK=$v ;; position) F_POS=$v ;;      first) F_FIRST=$v ;;    last) F_LAST=$v ;;
      url) F_URL=$v ;;          host) F_HOST=$v ;;         db) F_DB=$v ;;          log) F_LOG=$v ;;
      other) F_OTHERS+="$v"$'\n' ;;                        found) F_FOUND+="$v"$'\n' ;;
    esac
  done <<< "$out"
}

# a first install: the API's own site (deploy-api.sh) answers /iclock until enable-tls.sh writes mokaco-default
first_install() { [[ $F_OK != 1 && "$(basename "${F_FILE:-x}")" == mokaco ]]; }

# --------------------------------------------------------------------------------------------- the state file
S_EXISTS=0 S_NOTE=''
read_state() {   # read_state [lenient]: lenient notes a line it does not understand instead of stopping
  local line k v lenient=${1:-}
  S_EXISTS=0 S_POS='' S_PREVIOUS='' S_SET_AT='' S_FILE='' S_PENDING='' S_PENDING_AT='' S_NOTE=''
  S_SIS_LOCAL='' S_SIS_NAME='' S_SIS_DATABASE='' S_TESTING_LOCAL='' S_TESTING_NAME='' S_TESTING_DATABASE=''
  [[ -e "$STATE" ]] || return 0
  [[ -f "$STATE" && -r "$STATE" ]] || die "$STATE cannot be read."
  S_EXISTS=1
  bad() { if [[ -n "$lenient" ]]; then S_NOTE+="${S_NOTE:+; }$1"; else die "$STATE: $1. Nothing was changed."; fi; }
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    [[ "$line" =~ ^([a-z_]+)=(.*)$ ]] || { bad "the line \"$line\" is not understood"; continue; }
    k=${BASH_REMATCH[1]} v=${BASH_REMATCH[2]}
    case "$k" in
      position) if [[ "$v" =~ ^(hrms|copy|switch|sis)$ ]]; then S_POS=$v; else bad "position=$v is not a position"; fi ;;
      pending) if [[ "$v" =~ ^(hrms|copy|switch|sis)?$ ]]; then S_PENDING=$v; else bad "pending=$v is not a position"; fi ;;
      previous) S_PREVIOUS=$v ;;   set_at) S_SET_AT=$v ;;   file) S_FILE=$v ;;   pending_at) S_PENDING_AT=$v ;;
      sis_local) S_SIS_LOCAL=$v ;;  sis_name) S_SIS_NAME=$v ;;  sis_database) S_SIS_DATABASE=$v ;;
      testing_local) S_TESTING_LOCAL=$v ;;  testing_name) S_TESTING_NAME=$v ;;  testing_database) S_TESTING_DATABASE=$v ;;
      answers|answers_local|answers_name|copy_to|copy_local|copy_name|copy_database) ;;   # for readers (SIS)
      *) bad "the key \"$k\" is not understood" ;;
    esac
  done < "$STATE"
  [[ -n "$S_POS" ]] || bad "it has no position= line"
}

# the target a position names in the state file: "url host db" (empty for hrms)
state_target() {
  case "$1" in
    copy) printf '%s\n%s\n%s\n' "$S_TESTING_LOCAL" "$S_TESTING_NAME" "$S_TESTING_DATABASE" ;;
    switch|sis) printf '%s\n%s\n%s\n' "$S_SIS_LOCAL" "$S_SIS_NAME" "$S_SIS_DATABASE" ;;
    *) printf '\n\n\n' ;;
  esac
}

# does the file agree with the state file? sets AGREE=1/0 and DISAGREE (a sentence). A run left unfinished is
# told apart (S_PENDING): the file may agree, but nobody checked what nginx loaded.
agree() {
  AGREE=1 DISAGREE=''
  if [[ $S_EXISTS == 0 ]]; then
    [[ "$F_POS" == hrms ]] || { AGREE=0; DISAGREE="the site file is in position $F_POS, but there is no state file ($STATE): it was removed, or the file was written by hand"; }
    return 0
  fi
  if [[ "$S_POS" != "$F_POS" ]]; then
    AGREE=0; DISAGREE="the site file is in position $F_POS, but the last position checked (the state file, $S_SET_AT) is $S_POS: something changed the file since"
    return 0
  fi
  local t; t=$(state_target "$F_POS")
  if [[ "$t" != "$(printf '%s\n%s\n%s' "$F_URL" "$F_HOST" "$F_DB")" ]]; then
    AGREE=0; DISAGREE="the site file sends $F_POS's SIS side to $F_HOST at $F_URL${F_DB:+ (database $F_DB)}, but the state file says $(sed -n 2p <<< "$t") at $(sed -n 1p <<< "$t")"
  fi
}

describe() {   # describe <pos> <url> <host> <db>
  local where="$3 at $2${4:+, database $4}"
  case "$1" in
    hrms)   echo "the HRMS answers the terminals alone (http://$HRMS_API), as before any switch" ;;
    copy)   echo "the HRMS answers the terminals; SIS ($where) gets a copy of every request" ;;
    switch) echo "SIS ($where) answers the terminals; the HRMS gets a copy of every request" ;;
    sis)    echo "SIS ($where) answers the terminals alone; the HRMS gets nothing" ;;
  esac
}

# write_state <pos> <url> <host> <db> <previous> <set_at> [<pending> [<its url> <host> <db>]]: the whole file,
# written beside it and moved. The target of a pending run is kept with the other side's names, so that status
# knows its door whatever nginx loaded; the position's own names are never changed by it.
# over it (a reader never sees half of it). The targets of the other positions are kept as they were saved.
write_state() {
  local pos=$1 url=$2 host=$3 db=$4 prev=$5 at=$6 pending=${7:-} answers copy_to tmp
  local purl=${8:-} phost=${9:-} pdb=${10:-}
  local sl=$S_SIS_LOCAL sn=$S_SIS_NAME sd=$S_SIS_DATABASE tl=$S_TESTING_LOCAL tn=$S_TESTING_NAME td=$S_TESTING_DATABASE
  case "$pos" in
    hrms)   answers="HRMS http://$HRMS_API";   copy_to=nobody ;;
    copy)   answers="HRMS http://$HRMS_API";   copy_to="SIS $url $host${db:+ $db}" ;;
    switch) answers="SIS $url $host${db:+ $db}"; copy_to="HRMS http://$HRMS_API" ;;
    sis)    answers="SIS $url $host${db:+ $db}"; copy_to=nobody ;;
  esac
  if [[ -n "$phost" ]]; then
    case "$pending:$pos" in
      copy:hrms|copy:switch|copy:sis) tl=$purl tn=$phost td=$pdb ;;
      switch:hrms|switch:copy|sis:hrms|sis:copy) sl=$purl sn=$phost sd=$pdb ;;
    esac
  fi
  case "$pos" in
    copy) tl=$url tn=$host td=$db ;;
    switch|sis) sl=$url sn=$host sd=$db ;;
  esac
  tmp=$TMP/state.new
  {
    echo "# Where the fingerprint terminals' pushes (/iclock) go. Written by MokaCo.HRMS deploy/terminals-forward.sh;"
    echo "# change it only with that script. Read by deploy-api.sh, enable-tls.sh and SIS's deploy/terminals-site.sh."
    echo "position=$pos"
    echo "answers=$answers"
    echo "copy_to=$copy_to"
    echo "file=$F_FILE"
    echo "previous=$prev"
    echo "set_at=$at"
    if [[ -n "$pending" ]]; then
      echo "# A run of terminals-forward.sh $pending began at $(date -u +%Y-%m-%dT%H:%M:%SZ) and has not finished: nginx may"
      echo "# not serve what position= says. terminals-forward.sh status tells; the run's own position again settles it."
      echo "pending=$pending"
      echo "pending_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    fi
    echo "sis_local=$sl"
    echo "sis_name=$sn"
    echo "sis_database=$sd"
    echo "testing_local=$tl"
    echo "testing_name=$tn"
    echo "testing_database=$td"
  } > "$tmp"
  sudo cp "$tmp" "$STATE.new"
  sudo chmod 644 "$STATE.new"
  sudo mv -f "$STATE.new" "$STATE"
}
now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# the state file as it was before this run, put back as it was (none: removed)
save_state() { if [[ -e "$STATE" ]]; then cp "$STATE" "$TMP/state.orig"; else : > "$TMP/state.none"; fi; }
restore_state() {
  if [[ -e "$TMP/state.none" ]]; then sudo rm -f "$STATE"
  elif [[ -e "$TMP/state.orig" ]]; then sudo cp "$TMP/state.orig" "$STATE.new"; sudo chmod 644 "$STATE.new"; sudo mv -f "$STATE.new" "$STATE"; fi
}

# write_site <from> <file>: the new content beside the file (same folder: sites-available, which nginx does not
# read), with the file's owner and mode, then moved over it in one step
write_site() {
  local from=$1 file=$2 tmp
  tmp="$(dirname "$file")/.$(basename "$file").terminals-forward-new"
  sudo cp "$from" "$tmp"
  sudo chown --reference="$file" "$tmp"
  sudo chmod --reference="$file" "$tmp"
  sudo mv -f "$tmp" "$file"
}

# the copies of a site file kept by earlier runs, newest first
# our own file names: no spaces, no newlines
# shellcheck disable=SC2012
copies_of() { ls -1t "$BACKUPS/$(basename "$1")".before-terminals-* 2>/dev/null || true; }
newest_copy() { copies_of "$1" | head -1; }
readable_copy() {   # readable_copy <file>: "<path> <position>" of its newest copy that reads with certainty
  local c out
  while IFS= read -r c; do
    [[ -n "$c" ]] || continue
    out=$(py read-file "$c" 2>/dev/null) || continue
    if grep -qx 'ok=1' <<< "$out"; then echo "$c $(sed -n 's/^position=//p' <<< "$out")"; return 0; fi
  done < <(copies_of "$1")
}
make_copy() {   # make_copy <file>: prints the copy's path
  local to; to="$BACKUPS/$(basename "$1").before-terminals-$STAMP"
  [[ ! -e "$to" ]] || to="$to-$$"
  sudo mkdir -p "$BACKUPS"
  sudo cp --preserve=mode,ownership "$1" "$to"
  echo "$to"
}

# an old enable-tls.sh in ~ (Reda once ran it from there) knows nothing of the terminals' position
old_copy_note() {
  local f="${MOKACO_CALLER_HOME:-$HOME}/enable-tls.sh"
  [[ -f "$f" ]] && ! grep -q 'terminals-forward.sh' "$f" 2>/dev/null || return 0
  echo "$f is an old copy that knows nothing of the terminals' position: run once, it would send them back to the HRMS without a word. Remove it (rm $f); the one to run is ~/src/MokaCo.HRMS/deploy/enable-tls.sh."
}

# --------------------------------------------------------------------------------------------- the checks
# fetch <url> <name> <out-prefix> [curl args...]: GET url, the name as Host (and TLS name), connecting to the
# url's own address and port. Prints the status code (000 when nothing answered).
fetch() {
  local url=$1 name=$2 out=$3 scheme addr port path code; shift 3
  [[ "$url" =~ ^(https?)://([^/:]+):([0-9]+)(/.*)?$ ]] || { echo 000; return 0; }
  scheme=${BASH_REMATCH[1]} addr=${BASH_REMATCH[2]} port=${BASH_REMATCH[3]} path=${BASH_REMATCH[4]:-/}
  local def=80; [[ $scheme == https ]] && def=443
  rm -f "$out.h" "$out.b"
  code=$(curl -s -k --http1.1 --noproxy '*' -m 5 -A "$CUR_UA" -D "$out.h" -o "$out.b" -w '%{http_code}' \
           --connect-to "$name:$def:$addr:$port" "$scheme://$name$path" "$@" 2>/dev/null) || true
  echo "${code:-000}"
}

# signature of an answer: status, the header names (not the ones a proxy rewrites) and the body's sha256
signature() {
  local h=$1.h b=$1.b status
  status=$(awk '/^HTTP\//{s=$2} END{print s}' "$h" 2>/dev/null || true)
  [[ -n "$status" ]] || { echo none; return 0; }
  printf '%s|%s|%s\n' "$status" \
    "$(awk 'BEGIN{n=0} /^HTTP\//{n++; delete seen; next} { sub(/\r$/, ""); if ($0 == "") next; k=tolower($0); sub(/:.*/, "", k);
          if (k !~ /^(date|server|connection|keep-alive|transfer-encoding|content-length)$/) seen[k]=1 }
          END{for (k in seen) print k}' "$h" | sort | tr '\n' ',')" \
    "$( (cat "$b" 2>/dev/null || true) | sha256sum | cut -c1-16)"
}

door() {   # door <url> <name> <out>: the terminal door of a system, with the invented terminal
  fetch "$1/iclock/cdata?SN=$PROBE_SN" "$2" "$3"
}

# explain a door's answer that is not 403 (SIS side)
door_trouble() {   # <code> <out> <url> <name>
  local code=$1 out=$2 url=$3 name=$4 loc alt a
  loc=$(sed -n 's/^[Ll]ocation: *//p' "$out.h" 2>/dev/null | tr -d '\r' | tail -1)
  case "$code" in
    000) echo "nothing answers at $url for $name" ;;
    30?) echo "it answered $code (a redirect to ${loc:-elsewhere}): $url only redirects for $name, and a terminal does not follow redirects. Caddy serves $name over https here: SIS_LOCAL=https://127.0.0.1:8443 (or TESTING_LOCAL)" ;;
    404) echo "it answered 404: that is not SIS's terminal door for the name $name (is the name right, and is SIS v41 or later there?)" ;;
    *)   echo "it answered $code, not the 403 SIS's door gives an unknown terminal" ;;
  esac
  # the other ports SIS can have here, tried read only, to say which one works: share-ports-with-caddy.sh's pair, and
  # the first port of a SIS installed "behind nginx" (its install.sh)
  case "$url" in
    https://127.0.0.1:8443) alt="http://127.0.0.1:8088 http://127.0.0.1:8080" ;;
    http://127.0.0.1:8080) alt="https://127.0.0.1:8443 http://127.0.0.1:8088" ;;
    *) alt='' ;;
  esac
  for a in $alt; do
    if [[ "$(door "$a" "$name" "$TMP/alt")" == 403 ]]; then
      echo "SIS's door does answer at $a for $name: run again with that address (SIS_LOCAL=$a, or TESTING_LOCAL=$a for copy)"
      break
    fi
  done
}

who_answered() {   # <signature through nginx> <hrms> <sis signatures, one a line>
  local s in_sis=0
  while IFS= read -r s; do if [[ -n "$s" && "$1" == "$s" ]]; then in_sis=1; fi; done <<< "$3"
  if [[ $in_sis == 1 && "$1" == "$2" ]]; then echo alike
  elif [[ "$1" == "$2" ]]; then echo HRMS
  elif [[ $in_sis == 1 ]]; then echo SIS
  else echo none; fi
}
answerer_of() { case "$1" in hrms|copy) echo HRMS ;; switch|sis) echo SIS ;; esac; }
has_copy() { [[ $1 == copy || $1 == switch ]]; }

# the lines nginx's copy log got after <offset> for this run's requests: the status of the last one ('' none)
log_size() { stat -c %s "$1" 2>/dev/null || echo 0; }
copy_answer() {   # copy_answer <log> <offset>
  local f=$1 off=$2
  [[ $(log_size "$f") -ge $off ]] || off=0      # the log was rotated since
  { if [[ -r "$f" ]]; then tail -c +"$((off + 1))" "$f"; else sudo -n tail -c +"$((off + 1))" "$f"; fi 2>/dev/null || true; } \
    | sed -nE 's/^.*" ([0-9]{3}) [0-9-]+ "[^"]*" "'"$CUR_UA"'"$/\1/p' | tail -1
}
log_readable() { [[ -r "$1" ]] || sudo -n test -r "$1" 2>/dev/null; }

# probe <copy log> <hrms signature> <sis signature> [<position expected> <tries>]: one request as a terminal sends
# it, on port 80 of the bare address, and what nginx did with it. Sets P_CODE, P_WHO (HRMS, SIS, alike, none),
# P_COPY (the answer the copy got, as nginx's copy log says; none; or unknown: the log cannot be read here) and
# P_SERVES (hrms, copy, switch, sis; empty when it cannot be told)
probe() {
  local log=$1 sh=$2 ss=$3 want=${4:-} tries=${5:-1} i off a t0 end
  for ((i = 1; ; i++)); do
    off=$(log_size "$log")
    PROBE_N=$((PROBE_N + 1)); CUR_UA=$PROBE_UA-$PROBE_N
    P_CODE=$(fetch "http://127.0.0.1:$CHECK_HTTP_PORT/iclock/cdata?SN=$PROBE_SN" "$SERVER_IP" "$TMP/dn")
    P_WHO=$(who_answered "$(signature "$TMP/dn")" "$sh" "$ss")
    [[ $i -lt $tries && -n "$want" ]] || break
    [[ $P_CODE == 403 && ( $P_WHO == "$(answerer_of "$want")" || $P_WHO == alike ) ]] && break
    sleep 1
  done
  # a copy is logged when its answer comes or when it gives up (at most about 3 seconds); none is waited for as long
  P_COPY=none
  if [[ -e "$log" ]]; then
    if log_readable "$log"; then
      t0=$(date +%s.%N); end=$(awk -v a="$t0" -v b="$COPY_WAIT" 'BEGIN{printf "%.3f", a + b}')
      while :; do
        a=$(copy_answer "$log" "$off")
        [[ -z "$a" ]] || { P_COPY=$a; break; }
        awk -v n="$(date +%s.%N)" -v e="$end" 'BEGIN{exit !(n < e)}' || break
        sleep 0.2
      done
    else
      P_COPY=unknown
    fi
  fi
  P_SERVES=''
  case "$P_WHO:$P_COPY" in
    HRMS:none) P_SERVES=hrms ;;    HRMS:[0-9]*) P_SERVES=copy ;;
    SIS:none)  P_SERVES=sis ;;     SIS:[0-9]*)  P_SERVES=switch ;;
  esac
}

# what the probe found, in words
probe_words() {
  local who copy
  case "$P_WHO" in
    HRMS|SIS) who="$P_CODE from $P_WHO" ;;
    alike) who="$P_CODE (the HRMS and SIS answer alike here: which one answered cannot be told)" ;;
    *) who="$P_CODE from a door it does not know" ;;
  esac
  [[ $P_CODE == 000 ]] && who="nothing (no answer)"
  case "$P_COPY" in
    none) copy="no copy" ;;
    unknown) copy="the copy log ($1) cannot be read here (run status as a user with sudo rights)" ;;
    403) copy="a copy went out and was answered 403" ;;
    *) copy="a copy went out and was answered $P_COPY, not 403" ;;
  esac
  echo "$who; $copy"
}

# does what the probe found say that nginx answers in <position>? probe_consistent: yes, with certainty (the
# request reached a known door, the copy log was read, a copy went out and was answered 403 exactly when the
# position has one). probe_differs: no, with certainty; P_DIFF says how.
known_answer() { [[ $P_CODE != 000 && ( $P_WHO == HRMS || $P_WHO == SIS || $P_WHO == alike ) ]]; }
probe_consistent() {
  known_answer && [[ $P_COPY != unknown ]] || return 1
  [[ $P_WHO == alike || $P_WHO == "$(answerer_of "$1")" ]] || return 1
  if has_copy "$1"; then [[ $P_COPY == 403 ]]; else [[ $P_COPY == none ]]; fi
}
probe_differs() {
  P_DIFF=''
  known_answer || return 1
  if [[ $P_WHO != alike && $P_WHO != "$(answerer_of "$1")" ]]; then P_DIFF="$P_WHO answers, not $(answerer_of "$1")"; fi
  if [[ $P_COPY == none ]] && has_copy "$1"; then P_DIFF="${P_DIFF:+$P_DIFF; }no copy goes out"; fi
  if [[ $P_COPY =~ ^[0-9]{3}$ ]] && ! has_copy "$1"; then P_DIFF="${P_DIFF:+$P_DIFF; }a copy goes out"; fi
  [[ -n "$P_DIFF" ]]
}

# nginx's last error about the copy (a name without a resolver, a refused or slow copy target)
copy_error() {
  { if [[ -r "$ERROR_LOG" ]]; then tail -n 200 "$ERROR_LOG"; else sudo -n tail -n 200 "$ERROR_LOG"; fi 2>/dev/null || true; } \
    | grep -F '_mokaco_iclock_copy' | tail -1 | cut -c1-300
}

# the checks of the systems around the terminals, before and after a change: CHECK_<n>=pass|fail
CHECK_NAMES=()
run_checks() {   # run_checks <before|after> <sis url> <sis name>
  local when=$1 url=$2 name=$3 code
  CHECK_NAMES=(hrms_health hrms_signin website sis_health)
  code=$(fetch "https://127.0.0.1:$CHECK_HTTPS_PORT/health" "$HRMS_HOST" "$TMP/c1")
  record "$when" hrms_health "the HRMS's health (https://$HRMS_HOST/health)" "$code" '^200$'
  code=$(fetch "https://127.0.0.1:$CHECK_HTTPS_PORT/login" "$HRMS_HOST" "$TMP/c2")
  record "$when" hrms_signin "the HRMS's sign-in page (https://$HRMS_HOST/login)" "$code" '^[23][0-9][0-9]$'
  if [[ -n "$SITE_HOST" ]]; then
    code=$(fetch "https://127.0.0.1:$CHECK_HTTPS_PORT/" "$SITE_HOST" "$TMP/c3")
    record "$when" website "the website (https://$SITE_HOST/)" "$code" '^[23][0-9][0-9]$'
  else
    eval "CHECK_${when}_website=skip"; echo "    the website: not checked (SITE_HOST is empty)"
  fi
  if [[ -n "$url" ]]; then
    code=$(fetch "$url/health" "$name" "$TMP/c4")
    record "$when" sis_health "SIS's health ($name at $url)" "$code" '^200$'
  else
    eval "CHECK_${when}_sis_health=skip"
  fi
}
record() {   # record <when> <key> <label> <code> <regex>
  if [[ "$4" =~ $5 ]]; then eval "CHECK_$1_$2=pass"; echo "    $3: $4"
  else eval "CHECK_$1_$2=fail"; echo "    $3: $4 (DOES NOT ANSWER AS IT SHOULD)"; fi
}

# the signatures of the two doors, to tell which system answered through nginx: SIG_HRMS, SIG_SIS
door_signatures() {   # door_signatures [<sis url> <sis name>]...: SIG_SIS holds one signature a line, one per SIS door
  door "$CHECK_HRMS_API" "$SERVER_IP" "$TMP/dh" > /dev/null; SIG_HRMS=$(signature "$TMP/dh"); SIG_SIS=''
  local n=0 s seen=' '
  while [[ $# -ge 2 ]]; do
    if [[ -n "$1" && -n "$2" && "$seen" != *" $1|$2 "* ]]; then
      seen+="$1|$2 " n=$((n + 1))
      door "$1" "$2" "$TMP/ds$n" > /dev/null; s=$(signature "$TMP/ds$n")
      [[ $s == none ]] || SIG_SIS+="${SIG_SIS:+$'\n'}$s"
    fi
    shift 2
  done
}

# every SIS door the file and the state file name (production's and the testing site's), so that status tells
# which one answers whatever nginx loaded last: KNOWN_DOORS=(url name url name ...)
known_sis_doors() {
  KNOWN_DOORS=()
  if [[ $F_OK == 1 && $F_POS != hrms ]]; then KNOWN_DOORS+=("$F_URL" "$F_HOST"); fi
  if [[ -n "$S_SIS_NAME" ]]; then KNOWN_DOORS+=("${S_SIS_LOCAL:-$SIS_LOCAL_DEFAULT}" "$S_SIS_NAME"); fi
  if [[ -n "$S_TESTING_NAME" && -n "$S_TESTING_LOCAL" ]]; then KNOWN_DOORS+=("$S_TESTING_LOCAL" "$S_TESTING_NAME"); fi
}

# ------------------------------------------------------------------------------------------------- status
status() {
  read_file; read_state
  local rc=0 brief='' served='' plog='' differs=0 nocopy=0 told=0
  if [[ $F_OK == 1 ]]; then
    agree
    known_sis_doors
    door_signatures "${KNOWN_DOORS[@]}"
    plog=${F_LOG:-$COPY_LOG}
    probe "$plog" "$SIG_HRMS" "$SIG_SIS"
    served=$P_SERVES
    if probe_differs "$F_POS"; then differs=1; fi
    if has_copy "$F_POS" && [[ $P_COPY =~ ^[0-9]{3}$ && $P_COPY != 403 ]]; then nocopy=1; fi
    if probe_consistent "$F_POS"; then told=1; fi
  fi
  if [[ $BRIEF == 1 ]]; then
    if first_install && [[ $S_EXISTS == 0 ]]; then echo "no terminals part yet (a first install: $F_FILE serves /iclock with the API until enable-tls.sh writes mokaco-default)"; exit 0; fi
    [[ $F_OK == 1 ]] || { echo "NOT READ: ${F_FILE:+$F_FILE: }$F_REASON"; exit 3; }
    if [[ -n "$S_PENDING" ]]; then brief="UNFINISHED: a run of terminals-forward.sh $S_PENDING began at $S_PENDING_AT and did not finish; the file is in position $F_POS; port 80: $(probe_words "$plog")"
    elif [[ $AGREE == 0 ]]; then brief="DIFFERS: $DISAGREE"
    elif [[ $differs == 1 ]]; then brief="NGINX DOES NOT ANSWER AS THE FILE ($F_POS) SAYS: $P_DIFF; port 80: $(probe_words "$plog")"
    elif [[ $nocopy == 1 ]]; then brief="THE COPY DOES NOT ARRIVE: $F_POS, but port 80: $(probe_words "$plog")"
    fi
    if [[ -n "$brief" ]]; then echo "$brief ($F_FILE)"; exit 3; fi
    echo "$F_POS - $(describe "$F_POS" "$F_URL" "$F_HOST" "$F_DB") ($F_FILE)$([[ $told == 1 ]] || echo " (port 80 cannot tell: $(probe_words "$plog"))")"
    exit 0
  fi
  log "Where the terminals' pushes (/iclock) go (nginx in $NGINX_DIR; read only, nothing is changed)"
  echo "    the terminals' address: port $TERMINALS_PORT of $SERVER_IP (nginx's default site for that port)"
  if [[ -n "$F_FILE" ]]; then
    echo "    their site file: $F_FILE (enabled as $F_ENABLED), server block at line $F_BLOCK"
  fi
  if [[ $F_OK == 1 ]]; then
    echo "    their /iclock part: lines $F_FIRST-$F_LAST"
    echo "    position: $F_POS - $(describe "$F_POS" "$F_URL" "$F_HOST" "$F_DB")"
  elif first_install && [[ $S_EXISTS == 0 ]]; then
    echo "    no terminals part yet (a first install): $F_FILE serves /iclock with the API until enable-tls.sh writes mokaco-default"
  else
    echo "    NOT READ WITH CERTAINTY: $F_REASON"
    [[ -z "$F_FOUND" ]] || { echo "    the lines naming iclock there:"; sed 's/^/      /' <<< "${F_FOUND%$'\n'}"; }
    rc=3
  fi
  if [[ $S_EXISTS == 1 ]]; then
    echo "    the state file ($STATE): $S_POS, set $S_SET_AT${S_PREVIOUS:+ (before: $S_PREVIOUS)}"
  else
    echo "    the state file ($STATE): none yet (terminals-forward.sh has not changed anything)"
  fi
  if [[ -n "$S_PENDING" ]]; then
    echo "    !!! AN UNFINISHED RUN: terminals-forward.sh $S_PENDING began at $S_PENDING_AT and did not finish (the session or"
    echo "        the machine stopped it). The state file's position is the last one checked; the file and nginx may differ."
    rc=3
  fi
  if [[ $F_OK == 1 ]]; then
    echo "    port 80 now, an invented terminal: $(probe_words "$plog")${served:+ (nginx answers as $served)}"
    [[ $AGREE == 1 ]] || { echo "    !!! DIFFERS: $DISAGREE"; rc=3; }
    if [[ $differs == 1 ]]; then
      echo "    !!! NGINX DOES NOT ANSWER AS THE FILE ($F_POS) SAYS: $P_DIFF. The file was not loaded (an unfinished run?), or nginx was changed by hand."
      rc=3
    elif [[ $told == 0 && $nocopy == 0 ]]; then
      echo "    (whether nginx answers as the file says cannot be told from that answer)"
    fi
    if [[ $nocopy == 1 ]]; then
      echo "    !!! THE COPY DOES NOT ARRIVE as it should (nginx's error log: $(copy_error | grep . || echo 'nothing about it'))"
      rc=3
    fi
    if [[ -n "$S_PENDING" || $AGREE == 0 || $differs == 1 ]]; then
      if [[ $F_POS == copy && ( $S_POS == switch || $S_POS == sis ) ]]; then
        echo "    To settle it: bash $SELF back (the file is in copy, the last position checked was $S_POS)"
      else
        echo "    To settle it: bash $SELF $F_POS (loads the file as it is, with every check, then records it), or bash $SELF back"
      fi
    fi
  elif [[ -n "$F_FILE" ]] && ! first_install; then
    local rcopy; rcopy=$(readable_copy "$F_FILE")
    if [[ -n "$rcopy" ]]; then
      echo "    To go on: bash $SELF back --from-backup (the HRMS alone, made from the newest copy that reads with certainty, ${rcopy%% *}),"
      echo "      or put that copy back as it is (position ${rcopy#* }): sudo cp ${rcopy%% *} $F_FILE && sudo nginx -t && sudo systemctl reload nginx"
    fi
  fi
  [[ -z "$S_NOTE" ]] || echo "    note: $S_NOTE"
  if [[ -n "$F_OTHERS" ]]; then
    echo "    also naming /iclock, not the terminals' address (left alone):"
    sed 's/^/      /' <<< "${F_OTHERS%$'\n'}"
  fi
  if [[ -n "$F_FILE" ]]; then
    echo "    the copies kept: $BACKUPS ($(copies_of "$F_FILE" | grep -c . || true); the newest: $(newest_copy "$F_FILE" | grep . || echo none))"
  fi
  local runlog
  # shellcheck disable=SC2012
  runlog=$(ls -1t "$BACKUPS"/terminals-forward-*.log 2>/dev/null | head -1 || true)
  [[ -z "$runlog" ]] || echo "    the last change's own log: $runlog"
  local old; old=$(old_copy_note); [[ -z "$old" ]] || echo "    !!! $old"
  exit $rc
}

# ------------------------------------------------------------------------------- part (for enable-tls.sh)
part() {
  read_state
  read_file
  [[ -z "$S_PENDING" ]] || die "a run of terminals-forward.sh $S_PENDING began at $S_PENDING_AT and did not finish ($STATE): nginx may not serve what the file says. Writing the file again could send the terminals elsewhere without a word: settle it first (terminals-forward.sh status)."
  if [[ $S_EXISTS == 0 || "$S_POS" == hrms ]]; then
    # the HRMS's own part, as enable-tls.sh always wrote it, unless the file holds a part of ours that no state file
    # (or one that says hrms) explains: writing over it would move the terminals without a word
    if [[ $F_OK == 1 && "$F_POS" != hrms ]]; then
      agree
      die "$DISAGREE. Writing the file again would move the terminals without a word: settle it first (terminals-forward.sh status, then $F_POS, which loads the file with the checks and records it, or back)."
    fi
    if [[ $S_EXISTS == 1 && $F_OK != 1 && -n "$F_FILE" && "$(basename "$F_FILE")" == mokaco-default ]]; then
      warn "the state file says the HRMS answers the terminals alone; the /iclock part now in $F_FILE (not read: $F_REASON) is replaced by the HRMS's own"
    fi
    py render hrms '' '' '' ''
    return 0
  fi
  if [[ $F_OK != 1 && -z "$F_FILE" ]]; then
    # which site answers the bare address could not be told (another site's server_name, a listen...): the file the
    # state file names is read on its own; its own server block must be in the state file's position
    local why=$F_REASON f=${S_FILE:-$NGINX_DIR/sites-available/mokaco-default}
    read_file read-file "$f"
    [[ $F_OK == 1 ]] || die "the terminals were set to $S_POS by terminals-forward.sh ($STATE), but which site answers them cannot be told ($why), and $f cannot be read with certainty either ($F_REASON). Settle it first (terminals-forward.sh status)."
    warn "which site answers the terminals cannot be told ($why); $f, the file the state file names, is read on its own"
  fi
  [[ $F_OK == 1 ]] || die "the terminals were set to $S_POS by terminals-forward.sh ($STATE), but their site file cannot be read with certainty (${F_FILE:+$F_FILE: }$F_REASON). Writing it again could send them elsewhere without a word: settle it first (terminals-forward.sh status)."
  agree
  [[ $AGREE == 1 ]] || die "$DISAGREE. Writing the file again could send the terminals elsewhere without a word: settle it first (terminals-forward.sh status)."
  py render "$F_POS" "$F_URL" "$F_HOST" "$F_DB" "$F_LOG"
}

# ------------------------------------------------------------------------------- reload-ok (deploy-api.sh, enable-tls.sh)
# Would a reload load an /iclock part nobody checked? Only the terminals' file against the state file counts: a
# file that reads in another position, a part changed by hand, a run left unfinished (exit 3). Anything else (no
# state file, a site elsewhere that hides which site answers, a line of the state file it does not know) is said
# and the reload goes on as it always did (exit 0).
reload_ok() {
  if [[ ! -e "$STATE" ]]; then
    read_file
    if [[ $F_OK == 1 ]]; then echo "$F_POS - $(describe "$F_POS" "$F_URL" "$F_HOST" "$F_DB") (no state file: terminals-forward.sh has not moved them)"
    elif first_install; then echo "no terminals part yet (a first install: $F_FILE serves /iclock with the API until enable-tls.sh writes mokaco-default)"
    else echo "not read (${F_FILE:+$F_FILE: }$F_REASON); no state file: terminals-forward.sh has not moved them"; fi
    exit 0
  fi
  read_state lenient
  local note=${S_NOTE:+ (the state file: $S_NOTE)}
  if [[ -n "$S_PENDING" ]]; then
    echo "UNFINISHED: a run of terminals-forward.sh $S_PENDING began at $S_PENDING_AT and did not finish: the file may not be what was checked$note"
    exit 3
  fi
  if [[ -z "$S_POS" ]]; then echo "the state file names no position ($S_NOTE): the reload goes on as it always did"; exit 0; fi
  read_file
  if [[ $F_OK != 1 && -z "$F_FILE" ]]; then
    local why=$F_REASON f=${S_FILE:-$NGINX_DIR/sites-available/mokaco-default}
    read_file read-file "$f"
    note+=" (which site answers the terminals cannot be told: $why; $f read on its own)"
  fi
  if [[ $F_OK == 1 ]]; then
    agree
    if [[ $AGREE == 1 ]]; then echo "$F_POS - $(describe "$F_POS" "$F_URL" "$F_HOST" "$F_DB") ($F_FILE)$note"; exit 0; fi
    echo "DIFFERS: $DISAGREE$note"; exit 3
  fi
  if [[ $S_POS == hrms ]]; then   # the HRMS alone, as before any switch: what a reload loads is the HRMS's business
    echo "not read (${F_FILE:+$F_FILE: }$F_REASON); the state file says the HRMS answers alone: the reload goes on as it always did$note"
    exit 0
  fi
  echo "NOT READ: ${F_FILE:+$F_FILE: }$F_REASON (the state file says $S_POS)$note"
  exit 3
}

# --------------------------------------------------------------------------------------------- a change
# What a change keeps of its run: everything it says also goes to a log (kept in the folder of copies at the end),
# so a lost session neither stops the run nor loses what it said. The log writer ignores the signals of the session.
start_runlog() {
  exec > >(trap '' INT TERM HUP PIPE; exec tee --output-error=warn -a "$TMP/run.log" 9<&-) 2>&1
  TEE_PID=$!
}
end_runlog() {
  [[ -n "$TEE_PID" ]] || return 0
  exec >/dev/null 2>&1
  wait "$TEE_PID" 2>/dev/null || true
  if [[ $RUNLOG_KEEP == 1 ]]; then
    sudo mkdir -p "$BACKUPS" && sudo cp "$TMP/run.log" "$BACKUPS/terminals-forward-$STAMP-$$.log" && sudo chmod 644 "$BACKUPS/terminals-forward-$STAMP-$$.log"
  fi
}

on_signal() {
  trap '' INT TERM
  warn "stopped ($1)."
  exit "$([[ $1 == INT ]] && echo 130 || echo 143)"
}
on_exit() {
  local rc=$?
  set +e
  if [[ $PHASE == pending || $PHASE == written || $PHASE == loaded ]]; then
    warn "the run stopped before its end (exit $rc)"
    emergency
  fi
  end_runlog
  rm -rf "$TMP"
  exit $rc
}
emergency() {
  local phase=$PHASE
  PHASE=finished
  case "$phase" in
    pending) restore_state; warn "nothing was changed in nginx; the state file is as it was" ;;
    written) warn "putting the previous file back"; undo || true; warn "$UNDO_SAID" ;;
    loaded)  warn "nginx was reloaded with $LIVE as it is, and not every check was made: the state file keeps pending=$WANT. Run bash $SELF status." ;;
  esac
}

# undo: the previous file back and, when nginx may have loaded the new one, a reload and what port 80 answers
# then. The state file says the position before this run again only when that is proven: else it keeps pending=
# (status tells).

undo() {
  local tout
  UNDO_SAID=''
  if [[ -z "${BACKUP:-}" ]]; then
    UNDO_SAID="there is no earlier copy to put back: $F_FILE stays as it is, and the state file says pending=$WANT"
    return 1
  fi
  write_site "$BACKUP" "$LIVE"
  if ! tout=$(sudo nginx -t 2>&1 9<&-); then
    printf '%s\n' "$tout" | sed 's/^/      /' >&2
    UNDO_SAID="!!! NGINX -T FAILS WITH THE PREVIOUS FILE PUT BACK ($BACKUP, above). nginx keeps running on what it last loaded, but a restart or a reboot would leave it DOWN. Show this to Claude now. The state file says pending=$WANT."
    return 1
  fi
  echo "    the previous file is back ($BACKUP); nginx -t accepts it"
  if [[ $RELOAD_STARTED == 1 ]]; then
    if ! sudo systemctl reload nginx 9<&-; then
      UNDO_SAID="the reload with the previous file back failed: nginx keeps running on what it last loaded (port 80 is asked below)."
    fi
    sleep "$SETTLE"
  fi
  read_file
  if [[ $F_OK != 1 ]]; then
    UNDO_SAID="${UNDO_SAID:-the file put back cannot be read with certainty ($F_REASON).} The state file says pending=$WANT."
    return 1
  fi
  if [[ $RELOAD_STARTED == 1 ]]; then
    probe "${F_LOG:-$COPY_LOG}" "$SIG_HRMS" "$SIG_SIS" "$F_POS" 3
    echo "    port 80 now, an invented terminal: $(probe_words "${F_LOG:-$COPY_LOG}")"
    if ! probe_consistent "$F_POS"; then
      UNDO_SAID="${UNDO_SAID:-port 80 does not answer as the file put back ($F_POS) says.} The state file says pending=$WANT: run bash $SELF status."
      return 1
    fi
  fi
  agree
  if [[ $AGREE != 1 ]]; then
    UNDO_SAID="nginx answers as the file put back says ($F_POS), but that is not the last position checked ($DISAGREE). The state file says pending=$WANT: run bash $SELF status."
    return 1
  fi
  if [[ -e "$TMP/state.none" ]] || ! grep -q '^pending=' "$TMP/state.orig" 2>/dev/null; then
    restore_state
  else   # it was a run left unfinished: proven now, its mark goes
    write_state "$S_POS" "$(state_target "$S_POS" | sed -n 1p)" "$(state_target "$S_POS" | sed -n 2p)" "$(state_target "$S_POS" | sed -n 3p)" "$S_PREVIOUS" "$S_SET_AT"
  fi
  UNDO_SAID="nginx answers as the file put back says ($F_POS), the last position checked; the state file says so"
}

put_back() {   # put_back <why>
  PHASE=finished
  warn "$1: putting the previous file back"
  undo || true
  die "$1. ${UNDO_SAID}"
}

change() {
  local url='' host='' db='' plog prev mode=change
  WANT=$1; [[ $WANT == back ]] && WANT=hrms
  if [[ ${TERMINALS_EUID:-$EUID} != 0 && -z "${TERMINALS_AS_ROOT:-}" ]]; then
    # the run goes on as root: after a lost session, a sudo of its own would ask for a password with no terminal
    # to ask on, and stop the run halfway. The settings go with it (sudo keeps no environment).
    local v vars=()
    for v in SIS_NAME SIS_LOCAL SIS_DATABASE TESTING_NAME TESTING_LOCAL TESTING_DATABASE HRMS_HOST SITE_HOST SERVER_IP \
             CHECK_HTTP_PORT CHECK_HTTPS_PORT CHECK_HRMS_API SETTLE COPY_WAIT COPY_LOG ERROR_LOG NGINX_DIR TERMINALS_PORT; do
      [[ -z "${!v+x}" ]] || vars+=("$v=${!v}")
    done
    rm -rf "$TMP"; trap - EXIT
    exec sudo -- env "${vars[@]}" TERMINALS_AS_ROOT=1 MOKACO_CALLER_HOME="$HOME" bash "$SELF" "${ARGS[@]}"
  fi
  exec < /dev/null
  exec 9<"$NGINX_DIR"
  flock -n 9 || refuse "another run of terminals-forward.sh, enable-tls.sh or deploy-api.sh is going on (it holds the lock on $NGINX_DIR)."
  trap '' HUP PIPE
  start_runlog
  trap 'on_signal INT' INT
  trap 'on_signal TERM' TERM
  read_file; read_state
  [[ -n "$F_FILE" ]] || refuse "the terminals' site cannot be found: $F_REASON."
  [[ "$(dirname "$F_FILE")" == "$(cd "$NGINX_DIR" && pwd -P)/sites-available" ]] || refuse "$F_FILE: $F_REASON."
  LIVE=$F_FILE
  if [[ $FROM_BACKUP == 1 ]]; then
    [[ $F_OK != 1 ]] || refuse "$LIVE reads with certainty (position $F_POS): run back without --from-backup."
    local copy; copy=$(readable_copy "$LIVE"); copy=${copy%% *}
    [[ -n "$copy" ]] || refuse "no copy of $LIVE in $BACKUPS reads with certainty: there is none to make the HRMS's part from."
    read_file read-file "$copy"
    [[ $F_OK == 1 ]] || refuse "the copy $copy cannot be read with certainty: $F_REASON."
    mode='from-backup'
    log "terminals-forward.sh back --from-backup: $(describe hrms)"
    echo "    now: $LIVE cannot be read with certainty (the state file says ${S_POS:-none})"
    echo "    made from: $copy (in position $F_POS, lines $F_FIRST-$F_LAST), its /iclock part replaced by the HRMS's own"
    read_file write-file "$copy" hrms '' '' '' '' "$TMP/new"
    [[ $F_OK == 1 && -s "$TMP/new" ]] || refuse "the new file could not be made: $F_REASON."
    F_FILE=$LIVE F_POS=unknown AGREE=1
  elif [[ $F_OK != 1 ]]; then
    local hint newest
    newest=$(readable_copy "$F_FILE")
    if [[ -n "$newest" ]]; then
      hint="bash $SELF back --from-backup (the HRMS alone, made from the newest copy that reads with certainty, ${newest%% *}, with every check); or put that copy back as it is (position ${newest#* }) by hand: sudo cp ${newest%% *} $F_FILE && sudo nginx -t && sudo systemctl reload nginx, then bash $SELF status"
    else
      hint="no copy kept of it in $BACKUPS reads with certainty"
    fi
    [[ $S_EXISTS == 1 && $S_POS != hrms ]] || hint="$hint; or run enable-tls.sh, which writes the HRMS's own /iclock part when terminals-forward.sh never ran or last ran back"
    [[ -z "$F_FOUND" ]] || printf '%s\n' "${F_FOUND%$'\n'}" | sed 's/^/      /' >&2
    refuse "$F_FILE cannot be read with certainty: $F_REASON. To go on: $hint."
  else
    agree
  fi
  plog=${F_LOG:-$COPY_LOG}

  # the target's settings: given now, else (the position the file already has) the file's own, else saved, else
  # the default
  local su='' sh='' sd='' eu='' eh='' ed='' ed_set=''
  case "$WANT" in
    copy) su=$S_TESTING_LOCAL sh=$S_TESTING_NAME sd=$S_TESTING_DATABASE
          eu=${TESTING_LOCAL-} eh=${TESTING_NAME-} ed=${TESTING_DATABASE-} ed_set=${TESTING_DATABASE+x} ;;
    switch|sis) su=${S_SIS_LOCAL:-$SIS_LOCAL_DEFAULT} sh=$S_SIS_NAME sd=$S_SIS_DATABASE
          eu=${SIS_LOCAL-} eh=${SIS_NAME-} ed=${SIS_DATABASE-} ed_set=${SIS_DATABASE+x} ;;
  esac
  [[ $WANT != "$F_POS" || $WANT == hrms ]] || { su=$F_URL sh=$F_HOST sd=$F_DB; }
  url=${eu:-$su} host=${eh:-$sh}
  if [[ -n "$ed_set" ]]; then db=$ed; else db=$sd; fi
  if [[ $WANT == copy && ( -z "$host" || -z "$url" ) ]]; then
    refuse "copy sends the copy to SIS's testing site: say where, once (it is saved):
     TESTING_NAME=<its name> TESTING_LOCAL=http://127.0.0.1:<its local port> TESTING_DATABASE=<database> bash $SELF copy"
  fi
  if [[ ( $WANT == switch || $WANT == sis ) && -z "$host" ]]; then
    refuse "$WANT needs the name SIS answers to, once (it is saved): SIS_NAME=<SIS's name> bash $SELF $WANT"
  fi
  local wlog=''
  if has_copy "$WANT"; then if [[ $WANT == "$F_POS" ]]; then wlog=$F_LOG; else wlog=$COPY_LOG; fi; fi
  if [[ $WANT != hrms ]]; then
    py render "$WANT" "$url" "$host" "$db" "$wlog" > /dev/null 2> "$TMP/bad" || refuse "$(tail -1 "$TMP/bad" | sed 's/^[^:]*Bad: //')."
  fi
  [[ $WANT == hrms ]] || { local old; old=$(old_copy_note); [[ -z "$old" ]] || warn "$old"; }

  [[ $mode == 'from-backup' ]] || log "terminals-forward.sh $1: $(describe "$WANT" "$url" "$host" "$db")"
  local same=0; [[ $WANT == "$F_POS" && "$url|$host|$db" == "$F_URL|$F_HOST|$F_DB" ]] && same=1
  if [[ $mode == change ]]; then
    echo "    now: $F_POS - $(describe "$F_POS" "$F_URL" "$F_HOST" "$F_DB")"
    echo "    in $F_FILE (lines $F_FIRST-$F_LAST)"
    # a run left unfinished that changed nothing: the file is as the state file says and port 80 answers so
    if [[ -n "$S_PENDING" && $AGREE == 1 ]]; then
      known_sis_doors; door_signatures "${KNOWN_DOORS[@]}"
      probe "$plog" "$SIG_HRMS" "$SIG_SIS" "$F_POS" 2
      if probe_consistent "$F_POS"; then
        warn "a run of terminals-forward.sh $S_PENDING (at $S_PENDING_AT) did not finish, but the file is as the state file says and port 80 answers so ($(probe_words "$plog")): its mark is cleared"
        write_state "$S_POS" "$F_URL" "$F_HOST" "$F_DB" "$S_PREVIOUS" "$S_SET_AT"
        S_PENDING=''
      fi
    fi
    local unsettled=''
    [[ -z "$S_PENDING" ]] || unsettled="a run of terminals-forward.sh $S_PENDING began at $S_PENDING_AT and did not finish: nginx may not serve what the file says"
    [[ $AGREE == 1 ]] || unsettled="${unsettled:+$unsettled; }$DISAGREE"
    if [[ -n "$unsettled" ]]; then
      warn "$unsettled."
      if [[ $same == 1 ]]; then
        mode=settle
        echo "    the file is loaded as it is, with every check, before its position is recorded"
      elif [[ $WANT != hrms ]]; then
        if [[ $F_POS == copy && ( $S_POS == switch || $S_POS == sis ) ]]; then
          refuse "Settle that first: run \"bash $SELF back\" (the HRMS alone, with every check)."
        fi
        refuse "Settle that first: run \"bash $SELF $F_POS\" (it loads the file as it is, with every check, before it records anything), or back."
      fi
    elif [[ $same == 1 ]]; then
      # the position it already has: nothing changes, once port 80 answers that way
      known_sis_doors; door_signatures "${KNOWN_DOORS[@]}"
      probe "$plog" "$SIG_HRMS" "$SIG_SIS" "$F_POS" 2
      if probe_consistent "$WANT"; then
        log "already $WANT: nothing changed (no copy, no reload); port 80: $(probe_words "$plog")"
        exit 0
      fi
      echo "    port 80 now, an invented terminal: $(probe_words "$plog")"
      if probe_differs "$WANT"; then
        write_state "$S_POS" "$F_URL" "$F_HOST" "$F_DB" "$S_PREVIOUS" "${S_SET_AT:-$(now_utc)}" "$WANT"
        warn "the file and the state file say $WANT, but nginx does not answer so ($P_DIFF: the file was not loaded, or nginx was changed by hand). Nothing changed in nginx; the state file now says pending=$WANT: run \"bash $SELF $WANT\" again to load the file as it is, with every check, or back."
        exit 3
      fi
      if has_copy "$WANT" && [[ $P_COPY =~ ^[0-9]{3}$ && $P_COPY != 403 ]]; then
        warn "the copy does not arrive as it should (nginx's error log: $(copy_error | grep . || echo 'nothing about it'))."
      fi
      warn "already $WANT in the file, but port 80 does not show it with certainty (above): nothing changed. Run bash $SELF status."
      exit 3
    fi
  fi
  if [[ $WANT == sis && $F_POS != switch && $F_POS != sis && $mode != from-backup ]]; then
    refuse "sis stops the HRMS's copy of the punches; it follows switch (SIS answers, the HRMS gets a copy) and the month in parallel. The position now is $F_POS."
  fi
  if [[ $WANT == copy && ( $F_POS == switch || $F_POS == sis || $S_POS == switch || $S_POS == sis ) ]]; then
    local from=$F_POS; [[ $from == switch || $from == sis ]] || from=$S_POS
    refuse "copy after $from would send the terminals back to the HRMS and stop SIS production getting the punches. If that is really meant, run back first (the HRMS alone, with every check), then copy."
  fi

  # ---- checks before any change
  log "checks before any change"
  local tout
  if tout=$(sudo nginx -t 2>&1 9<&-); then echo "    nginx -t: ok"
  else sed 's/^/      /' <<< "$tout" >&2; refuse "nginx -t fails already, before any change (above): that comes first."; fi
  local hrms_code sis_code sis_url='' sis_name=''
  hrms_code=$(door "$CHECK_HRMS_API" "$SERVER_IP" "$TMP/dh")
  if [[ $WANT != hrms ]]; then sis_url=$url sis_name=$host
  elif [[ $F_OK == 1 && $F_POS != hrms && $F_POS != unknown ]]; then sis_url=$F_URL sis_name=$F_HOST
  elif [[ $mode == from-backup && -n "$S_SIS_NAME" && ( $S_POS == switch || $S_POS == sis ) ]]; then sis_url=$S_SIS_LOCAL sis_name=$S_SIS_NAME
  fi
  if [[ $WANT == hrms || $WANT == copy || $WANT == switch ]]; then
    if [[ $hrms_code == 403 ]]; then echo "    the HRMS's terminal door ($CHECK_HRMS_API): 403 for an invented terminal, as it should"
    else refuse "the HRMS's terminal door ($CHECK_HRMS_API) answered $hrms_code to an invented terminal, not 403: the HRMS is not ready to $( [[ $WANT == switch ]] && echo 'get the copy' || echo 'answer the terminals')."; fi
  fi
  if [[ $WANT != hrms ]]; then
    sis_code=$(door "$url" "$host" "$TMP/ds")
    if [[ $sis_code == 403 ]]; then echo "    SIS's terminal door ($host at $url): 403 for an invented terminal, as it should"
    else
      local why; why=$(door_trouble "$sis_code" "$TMP/ds" "$url" "$host")
      refuse "SIS's terminal door ($host at $url) is not ready: $(head -1 <<< "$why").$(sed -n '2p' <<< "$why" | sed 's/^/ /')"
    fi
  elif [[ -n "$sis_url" ]]; then
    door "$sis_url" "$sis_name" "$TMP/ds" > /dev/null
  fi
  run_checks before "$sis_url" "$sis_name"

  # who answers what: the two doors' signatures, to tell which system answered through nginx
  SIG_HRMS=$(signature "$TMP/dh"); SIG_SIS=''; [[ -z "$sis_url" ]] || SIG_SIS=$(signature "$TMP/ds")
  local expect=SIS; [[ $WANT != hrms && $WANT != copy ]] || expect=HRMS

  # ---- the change: first the state file says a run is under way, then the file
  save_state
  PHASE=pending RUNLOG_KEEP=1
  if [[ $S_EXISTS == 1 ]]; then write_state "$S_POS" "$(state_target "$S_POS" | sed -n 1p)" "$(state_target "$S_POS" | sed -n 2p)" "$(state_target "$S_POS" | sed -n 3p)" "$S_PREVIOUS" "$S_SET_AT" "$WANT" "$url" "$host" "$db"
  else write_state hrms '' '' '' none "$(now_utc)" "$WANT" "$url" "$host" "$db"; fi
  if [[ $mode == settle ]]; then
    BACKUP=$(readable_copy "$LIVE"); BACKUP=${BACKUP%% *}
    log "loading $LIVE as it is (if a check fails, the copy put back is ${BACKUP:-none: there is none})"
  else
    BACKUP=$(make_copy "$LIVE")
    log "writing the /iclock part (the previous file is kept as $BACKUP)"
    if [[ $mode == change ]]; then
      read_file write "$WANT" "$url" "$host" "$db" "$wlog" "$TMP/new"
      [[ $F_OK == 1 && -s "$TMP/new" ]] || { PHASE=finished; restore_state; refuse "the new file could not be made: $F_REASON."; }
    fi
    PHASE=written
    write_site "$TMP/new" "$LIVE"
    if tout=$(sudo nginx -t 2>&1 9<&-); then
      echo "    nginx -t: ok"
    else
      sed 's/^/      /' <<< "$tout" >&2
      PHASE=finished
      undo || true
      die "nginx -t refused the new /iclock part (above): the previous file is put back (nginx was not reloaded: it never loaded the refused file). $UNDO_SAID"
    fi
  fi
  RELOAD_STARTED=1
  [[ $mode != settle ]] || PHASE=loaded
  if ! sudo systemctl reload nginx 9<&-; then
    put_back "the reload failed"
  fi
  echo "    nginx reloaded (not restarted)"
  sleep "$SETTLE"

  # ---- checks after the change
  log "checks after the change"
  plog=${wlog:-$COPY_LOG}
  probe "$plog" "$SIG_HRMS" "$SIG_SIS" "$WANT" 5
  if [[ $P_CODE == 403 && $P_WHO == "$expect" ]]; then
    echo "    the terminals' address (port $CHECK_HTTP_PORT, /iclock/cdata, an invented terminal): 403 from $expect, as it should"
  elif [[ $P_CODE == 403 && $P_WHO == alike ]]; then
    echo "    the terminals' address (port $CHECK_HTTP_PORT, /iclock/cdata, an invented terminal): 403 (the HRMS and SIS answer alike here, so which one answered cannot be told)"
  else
    put_back "the terminals' address answered $P_CODE from ${P_WHO/none/nobody we know}, not 403 from $expect"
  fi
  if has_copy "$WANT"; then
    local other; other=$( [[ $WANT == copy ]] && echo "SIS ($host at $url)" || echo "the HRMS ($HRMS_API)")
    if [[ $P_COPY == 403 ]]; then
      echo "    the copy of that request: it reached $other, which answered 403, as its door should (nginx's copy log, $plog)"
    else
      put_back "the copy of that request did not arrive as it should: $(probe_words "$plog" | sed 's/^[^;]*; //') (nginx's error log: $(copy_error | grep . || echo 'nothing about it'))"
    fi
  elif [[ $P_COPY =~ ^[0-9]{3}$ ]]; then
    put_back "nginx still sends a copy of that request (its copy log, $plog), but $WANT sends none"
  fi
  run_checks after "$sis_url" "$sis_name"
  local k failed=''
  for k in "${CHECK_NAMES[@]}"; do
    local b a; b=$(eval "echo \${CHECK_before_$k:-skip}"); a=$(eval "echo \${CHECK_after_$k:-skip}")
    [[ $b == pass && $a != pass ]] && failed+=" $k"
    [[ $b == fail && $a != pass ]] && echo "    ($k was already failing before this change: not counted against it)"
  done
  if [[ $WANT == hrms && -n "$failed" ]]; then
    failed=$(sed 's/ sis_health//' <<< "$failed")   # going back: SIS may well be why
  fi
  [[ -z "$failed" ]] || put_back "a check that passed before fails now:${failed}"

  case "$mode" in change) prev=$F_POS ;; *) prev=${S_POS:-none} ;; esac
  PHASE=finished    # every check passed: from here an interruption leaves at worst pending= (the next run settles it)
  write_state "$WANT" "$url" "$host" "$db" "$prev" "$(now_utc)"
  log "done: $WANT. $(describe "$WANT" "$url" "$host" "$db")."
  if [[ $mode == settle ]]; then
    echo "    $LIVE was loaded as it is (nothing written to it)."
  else
    echo "    What changed in $LIVE (its /iclock part only; the previous file is $BACKUP):"
    diff -u "$BACKUP" "$LIVE" | tail -n +3 | sed 's/^/      /' || true
  fi
  echo "    The state file $STATE says: position=$WANT (before: $prev)."
  [[ $WANT == hrms ]] || echo "    To go back: bash $SELF back"
}

case "$cmd" in
  status) status ;;
  part) part ;;
  reload-ok) reload_ok ;;
  *) change "$cmd" ;;
esac
