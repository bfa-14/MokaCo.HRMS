#!/usr/bin/env bash
#
# Run ON THE VM, from the synced copy (sync-prod.sh and fetch-code.sh update ~/src, never a ~/deploy-site.sh in
# the home folder: an old home copy writes the site without the paths added since, and knows nothing of the switch):
#
#   bash ~/src/MokaCo.HRMS/deploy/deploy-site.sh                 a full run: build, publish, certificate, nginx site
#   bash ~/src/MokaCo.HRMS/deploy/deploy-site.sh --status        where the three booking paths go now (reads only)
#   bash ~/src/MokaCo.HRMS/deploy/deploy-site.sh --switch sis    the switch-only step: the three paths to SIS
#   bash ~/src/MokaCo.HRMS/deploy/deploy-site.sh --switch hrms   ... and back to the HRMS
#
# A FULL RUN builds the public website (mokanco-lb, Astro, static) from ~/src/mokanco-lb and serves it through
# nginx on 80/443 as mokanco.com.lb (www redirects there).
#   - The website reaches the booking API THROUGH ITS OWN ADDRESS: it is built with
#     PUBLIC_BOOKING_API=https://mokanco.com.lb, and nginx passes /api/public/booking/, /hubs/booking and
#     /api/public/feedback (the QR card's "How was your visit?", script 132; one exact path, a 16k body at most)
#     on that site to the HRMS API on this server (or to SIS, after --switch sis). Same chain as development
#     (site -> API -> DB), no api.* DNS needed.
#     To use a separate API host instead (the three paths are then not forwarded, so there is nothing to switch):
#       PUBLIC_BOOKING_API=https://api.mokanco.com.lb bash ~/src/MokaCo.HRMS/deploy/deploy-site.sh
#   - The three paths are written where the state file says they go (SITE_STATE, below; W14 of SIS's
#     docs/plans/ERP_BOOKINGS_V39_1_PLAN.md), so a later full run never points them back to the HRMS by itself.
#     A full run whose site file and state file disagree (something else wrote the file) stops, nothing changed.
#     After the first run HRMS_API_PORT and SIS_DOMAIN, when given, must name what the site already uses (where its
#     paths go, or go back to); another value stops the run before it builds (another copy was meant: SITE_NAME).
#   - SITE_HOST must be the website the site file already serves: a run for another copy of the website without its
#     SITE_NAME (the test copy's first-run line below without its first word) stops before it builds, nothing changed.
#     After its first run a copy's names (SITE_HOST, SITE_WWW) come from its site file when they are not given.
#   - The pay page (/pay/) may load the bank's gateway host PAY_BANK_HOST: one the HRMS's gateway settings accept
#     (GatewayAdminService.IsCardGatewayHost: https://<name>.gateway.mastercard.com or
#     https://<name>-gateway.mastercard.com). Without it a full run keeps the host the site file has (one the HRMS
#     would refuse stops the run: it is never replaced by itself); the first run takes the bank's TEST host. Live
#     cards need the live host (go-live).
#   - public/_headers and public/_redirects are Netlify/Cloudflare files that nginx ignores; their rules are
#     reproduced below in nginx form.
#   - If the website's names already resolve to this server, certbot issues their certificate. If not, the site is
#     installed (self-signed) and waits for DNS.
#   Safe to re-run (each run = rebuild + atomic swap). Every full run tests and reloads nginx, also when the site
#   file comes out exactly as it was, so a run that stopped (or whose reload failed) after writing the file is
#   applied by the next one. The state file is written only once the side it names answers the catalogue.
#
# THE SWITCH (the bookings cutover: SIS's deploy/README.md "The bookings cutover", step 6 of the sitting and step 5 of
# the way back; Reda runs it with the owner's OK). No build, no certificate step. It changes only the target of the
# three locations (/api/public/booking/, = /api/public/feedback, /hubs/booking): each one's proxy_pass and Host, and
# for an https target proxy_ssl_server_name / proxy_ssl_name. Origin, X-Forwarded-For, the WebSocket upgrade and the
# 3600 s read timeout of /hubs/booking and the 16k body limit of the feedback path stay as they are. In order:
#   1. It reads the three locations. A file with some paths on one side and some on the other (HALF SWITCHED) or
#      with a path missing is refused with a sentence, never guessed. Already where it was asked to go: when that
#      side answers the website's catalogue, nothing is changed and it says so. When it does not, nginx has not loaded
#      the file (a run stopped, or its reload failed, after writing it): the same steps as below without writing the
#      file (the name typed, nginx -t, a reload, the checks of 4); if the checks fail, the .before-switch copy is put
#      back when its paths go where nginx sent them before the reload.
#   2. SIS: the paths go where nginx already sends SIS's own name (the enabled site whose server_name is
#      SIS_DOMAIN, its "location /", the https one first; SIS_UPSTREAM names another address), with
#      Host SIS_DOMAIN (and that TLS name over https): SIS's Caddy answers only for its own name.
#      The HRMS: http://127.0.0.1:HRMS_API_PORT with the website's own Host.
#   3. It shows where the paths go now and after, and asks you to type the website's name.
#   4. It copies the file to <file>.before-switch, writes the new one and runs nginx -t. Refused: the copy is put
#      back and nginx is NOT reloaded. Accepted: reload, then the website must answer /learn and its catalogue must
#      be answered by the side asked for (SIS's answers carry X-Served-By: sis). If the reload fails or a check does,
#      the copy is put back, tested and reloaded; a stop while the new file is in place (Ctrl-C, a dropped session,
#      kill) puts it back too. Either way it says in words what nginx serves then, and exits 1 (a stop: 129-143). It
#      prints the lines it changed.
#   5. Only then (the side asked for answers) it writes the state file, and prints SIS's own read-only check, which
#      also prints that file:
#      sudo env BOOKING_SITE_STATE=/etc/mokaco/mokanco-site.booking-target \
#        bash /opt/sis/SIS_Backend/deploy/booking-site.sh check --expect sis      (--expect hrms after the way back)
# --status prints the same reading (each location, the state file, the copy, the pay page's bank host, who answers
# the catalogue) and changes nothing: exit code 0 when the three paths agree with each other and with the state file
# and the catalogue is answered by the side they go to; 3 when not, and when the site file or the state file cannot be
# read as this script writes them (said in a sentence); 1 only for a refused command line or setting.
#
# Every change to the site file: the previous file is kept, nginx -t, the previous file is put back when nginx
# refuses, reload only after a good test, then the site must still answer (else the previous file is put back, and
# a failure says what was put back and what nginx serves; a full run also says its build is published already). One
# run at a time per site (/run/lock/deploy-site-<SITE_NAME>.lock: opened for reading only, made writable by all, so
# a root run and a user's run never stop each other but by the lock itself). Touches only its own nginx site file
# (and its link), its copies beside it, its state file and the website's folder; never another site, never sshd,
# the firewall, netplan, Docker or SIS's files.
#
# SETTINGS (environment). The defaults are the live website's.
#   SITE_HOST       the website's name                          mokanco.com.lb (a copy: as its site file has it)
#   SITE_WWW        its www name, or none                       www.<SITE_HOST> (with a site file: as it has it)
#   SITE_NAME       its nginx site file, in NGINX_DIR/sites-available, linked from sites-enabled    mokanco-site
#   NGINX_DIR       the nginx folder                            /etc/nginx
#   SITE_ROOT       the folder the build is published to        /var/www/<SITE_NAME>
#   SITE_STATE      the state file                              /etc/mokaco/<SITE_NAME>.booking-target
#   SITE_SRC        the website's source                        ~/src/mokanco-lb
#   PAY_BANK_HOST   the bank's gateway host the pay page may load (https://<name>.gateway.mastercard.com, or
#                   https://<name>-gateway.mastercard.com: the hosts the HRMS accepts)
#   HRMS_API_PORT   the HRMS API's local port                   5078 (the HRMS's test API: 5079); the state file keeps it
#   SIS_DOMAIN      SIS's own name                              sis.mokanco.com.lb; the state file keeps it
#   SIS_UPSTREAM    SIS's address, when not the one nginx uses for SIS_DOMAIN (scheme://address:port, no path)
#   SITE_CONFIRM    the website's name, when --switch runs without a terminal
#   For a rehearsal on a throwaway nginx (tests/deploy/deploy-site-test.sh): TLS_DIR, LE_DIR, ACME_DIR, SITE_LOCK,
#   SITE_HTTPS_PORT, SITE_HTTP_PORT.
#
# THE TEST COPY OF THE WEBSITE (SIS's docs/plans/ERP_BOOKINGS_PLAN.md 7.6): the same build on its own name, with its
# own site file, folder, certificate and state file. SITE_HOST and HRMS_API_PORT are needed on its first run, and
# SIS_DOMAIN on its first switch; after that the site file and the state file remember them. SITE_NAME comes first:
# without it the line is a run of the live website's file, which serves another name, and is refused.
#   SITE_NAME=mokanco-site-test SITE_HOST=test.mokanco.com.lb SITE_WWW=none HRMS_API_PORT=5079 \
#     bash ~/src/MokaCo.HRMS/deploy/deploy-site.sh
#   SITE_NAME=mokanco-site-test bash ~/src/MokaCo.HRMS/deploy/deploy-site.sh                (its later full runs)
#   SITE_NAME=mokanco-site-test SIS_DOMAIN=test.sis.mokanco.com.lb bash ~/src/MokaCo.HRMS/deploy/deploy-site.sh --switch sis
#   SITE_NAME=mokanco-site-test bash ~/src/MokaCo.HRMS/deploy/deploy-site.sh --switch hrms
#
set -euo pipefail

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit "${DIE_RC:-1}"; }   # --status: 3 (DIE_RC)

USAGE="usage: bash $0 [--status | --switch sis | --switch hrms]"
MODE=full SIDE=
case "${1:-}" in
  '') ;;
  --status) [[ $# -eq 1 ]] || die "$USAGE
Nothing was changed."; MODE=status ;;
  --switch) [[ $# -eq 2 && ( "$2" == sis || "$2" == hrms ) ]] || die "--switch takes sis or hrms. $USAGE
Nothing was changed."; MODE=switch SIDE=$2 ;;
  -h|--help) sed -n '2,/^set -euo pipefail$/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
  *) die "$USAGE
Nothing was changed." ;;
esac

# --- settings ---------------------------------------------------------------------------------------------------------
LIVE_SITE=mokanco-site
NGINX_DIR=${NGINX_DIR:-/etc/nginx}
SITE_NAME=${SITE_NAME:-$LIVE_SITE}
[[ "$SITE_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && "$SITE_NAME" != *.before-switch && "$SITE_NAME" != *.before-deploy && "$SITE_NAME" != *.new ]] \
  || die "SITE_NAME must be a plain file name (letters, digits, . _ -): \"$SITE_NAME\". Nothing was changed."
NGX=$NGINX_DIR/sites-available/$SITE_NAME
NGX_LINK=$NGINX_DIR/sites-enabled/$SITE_NAME
ROOT=${SITE_ROOT:-/var/www/$SITE_NAME}
STATE=${SITE_STATE:-/etc/mokaco/$SITE_NAME.booking-target}
SRC=${SITE_SRC:-$HOME/src/mokanco-lb}
TLSDIR=${TLS_DIR:-/etc/mokaco/tls}
LE_LIVE=${LE_DIR:-/etc/letsencrypt/live}
ACME=${ACME_DIR:-/var/www/letsencrypt}
LOCK=${SITE_LOCK:-/run/lock/deploy-site-$SITE_NAME.lock}
HTTPS_PORT=${SITE_HTTPS_PORT:-443}
HTTP_PORT=${SITE_HTTP_PORT:-80}
CLIENT_IP_CONF=$NGINX_DIR/conf.d/mokaco-client-ip.conf
IP=82.146.175.34
DEFAULT_HOST=mokanco.com.lb
DEFAULT_HRMS_PORT=5078
DEFAULT_SIS_DOMAIN=sis.mokanco.com.lb
DEFAULT_PAY_HOST=https://test-bobsal.gateway.mastercard.com   # the bank's TEST host (see public/_headers); live: PAY_BANK_HOST
EMAIL=${CERTBOT_EMAIL:-}
SELF="bash ~/src/MokaCo.HRMS/deploy/deploy-site.sh"
[[ "$SITE_NAME" == "$LIVE_SITE" ]] || SELF="SITE_NAME=$SITE_NAME $SELF"
# shellcheck disable=SC2016   # nginx's own variable, written and compared literally
OWN_HOST='$host'
NAME_RE='^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$'
for p in "$HTTPS_PORT" "$HTTP_PORT" "${HRMS_API_PORT:-1}"; do
  [[ "$p" =~ ^[0-9]{1,5}$ && "$p" -ge 1 && "$p" -le 65535 ]] || die "A port must be a number from 1 to 65535: \"$p\". Nothing was changed."
done
[[ -z "${SIS_DOMAIN:-}" || "${SIS_DOMAIN}" =~ $NAME_RE ]] || die "SIS_DOMAIN must be SIS's own name in lower case, such as $DEFAULT_SIS_DOMAIN: \"$SIS_DOMAIN\". Nothing was changed."
UPSTREAM_RE='^https?://[A-Za-z0-9._-]+(:[0-9]{1,5})?$'
[[ -z "${SIS_UPSTREAM:-}" || "${SIS_UPSTREAM%/}" =~ $UPSTREAM_RE ]] || die "SIS_UPSTREAM must be a scheme, an address and a port, without a path, such as https://127.0.0.1:8443: \"$SIS_UPSTREAM\". Nothing was changed."
# the bank's gateway host: the hosts the HRMS's own gateway settings accept (GatewayAdminService.IsCardGatewayHost:
# gateway.mastercard.com, <name>.gateway.mastercard.com or <name>-gateway.mastercard.com such as ap-gateway, https, the
# default port, nothing after the host), written as the HRMS saves it (lower case, no slash at the end, no :443)
PAY_RE='^https://(([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)*([a-z0-9]([a-z0-9-]*[a-z0-9])?\.|[a-z0-9][a-z0-9-]*-))?gateway\.mastercard\.com$'
pay_host() { local h=${1,,}; while [[ "$h" == */ ]]; do h=${h%/}; done; printf '%s' "${h%:443}"; }
if [[ -n "${PAY_BANK_HOST:-}" ]]; then
  [[ "$(pay_host "$PAY_BANK_HOST")" =~ $PAY_RE ]] || die "PAY_BANK_HOST must be the bank's gateway host alone, as the HRMS's gateway settings accept it: https://<name>.gateway.mastercard.com or https://<name>-gateway.mastercard.com (no path, no other port): \"$PAY_BANK_HOST\". Nothing was changed."
  PAY_BANK_HOST=$(pay_host "$PAY_BANK_HOST")
fi

WORK=$(mktemp -d)
trap 'rm -rf -- "$WORK"' EXIT
# the site file may be root's only; reading never needs more than cat
rd() { if [[ -r "$1" ]]; then cat -- "$1"; else sudo cat -- "$1"; fi; }
# The lock file is opened for reading only (flock needs no more), so a file another user's run made (a root run's
# 0644, say) never stops a run by itself; it is made only when absent, writable by all (in the sticky /run/lock, root's
# create-open of a user's file is refused, fs.protected_regular).
take_lock() {
  [[ -e "$LOCK" ]] || ( set -C; umask 000; : > "$LOCK" ) 2>/dev/null || true
  exec 9<"$LOCK" || die "The lock file $LOCK could not be opened. Nothing was changed."
  flock -n 9 || die "Another deploy-site.sh run for the site $SITE_NAME is running. Nothing was changed."
}
resolves_here() { [[ "$(getent hosts "$1" | awk '{print $1}' | head -1)" == "$IP" ]]; }

# --- reading and editing nginx files (python3, as enable-tls.sh: comments, quotes and braces read as nginx reads them)
NGX_PY=$(cat <<'PY'
import os, re, sys

class Bad(Exception):
    pass

def scan(lines):
    """Top-level blocks; each: words, first/open/last line, items (statements and child blocks) in order."""
    top, stack = [], []
    words, word, quote, first = [], '', None, None
    for n, line in enumerate(lines):
        i, space = 0, True
        while i < len(line):
            c = line[i]
            if quote:
                if c == '\\':
                    word += line[i:i + 2]; i += 2; continue
                if c == quote:
                    quote = None
                else:
                    word += c
            elif c in ' \t\r':
                if word:
                    words.append(word); word = ''
                space = True; i += 1; continue
            elif c == '#' and space:
                break
            elif c in '"\'' and not word:
                quote = c
                first = n if first is None else first
            elif c in '{};':
                if word:
                    words.append(word); word = ''
                if c == '{':
                    stack.append({'words': words, 'first': n if first is None else first, 'open': n, 'items': []})
                elif c == '}':
                    if not stack:
                        raise Bad('a "}" too many on line %d' % (n + 1))
                    block = stack.pop()
                    block['last'] = n
                    (stack[-1]['items'] if stack else top).append(('block', block))
                elif stack:
                    stack[-1]['items'].append(('stmt', {'words': words, 'first': n if first is None else first, 'end': n}))
                words, first = [], None
                space = True; i += 1; continue
            else:
                word += c
                first = n if first is None else first
            space = False
            i += 1
        if quote:
            word += '\n'
        elif word:
            words.append(word); word = ''
    if stack:
        raise Bad('the braces do not balance')
    return [b for kind, b in top if kind == 'block']

def children(block):
    return [b for kind, b in block['items'] if kind == 'block']

def every(blocks):
    for b in blocks:
        yield b
        yield from every(children(b))

def stmts(block, name):
    return [s for kind, s in block['items'] if kind == 'stmt' and s['words'][:1] == [name]]

def headers(block, name):
    return [s for s in stmts(block, 'proxy_set_header') if len(s['words']) >= 3 and s['words'][1].lower() == name]

KINDS = [('booking', ['location', '/api/public/booking/']),
         ('feedback', ['location', '=', '/api/public/feedback']),
         ('hub', ['location', '/hubs/booking'])]

def stdin_lines():
    return sys.stdin.buffer.read().decode('utf-8', 'surrogateescape').split('\n')

def the_paths(lines):
    found = {k: [] for k, _ in KINDS}
    for b in every(scan(lines)):
        for k, w in KINDS:
            if b['words'] == w:
                found[k].append(b)
    return found

def tls_of(loc):
    on = [s for s in stmts(loc, 'proxy_ssl_server_name') if s['words'][1:] == ['on']]
    names = stmts(loc, 'proxy_ssl_name')
    if not stmts(loc, 'proxy_ssl_server_name') and not names:
        return '-'
    if len(on) == 1 and len(names) == 1 and len(names[0]['words']) == 2:
        return names[0]['words'][1]
    return '?'

def one(values):
    return '|'.join(values) if values else '-'

def configuration_files(text):
    """nginx -T: the files nginx read, in the order it read them."""
    parts = re.split(r'^# configuration file (.+):$', text, flags=re.M)
    for j in range(1, len(parts) - 1, 2):
        try:
            yield parts[j], scan(parts[j + 1].split('\n'))
        except Bad:
            continue

def servers_naming(text, wanted):
    for fname, blocks in configuration_files(text):
        for b in every(blocks):
            if b['words'] != ['server']:
                continue
            names = [w.lower() for s in stmts(b, 'server_name') for w in s['words'][1:]]
            if wanted & set(names):
                yield fname, b

def pad(name, width):
    return name + ' ' * max(1, width - len(name))

def main(cmd, args):
    if cmd == 'paths':
        # per path: kind, locations, proxy_pass count and value, Host count and value, TLS name, Origin
        found = the_paths(stdin_lines())
        for k, w in KINDS:
            locs = found[k]
            if len(locs) != 1:
                print('\t'.join([k, str(len(locs)), '0', '-', '0', '-', '-', '-']))
                continue
            loc = locs[0]
            ps = [' '.join(s['words'][1:]) for s in stmts(loc, 'proxy_pass')]
            hs = [' '.join(s['words'][2:]) for s in headers(loc, 'host')]
            os_ = [' '.join(s['words'][2:]) for s in headers(loc, 'origin')]
            print('\t'.join([k, '1', str(len(ps)), one(ps), str(len(hs)), one(hs), tls_of(loc), one(os_)]))
    elif cmd == 'retarget':
        new_pass, new_host, new_tls = args
        lines = stdin_lines()
        found = the_paths(lines)
        drop, replace, after = set(), {}, {}
        for k, w in KINDS:
            where = ' '.join(w)
            if len(found[k]) != 1:
                raise Bad('%s: %d such locations (one is needed)' % (where, len(found[k])))
            loc = found[k][0]
            ps, hs = stmts(loc, 'proxy_pass'), headers(loc, 'host')
            if len(ps) != 1 or len(hs) != 1:
                raise Bad('%s: %d proxy_pass and %d Host lines (one each is needed)' % (where, len(ps), len(hs)))
            tls = stmts(loc, 'proxy_ssl_server_name') + stmts(loc, 'proxy_ssl_name')
            for s in ps + hs + tls:
                if s['first'] != s['end']:
                    raise Bad('%s: line %d: a statement over several lines' % (where, s['first'] + 1))
            p = ps[0]['first']
            m = re.fullmatch(r'([ \t]*proxy_pass[ \t]+)[^;\s]+;([ \t]*(#.*)?)', lines[p])
            if not m:
                raise Bad('%s: line %d is not one proxy_pass alone on its line' % (where, p + 1))
            replace[p] = m.group(1) + new_pass + ';' + m.group(2)
            h = hs[0]['first']
            mh = re.fullmatch(r'([ \t]*proxy_set_header[ \t]+host[ \t]+)[^;\s]+;([ \t]*(#.*)?)', lines[h], re.I)
            if not mh or h == p:
                raise Bad('%s: line %d is not one Host header alone on its line' % (where, h + 1))
            replace[h] = mh.group(1) + new_host + ';' + mh.group(2)
            for s in tls:
                n = s['first']
                if n in (p, h) or not re.fullmatch(r'[ \t]*proxy_ssl_(server_)?name[ \t]+[^;\s]+;[ \t]*(#.*)?', lines[n]):
                    raise Bad('%s: line %d is not one proxy_ssl line alone on its line' % (where, n + 1))
                drop.add(n)
            if new_tls != '-':
                indent = re.match(r'[ \t]*', lines[p]).group(0)
                width = len(m.group(1)) - len(indent)
                after[p] = [indent + pad('proxy_ssl_server_name', width) + 'on;',
                            indent + pad('proxy_ssl_name', width) + new_tls + ';']
        out = []
        for i, line in enumerate(lines):
            if i in drop:
                continue
            out.append(replace.get(i, line))
            out.extend(after.get(i, []))
        sys.stdout.buffer.write('\n'.join(out).encode('utf-8', 'surrogateescape'))
    elif cmd == 'sis':
        # where nginx sends SIS's own name: the "location /" of each server naming it, in nginx's own order
        domain = args[0].lower()
        text = sys.stdin.buffer.read().decode('utf-8', 'surrogateescape')
        found = []
        for fname, server in servers_naming(text, {domain}):
            ssl = any('ssl' in s['words'][1:] for s in stmts(server, 'listen'))
            for loc in children(server):
                if loc['words'] == ['location', '/']:
                    for s in stmts(loc, 'proxy_pass'):
                        found.append((ssl, ' '.join(s['words'][1:]), fname))
        best = [f for f in found if f[0]] or found
        if best:
            print('use\t%s\t%s\t%s' % (best[0][1], best[0][2], 'https' if best[0][0] else 'http'))
            for ssl, target, fname in best[1:]:
                if target != best[0][1]:
                    print('also\t%s\t%s' % (target, fname))
    elif cmd == 'names':
        # the other files nginx reads that name the website's host (a second site for the same name)
        skip, wanted = os.path.realpath(args[0]), {a.lower() for a in args[1:] if a}
        text = sys.stdin.buffer.read().decode('utf-8', 'surrogateescape')
        seen = []
        for fname, server in servers_naming(text, wanted):
            if os.path.realpath(fname) != skip and fname not in seen:
                seen.append(fname)
                print(fname)
    elif cmd == 'sitehost':
        # the website a site file serves: the first name of its server with a root, then its one other name (www), "-"
        # when there is none, "?" when there are several
        servers = [b for b in every(scan(stdin_lines())) if b['words'] == ['server']]
        main = [b for b in servers if stmts(b, 'root')]
        names = [w.lower() for s in stmts(main[0], 'server_name') for w in s['words'][1:]] if main else []
        if names:
            others = []
            for b in servers:
                for w in [w.lower() for s in stmts(b, 'server_name') for w in s['words'][1:]]:
                    if w != names[0] and w not in others:
                        others.append(w)
            print('%s\t%s' % (names[0], others[0] if len(others) == 1 else ('-' if not others else '?')))
    elif cmd == 'payhost':
        for b in every(scan(stdin_lines())):
            if b['words'] == ['location', '=', '/pay/']:
                for s in stmts(b, 'add_header'):
                    if len(s['words']) >= 3 and s['words'][1].lower() == 'content-security-policy':
                        m = re.search(r'frame-src\s+(https://[A-Za-z0-9.-]+)', s['words'][2])
                        if m:
                            print(m.group(1))
                            return
    else:
        raise Bad('unknown command ' + cmd)

try:
    main(sys.argv[1], sys.argv[2:])
except Bad as e:
    sys.stderr.write(str(e) + '\n')
    sys.exit(3)
PY
)
ngxpy() { python3 -I -c "$NGX_PY" "$@"; }

# --- the three booking locations of a site file ------------------------------------------------------------------------
KINDS=(booking feedback hub)
where_of() { case "$1" in booking) echo "location /api/public/booking/" ;; feedback) echo "location = /api/public/feedback" ;; hub) echo "location /hubs/booking" ;; esac; }
tls_for() { if [[ "$1" == https://* && "$2" != "$OWN_HOST" ]]; then printf '%s' "$2"; else printf -- '-'; fi; }
# where one target goes, in words: the HRMS (a local http port with the website's own Host), SIS (another Host), else
side_of() {
  if [[ "$2" == "$OWN_HOST" && "$1" =~ ^http://(127\.0\.0\.1|localhost):[0-9]+$ ]]; then echo hrms
  elif [[ "$2" != "$OWN_HOST" && "$2" != - ]]; then echo sis
  else echo other; fi
}
describe() {   # pass host
  case "$(side_of "$1" "$2")" in
    hrms) echo "the HRMS ($1)" ;;
    sis) echo "SIS ($1 as $2)" ;;
    *) echo "another address ($1, Host $2)" ;;
  esac
}
# read_paths <file>: R_PASS / R_HOST / R_TLS / R_ORIGIN per path, and R_SIDE: one (all present and the same), half,
# missing (those present agree: R_T_*), none, or unreadable (R_BAD says why).
declare -A R_PASS R_HOST R_TLS
read_paths() {
  local out kind n np pass nh host tls origin keys=""
  out=$(rd "$1" | ngxpy paths 2>&1) || die "$1 cannot be read as nginx reads it: $out. Nothing was changed."
  R_MISSING="" R_BAD="" R_ORIGINS=""
  while IFS=$'\t' read -r kind n np pass nh host tls origin; do
    if [[ "$n" == 0 ]]; then R_MISSING+=" $(where_of "$kind" | sed 's/^location //')"; continue; fi
    [[ "$n" == 1 ]] || { R_BAD+=" $(where_of "$kind") is there $n times;"; continue; }
    [[ "$np" == 1 && "$nh" == 1 ]] || { R_BAD+=" $(where_of "$kind") has $np proxy_pass and $nh Host lines;"; continue; }
    [[ "$tls" != "?" ]] || { R_BAD+=" $(where_of "$kind") has one of proxy_ssl_server_name / proxy_ssl_name without the other;"; continue; }
    R_PASS[$kind]=$pass R_HOST[$kind]=$host R_TLS[$kind]=$tls
    [[ " $keys " == *" $pass|$host|$tls "* ]] || keys+=" $pass|$host|$tls"
    [[ " $R_ORIGINS " == *" $origin "* ]] || R_ORIGINS+=" $origin"
  done <<< "$out"
  keys=${keys# }
  if [[ -n "$R_BAD" ]]; then R_SIDE=unreadable
  elif [[ -z "$keys" ]]; then R_SIDE=none
  elif [[ "$keys" == *" "* ]]; then R_SIDE=half
  else
    IFS='|' read -r R_T_PASS R_T_HOST R_T_TLS <<< "$keys"
    if [[ -n "$R_MISSING" ]]; then R_SIDE=missing; else R_SIDE=one; fi
  fi
}
print_paths() {
  local kind
  for kind in "${KINDS[@]}"; do
    if [[ -n "${R_PASS[$kind]:-}" ]]; then
      printf '    %-32s -> %s, Host %s%s\n' "$(where_of "$kind")" "${R_PASS[$kind]}" "${R_HOST[$kind]}" \
        "$([[ "${R_TLS[$kind]}" == - ]] || echo ", TLS name ${R_TLS[$kind]}")   ($(describe "${R_PASS[$kind]}" "${R_HOST[$kind]}" | sed 's/ (.*//'))"
    fi
  done
  [[ -z "$R_MISSING" ]] || echo "    A PATH IS MISSING:$R_MISSING"
}
half_sentence() {
  echo "HALF SWITCHED: the three booking paths of $NGX do not go to one place (above). This script never guesses which
one is right: put the file back by hand from $NGX.before-switch (when that copy is the one you want), or tell the
owner and Reda. Nothing was changed."
}
# the website's own name, from the Origin its three locations send (they set Origin https://<name>)
host_from_file() {
  local origins=${R_ORIGINS# }
  [[ "$origins" != *" "* && "$origins" =~ ^https://([a-z0-9.-]+)$ ]] \
    || die "The booking locations of $NGX do not send one Origin https://<the website> ($origins): not as this script writes them. Nothing was changed."
  local name=${BASH_REMATCH[1]}
  [[ -z "${SITE_HOST:-}" || "$SITE_HOST" == "$name" ]] \
    || die "SITE_HOST=$SITE_HOST, but the site file $NGX is the website $name. Nothing was changed."
  HOST=$name
}

# --- the state file: where the three paths go (W14). booking-site.sh shows its first five lines. --------------------
read_state() {
  S_TARGET="" S_PASS="" S_HOST="" S_TLS="" S_SINCE="" S_HRMS_PASS="" S_SIS_HOST="" S_SITE=""
  [[ -e "$STATE" ]] || return 0
  local text; text=$(rd "$STATE") || die "The state file $STATE cannot be read. Nothing was changed."
  val() { sed -n "s/^$1=//p" <<< "$text" | head -n 1; }
  S_TARGET=$(val target) S_PASS=$(val proxy_pass) S_HOST=$(val host) S_SINCE=$(val written)
  S_HRMS_PASS=$(val hrms_proxy_pass) S_SIS_HOST=$(val sis_host)
  S_SITE=$(val site | sed -nE 's#^https://([a-z0-9.-]+)( .*)?$#\1#p')
  [[ "$S_TARGET" =~ ^(hrms|sis)$ && "$S_PASS" =~ $UPSTREAM_RE && ( "$S_HOST" == "$OWN_HOST" || "$S_HOST" =~ $NAME_RE ) ]] \
    && [[ -z "$S_HRMS_PASS" || "$S_HRMS_PASS" =~ ^http://127\.0\.0\.1:[0-9]{1,5}$ ]] && [[ -z "$S_SIS_HOST" || "$S_SIS_HOST" =~ $NAME_RE ]] \
    || die "The state file $STATE is not as this script writes it (target=, proxy_pass=, host=): look at it, and put it
right or remove it (then the site file decides). Nothing was changed."
  # target= must say where proxy_pass= and host= go (a hand-edited target= would pass for the other side)
  [[ "$(side_of "$S_PASS" "$S_HOST")" == "$S_TARGET" ]] \
    || die "The state file $STATE says target=$S_TARGET, but its proxy_pass= and host= go to $(describe "$S_PASS" "$S_HOST"): it
contradicts itself, so it is not as this script writes it. Look at it, and put it right or remove it (then the site file
decides). Nothing was changed."
  S_TLS=$(tls_for "$S_PASS" "$S_HOST")
}
write_state() {   # side pass host how
  local tmp=$WORK/state
  local hrms_pass=${S_HRMS_PASS:-} sis_host=${S_SIS_HOST:-}
  [[ "$1" == hrms ]] && hrms_pass=$2
  [[ "$1" == sis ]] && sis_host=$3
  {
    printf 'target=%s\n' "$1"
    printf 'proxy_pass=%s\n' "$2"
    printf 'host=%s\n' "$3"
    printf 'site=https://%s (nginx site file %s)\n' "$HOST" "$NGX"
    printf 'written=%s by deploy-site.sh %s\n' "$(date -u '+%Y-%m-%d %H:%M UTC')" "$4"
    printf 'hrms_proxy_pass=%s\n' "$hrms_pass"
    printf 'sis_host=%s\n' "$sis_host"
    echo "# Written by MokaCo.HRMS deploy/deploy-site.sh: where the website's three booking paths go (/api/public/booking/,"
    echo "# /api/public/feedback, /hubs/booking). A full run writes them there; only deploy-site.sh --switch changes this file."
  } > "$tmp"
  sudo mkdir -p "$(dirname "$STATE")"
  sudo cp "$tmp" "$STATE.new"
  sudo chmod 644 "$STATE.new"
  sudo mv -f "$STATE.new" "$STATE"
  S_TARGET=$1 S_PASS=$2 S_HOST=$3 S_HRMS_PASS=$hrms_pass S_SIS_HOST=$sis_host
}

# --- local checks through nginx (never through a proxy of this machine) -------------------------------------------------
site_url() { if [[ "$HTTPS_PORT" == 443 ]]; then echo "https://$1"; else echo "https://$1:$HTTPS_PORT"; fi; }
lc() { curl -sk --noproxy '*' -m 5 --resolve "$HOST:$HTTPS_PORT:127.0.0.1" ${WWW:+--resolve "$WWW:$HTTPS_PORT:127.0.0.1"} "$@"; }
learn_answers() { [[ "$(lc -o /dev/null -w '%{http_code}' "$(site_url "$HOST")/learn" 2>/dev/null || true)" == 301 ]]; }
wait_learn() { local _; for _ in $(seq 1 20); do learn_answers && return 0; sleep 0.5; done; return 1; }
# who answers the website's catalogue: "sis <code>" (X-Served-By: sis), "none <code>" (no answer, or nginx's own
# 502/504: the target does not answer), else "hrms <code>"
who_answers() {
  local h code
  h=$(lc -o /dev/null -D - -H 'Accept: application/json' "$(site_url "$HOST")/api/public/booking/catalog" 2>/dev/null | tr -d '\r' || true)
  code=$(sed -nE 's#^HTTP/[0-9.]+ ([0-9]{3}).*#\1#p' <<< "$h" | tail -n 1)
  if grep -qiE '^x-served-by:[[:space:]]*sis[[:space:]]*$' <<< "$h"; then echo "sis ${code:-000}"
  elif [[ -z "$code" || "$code" == 502 || "$code" == 504 ]]; then echo "none ${code:-000}"
  else echo "hrms $code"; fi
}
answer_words() {   # "<who> <code>"
  case "${1%% *}" in
    sis) echo "answered by SIS (X-Served-By: sis, HTTP ${1#* })" ;;
    hrms) echo "answered by the HRMS (HTTP ${1#* }, no X-Served-By: sis)" ;;
    *) echo "NOT ANSWERED (HTTP ${1#* }: the target does not answer)" ;;
  esac
}
wait_answer() {   # side: up to 10 s for that side to answer the catalogue (a reload takes a moment)
  local _
  for _ in $(seq 1 20); do
    ANSWER=$(who_answers)
    [[ "${ANSWER%% *}" == "$1" ]] && return 0
    sleep 0.5
  done
  return 1
}
side_name() { case "$1" in sis) echo SIS ;; hrms) echo "the HRMS" ;; *) echo "$1" ;; esac; }
other_side() { if [[ "$1" == sis ]]; then echo hrms; else echo sis; fi; }
# file_side <file>: "<side> <proxy_pass> <Host>" when the file's three paths all go to one place, else nothing
file_side() {
  ( read_paths "$1" && [[ "$R_SIDE" == one ]] && echo "$(side_of "$R_T_PASS" "$R_T_HOST") $R_T_PASS $R_T_HOST" ) 2>/dev/null || true
}

# --- writing the site file: keep the previous one, nginx -t, put it back when refused, reload, the site must answer ---
# Until the new file has passed every check, IN_FLIGHT names the copy to put back: a stop then (Ctrl-C, a dropped
# session, kill) puts it back too, so a stopped run never leaves on disk a file nginx has not taken (the next reload of
# anything, certbot's renewal say, would apply it unchecked). A run killed outright is caught by the next one: a switch
# to where the file already goes, and every full run, ask who answers and reload.
IN_FLIGHT="" IN_FLIGHT_HAD=0 PB_SAID="" NOW_WORDS="" AFTER_WORDS="" ANSWER="" WHY="" WHY_KIND="" RELOADED=0
nginx_ok() { sudo nginx -t >/dev/null 2>&1; }
# reload_check side [or-none]: systemctl reload nginx, then /learn must answer 301 and, with a side, the catalogue be
# answered by that side ("or-none": a catalogue nobody answers only warns). WHY says what failed (empty: all went well),
# WHY_KIND which check (reload, learn, side); RELOADED=1 once the reload command went through.
reload_check() {
  WHY="" WHY_KIND="" RELOADED=0
  if ! sudo systemctl reload nginx; then WHY="systemctl reload nginx failed (above)" WHY_KIND=reload; return 0; fi
  RELOADED=1
  # reload is asynchronous; wait for something only THIS site does: the /learn redirect
  if ! wait_learn; then WHY="after the reload https://$HOST/learn does not answer 301" WHY_KIND=learn; return 0; fi
  [[ -n "${1:-}" ]] || return 0
  wait_answer "$1" && return 0
  if [[ "${2:-}" == or-none && "${ANSWER%% *}" == none ]]; then
    warn "the website's catalogue is $(answer_words "$ANSWER"): $(side_name "$1") does not answer it now"
    return 0
  fi
  WHY="after the reload the website's catalogue was $(answer_words "$ANSWER"), not by $(side_name "$1")" WHY_KIND=side
}
# put_back copy what-nginx-serves: the previous file back, tested and reloaded. 0 when all of it went well; PB_SAID says
# what happened, in words (the truth, also when nginx refuses the file put back).
put_back() {
  if ! { sudo cp -p "$1" "$NGX.new" && sudo mv -f "$NGX.new" "$NGX"; }; then
    PB_SAID="THE PREVIOUS FILE COULD NOT BE PUT BACK (above): $NGX is still the new file and nginx serves $2. The copy is
$1. Do not restart nginx; show this to Reda."
    return 1
  fi
  if ! sudo nginx -t; then
    PB_SAID="THE PREVIOUS FILE ($1) IS BACK BUT NGINX REFUSES IT NOW (above): nginx was not reloaded again and keeps
serving $2. Do not restart nginx; show this to Reda."
    return 1
  fi
  if ! sudo systemctl reload nginx; then
    PB_SAID="The previous file is back ($1 is the same) and nginx accepts it, but systemctl reload nginx failed again
(above): nginx keeps serving $2. Look at nginx now (sudo systemctl status nginx); do not restart it without Reda."
    return 1
  fi
  if ! wait_learn; then
    PB_SAID="The previous file is back ($1 is the same) and nginx was reloaded, but https://$HOST/learn does not answer 301
yet: look at nginx now."
    return 1
  fi
  PB_SAID="The previous file is back ($1 is the same), nginx accepted it and was reloaded."
}
remove_new() {   # what-nginx-serves: a first install's new file and link removed again, tested and reloaded (as put_back)
  if ! sudo rm -f "$NGX_LINK" "$NGX"; then PB_SAID="THE NEW FILE COULD NOT BE REMOVED (above): look at $NGX now."; return 1; fi
  if sudo nginx -t && sudo systemctl reload nginx; then PB_SAID="The new site file was removed again and nginx reloaded without it."; return 0; fi
  PB_SAID="The new site file was removed again, but nginx -t or its reload failed (above): nginx serves $1. Look at nginx now."
  return 1
}
# what a run leaves besides the site file, said after a failed step
left_words() {
  if [[ "$MODE" == switch ]]; then echo "The state file $STATE was not changed."
  elif [[ -n "${PUBLISHED:-}" ]]; then echo "The new build IS published in $ROOT (nginx serves its pages from there without a reload)."
  else echo "Nothing else was changed."; fi
}
# put_site new-file copy-suffix [side [or-none]]: writes NGX from new-file, keeping the previous one as NGX<suffix>;
# nginx -t, reload, /learn and (with a side) the catalogue. Returns only when all of it went well; anything that fails
# once the new file is in place puts the previous file back and stops with a sentence that says what nginx serves now.
put_site() {
  local new=$1 copy=$NGX$2 had=0 restored=0 serves first
  if sudo test -f "$NGX"; then had=1; sudo cp -p "$NGX" "$copy"; fi
  IN_FLIGHT=$copy IN_FLIGHT_HAD=$had
  sudo cp "$new" "$NGX.new"
  sudo chmod 644 "$NGX.new"
  sudo mv -f "$NGX.new" "$NGX"
  sudo ln -sf "$NGX" "$NGX_LINK"
  if ! sudo nginx -t; then
    if [[ $had == 1 ]]; then
      sudo cp -p "$copy" "$NGX.new"; sudo mv -f "$NGX.new" "$NGX"; IN_FLIGHT=""
      die "nginx refused the new site file (above). The previous file is back ($copy is the same) and nginx was not
reloaded. $(left_words)"
    fi
    sudo rm -f "$NGX_LINK" "$NGX"; IN_FLIGHT=""
    die "nginx refused the new site file (above). It was removed again and nginx was not reloaded. $(left_words)"
  fi
  reload_check "${3:-}" "${4:-}"
  if [[ $had == 0 && "$WHY_KIND" == learn ]]; then
    warn "https://$HOST/learn does not answer 301 yet (a first install: the checks below say more)"
    WHY=""
  fi
  if [[ -z "$WHY" ]]; then IN_FLIGHT=""; return 0; fi
  warn "$WHY: putting the previous file back"
  if [[ $RELOADED == 1 ]]; then serves="the new file (the reload above went through)"
  else serves="the configuration it had before this run (the reload above failed)"; fi
  if [[ $had == 1 ]]; then put_back "$copy" "$serves" && restored=1; else remove_new "$serves" && restored=1; fi
  IN_FLIGHT=""
  first=$WHY
  [[ "$MODE" != switch || "$WHY_KIND" != side ]] || first="$AFTER_WORDS did not answer the website's catalogue"
  if [[ "$MODE" == switch && $restored == 1 ]]; then
    wait_answer "$(side_of "$R_T_PASS" "$R_T_HOST")" || true   # the reload takes a moment
    die "$first, so the previous file is back: the three paths go to $NOW_WORDS as before (the catalogue:
$(answer_words "$ANSWER")). $(left_words)"
  fi
  die "$first. $PB_SAID $(left_words)"
}
on_signal() {   # name exit-code: a stop while a new site file is in place and not yet checked puts the previous file back
  trap '' HUP INT TERM
  set +e
  if [[ -n "$IN_FLIGHT" ]]; then
    warn "stopped ($1) while the new site file was in place and not yet checked: putting the previous file back"
    if [[ "$IN_FLIGHT_HAD" == 1 ]]; then put_back "$IN_FLIGHT" "what it loaded last"; else remove_new "what it loaded last"; fi
    warn "$PB_SAID"
  fi
  exit "$2"
}
trap 'on_signal HUP 129' HUP
trap 'on_signal INT 130' INT
trap 'on_signal TERM 143' TERM
changed_lines() {   # old new: the lines that differ, as diff shows them
  diff -U0 "$1" "$2" | sed -n '/^[-+][^-+]/p' | sed 's/^/      /' || true
}

# --- the targets ------------------------------------------------------------------------------------------------------
hrms_target() {
  local port=${HRMS_API_PORT:-}
  if [[ -n "$port" ]]; then T_PASS=http://127.0.0.1:$port
  elif [[ -n "${S_HRMS_PASS:-}" ]]; then T_PASS=$S_HRMS_PASS
  elif [[ "$SITE_NAME" == "$LIVE_SITE" ]]; then T_PASS=http://127.0.0.1:$DEFAULT_HRMS_PORT
  else die "$SITE_NAME is not the live website's site file and its state file does not say which HRMS API its paths go
to: give it, HRMS_API_PORT=5079 for the HRMS's test API. Nothing was changed."; fi
  T_HOST=$OWN_HOST T_TLS=-
}
sis_target() {
  local domain=${SIS_DOMAIN:-${S_SIS_HOST:-}} dump out kind target file proto
  if [[ -z "$domain" ]]; then
    [[ "$SITE_NAME" == "$LIVE_SITE" ]] || die "$SITE_NAME is not the live website's site file: say which SIS it goes to, SIS_DOMAIN=<SIS's name> (the
testing site: test.sis.mokanco.com.lb). Nothing was changed."
    domain=$DEFAULT_SIS_DOMAIN
  fi
  [[ "$domain" != "$HOST" && "$domain" != "${WWW:-}" ]] || die "SIS_DOMAIN=$domain is the website's own name. Nothing was changed."
  if [[ -n "${SIS_UPSTREAM:-}" ]]; then
    T_PASS=${SIS_UPSTREAM%/} T_FROM="SIS_UPSTREAM"
  else
    dump=$(sudo nginx -T 2>/dev/null) || die "nginx -T could not read nginx's configuration. Nothing was changed."
    out=$(ngxpy sis "$domain" <<< "$dump") || die "nginx's configuration could not be read for $domain. Nothing was changed."
    T_PASS=""
    while IFS=$'\t' read -r kind target file proto; do
      case "$kind" in
        use) T_PASS=${target%/} T_FROM="what nginx sends $domain to (its $proto site, $file)" ;;
        also) warn "nginx also names $domain in $file (to $target); nginx uses the first one it reads, $T_FROM" ;;
      esac
    done <<< "$out"
    [[ -n "$T_PASS" ]] || die "No enabled nginx site serves $domain with a \"location /\" that forwards it, so SIS's own address is not
known here. Check SIS_DOMAIN (SIS's own name, from SIS's deploy/.env), or give the address: SIS_UPSTREAM=https://127.0.0.1:8443
(share-ports-with-caddy.sh) or http://127.0.0.1:8088 (SIS's install.sh --behind-nginx). Nothing was changed."
    [[ "$T_PASS" =~ $UPSTREAM_RE ]] || die "nginx sends $domain to \"$T_PASS\" ($T_FROM): not a plain scheme://address:port, so it is not copied.
Give the address: SIS_UPSTREAM=<scheme://address:port>. Nothing was changed."
  fi
  T_HOST=$domain
  T_TLS=$(tls_for "$T_PASS" "$domain")
}

# ======================================================================================================== --status ===
status_mode() {
  HOST="" WWW="" DIE_RC=3   # a site file or state file it cannot read as this script writes them: said, exit code 3
  [[ -e "$NGX" ]] || { echo "There is no site file $NGX (SITE_NAME=$SITE_NAME): the website was never deployed here. Nothing was changed."; exit 3; }
  read_paths "$NGX"
  [[ "$R_SIDE" == unreadable || "$R_SIDE" == none ]] || host_from_file
  read_state
  local rc=0 enabled="NOT ENABLED (no link $NGX_LINK)"
  [[ "$(readlink -f "$NGX_LINK" 2>/dev/null || true)" != "$(readlink -f "$NGX")" ]] || enabled="enabled"
  log "the website ${HOST:+https://$HOST}: nginx site file $NGX ($enabled)"
  print_paths
  case "$R_SIDE" in
    one) echo "    => all three go to $(describe "$R_T_PASS" "$R_T_HOST")." ;;
    missing) echo "    => those there go to $(describe "$R_T_PASS" "$R_T_HOST"), but a path is missing (a full run writes it)."; rc=3 ;;
    half) echo "    => HALF SWITCHED: the paths go to different places."; rc=3 ;;
    none) echo "    => this site forwards none of the three booking paths (built for a separate API host?)." ;;
    unreadable) echo "    => NOT AS THIS SCRIPT WRITES THEM:$R_BAD"; rc=3 ;;
  esac
  if [[ -z "$S_TARGET" ]]; then
    echo "    state file $STATE: not there (a full run or a switch writes it)"
  else
    echo "    state file $STATE: target=$S_TARGET, $S_PASS, Host $S_HOST (written $S_SINCE)"
    if [[ "$R_SIDE" == one || "$R_SIDE" == missing ]]; then
      if [[ "$S_PASS|$S_HOST|$S_TLS" == "$R_T_PASS|$R_T_HOST|$R_T_TLS" ]]; then echo "      it agrees with the site file"
      else echo "      IT DISAGREES WITH THE SITE FILE: something else wrote the file (a full run stops until --switch decides)"; rc=3; fi
    fi
  fi
  if [[ -f "$NGX.before-switch" ]]; then
    echo "    the copy kept by the last switch: $NGX.before-switch ($(date -r "$NGX.before-switch" '+%Y-%m-%d %H:%M'))"
  fi
  local pay; pay=$(rd "$NGX" | ngxpy payhost 2>/dev/null || true)
  echo "    the pay page (/pay/) may load the bank's host ${pay:-(none found)}$([[ -z "$pay" || "$(pay_host "$pay")" =~ $PAY_RE ]] || echo " (NOT a bank gateway host the HRMS accepts: a full run stops until PAY_BANK_HOST names one)")"
  if [[ -n "$HOST" ]]; then
    local answer side=""
    answer=$(who_answers)
    echo "    the website's catalogue: $(answer_words "$answer")"
    [[ "$R_SIDE" != one && "$R_SIDE" != missing ]] || side=$(side_of "$R_T_PASS" "$R_T_HOST")
    if [[ ( "$side" == hrms || "$side" == sis ) && "${answer%% *}" != "$side" ]]; then
      local loud; loud=$(side_name "$side" | tr '[:lower:]' '[:upper:]')
      if [[ "${answer%% *}" == none ]]; then
        echo "      NOT BY $loud, where the file sends it: $(side_name "$side") does not answer now, or nginx has not loaded the"
        echo "      file (a run that stopped before its reload). To load it: $SELF --switch $side (nginx -t, a reload, the checks)"
      else
        echo "      NOT BY $loud, where the file sends it: nginx has not loaded the file (a run that stopped, or whose"
        echo "      reload failed, after writing it). To load it: $SELF --switch $side (nginx -t, a reload, the checks);"
        echo "      to go back instead: --switch $(other_side "$side")"
      fi
      rc=3
    fi
  fi
  echo "Nothing was changed."
  exit "$rc"
}

# ======================================================================================================== --switch ===
switch_mode() {
  [[ -e "$NGX" ]] || die "There is no site file $NGX (SITE_NAME=$SITE_NAME): deploy the website first ($SELF). Nothing was changed."
  [[ "$(readlink -f "$NGX_LINK" 2>/dev/null || true)" == "$(readlink -f "$NGX")" ]] \
    || die "$NGX_LINK is not the enabled link to $NGX, so changing that file would change nothing nginx serves (or another
file). Look at $NGINX_DIR/sites-enabled first. Nothing was changed."
  take_lock
  read_paths "$NGX"
  case "$R_SIDE" in
    unreadable) die "The booking locations of $NGX are not as this script writes them:$R_BAD Look at the file. Nothing was changed." ;;
    none) die "$NGX forwards none of the three booking paths (the website was built for a separate API host): there is nothing to switch. Nothing was changed." ;;
    half) print_paths; die "$(half_sentence)" ;;
    missing) print_paths; die "A PATH IS MISSING in $NGX:$R_MISSING. Run a full deploy first ($SELF): it writes every path where the
others go. Then switch. Nothing was changed." ;;
  esac
  host_from_file
  WWW=""
  read_state
  # before anything else reads nginx (SIS's address comes from nginx -T): nginx must accept what it has now
  nginx_ok || { sudo nginx -t || true; die "nginx already refuses its configuration (above), before any change by this script: fix that first. Nothing was changed."; }
  if [[ "$SIDE" == hrms ]]; then hrms_target; else sis_target; fi
  NOW_WORDS=$(describe "$R_T_PASS" "$R_T_HOST") AFTER_WORDS=$(describe "$T_PASS" "$T_HOST")

  if [[ "$R_T_PASS|$R_T_HOST|$R_T_TLS" == "$T_PASS|$T_HOST|$T_TLS" ]]; then
    # the file already says so; nginx must also serve it (a run stopped or failed between writing it and the reload)
    ANSWER=$(who_answers)
    if [[ "${ANSWER%% *}" != "$SIDE" ]]; then reload_written_file; fi
    log "the three booking paths of https://$HOST already go to $NOW_WORDS: nothing to change"
    print_paths
    echo "    the catalogue is $(answer_words "$ANSWER")."
    if [[ "$S_PASS|$S_HOST|$S_TARGET" != "$T_PASS|$T_HOST|$SIDE" ]]; then
      write_state "$SIDE" "$T_PASS" "$T_HOST" "--switch $SIDE (the paths were already there)"
      echo "    the state file $STATE did not say so: it says target=$SIDE now (the only change)."
    fi
    echo "Nothing was changed in nginx."
    exit 0
  fi

  confirm_switch "now:   its three booking paths go to $NOW_WORDS"
  local before=$WORK/before new=$WORK/new out
  rd "$NGX" > "$before"
  out=$(ngxpy retarget "$T_PASS" "$T_HOST" "$T_TLS" < "$before" 2>&1 > "$new") \
    || die "The booking locations of $NGX are not as this script writes them: $out. Nothing was changed."

  log "switching: the previous file is kept as $NGX.before-switch; nginx -t"
  # reload, /learn and the catalogue answered by the side asked for; anything else puts the copy back and stops
  put_site "$new" .before-switch "$SIDE"
  # the side the paths leave is remembered too (the way back of a test website needs its HRMS address)
  case "$(side_of "$R_T_PASS" "$R_T_HOST")" in
    hrms) S_HRMS_PASS=$R_T_PASS ;;
    sis) S_SIS_HOST=$R_T_HOST ;;
  esac
  write_state "$SIDE" "$T_PASS" "$T_HOST" "--switch $SIDE"

  log "switched: the three booking paths of https://$HOST now go to $AFTER_WORDS"
  read_paths "$NGX"
  print_paths
  echo "    The lines that changed (the copy $NGX.before-switch, then the new file):"
  changed_lines "$before" "$NGX"
  echo "    nginx -t was good and nginx reloaded; https://$HOST/learn answers 301; the catalogue was $(answer_words "$ANSWER")."
  switch_done
}
# confirm_switch now-line: what changes, then the website's name typed (or SITE_CONFIRM); /learn must answer before it
confirm_switch() {
  local site_test=0 sis_test=0 typed=""
  [[ "$HOST" == test.* || "$HOST" == test-* || "$HOST" == *-test.* ]] && site_test=1
  [[ "$T_HOST" == test.* ]] && sis_test=1
  if [[ "$SIDE" == sis && $site_test != "$sis_test" ]]; then
    warn "the website $HOST and SIS's name $T_HOST do not look like the same kind of copy (one says test, the other not)."
    warn "The test website goes to SIS's testing site, the live website to the live SIS. Look twice before you type."
  fi
  echo
  echo "The website https://$HOST (nginx site file $NGX):"
  echo "  $1"
  echo "  after: they go to $AFTER_WORDS$([[ "$T_TLS" == - ]] || echo ", TLS name $T_TLS")"
  [[ "$SIDE" != sis ]] || echo "         (SIS's address: $T_FROM)"
  if [[ -t 0 ]]; then
    read -r -p "Type the website's name ($HOST) to go on: " typed || true
  elif [[ -n "${SITE_CONFIRM:-}" ]]; then
    typed=$SITE_CONFIRM
  else
    die "--switch asks for the website's name in a terminal (without one: SITE_CONFIRM=$HOST). Nothing was changed."
  fi
  [[ "$typed" == "$HOST" ]] || die "Cancelled: \"$typed\" is not $HOST. Nothing was changed."
  learn_answers || die "https://$HOST/learn does not answer 301 now, before any change: look at nginx first. Nothing was changed."
}
# The site file already sends the paths where --switch was asked to send them, but the catalogue is not answered by that
# side (ANSWER): nginx has not loaded the file (a run stopped, or its reload failed, after writing it). The same steps as
# a switch, without writing the file: the name typed, nginx -t, a reload, /learn and the catalogue answered by the side
# asked for, then the state file. If a check fails, the copy the last switch kept is put back when its paths go where
# nginx sent them before (and the state file says so too, or there is none). It ends the run either way.
reload_written_file() {
  local was=${ANSWER%% *} before=$ANSWER copy="" c_side="" c_pass="" c_host="" serves
  print_paths
  warn "the site file already sends the three booking paths to $AFTER_WORDS, but the catalogue is $(answer_words "$ANSWER"):"
  warn "nginx has not loaded the file (an earlier run stopped, or its reload failed, after writing it)."
  confirm_switch "now:   nginx still serves what it had before the file was written (the catalogue is $(answer_words "$ANSWER"))"
  if [[ -f "$NGX.before-switch" ]]; then
    read -r c_side c_pass c_host <<< "$(file_side "$NGX.before-switch")" || true
    if [[ ( "$was" == hrms || "$was" == sis ) && "$c_side" == "$was" && ( -z "$S_TARGET" || "$S_TARGET" == "$was" ) ]]; then
      copy=$NGX.before-switch
    fi
  fi
  if ! sudo nginx -t; then
    die "nginx refuses its configuration now (above): it was not reloaded, and the site file is as it was. $(left_words)"
  fi
  log "nginx -t was good: reloading nginx, so that it serves the site file"
  IN_FLIGHT=$copy IN_FLIGHT_HAD=1
  reload_check "$SIDE"
  if [[ -n "$WHY" ]]; then
    IN_FLIGHT=""
    if [[ -z "$copy" ]]; then
      die "$WHY. nginx serves $([[ $RELOADED == 1 ]] && echo "the site file as it is (its paths to $AFTER_WORDS)" || echo "what it had before (the reload failed)"),
and no copy of what it served before is there to put back. Look at $(side_name "$SIDE") now, or go back:
$SELF --switch $(other_side "$SIDE"). $(left_words)"
    fi
    warn "$WHY: putting back $copy (its paths go to $(side_name "$was"), as nginx served them before this reload)"
    if [[ $RELOADED == 1 ]]; then serves="the site file as it was (its paths to $AFTER_WORDS)"
    else serves="what it had before (the reload above failed)"; fi
    if put_back "$copy" "$serves"; then
      wait_answer "$was" || true   # the reload takes a moment
      die "$WHY, so the copy the last switch kept is back: the three paths go to $(describe "$c_pass" "$c_host") as before
(the catalogue: $(answer_words "$ANSWER")). $(left_words)"
    fi
    die "$WHY. $PB_SAID $(left_words)"
  fi
  IN_FLIGHT=""
  [[ "$was" != hrms ]] || S_HRMS_PASS=${c_pass:-$S_HRMS_PASS}
  [[ "$was" != sis ]] || S_SIS_HOST=${c_host:-$S_SIS_HOST}
  write_state "$SIDE" "$T_PASS" "$T_HOST" "--switch $SIDE (the file was there; nginx reloaded)"
  log "reloaded: nginx serves the site file, and the three booking paths of https://$HOST go to $AFTER_WORDS"
  print_paths
  echo "    before the reload the catalogue was $(answer_words "$before"); now it is $(answer_words "$ANSWER")."
  echo "    nginx -t was good and nginx reloaded; https://$HOST/learn answers 301. The site file was not changed."
  switch_done
}
switch_done() {   # the closing lines of a switch: the state file, SIS's own check, the way back
  echo "    The state file $STATE says target=$SIDE: a full run of this script keeps it."
  echo
  # SIS's own read-only check: the copy of SIS whose name the paths go to (or came from); its testing copy for a test. name
  local sis_dir=/opt/sis
  [[ "$([[ "$SIDE" == sis ]] && echo "$T_HOST" || echo "${S_SIS_HOST:-}")" != test.* ]] || sis_dir=/opt/sis-test
  echo "From SIS:  sudo env BOOKING_SITE_STATE=$STATE bash $sis_dir/SIS_Backend/deploy/booking-site.sh check --expect $SIDE"
  if [[ "$SIDE" == sis ]]; then echo "Back:      $SELF --switch hrms"; else echo "To SIS:    $SELF --switch sis"; fi
  if [[ "$SITE_NAME" != "$LIVE_SITE" ]]; then
    echo "(SIS's check reads every enabled site, the live website's too: for this copy alone, read its lines for $NGX.)"
  fi
  exit 0
}

[[ "$MODE" == status ]] && status_mode
[[ "$MODE" == switch ]] && switch_mode

# ======================================================================================================= a full run ===
# The website a site file already serves (and its www name): SITE_HOST must be that one, so that a run meant for
# another copy of the website (its first-run line without SITE_NAME) never rewrites this one. Not given, the names come
# from the site file (the live website's: the default name).
FILE_HOST="" FILE_WWW="" NAMES_FROM=""
if [[ -e "$NGX" ]]; then
  IFS=$'\t' read -r FILE_HOST FILE_WWW < <(rd "$NGX" | ngxpy sitehost 2>/dev/null || true) || true
  [[ -n "$FILE_HOST" ]] || die "Which website the site file $NGX serves cannot be read from it (no server with a root and a
server_name): not as this script writes it. Look at the file. Nothing was changed."
  if [[ "$SITE_NAME" != "$LIVE_SITE" && -z "${SITE_HOST:-}" ]]; then SITE_HOST=$FILE_HOST NAMES_FROM=1; fi
fi
if [[ "$SITE_NAME" != "$LIVE_SITE" && ( -z "${SITE_HOST:-}" || "$SITE_HOST" == "$DEFAULT_HOST" ) ]]; then
  die "$SITE_NAME is not the live website's site file: give its own name, SITE_HOST=<the website's name> (the test copy:
test.mokanco.com.lb). Nothing was changed."
fi
HOST=${SITE_HOST:-$DEFAULT_HOST}
[[ "$HOST" =~ $NAME_RE ]] || die "SITE_HOST must be the website's name in lower case: \"$HOST\". Nothing was changed."
if [[ -n "$FILE_HOST" && "$FILE_HOST" != "$HOST" ]]; then
  die "This run is for the website $HOST$([[ -n "${SITE_HOST:-}" ]] && echo " (SITE_HOST)" || echo " (the default: no SITE_HOST)"), but the site file $NGX
(SITE_NAME=$SITE_NAME) is the website $FILE_HOST: this run would give that website's file, folder and state file to
$HOST. Another copy of the website has its own site file: give its name first, SITE_NAME=<its site file> (the test copy:
SITE_NAME=mokanco-site-test SITE_HOST=$HOST ...). Nothing was changed."
fi
if [[ -z "${SITE_WWW:-}" && -n "$FILE_WWW" && "$FILE_WWW" != "?" ]]; then
  WWW=$FILE_WWW
  [[ "$WWW" != - ]] || WWW=""
  [[ "$WWW" == "www.$HOST" ]] || NAMES_FROM=1
else
  WWW=${SITE_WWW:-www.$HOST}
fi
[[ "$WWW" != none ]] || WWW=""
[[ -z "$WWW" || "$WWW" =~ $NAME_RE ]] || die "SITE_WWW must be a name or none: \"$WWW\". Nothing was changed."
[[ -z "$NAMES_FROM" ]] || echo "    the website's names, from its site file: $HOST$([[ -n "$WWW" ]] && echo " and $WWW" || echo " (no www name)")"
API=${PUBLIC_BOOKING_API:-https://$HOST}
API_HOST=${API#https://}
SAME_ORIGIN=0; [[ "$API_HOST" == "$HOST" ]] && SAME_ORIGIN=1
TLS_BASE=site; [[ "$SITE_NAME" == "$LIVE_SITE" ]] || TLS_BASE=$SITE_NAME

[[ -f "$SRC/package.json" ]] || die "$SRC not found — run sync-site.sh on the laptop first"
# The booking calls carry the visitor's address ($mokaco_client_ip; the API's rate limit counts it),
# from the map deploy-api.sh writes. Until QA3 SEC-4 that map believed a CF-Connecting-IP header from
# anybody; the current one believes it only from a Cloudflare edge.
[[ -f "$CLIENT_IP_CONF" ]] || die "$CLIENT_IP_CONF missing — run deploy-api.sh first (it writes the visitor-address map this site uses)"
grep -q 'mokaco_via_cloudflare' "$CLIENT_IP_CONF" \
  || warn "$CLIENT_IP_CONF believes a CF-Connecting-IP header from anybody: re-run deploy-api.sh to replace it (QA3 SEC-4)"
command -v node >/dev/null || die "node is not installed"
[[ $(node -v | sed -E 's/^v([0-9]+).*/\1/') -ge 22 ]] || die "node $(node -v) is too old; the site's .nvmrc asks for 22"
take_lock

# --- 0. before building: where the three paths go, the pay page's bank host, no other site with this name -------------
read_state
if [[ -n "$S_SITE" && "$S_SITE" != "$HOST" ]]; then
  die "This run is for the website $HOST, but the state file $STATE is the website $S_SITE's (its site= line): give
the other copy its own site file first, SITE_NAME=<its site file>. Nothing was changed."
fi
T_PASS="" T_HOST="" T_SIDE="" T_WHY=""
if [[ -e "$NGX" ]]; then
  read_paths "$NGX"
  case "$R_SIDE" in
    unreadable) die "The booking locations of $NGX are not as this script writes them:$R_BAD Look at the file. Nothing was changed." ;;
    half) print_paths; die "$(half_sentence)" ;;
  esac
fi
if [[ -n "$S_TARGET" ]]; then
  if [[ -e "$NGX" && ( "$R_SIDE" == one || "$R_SIDE" == missing ) && "$R_T_PASS|$R_T_HOST|$R_T_TLS" != "$S_PASS|$S_HOST|$S_TLS" ]]; then
    print_paths
    die "The state file $STATE says the booking paths go to $(describe "$S_PASS" "$S_HOST") (written $S_SINCE),
but the site file sends them to $(describe "$R_T_PASS" "$R_T_HOST"): something else wrote the file (an old copy of this
script?). Decide with $SELF --switch sis (or --switch hrms), then run this again. Nothing was changed."
  fi
  T_PASS=$S_PASS T_HOST=$S_HOST T_SIDE=$S_TARGET T_WHY="the state file $STATE"
elif [[ -e "$NGX" && ( "$R_SIDE" == one || "$R_SIDE" == missing ) ]]; then
  T_SIDE=$(side_of "$R_T_PASS" "$R_T_HOST")
  [[ "$T_SIDE" != other ]] || die "The booking paths of $NGX go to $(describe "$R_T_PASS" "$R_T_HOST"), which is neither the HRMS nor SIS, and
there is no state file: decide with $SELF --switch hrms (or --switch sis), then run this again. Nothing was changed."
  T_PASS=$R_T_PASS T_HOST=$R_T_HOST T_WHY="the site file (there was no state file yet)"
else
  hrms_target
  T_SIDE=hrms T_WHY="a first install"
fi
# A full run never moves the paths (W14), so after the first run HRMS_API_PORT and SIS_DOMAIN must name what this site
# already uses (where its paths go, or where its way back goes): another value means another copy of the website was
# meant (SITE_NAME), or a switch.
if [[ "$T_WHY" != "a first install" ]]; then
  if [[ -n "${HRMS_API_PORT:-}" ]]; then
    if [[ "$T_SIDE" == hrms ]]; then known=$T_PASS uses="the booking paths of $NGX go to $T_PASS (from $T_WHY)"
    else known=${S_HRMS_PASS:-} uses="the HRMS address the paths of $NGX go back to is ${S_HRMS_PASS:-} (the state file)"; fi
    if [[ -z "$known" ]]; then
      warn "HRMS_API_PORT=$HRMS_API_PORT is not used by a full run: the paths go to SIS, and --switch hrms uses it"
    elif [[ "$known" != "http://127.0.0.1:$HRMS_API_PORT" ]]; then
      die "HRMS_API_PORT=$HRMS_API_PORT, but $uses:
a full run never moves them, so this run would leave the website $HOST on $known. If another copy of the website
was meant, give its site file first: SITE_NAME=<its site file> (the test copy: mokanco-site-test). To move them on
purpose: HRMS_API_PORT=$HRMS_API_PORT $SELF --switch hrms. Nothing was changed."
    fi
  fi
  if [[ -n "${SIS_DOMAIN:-}" ]]; then
    if [[ "$T_SIDE" == sis ]]; then known=$T_HOST uses="the booking paths of $NGX go to SIS as $T_HOST (from $T_WHY)"
    else known=${S_SIS_HOST:-} uses="the SIS that --switch sis sends the paths of $NGX to is ${S_SIS_HOST:-} (the state file)"; fi
    if [[ -z "$known" ]]; then
      warn "SIS_DOMAIN=$SIS_DOMAIN is not used by a full run: the paths go to the HRMS, and the first --switch sis uses it"
    elif [[ "$known" != "$SIS_DOMAIN" ]]; then
      die "SIS_DOMAIN=$SIS_DOMAIN, but $uses:
a full run never moves them. If another copy of the website was meant, give its site file first: SITE_NAME=<its site
file>. To move them on purpose: SIS_DOMAIN=$SIS_DOMAIN $SELF --switch sis. Nothing was changed."
    fi
  fi
elif [[ -n "${SIS_DOMAIN:-}" ]]; then
  warn "SIS_DOMAIN=$SIS_DOMAIN is not used by a full run: the paths go to the HRMS, and the first --switch sis uses it"
fi
[[ -z "${SIS_UPSTREAM:-}" ]] || warn "SIS_UPSTREAM is not used by a full run: the paths go where the state file says; --switch changes it"
if [[ "$SAME_ORIGIN" == 0 && "$T_SIDE" == sis ]]; then
  die "PUBLIC_BOOKING_API=$API is another host, so this site would forward no booking path, but the state file says they
go to SIS: switch them back first ($SELF --switch hrms). Nothing was changed."
fi
T_TLS=$(tls_for "$T_PASS" "$T_HOST")
if [[ -n "${PAY_BANK_HOST:-}" ]]; then
  PAY=$PAY_BANK_HOST PAY_WHY="PAY_BANK_HOST"
else
  PAY="" PAY_WHY=""
  if [[ -e "$NGX" ]]; then PAY=$(rd "$NGX" | ngxpy payhost 2>/dev/null || true); PAY_WHY="kept from the site file"; fi
  # the host the site file has is kept, never replaced by another by itself (the live host by the test one: live cards
  # would be blocked by the pay page's rules)
  if [[ -n "$PAY" ]]; then
    [[ "$(pay_host "$PAY")" =~ $PAY_RE ]] || die "The pay page of $NGX may load $PAY, which is not the bank's gateway host as the HRMS's
gateway settings accept it (https://<name>.gateway.mastercard.com or https://<name>-gateway.mastercard.com). This script
does not put another one in its place by itself: give the host to write, PAY_BANK_HOST=https://<the bank's host> $SELF.
Nothing was changed."
    PAY=$(pay_host "$PAY")
  else
    [[ ! -e "$NGX" ]] || warn "the pay page of $NGX names no bank host: the bank's TEST host is written (live cards: PAY_BANK_HOST)"
    PAY=$DEFAULT_PAY_HOST PAY_WHY="the bank's TEST host, the first value"
  fi
fi
NGINX_DUMP=$(sudo nginx -T 2>/dev/null) || { sudo nginx -t || true; die "nginx already refuses its configuration (above), before any change by this script: fix that first. Nothing was changed."; }
OTHERS=$(ngxpy names "$NGX" "$HOST" "$WWW" <<< "$NGINX_DUMP" || true)
[[ -z "$OTHERS" ]] || die "Another nginx file already serves $HOST${WWW:+ or $WWW}: ${OTHERS//$'\n'/, }. Two sites for one name: nginx
uses one and ignores the other. Choose another SITE_HOST (or SITE_NAME). Nothing was changed."
echo "    booking paths: $(describe "$T_PASS" "$T_HOST") (from $T_WHY)"
echo "    pay page: $PAY ($PAY_WHY)"

# --- 1. build -------------------------------------------------------------------------
cd "$SRC"
log "npm ci"
npm ci --no-audit --no-fund 2>&1 | tail -3
log "astro build  (PUBLIC_BOOKING_API=$API)"
rm -rf dist
PUBLIC_BOOKING_API="$API" npm run build 2>&1 | tail -12
[[ -f dist/index.html ]] || die "build produced no dist/index.html — the errors above say why"
grep -rqF "$API" dist || die "the build does not contain $API — PUBLIC_BOOKING_API did not reach the bundle"
if grep -rlE 'localhost:5078' dist >/dev/null 2>&1; then die "the build still points at localhost:5078"; fi
echo "    $(find dist -type f | wc -l) files, $(du -sh dist | cut -f1)"

# --- 2. publish (atomic swap) -------------------------------------------------------------
log "publishing to $ROOT"
sudo rm -rf "$ROOT.new" "$ROOT.old"
sudo cp -a dist "$ROOT.new"
sudo chown -R www-data:www-data "$ROOT.new"
[[ -d "$ROOT" ]] && sudo mv "$ROOT" "$ROOT.old"
sudo mv "$ROOT.new" "$ROOT"
sudo rm -rf "$ROOT.old"
PUBLISHED=1   # from here a failure says that the new build is already served

# --- 3. certificate: the real one if certbot already issued it, else self-signed -----------
# The script owns the whole nginx file and only POINTS at a certificate, so a re-deploy never
# undoes HTTPS. certbot is used in "certonly --webroot" mode and never edits nginx itself.
LE=$LE_LIVE/$HOST
sudo mkdir -p "$ACME" "$TLSDIR"
pick_cert() {
  if sudo test -f "$LE/fullchain.pem"; then
    CRT=$LE/fullchain.pem; KEY=$LE/privkey.pem; CERT_KIND="Let's Encrypt (trusted)"
  else
    if ! sudo test -f "$TLSDIR/$TLS_BASE.crt"; then
      sudo openssl req -x509 -newkey rsa:2048 -nodes -days 825 \
        -keyout "$TLSDIR/$TLS_BASE.key" -out "$TLSDIR/$TLS_BASE.crt" \
        -subj "/CN=$HOST/O=Moka & Co (interim)" \
        -addext "subjectAltName=DNS:$HOST${WWW:+,DNS:$WWW}" 2>/dev/null
      sudo chmod 600 "$TLSDIR/$TLS_BASE.key"
    fi
    CRT=$TLSDIR/$TLS_BASE.crt; KEY=$TLSDIR/$TLS_BASE.key; CERT_KIND="self-signed (interim — browsers warn)"
  fi
}

# --- 4. nginx: the site on 443, port 80 only redirects (and answers certbot's challenge) ----
# nginx replaces (does not merge) add_header sets per location, so every location repeats the
# headers it needs — which is also exactly the _headers semantics: "/pay/" drops the site CSP
# and Referrer-Policy and brings its own.
CSP_SITE="default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'self' https://$API_HOST wss://$API_HOST; frame-ancestors 'none'; base-uri 'self'; form-action 'self'"
CSP_PAY="default-src 'self'; script-src 'self' $PAY; connect-src 'self' https://$API_HOST $PAY; frame-src $PAY; img-src 'self' data: $PAY; style-src 'self' 'unsafe-inline'; font-src 'self'; frame-ancestors 'none'; base-uri 'self'; form-action 'self' $PAY"

# The three booking locations are written with the HRMS's address and then pointed at their target by the same
# edit --switch makes, so a full run and a switch always write them alike.
render_site() {
  cat <<EOF
# $HOST — the public website (static Astro build). Written by deploy-site.sh.
# Headers and redirects mirror public/_headers and public/_redirects in the repo.
# Certificate: $CERT_KIND

# port 80: nothing but the certbot challenge and a redirect to https
server {
    listen $HTTP_PORT;
    server_name $HOST${WWW:+ $WWW};
    location /.well-known/acme-challenge/ { root $ACME; }
    location / { return 301 https://$HOST\$request_uri; }
}
$( [[ -n "$WWW" ]] && cat <<WWWBLOCK

# www -> bare domain
server {
    listen $HTTPS_PORT ssl http2;
    server_name $WWW;
    ssl_certificate     $CRT;
    ssl_certificate_key $KEY;
    ssl_protocols       TLSv1.2 TLSv1.3;
    return 301 https://$HOST\$request_uri;
}
WWWBLOCK
)

server {
    listen $HTTPS_PORT ssl http2;
    server_name $HOST;
    ssl_certificate     $CRT;
    ssl_certificate_key $KEY;
    ssl_protocols       TLSv1.2 TLSv1.3;

    root $ROOT;
    index index.html;
    error_page 404 /404.html;

    # --- _headers "/*"
    add_header Content-Security-Policy   "$CSP_SITE" always;
    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
    add_header Referrer-Policy           "strict-origin-when-cross-origin" always;
    add_header Permissions-Policy        "camera=(), microphone=(), geolocation=()" always;
    add_header X-Content-Type-Options    "nosniff" always;

    # --- _redirects
    location = /learn  { return 301 /our-story; }
    location = /learn/ { return 301 /our-story; }

    # --- _headers "/_astro/*": content-hashed build output, cache forever
    location /_astro/ {
        add_header Content-Security-Policy   "$CSP_SITE" always;
        add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
        add_header Referrer-Policy           "strict-origin-when-cross-origin" always;
        add_header Permissions-Policy        "camera=(), microphone=(), geolocation=()" always;
        add_header X-Content-Type-Options    "nosniff" always;
        add_header Cache-Control             "public, max-age=31536000, immutable" always;
        try_files \$uri =404;
    }

    # --- _headers "/pay/": its own CSP (payment gateway) and Referrer-Policy, no caching
    location = /pay/ {
        add_header Content-Security-Policy   "$CSP_PAY" always;
        add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
        add_header Referrer-Policy           "no-referrer" always;
        add_header Permissions-Policy        "camera=(), microphone=(), geolocation=()" always;
        add_header X-Content-Type-Options    "nosniff" always;
        add_header Cache-Control             "no-store" always;
        try_files /pay/index.html =404;
    }

$( [[ $SAME_ORIGIN == 1 ]] && cat <<PROXY
    # --- the booking API, reached through the website's own address (-> API -> database).
    # Only the PUBLIC booking surface; the staff API is not exposed on this site.
    # Origin is set to the site itself: a same-origin GET from the browser carries no
    # Origin header, and the API admits the website by its origin (BookingCorsOrigins; SIS: the
    # Website tab). Where the three go (the HRMS or SIS) is changed only by deploy-site.sh --switch.
    location /api/public/booking/ {
        proxy_pass         http://127.0.0.1:$DEFAULT_HRMS_PORT;
        proxy_http_version 1.1;
        proxy_set_header   Host              \$host;
        proxy_set_header   Origin            https://$HOST;
        proxy_set_header   X-Forwarded-For   \$mokaco_client_ip;
        proxy_set_header   X-Forwarded-Proto \$mokaco_proto;
    }
    # table feedback (the QR card's "How was your visit?", script 132): this one exact path,
    # a small body; the API counts the visitor's address (5 a minute, 20 a day) and stores
    # only a keyed hash of it.
    location = /api/public/feedback {
        proxy_pass           http://127.0.0.1:$DEFAULT_HRMS_PORT;
        proxy_http_version   1.1;
        client_max_body_size 16k;
        proxy_set_header     Host              \$host;
        proxy_set_header     Origin            https://$HOST;
        proxy_set_header     X-Forwarded-For   \$mokaco_client_ip;
        proxy_set_header     X-Forwarded-Proto \$mokaco_proto;
    }
    # live confirmation page (SignalR): WebSocket upgrade + long read timeout
    location /hubs/booking {
        proxy_pass         http://127.0.0.1:$DEFAULT_HRMS_PORT;
        proxy_http_version 1.1;
        proxy_set_header   Host              \$host;
        proxy_set_header   Origin            https://$HOST;
        proxy_set_header   X-Forwarded-For   \$mokaco_client_ip;
        proxy_set_header   X-Forwarded-Proto \$mokaco_proto;
        proxy_set_header   Upgrade           \$http_upgrade;
        proxy_set_header   Connection        \$connection_upgrade;
        proxy_read_timeout 3600s;
        proxy_buffering    off;
    }
PROXY
)

    location / {
        try_files \$uri \$uri/ \$uri.html =404;
    }
}
EOF
}

# A full run writes the site file it renders, then nginx -t, a reload and the checks (put_site). When the file is already
# exactly that, it is tested and reloaded all the same, as every full run did before the switch existed: a run that
# stopped (or whose reload failed) after writing the file is applied by the next one.
write_nginx() {
  local text=$WORK/rendered new=$WORK/new out side=""
  [[ $SAME_ORIGIN == 0 ]] || side=$T_SIDE
  render_site > "$text"
  if [[ $SAME_ORIGIN == 1 ]]; then
    out=$(ngxpy retarget "$T_PASS" "$T_HOST" "$T_TLS" < "$text" 2>&1 > "$new") \
      || die "the booking locations could not be written: $out. The site file was not changed. $(left_words)"
  else
    cp "$text" "$new"
  fi
  if sudo test -f "$NGX" && sudo cmp -s "$new" "$NGX"; then
    reload_same_file "$side"
    return 0
  fi
  if sudo test -f "$NGX"; then
    echo "    the lines that change (the previous file is kept as $NGX.before-deploy):"
    local old=$WORK/old; rd "$NGX" > "$old"
    changed_lines "$old" "$new"
  fi
  # a catalogue nobody answers (the API stopped) only warns: the website itself is what a full run puts up
  put_site "$new" .before-deploy "$side" or-none
}
reload_same_file() {   # side: the site file is already what this run writes
  local before="" linked=0
  echo "    the site file is already exactly this: nginx -t and a reload all the same (what an earlier run wrote is in effect then)"
  if [[ "$(readlink -f "$NGX_LINK" 2>/dev/null || true)" != "$(readlink -f "$NGX")" ]]; then sudo ln -sf "$NGX" "$NGX_LINK"; linked=1; fi
  [[ -z "$1" ]] || before=$(who_answers)
  if ! sudo nginx -t; then
    [[ $linked == 0 ]] || sudo rm -f "$NGX_LINK"
    die "nginx refuses its configuration now (above), so it was not reloaded; the site file is as it was. $(left_words)"
  fi
  reload_check "$1" or-none
  [[ -z "$WHY" ]] || die "$WHY. The site file was already this one, so there is no previous file to put back: look at nginx now
(sudo systemctl status nginx). $(left_words)"
  if [[ -n "$1" && "${before%% *}" != "$1" && "${ANSWER%% *}" == "$1" ]]; then
    echo "    before this reload the catalogue was $(answer_words "$before"): nginx had not loaded the site file (an earlier run"
    echo "    stopped, or its reload failed, after writing it). Now it is $(answer_words "$ANSWER")."
  fi
}

pick_cert
log "nginx site https://$HOST  (certificate: $CERT_KIND)"
write_nginx
# the state file only once the side it names answers the catalogue (a later full run writes it, else)
if [[ $SAME_ORIGIN == 1 && "$S_TARGET" != "$T_SIDE" ]]; then
  [[ -n "$ANSWER" ]] || ANSWER=$(who_answers)
  if [[ "${ANSWER%% *}" == "$T_SIDE" ]]; then
    write_state "$T_SIDE" "$T_PASS" "$T_HOST" "(a full run; from $T_WHY)"
    echo "    state file $STATE written: target=$T_SIDE"
  else
    warn "the state file $STATE is not written yet: $(side_name "$T_SIDE") does not answer the catalogue now (the next full run writes it)"
  fi
fi

# --- 5. real certificate, if DNS already points here and we do not have one yet -------------
if [[ "$CERT_KIND" != Let* ]] && resolves_here "$HOST" && { [[ -z "$WWW" ]] || resolves_here "$WWW"; }; then
  log "DNS points here — requesting the Let's Encrypt certificate"
  args=(certonly --webroot -w "$ACME" --non-interactive --agree-tos
        --cert-name "$HOST" -d "$HOST")
  [[ -z "$WWW" ]] || args+=(-d "$WWW")
  args+=(--deploy-hook "systemctl reload nginx")
  if [[ -n "$EMAIL" ]]; then args+=(--email "$EMAIL"); else args+=(--register-unsafely-without-email); fi
  if sudo certbot "${args[@]}"; then
    pick_cert
    log "switching nginx to the real certificate"
    write_nginx
  else
    warn "certbot failed — the site stays on the self-signed certificate; the message above says why"
  fi
fi

# --- 6. check it locally (works before DNS: asks nginx for the name directly) --------------
log "checking through nginx"
chk() { lc -o /dev/null -w "$2" "$(site_url "$HOST")$1"; }
echo "    https://$HOST/        -> HTTP $(chk / '%{http_code}')"
echo "    https://$HOST/learn   -> $(chk /learn '%{http_code} %{redirect_url}')"
echo "    https://$HOST/pay/    -> HTTP $(chk /pay/ '%{http_code}')"
[[ -z "$WWW" ]] || echo "    https://$WWW/     -> $(lc -o /dev/null -w '%{http_code} %{redirect_url}' "$(site_url "$WWW")/")"
echo "    http://$HOST/         -> $(curl -s --noproxy '*' -o /dev/null -m 5 -w '%{http_code} %{redirect_url}' -H "Host: $HOST" "http://127.0.0.1:$HTTP_PORT/")"
[[ $SAME_ORIGIN == 0 ]] || echo "    the booking paths go to $(describe "$T_PASS" "$T_HOST"); the catalogue: $(answer_words "$(who_answers)")"

if [[ "$CERT_KIND" == Let* ]]; then
  DONE="The website is live at https://$HOST (trusted certificate, renews automatically)."
else
  DONE="Installed on https with a SELF-SIGNED certificate (browsers warn once).
Waiting for DNS: $HOST${WWW:+ and $WWW} must point to $IP (IDM). Then re-run this script:
it fetches the real certificate and switches to it by itself."
fi

cat <<EOF

$DONE

$( if [[ $SAME_ORIGIN == 1 && "$T_SIDE" == sis ]]; then
  echo "Booking: the website's three paths go to SIS ($T_PASS as $T_HOST; the state file $STATE)."
  echo "  SIS finds the website by its origin https://$HOST (Company Settings, the Website tab)."
  echo "  Back to the HRMS: $SELF --switch hrms"
elif [[ $SAME_ORIGIN == 1 ]]; then
  echo "Booking: the website calls the API through https://$HOST/api/public/booking/ (same server, $T_PASS)."
  echo "  Make sure the API admits it:  bash ~/check-website-link.sh --fix"
  echo "Feedback: the QR card's \"How was your visit?\" posts to https://$HOST/api/public/feedback (same server)."
  echo "  Check it (400 invalid_input, nothing stored; a 404 means nginx lacks the path):"
  echo "  curl --resolve $HOST:443:127.0.0.1 -sk -X POST https://$HOST/api/public/feedback -H 'Content-Type: application/json' -d '{}'"
else
  echo "Booking: the website calls $API. Needs DNS $API_HOST -> $IP and  bash ~/src/MokaCo.HRMS/deploy/enable-tls.sh,"
  echo "  then  bash ~/check-website-link.sh --fix"
fi )
EOF
