#!/usr/bin/env bash
#
# deploy/terminals-forward.sh — where the fingerprint terminals' pushes (/iclock) go: the HRMS, SIS, or one of
# them with a copy to the other. Run ON THE VM, by Reda, with the owner's OK, each time:
#
#   bash ~/src/MokaCo.HRMS/deploy/terminals-forward.sh status    # read only: where /iclock goes now
#   TESTING_NAME=<SIS testing's name> TESTING_LOCAL=http://127.0.0.1:<its port> TESTING_DATABASE=<database> \
#     bash ~/src/MokaCo.HRMS/deploy/terminals-forward.sh copy    # the HRMS answers, SIS's testing site gets a copy
#   SIS_NAME=<SIS's name> \
#     bash ~/src/MokaCo.HRMS/deploy/terminals-forward.sh switch  # SIS answers, the HRMS gets a copy
#   bash ~/src/MokaCo.HRMS/deploy/terminals-forward.sh sis       # SIS alone (only after switch; the HRMS retires)
#   bash ~/src/MokaCo.HRMS/deploy/terminals-forward.sh back      # the HRMS alone, as before any switch
#
# The names and addresses are typed once: each is saved in the state file (below) and used again by later runs.
# SIS's plan: docs/plans/ERP_ATTENDANCE_PLAN.md A8 and 7.6 in the SIS repository. Nothing is changed on a terminal.
#
# WHAT IT CHANGES. Only the /iclock part of the one HRMS site file the terminals use: nginx's default site for port
# 80, which answers the server's bare address (enable-tls.sh writes it: sites-available/mokaco-default), and its
# state file. Not the redirect beside it, not the HRMS's pages or API, not the website's site, not SIS's sites,
# never sshd, the firewall, netplan, the Bitdefender agent, the shared account or Docker. A file it cannot read with
# certainty (an /iclock part it did not write and that is not enable-tls.sh's own) is refused, never guessed.
#
# HOW A CHANGE GOES. Checks first (nginx -t, the terminal door of each system involved, the HRMS's health and
# sign-in page, the website, SIS's health); then the file is copied to <file>.before-terminals-<time>, the part is
# written and nginx -t runs: refused -> the copy is put back and it stops. Accepted -> a reload (never a restart:
# open connections are kept). Then the same checks again, and /iclock/cdata with an invented terminal on port 80
# must be answered 403 by the system that should answer. Any check that passed before and fails now -> the copy is
# put back, a reload, and it says so. A position it already has changes nothing and says so. `sis` is refused
# unless the position is `switch` (the HRMS stops getting the punches only after the month in parallel).
#
# THE COPY. nginx's mirror: every request (with its whole body, the punches) also goes to the other system, whose
# answer is thrown away. The copy gives up after 1 second to connect and 2 seconds to answer, and the connection
# to the terminal is closed after each answer, so a copy that is slow or down never holds up the answer the
# terminal gets, nor its next request. A copy can be lost (the other side was restarting); each system refuses a
# punch it already has, so the top-up of ERP_ATTENDANCE_PLAN.md 7.6 counts nothing twice.
#
# HOW SIS IS REACHED. SIS's Caddy listens on the loopback only (share-ports-with-caddy.sh: 127.0.0.1:8080 http,
# 127.0.0.1:8443 https). Caddy picks SIS's site by its name, so the name is sent as the Host and, over https, as
# the TLS name (a terminal cannot do TLS; nginx does it for it). When Caddy serves the name over https, its http
# port only redirects (a terminal does not follow redirects): the default is therefore https://127.0.0.1:8443.
# A SIS installed "behind nginx" serves plain http on its own port: give SIS_LOCAL=http://127.0.0.1:<port>. The
# checks say which one answers. X-SIS-Database (which database a push goes to: SIS's testing site only) is always
# set or cleared here: Caddy believes it only from a trusted proxy, and nginx is one.
#
# Settings (environment; each saved in the state file once a change succeeds):
#   SIS_NAME, SIS_LOCAL (default https://127.0.0.1:8443), SIS_DATABASE (default none)    for switch and sis
#   TESTING_NAME, TESTING_LOCAL, TESTING_DATABASE                                         for copy (SIS's testing site)
# Checks (production's values by default): HRMS_HOST (hrms.mokanco.com.lb), SITE_HOST (mokanco.com.lb; empty: the
# website is not checked), SERVER_IP (82.146.175.34), CHECK_HTTP_PORT / CHECK_HTTPS_PORT (80 / 443), CHECK_HRMS_API
# (http://127.0.0.1:5078), SETTLE (seconds after a reload, 2). NGINX_DIR (default /etc/nginx) and TERMINALS_PORT
# (default 80) are for the test only (tests/deploy/terminals-forward-test.sh, with stand-ins for sudo, nginx and
# systemctl).
#
# THE STATE FILE: $NGINX_DIR/mokaco-terminals.state (/etc/nginx/mokaco-terminals.state), readable by everyone, one
# "key=value" a line, nothing secret: position= (hrms|copy|switch|sis), answers=, copy_to=, file=, previous=,
# set_at= and the settings above. nginx never reads it (it is outside conf.d and sites-enabled). deploy-api.sh and
# enable-tls.sh read it to keep the position on a later run; SIS's terminals-site.sh can read it the same way:
#   sed -n 's/^position=//p' "${NGINX_DIR:-/etc/nginx}/mokaco-terminals.state"      # none: the HRMS alone
#
# Used by enable-tls.sh and deploy-api.sh (not by hand):
#   terminals-forward.sh part            prints the /iclock part to write: the state file's position, read back from
#                                        the file (no state file, or hrms: the HRMS's own); refuses when they disagree
#   terminals-forward.sh status --brief  one line; exit code 0 when the file is in the state file's position
#
set -euo pipefail
NGINX_DIR=${NGINX_DIR:-/etc/nginx}
STATE=$NGINX_DIR/mokaco-terminals.state
TERMINALS_PORT=${TERMINALS_PORT:-80}
SERVER_IP=${SERVER_IP:-82.146.175.34}
HRMS_API=127.0.0.1:5078                            # the HRMS API, as deploy-api.sh and enable-tls.sh write it
HRMS_HOST=${HRMS_HOST:-hrms.mokanco.com.lb}
SITE_HOST=${SITE_HOST-mokanco.com.lb}
CHECK_HTTP_PORT=${CHECK_HTTP_PORT:-80}
CHECK_HTTPS_PORT=${CHECK_HTTPS_PORT:-443}
CHECK_HRMS_API=${CHECK_HRMS_API:-http://$HRMS_API}
SETTLE=${SETTLE:-2}
PROBE_SN=MOKACO-SWITCH-CHECK                       # an invented terminal: every system refuses it with 403
SIS_LOCAL_DEFAULT=https://127.0.0.1:8443
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
STAMP=$(date +%Y%m%d-%H%M%S)

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }
refuse() { die "$* Nothing was changed."; }

usage() { sed -n '3,12p' "$SELF" | sed 's/^# \{0,1\}//'; }
cmd=${1:-}
case "$cmd" in
  status|copy|switch|sis|back|part) ;;
  -h|--help|help|'') usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac
BRIEF=0
if [[ "$cmd" == status && "${2:-}" == --brief ]]; then BRIEF=1; shift; fi
[[ $# -eq 1 ]] || { usage >&2; exit 2; }

[[ -d "$NGINX_DIR" ]] || die "$NGINX_DIR not found (NGINX_DIR names the nginx folder)."
command -v python3 >/dev/null || die "python3 is not installed (it reads the nginx files)."
[[ "$TERMINALS_PORT" =~ ^[0-9]{1,5}$ && "$CHECK_HTTP_PORT" =~ ^[0-9]{1,5}$ && "$CHECK_HTTPS_PORT" =~ ^[0-9]{1,5}$ ]] \
  || die "TERMINALS_PORT, CHECK_HTTP_PORT and CHECK_HTTPS_PORT must be port numbers."
[[ "$SERVER_IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || die "SERVER_IP must be an IPv4 address."
[[ "$SETTLE" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "SETTLE must be a number of seconds."

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# --------------------------------------------------------------------------------------------------------------
# The nginx files: read (which site and server block answer the bare address on port 80, and its /iclock part),
# the part of each position, and the file with a new part. Brace-, comment- and quote-aware, as nginx reads them.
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
URL = re.compile(r'^(http|https)://(127\.0\.0\.1|localhost|[0-9]{1,3}(?:\.[0-9]{1,3}){3}):([0-9]{1,5})$')
NAME = re.compile(r'^(?=.{1,253}$)[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$')
DB = re.compile(r'^[A-Za-z0-9_-]{1,64}$')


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


def stmts(block, name):
    return [s for s in block['items'] if s['kind'] == 'stmt' and s['words'][:1] == [name]]


def names_iclock(block):
    """A location (at any depth) whose path names iclock."""
    for it in block['items']:
        if it['kind'] == 'block':
            if it['words'][:1] == ['location'] and any('iclock' in w for w in it['words'][1:]):
                return True
            if names_iclock(it):
                return True
    return False


# ---------------------------------------------------------------------------------------- the part of a position
def render(pos, url='', host='', db=''):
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
               J + 'proxy_set_header      Host            %s;' % host,
               J + 'proxy_set_header      X-SIS-Database  %s;' % (db or '""'),
               J + 'proxy_set_header      X-Forwarded-For $remote_addr;']
        if url.startswith('https://'):
            out += [J + 'proxy_ssl_server_name on;', J + 'proxy_ssl_name        %s;' % host]
        return out
    mirror = [J + '# Every request is also sent to the copy below. The connection is closed after each answer,',
              J + '# so a copy that is slow or down never holds up the terminal, not even its next request.',
              J + 'mirror                %s;' % COPY_LOC,
              J + 'mirror_request_body   on;',
              J + 'keepalive_timeout     0;']
    limits = [J + 'proxy_connect_timeout 1s;',
              J + 'proxy_send_timeout    2s;',
              J + 'proxy_read_timeout    2s;']
    where = '%s at %s%s' % (host, url, ', database %s' % db if db else '')
    head = [I + '# mokaco-terminals: %s begin. Written by MokaCo.HRMS deploy/terminals-forward.sh; change it only' % pos,
            I + '# with that script (status, copy, switch, sis, back). The previous file is kept beside this one.']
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


def check_target(url, host, db):
    if not URL.match(url) or not (0 < int(URL.match(url).group(3)) < 65536):
        raise Bad('the address %s is not of the form http(s)://<IPv4 address or localhost>:<port>' % url)
    if not NAME.match(host):
        raise Bad('the name %s is not a host name' % host)
    if db and not DB.match(db):
        raise Bad('the database %s is not a database key (letters, digits, - and _)' % db)


def target_of(pos, items):
    """The SIS address, name and database a part of ours names (copy: its copy; switch and sis: who answers)."""
    main = [b for b in items if b['kind'] == 'block' and b['words'] == ['location', '/iclock']]
    copy = [b for b in items if b['kind'] == 'block' and b['words'] == ['location', '=', COPY_LOC]]
    if len(main) != 1 or len(copy) > 1:
        raise Bad('it does not hold one "location /iclock"')
    block = main[0]
    if pos == 'copy':
        if not copy:
            raise Bad('its copy location is missing')
        block = copy[0]

    def value(*head):
        found = [s['words'][-1] for s in block['items'] if s['kind'] == 'stmt'
                 and s['words'][:len(head)] == list(head) and len(s['words']) == len(head) + 1]
        if len(found) != 1:
            raise Bad('it does not name %s once' % ' '.join(head))
        return found[0]
    url = value('proxy_pass')
    if pos == 'copy':
        if not url.endswith('$request_uri'):
            raise Bad('its copy does not pass the request as it came')
        url = url[:-len('$request_uri')]
    host, db = value('proxy_set_header', 'Host'), value('proxy_set_header', 'X-SIS-Database')
    check_target(url, host, db)
    return url, host, db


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


def find():
    files = sorted(glob.glob(os.path.join(NGX, 'conf.d', '*.conf'))) + sorted(glob.glob(os.path.join(NGX, 'sites-enabled', '*')))
    servers, others, specific, guess = [], [], [], []
    for f in files:
        if not os.path.isfile(f):
            continue
        real = os.path.realpath(f)
        try:
            with open(real, 'rb') as fh:
                lines = fh.read().decode('utf-8', 'surrogateescape').split('\n')
        except OSError as e:
            raise Bad('%s cannot be read (%s)' % (real, e.strerror))
        try:
            tree = scan(lines)
        except Bad as e:
            raise Bad('%s cannot be read: %s' % (real, e))
        for b in tree['items']:
            if b['kind'] != 'block' or b['words'] != ['server']:
                continue
            on = [l for l in (listen_of(s['words'][1:]) for s in stmts(b, 'listen') if len(s['words']) > 1) if l and l[1] == PORT]
            names = [w for s in stmts(b, 'server_name') for w in s['words'][1:]]
            if names_iclock(b):
                others.append((real, b))
            if not on:
                continue
            if any(l[0] not in ('*', '0.0.0.0') for l in on):
                specific.append(real)
            for n in names:
                if n.startswith('~') or ('*' in n and re.fullmatch(re.escape(n).replace(r'\*', '.*'), IP)):
                    guess.append('%s (server_name %s)' % (real, n))
            servers.append({'file': f, 'real': real, 'lines': lines, 'block': b, 'names': names,
                            'default': any(l[2] for l in on)})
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


def part_of(server):
    """(position, first line, last line, url, host, db) of the terminals' /iclock part, or Bad."""
    lines, block = server['lines'], server['block']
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
        if any(names_iclock({'items': [it]}) for it in rest):
            raise Bad('it names /iclock also outside the part terminals-forward.sh wrote')
        try:
            url, host, db = target_of(pos, inside)
            same = canon(scan(render(pos, url, host, db))['items']) == canon(inside)
        except Bad as e:
            raise Bad('the part terminals-forward.sh wrote was changed by hand since (%s)' % e)
        if not same:
            raise Bad('the part terminals-forward.sh wrote (%s) was changed by hand since' % pos)
        return pos, b, e, url, host, db
    locs = [it for it in block['items'] if it['kind'] == 'block' and names_iclock({'items': [it]})]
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
    return 'hrms', loc['first'], loc['last'], '', '', ''


def kv(k, v):
    print('%s=%s' % (k, str(v).replace('\n', ' ')))


def main():
    mode = sys.argv[1]
    if mode == 'render':
        pos, url, host, db = sys.argv[2:6]
        if pos != 'hrms':
            check_target(url, host, db)
        print('\n'.join(render(pos, url, host, db)))
        return
    try:
        server, others = find()
    except Bad as e:
        kv('ok', 0); kv('reason', e); return
    for real, b in others:
        kv('other', '%s line %d (server %s)' % (real, b['first'] + 1, ' '.join(
            w for s in stmts(b, 'server_name') for w in s['words'][1:]) or '_'))
    kv('file', server['real'])
    kv('enabled', server['file'])
    kv('block_line', server['block']['first'] + 1)
    site = os.path.basename(server['real'])
    if site not in HRMS_SITES or os.path.dirname(server['real']) not in (os.path.join(NGX, 'sites-available'),
                                                                         os.path.join(NGX, 'sites-enabled')):
        kv('ok', 0); kv('reason', 'that is not an HRMS site file (this step changes only the HRMS\'s own '
                                  'mokaco-default)'); return
    try:
        pos, first, last, url, host, db = part_of(server)
    except Bad as e:
        kv('ok', 0); kv('reason', e)
        blk = server['block']
        for n in range(blk['first'], blk['last'] + 1):
            if 'iclock' in server['lines'][n]:
                kv('found', '%d: %s' % (n + 1, server['lines'][n].rstrip()))
        return
    kv('position', pos); kv('first', first + 1); kv('last', last + 1)
    kv('url', url); kv('host', host); kv('db', db)
    if mode == 'write':
        new = render(sys.argv[2], *sys.argv[3:6])
        out = server['lines'][:first] + new + server['lines'][last + 1:]
        with open(sys.argv[6], 'wb') as fh:
            fh.write('\n'.join(out).encode('utf-8', 'surrogateescape'))
    kv('ok', 1)


main()
PY
)

py() { NGINX_DIR="$NGINX_DIR" TERMINALS_PORT="$TERMINALS_PORT" SERVER_IP="$SERVER_IP" HRMS_API="$HRMS_API" python3 -I -c "$PY" "$@"; }

# read_file [write <pos> <url> <host> <db> <out>]: sets F_OK, F_REASON, F_FILE, F_POS, F_URL, F_HOST, F_DB, F_FIRST,
# F_LAST, F_OTHERS (lines), F_FOUND (lines)
read_file() {
  local out k v
  F_OK=0 F_REASON='' F_FILE='' F_ENABLED='' F_BLOCK='' F_POS='' F_URL='' F_HOST='' F_DB='' F_FIRST='' F_LAST='' F_OTHERS='' F_FOUND=''
  out=$(py "${@:-read}") || die "reading the nginx files failed (above)."
  while IFS= read -r line; do
    k=${line%%=*} v=${line#*=}
    case "$k" in
      ok) F_OK=$v ;;            reason) F_REASON=$v ;;     file) F_FILE=$v ;;      enabled) F_ENABLED=$v ;;
      block_line) F_BLOCK=$v ;; position) F_POS=$v ;;      first) F_FIRST=$v ;;    last) F_LAST=$v ;;
      url) F_URL=$v ;;          host) F_HOST=$v ;;         db) F_DB=$v ;;
      other) F_OTHERS+="$v"$'\n' ;;                        found) F_FOUND+="$v"$'\n' ;;
    esac
  done <<< "$out"
}

# --------------------------------------------------------------------------------------------- the state file
S_EXISTS=0
read_state() {
  local line k v
  S_EXISTS=0 S_POS='' S_PREVIOUS='' S_SET_AT=''
  S_SIS_LOCAL='' S_SIS_NAME='' S_SIS_DATABASE='' S_TESTING_LOCAL='' S_TESTING_NAME='' S_TESTING_DATABASE=''
  [[ -e "$STATE" ]] || return 0
  [[ -f "$STATE" && -r "$STATE" ]] || die "$STATE cannot be read."
  S_EXISTS=1
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    [[ "$line" =~ ^([a-z_]+)=(.*)$ ]] || die "$STATE: the line \"$line\" is not understood. Nothing was changed."
    k=${BASH_REMATCH[1]} v=${BASH_REMATCH[2]}
    case "$k" in
      position) [[ "$v" =~ ^(hrms|copy|switch|sis)$ ]] || die "$STATE: position=$v is not a position. Nothing was changed."; S_POS=$v ;;
      previous) S_PREVIOUS=$v ;;   set_at) S_SET_AT=$v ;;   file) ;;
      sis_local) S_SIS_LOCAL=$v ;;  sis_name) S_SIS_NAME=$v ;;  sis_database) S_SIS_DATABASE=$v ;;
      testing_local) S_TESTING_LOCAL=$v ;;  testing_name) S_TESTING_NAME=$v ;;  testing_database) S_TESTING_DATABASE=$v ;;
      answers|answers_local|answers_name|copy_to|copy_local|copy_name|copy_database) ;;   # for readers (SIS)
      *) die "$STATE: the key \"$k\" is not understood. Nothing was changed." ;;
    esac
  done < "$STATE"
  [[ -n "$S_POS" ]] || die "$STATE has no position= line. Nothing was changed."
}

# the target a position names in the state file: "url host db" (empty for hrms)
state_target() {
  case "$1" in
    copy) printf '%s\n%s\n%s\n' "$S_TESTING_LOCAL" "$S_TESTING_NAME" "$S_TESTING_DATABASE" ;;
    switch|sis) printf '%s\n%s\n%s\n' "$S_SIS_LOCAL" "$S_SIS_NAME" "$S_SIS_DATABASE" ;;
    *) printf '\n\n\n' ;;
  esac
}

# does the file agree with the state file? sets AGREE=1/0 and DISAGREE (a sentence)
agree() {
  AGREE=1 DISAGREE=''
  if [[ $S_EXISTS == 0 ]]; then
    [[ "$F_POS" == hrms ]] || { AGREE=0; DISAGREE="the site file is in position $F_POS, but there is no state file ($STATE): it was removed, or the file was written by hand"; }
    return 0
  fi
  if [[ "$S_POS" != "$F_POS" ]]; then
    AGREE=0; DISAGREE="the site file is in position $F_POS, but the last position set (the state file, $S_SET_AT) is $S_POS: something changed the file since"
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

write_state() {   # write_state <pos> <url> <host> <db> <previous>
  local pos=$1 url=$2 host=$3 db=$4 prev=$5 answers copy_to tmp
  case "$pos" in
    hrms)   answers="HRMS http://$HRMS_API";   copy_to=nobody ;;
    copy)   answers="HRMS http://$HRMS_API";   copy_to="SIS $url $host${db:+ $db}" ;;
    switch) answers="SIS $url $host${db:+ $db}"; copy_to="HRMS http://$HRMS_API" ;;
    sis)    answers="SIS $url $host${db:+ $db}"; copy_to=nobody ;;
  esac
  # what is not this position's own target is kept as it was saved
  case "$pos" in
    copy) S_TESTING_LOCAL=$url S_TESTING_NAME=$host S_TESTING_DATABASE=$db ;;
    switch|sis) S_SIS_LOCAL=$url S_SIS_NAME=$host S_SIS_DATABASE=$db ;;
  esac
  tmp=$TMP/state
  {
    echo "# Where the fingerprint terminals' pushes (/iclock) go. Written by MokaCo.HRMS deploy/terminals-forward.sh;"
    echo "# change it only with that script. Read by deploy-api.sh, enable-tls.sh and SIS's deploy/terminals-site.sh."
    echo "position=$pos"
    echo "answers=$answers"
    echo "copy_to=$copy_to"
    echo "file=$F_FILE"
    echo "previous=$prev"
    echo "set_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "sis_local=$S_SIS_LOCAL"
    echo "sis_name=$S_SIS_NAME"
    echo "sis_database=$S_SIS_DATABASE"
    echo "testing_local=$S_TESTING_LOCAL"
    echo "testing_name=$S_TESTING_NAME"
    echo "testing_database=$S_TESTING_DATABASE"
  } > "$tmp"
  # shellcheck disable=SC2024   # $tmp is ours to read; only the write needs root
  sudo tee "$STATE" >/dev/null < "$tmp"
  sudo chmod 644 "$STATE"
}

# shellcheck disable=SC2012   # our own file names: no spaces, no newlines
newest_copy() { ls -1t "$1".before-terminals-* 2>/dev/null | head -1 || true; }

# ------------------------------------------------------------------------------------------------- status
status() {
  read_file; read_state
  if [[ $BRIEF == 1 ]]; then
    [[ $F_OK == 1 ]] || { echo "NOT READ: ${F_FILE:+$F_FILE: }$F_REASON"; exit 3; }
    agree
    if [[ $AGREE == 1 ]]; then echo "$F_POS - $(describe "$F_POS" "$F_URL" "$F_HOST" "$F_DB") ($F_FILE)"; exit 0; fi
    echo "DIFFERS: $DISAGREE ($F_FILE)"; exit 3
  fi
  log "Where the terminals' pushes (/iclock) go (nginx in $NGINX_DIR; read only, nothing is changed)"
  echo "    the terminals' address: port $TERMINALS_PORT of $SERVER_IP (nginx's default site for that port)"
  if [[ -n "$F_FILE" ]]; then
    echo "    their site file: $F_FILE (enabled as $F_ENABLED), server block at line $F_BLOCK"
  fi
  local rc=0
  if [[ $F_OK == 1 ]]; then
    echo "    their /iclock part: lines $F_FIRST-$F_LAST"
    echo "    position: $F_POS - $(describe "$F_POS" "$F_URL" "$F_HOST" "$F_DB")"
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
  if [[ $F_OK == 1 ]]; then
    agree
    [[ $AGREE == 1 ]] || { echo "    !!! DIFFERS: $DISAGREE"; rc=3; }
  fi
  if [[ -n "$F_OTHERS" ]]; then
    echo "    also naming /iclock, not the terminals' address (left alone):"
    sed 's/^/      /' <<< "${F_OTHERS%$'\n'}"
  fi
  [[ -z "$F_FILE" ]] || echo "    the copy kept before the last change: $(newest_copy "$F_FILE" | grep . || echo none)"
  exit $rc
}

# ------------------------------------------------------------------------------- part (for enable-tls.sh)
part() {
  read_state
  read_file
  if [[ $S_EXISTS == 0 || "$S_POS" == hrms ]]; then
    # the HRMS's own part, as enable-tls.sh always wrote it, unless the file holds a part of ours that no state file
    # (or one that says hrms) explains: writing over it would move the terminals without a word
    if [[ $F_OK == 1 && "$F_POS" != hrms ]]; then
      agree
      die "$DISAGREE. Writing the file again would move the terminals without a word: settle it first (terminals-forward.sh status, then $F_POS to record the file's position as it is, or back)."
    fi
    if [[ $S_EXISTS == 1 && $F_OK != 1 && -n "$F_FILE" && "$(basename "$F_FILE")" == mokaco-default ]]; then
      warn "the state file says the HRMS answers the terminals alone; the /iclock part now in $F_FILE (not read: $F_REASON) is replaced by the HRMS's own"
    fi
    py render hrms '' '' ''
    return 0
  fi
  [[ $F_OK == 1 ]] || die "the terminals were set to $S_POS by terminals-forward.sh ($STATE), but their site file cannot be read with certainty (${F_FILE:+$F_FILE: }$F_REASON). Writing it again could send them elsewhere without a word: settle it first (terminals-forward.sh status)."
  agree
  [[ $AGREE == 1 ]] || die "$DISAGREE. Writing the file again could send the terminals elsewhere without a word: settle it first (terminals-forward.sh status)."
  py render "$F_POS" "$F_URL" "$F_HOST" "$F_DB"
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
  code=$(curl -s -k --http1.1 --noproxy '*' -m 5 -D "$out.h" -o "$out.b" -w '%{http_code}' \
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

# --------------------------------------------------------------------------------------------- a change
change() {
  local want=$1 url='' host='' db='' prev
  [[ $want == back ]] && want=hrms
  exec 9<"$NGINX_DIR"
  flock -n 9 || refuse "another run of terminals-forward.sh is going on."
  read_file; read_state
  [[ -n "$F_FILE" ]] || refuse "the terminals' site cannot be found: $F_REASON."
  if [[ $F_OK != 1 ]]; then
    local hint newest
    newest=$(newest_copy "$F_FILE" | grep . || echo 'there is none')
    hint="put the newest copy back by hand ($newest)"
    [[ $S_EXISTS == 1 && $S_POS != hrms ]] || hint="$hint, or run enable-tls.sh, which writes the HRMS's own /iclock part when terminals-forward.sh never ran or last ran back"
    [[ -z "$F_FOUND" ]] || printf '%s\n' "${F_FOUND%$'\n'}" | sed 's/^/      /' >&2
    refuse "$F_FILE cannot be read with certainty: $F_REASON. To go on: $hint."
  fi
  agree

  # the target's settings: given now, else (the position the file already has) the file's own, else saved, else
  # the default
  local su='' sh='' sd='' eu='' eh='' ed='' ed_set=''
  case "$want" in
    copy) su=$S_TESTING_LOCAL sh=$S_TESTING_NAME sd=$S_TESTING_DATABASE
          eu=${TESTING_LOCAL-} eh=${TESTING_NAME-} ed=${TESTING_DATABASE-} ed_set=${TESTING_DATABASE+x} ;;
    switch|sis) su=${S_SIS_LOCAL:-$SIS_LOCAL_DEFAULT} sh=$S_SIS_NAME sd=$S_SIS_DATABASE
          eu=${SIS_LOCAL-} eh=${SIS_NAME-} ed=${SIS_DATABASE-} ed_set=${SIS_DATABASE+x} ;;
  esac
  [[ $want != "$F_POS" || $want == hrms ]] || { su=$F_URL sh=$F_HOST sd=$F_DB; }
  url=${eu:-$su} host=${eh:-$sh}
  if [[ -n "$ed_set" ]]; then db=$ed; else db=$sd; fi
  if [[ $want == copy && ( -z "$host" || -z "$url" ) ]]; then
    refuse "copy sends the copy to SIS's testing site: say where, once (it is saved):
     TESTING_NAME=<its name> TESTING_LOCAL=http://127.0.0.1:<its local port> TESTING_DATABASE=<database> bash $SELF copy"
  fi
  if [[ ( $want == switch || $want == sis ) && -z "$host" ]]; then
    refuse "$want needs the name SIS answers to, once (it is saved): SIS_NAME=<SIS's name> bash $SELF $want"
  fi
  if [[ $want != hrms ]]; then
    py render "$want" "$url" "$host" "$db" > /dev/null 2> "$TMP/bad" || refuse "$(tail -1 "$TMP/bad" | sed 's/^[^:]*Bad: //')."
  fi

  log "terminals-forward.sh $1: $(describe "$want" "$url" "$host" "$db")"
  echo "    now: $F_POS - $(describe "$F_POS" "$F_URL" "$F_HOST" "$F_DB")"
  echo "    in $F_FILE (lines $F_FIRST-$F_LAST)"
  if [[ $AGREE == 0 ]]; then
    warn "$DISAGREE."
    if [[ $want != hrms && $want != "$F_POS" ]] || [[ $want == "$F_POS" && "$url|$host|$db" != "$F_URL|$F_HOST|$F_DB" ]]; then
      refuse "Settle that first: run \"bash $SELF $F_POS\" to record the file's position as it is (it changes nothing in nginx), or back."
    fi
  fi
  if [[ $want == "$F_POS" && "$url|$host|$db" == "$F_URL|$F_HOST|$F_DB" ]]; then
    if [[ $AGREE == 1 ]]; then
      log "already $want: nothing changed (no copy, no reload)"
      exit 0
    fi
    write_state "$want" "$url" "$host" "$db" "${S_POS:-unknown}"
    log "already $want in nginx: nothing changed there; the state file ($STATE) now says $want too"
    exit 0
  fi
  if [[ $want == sis && $F_POS != switch && $F_POS != sis ]]; then
    refuse "sis stops the HRMS's copy of the punches; it follows switch (SIS answers, the HRMS gets a copy) and the month in parallel. The position now is $F_POS."
  fi

  # ---- checks before any change
  log "checks before any change"
  local tout
  if tout=$(sudo nginx -t 2>&1); then echo "    nginx -t: ok"
  else sed 's/^/      /' <<< "$tout" >&2; refuse "nginx -t fails already, before any change (above): that comes first."; fi
  local hrms_code sis_code sis_url='' sis_name=''
  hrms_code=$(door "$CHECK_HRMS_API" "$SERVER_IP" "$TMP/dh")
  if [[ $want != hrms ]]; then sis_url=$url sis_name=$host; elif [[ $F_POS != hrms ]]; then sis_url=$F_URL sis_name=$F_HOST; fi
  if [[ $want == hrms || $want == copy || $want == switch ]]; then
    if [[ $hrms_code == 403 ]]; then echo "    the HRMS's terminal door ($CHECK_HRMS_API): 403 for an invented terminal, as it should"
    else refuse "the HRMS's terminal door ($CHECK_HRMS_API) answered $hrms_code to an invented terminal, not 403: the HRMS is not ready to $( [[ $want == switch ]] && echo 'get the copy' || echo 'answer the terminals')."; fi
  fi
  if [[ $want != hrms ]]; then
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
  local sig_hrms sig_sis="" expect=SIS
  sig_hrms=$(signature "$TMP/dh"); [[ -z "$sis_url" ]] || sig_sis=$(signature "$TMP/ds")
  [[ $want != hrms && $want != copy ]] || expect=HRMS

  # ---- the change
  BACKUP="$F_FILE.before-terminals-$STAMP"
  log "writing the /iclock part (the previous file is kept as $BACKUP)"
  read_file write "$want" "$url" "$host" "$db" "$TMP/new"
  [[ $F_OK == 1 && -s "$TMP/new" ]] || refuse "the new file could not be made: $F_REASON."
  sudo cp -p "$F_FILE" "$BACKUP"
  # shellcheck disable=SC2024   # $TMP/new is ours to read; only the write needs root
  sudo tee "$F_FILE" >/dev/null < "$TMP/new"
  if tout=$(sudo nginx -t 2>&1); then
    echo "    nginx -t: ok"
  else
    sed 's/^/      /' <<< "$tout" >&2
    sudo cp -p "$BACKUP" "$F_FILE"
    sudo nginx -t >/dev/null 2>&1 && echo "    the previous file is back; nginx -t accepts it (nginx was not reloaded: it never loaded the refused file)" >&2
    die "nginx -t refused the new /iclock part (above): the previous file is back. Nothing changed for the terminals ($F_POS)."
  fi
  if ! sudo systemctl reload nginx; then
    put_back "the reload failed"
  fi
  echo "    nginx reloaded (not restarted)"
  sleep "$SETTLE"

  # ---- checks after the change
  log "checks after the change"
  local code who tries=0
  while :; do
    code=$(fetch "http://127.0.0.1:$CHECK_HTTP_PORT/iclock/cdata?SN=$PROBE_SN" "$SERVER_IP" "$TMP/dn")
    who=$(who_answered "$(signature "$TMP/dn")" "$sig_hrms" "$sig_sis")
    { [[ $code == 403 ]] && [[ $who == "$expect" || $who == alike ]]; } && break
    tries=$((tries + 1)); [[ $tries -lt 5 ]] || break
    sleep 1
  done
  if [[ $code == 403 && $who == "$expect" ]]; then
    echo "    the terminals' address (port $CHECK_HTTP_PORT, /iclock/cdata, an invented terminal): 403 from $expect, as it should"
  elif [[ $code == 403 && $who == alike ]]; then
    echo "    the terminals' address (port $CHECK_HTTP_PORT, /iclock/cdata, an invented terminal): 403 (the HRMS and SIS answer alike here, so which one answered cannot be told)"
  else
    put_back "the terminals' address answered $code from ${who/none/nobody we know}, not 403 from $expect"
  fi
  run_checks after "$sis_url" "$sis_name"
  local k failed=''
  for k in "${CHECK_NAMES[@]}"; do
    local b a; b=$(eval "echo \${CHECK_before_$k:-skip}"); a=$(eval "echo \${CHECK_after_$k:-skip}")
    [[ $b == pass && $a != pass ]] && failed+=" $k"
    [[ $b == fail && $a != pass ]] && echo "    ($k was already failing before this change: not counted against it)"
  done
  if [[ $want == hrms && -n "$failed" ]]; then
    failed=$(sed 's/ sis_health//' <<< "$failed")   # going back: SIS may well be why
  fi
  [[ -z "$failed" ]] || put_back "a check that passed before fails now:${failed}"

  prev=$F_POS
  write_state "$want" "$url" "$host" "$db" "$prev"
  log "done: $want. $(describe "$want" "$url" "$host" "$db")."
  echo "    What changed in $F_FILE (its /iclock part only; the previous file is $BACKUP):"
  diff -u "$BACKUP" "$F_FILE" | tail -n +3 | sed 's/^/      /' || true
  echo "    The state file $STATE says: position=$want (before: $prev)."
  [[ $want == hrms ]] || echo "    To go back: bash $SELF back"
}

who_answered() {   # <signature through nginx> <hrms> <sis>
  if [[ -n "$3" && "$2" == "$3" && "$1" == "$2" ]]; then echo alike
  elif [[ "$1" == "$2" ]]; then echo HRMS
  elif [[ -n "$3" && "$1" == "$3" ]]; then echo SIS
  else echo none; fi
}

put_back() {
  warn "$1: putting the previous file back"
  sudo cp -p "$BACKUP" "$F_FILE"
  if sudo nginx -t >/dev/null 2>&1 && sudo systemctl reload nginx; then
    sleep "$SETTLE"
    local code; code=$(fetch "http://127.0.0.1:$CHECK_HTTP_PORT/iclock/cdata?SN=$PROBE_SN" "$SERVER_IP" "$TMP/dn")
    warn "the previous file is back and nginx reloaded; the terminals' address answers $code"
  else
    warn "nginx -t or the reload failed with the previous file put back: nginx keeps running on what it last loaded. Show this to Claude."
  fi
  die "$1. The previous file ($F_POS) is back; the state file is unchanged ($STATE)."
}

case "$cmd" in
  status) status ;;
  part) part ;;
  *) change "$cmd" ;;
esac
