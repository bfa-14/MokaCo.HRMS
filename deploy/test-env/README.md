# Test environment on the production VM

A second API (`mokaco-api-test`, 127.0.0.1:5079) on the database `MokaCo_HRMS_Test`. It uses the same VM,
SQL Server and nginx as production, with no Docker. It is reached at the **same address** through the
**Test environment switch on the login page**: on, nginx sends the API and the pages to the test copy; off,
to production. In test, the login page and the header turn red with a TEST tag.

| | Production | Test |
|---|---|---|
| systemd unit | `mokaco-api` | `mokaco-api-test` (capped at 1 CPU, 2 GB) |
| port | 127.0.0.1:5078 | 127.0.0.1:5079 |
| API folder | `/opt/mokaco/api` | `/opt/mokaco/api-test` |
| settings | `/etc/mokaco/api.env` | `/etc/mokaco/api-test.env` |
| database / login | `MokaCo_HRMS` / `mokaco_api` | `MokaCo_HRMS_Test` / `mokaco_api_test` (no access to production) |
| documents | `/var/lib/mokaco/documents` | `/var/lib/mokaco-test/documents` |
| front end | `/var/www/mokaco-web` | `/var/www/mokaco-web-test` |
| routing | default | cookie `mokaco_env=test`, set by the login switch (`/iclock` always production) |
| JWT issuer/audience/key | production's | different, so tokens do not cross |
| card gateway | `MOKANDCO` | `TESTMOKANDCO` only |

## The one rule: neutralise before the test API starts

`MokaCo_HRMS_Test` is a copy of production. Without `neutralise-test-db.sql`, a test API started on it would:

- **e-mail and WhatsApp real staff and guests.** EmailWorker runs every minute.
- **erase the real fingerprint terminals.** "Pull now" and "Clear machine log" ignore `MachinePullEnabled` and
  `IsActive`; only an empty `PullIp` stops them. Clear reads a terminal into the *test* database and then deletes
  the terminal's own log, so production loses those punches for good.
- **take website bookings.** A missing `BookingWebsiteEnabled` row means *on*.

`refresh-test-db.sh` always runs the neutralise script, so use it rather than restoring by hand.

**The mail guard (22 Nov 2026).** Neutralising is no longer the only thing between the test API and real people:
an API that is not the production one (the test API runs as `Staging`) writes e-mail and WhatsApp **only to the
test recipients** listed on Settings > Notifications (`TestMailRecipients`; empty = nobody), whatever the mail
settings say. So a mail account, or the bookings mailbox, may be filled on the test side to try a booking's
e-mail: add your own address to the list first. `deploy-test.sh` accepts a test API whose log says either
"Notifications are OFF" or "Mail guard: this is not the production system"; an older build with mail
switched on is still stopped (that was the 502 after filling the Mail server on test).

## Files

| File | Goes to | What it does |
|---|---|---|
| `neutralise-test-db.sql` | run, not installed | Mail, WhatsApp, terminal and booking settings off; pending outbox marked Failed; device addresses removed; the payment keys that came with the backup removed and a gateway production runs live put on test (script 119; keys typed into the test side afterwards are kept); the SIS link that came with the backup switched off, its address cleared and its SIS user removed (script 127; what is typed on the test side afterwards is kept). Refuses any database but `MokaCo_HRMS_Test`. |
| `refresh-test-db.sh` | run with sudo | Restores a production backup over `MokaCo_HRMS_Test`, then neutralises it and maps the test login. `--in-place` skips the restore. |
| `setup-test-api.sh` | run with sudo | Steps 2, 4, 5 and 6 below in one run: login, files, settings, service, then checks it. |
| `deploy-test.sh` | run on the VM | Builds what `deploy/sync-test.sh` (laptop) sent from `dev` and updates the test side only. |
| `apply-sql-test.sh` | run | Applies `docs/*.sql` to the test DB with the `USE MokaCo_HRMS;` line removed. |
| `update-test.sh` | run from `~/src-test/MokaCo.HRMS/deploy/test-env/` | **The one command for the test side.** Asks the test database which numbered scripts it lacks (`deploy/check-scripts.sql`), applies exactly those in order with `apply-sql-test.sh`, then runs `deploy-test.sh`. `--check` only lists what is missing. `--fresh` first replaces the test database with a copy of the live one as it is now (see "A fresh copy of production" below). Use it whenever the test login answers 502 after a deploy: that is `deploy-test.sh` having stopped the test API because a script was missing. |
| `mokaco-api-test.service` | `/etc/systemd/system/` | The unit. |
| `api-test.env.example` | `/etc/mokaco/api-test.env` | Settings template; fill it in on the VM. |
| `enable-env-switch.sh` | run with sudo | Turns the login switch on in nginx; `--undo` puts the site back exactly. |
| `nginx-mokaco-test.conf` | `/etc/nginx/sites-available/mokaco-test` | Optional: a separate address instead (step 8). |

## Setting it up

Read `~/SETUP_NOTES.md` on the VM first. This setup does not touch sshd, the firewall, the `user`
password, netplan or Bitdefender. It adds an SQL login, a systemd unit and an nginx site. Ports 80/443 are
already open.

### 0. Before you start

- **Ask IDM for the DNS record** `test.hrms.mokanco.com.lb  A  82.146.175.34`.
- **Check there is room:** `free -h`, `df -h /var/opt/mssql /var/lib`. SQL Server Express caps each
  database at 10 GB, and the test copy takes as much disk as production.
- **Keep the pre-wipe data safe.** Apart from `MokaCo_HRMS_Test`, which testing will change, the backups
  taken before the 3 Oct wipe are the only copies of that data. The backup timer keeps 14 days, so they are
  disappearing now, and the last one goes around 17 Oct. Copy the newest pre-wipe `.bak` out of
  `/var/opt/mssql/backup` and `/var/backups/mokaco`, and off the VM.

### 1. Put the kit on the VM

With the VPN on:
```bash
scp -r deploy/test-env mokanco-vm:~/test-env
ssh mokanco-vm 'chmod +x ~/test-env/*.sh'
```

**Steps 2 to 6 in one run** (after step 3's test database exists):
```bash
sudo ~/test-env/setup-test-api.sh       # or: sudo MPGS_TEST_PASSWORD='...' ~/test-env/setup-test-api.sh
```
It creates the login with a generated password, copies production's build and front end, writes
`/etc/mokaco/api-test.env` once, installs the service with production's `ExecStart`, starts it, and stops
it again unless `/health` says Staging and the log says the machine pull is OFF and mail is OFF or guarded. The steps below
are what it does, for doing them by hand.

### 2. Create the test API's SQL login (once)

```bash
openssl rand -base64 24          # the password; it goes into api-test.env in step 5, nowhere else
/opt/mssql-tools18/bin/sqlcmd -S 127.0.0.1 -U sa -C -I
```
```sql
CREATE LOGIN mokaco_api_test WITH PASSWORD = '<that password>', CHECK_POLICY = ON;
GO
```
The login has no user in `MokaCo_HRMS`, so it cannot open production. The next step makes it db_owner in
`MokaCo_HRMS_Test` only.

### 3. Neutralise the test database

**First time: keep the copy you have.** Today's `MokaCo_HRMS_Test` holds the pre-wipe data, and production's
newest backup is the wiped database. So neutralise the copy in place:
```bash
~/test-env/refresh-test-db.sh --in-place
```
**Later, for a fresh copy of production** (this replaces everything in `MokaCo_HRMS_Test`). In one command, with
the live database as it is at that moment:
```bash
bash ~/src-test/MokaCo.HRMS/deploy/fetch-code.sh test
bash ~/src-test/MokaCo.HRMS/deploy/test-env/update-test.sh --fresh
```
It checks the free disk space, takes a `COPY_ONLY` backup of `MokaCo_HRMS` (production is only read), restores it
with `refresh-test-db.sh` (which asks `[y/N]` before replacing), removes the backup file, applies the numbered
scripts the copy lacks and deploys, which starts the test API again. It asks for the SQL password, then for the
account's own `sudo` password. Or by hand, from a backup that already exists (the test API stays stopped until
`update-test.sh` or `deploy-test.sh` runs):
```bash
sudo ~/test-env/refresh-test-db.sh                       # newest MokaCo_HRMS_<date>.bak
sudo ~/test-env/refresh-test-db.sh /path/to/backup.bak   # a given one
```
Both modes end by printing the settings. `PendingOutbox`, `DevicesWithAddress`, `CopiedGatewayKeys`,
`CopiedGatewaysOnLive`, `CopiedSisLinkOn` and `CopiedSisUser` must all be 0.

After a copy, on the test side: everyone signs in again; website bookings are off (`BookingWebsiteEnabled`,
`BookingApiKey`, `BookingCorsOrigins` are blank, so set them again to try the website against the test API); the
card works from the test keys of `/etc/mokaco/api-test.env`; the Whish test keys are typed again on Settings >
Payment gateways (production's saved keys are never copied); the SIS link is off: type the test SIS user on Settings >
SIS link (a blank address is the test SIS), press Test connection, then switch it on (production's SIS user is never
copied).

### 4. Folders, build and front end

To start with, the test instance runs the same build as production:
```bash
sudo rsync -a --delete /opt/mokaco/api/ /opt/mokaco/api-test/        # keeps production's owner and mode 750
sudo install -d -o mokaco -g mokaco -m 750 /var/lib/mokaco-test /var/lib/mokaco-test/documents
sudo rsync -a --delete /var/www/mokaco-web/ /var/www/mokaco-web-test/
```
The front end calls a relative `/api` because it is built with an empty `VITE_API_BASE_URL`, so the same
build works on either host.

Optional: to open old documents in test, copy them too:
`sudo rsync -a /var/lib/mokaco/documents/ /var/lib/mokaco-test/documents/`.

### 5. Settings

```bash
sudo install -o root -g root -m 600 ~/test-env/api-test.env.example /etc/mokaco/api-test.env
sudo nano /etc/mokaco/api-test.env            # fill the three <...> values
sudo grep -c 'Database=MokaCo_HRMS_Test;User Id=mokaco_api_test;' /etc/mokaco/api-test.env   # must print 1
```
For the JWT key, use `openssl rand -base64 48`. Ask Reda for the TESTMOKANDCO API password, and never use the
live MOKANDCO one.

### 6. The service

```bash
systemctl cat mokaco-api                      # compare ExecStart with the test unit (see its header)
sudo install -m 644 ~/test-env/mokaco-api-test.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now mokaco-api-test
curl -s http://127.0.0.1:5079/health          # "environment":"Staging"
sleep 30; sudo journalctl -u mokaco-api-test -n 60 --no-pager
```
About 20 seconds after startup, the journal must say **"Notifications are OFF"** and **"Machine pull is OFF"**. If
either line is missing, stop the service and go back to step 3.

### 7. The login switch

The front end must be a build that has the switch (mokaco-web-mantine, Oct 2026 or later) in **both**
folders: deploy it to production as usual (`deploy-web.sh`), then copy it to the test folder:
```bash
sudo rsync -a --delete /var/www/mokaco-web/ /var/www/mokaco-web-test/
sudo ~/test-env/enable-env-switch.sh            # shows what it changed; undo: --undo
```
Then on the login page: **Test environment** on → the page reloads with a red TEST tag, and everything
after sign-in uses `MokaCo_HRMS_Test`. Off → production. Switching signs that tab out; other open tabs
follow when they are next looked at.

### 8. Optional: a separate address instead

Only if you also want `test.hrms.mokanco.com.lb` (needs the DNS record from IDM).
Use a self-signed certificate until DNS is live:
```bash
sudo openssl req -x509 -newkey rsa:2048 -nodes -days 825 \
  -subj "/CN=test.hrms.mokanco.com.lb" -addext "subjectAltName=DNS:test.hrms.mokanco.com.lb" \
  -keyout /etc/mokaco/tls/test.key -out /etc/mokaco/tls/test.crt
sudo chmod 600 /etc/mokaco/tls/test.key
sudo install -m 644 ~/test-env/nginx-mokaco-test.conf /etc/nginx/sites-available/mokaco-test
sudo ln -s /etc/nginx/sites-available/mokaco-test /etc/nginx/sites-enabled/mokaco-test
sudo nginx -t && sudo systemctl reload nginx
```
Before DNS exists, test from the laptop with the **VPN off**:
`curl -k --resolve test.hrms.mokanco.com.lb:443:82.146.175.34 https://test.hrms.mokanco.com.lb/health`.

Once IDM's record resolves: `sudo certbot --nginx -d test.hrms.mokanco.com.lb`.

## Day to day: `dev` for work and test, `main` for production

Two branches in both repos: **`main` is what production runs**; **`dev` is where all work goes**. Check out
`dev` on the laptop to see and edit the work in progress.

| Step | Code | Then you run |
|---|---|---|
| Work and test | pushed to `dev` | laptop: `bash deploy/sync-test.sh` · VM: `bash ~/test-env/deploy-test.sh` |
| Ready for production | `dev` merged into `main` | laptop: `bash deploy/sync-prod.sh` · VM: `bash ~/src/MokaCo.HRMS/deploy/update-prod.sh --web` (backup, missing scripts, API, website) |

- **Without a laptop** (a tablet, a phone): on the VM, `bash ~/src-test/MokaCo.HRMS/deploy/fetch-code.sh test` downloads
  `dev` into `~/src-test` and `... fetch-code.sh prod` downloads `main` into `~/src` - the same result as the two
  sync scripts. When the GitHub repositories are private it needs a token: a fine-grained one for the two
  repositories with "Contents: Read-only", saved once with `... fetch-code.sh token` (typed at a hidden prompt, kept
  in `~/.config/mokaco/github-token`; never in a chat or a tracked file). `... fetch-code.sh check` says whether
  GitHub answers.
- `sync-test.sh` sends what is **pushed** on `dev` to `~/src-test` on the VM; `deploy-test.sh` builds only
  from there, into the test folders, and restarts only `mokaco-api-test`.
- `sync-prod.sh` sends what is **pushed** on `main` to `~/src`, whatever the laptop has checked out (the old
  `sync-to-vm.sh` copied the working folder, so being on `dev` would have deployed untested code).
- `deploy-test.sh api` or `deploy-test.sh web` does one side only. It refuses a front end without the
  Test environment switch (there would be no way back), and stops the test API again if it does not come
  up as Staging with mail and the machine pull off.
- A new `docs/*.sql`: on test with `~/test-env/apply-sql-test.sh docs/NN_name.sql`; on production after the
  merge, as usual.
- An urgent production fix: make it on `main`, deploy it, then merge `main` into `dev` so the fix is not lost.

## Using it

- **Try a new API build:** publish it into `/opt/mokaco/api-test`, as `deploy-api.sh` does for `/opt/mokaco/api`,
  then run `sudo systemctl restart mokaco-api-test`. For a new front end, copy its `dist/` into `/var/www/mokaco-web-test`.
- **Apply a `docs/` script to test:** `~/test-env/apply-sql-test.sh docs/NN_name.sql`. **Never** run
  `sqlcmd -d MokaCo_HRMS_Test -i docs/...` directly: 29 of those scripts start with `USE MokaCo_HRMS;` and
  would run in production.
- **Sign in:** the copy has production's users and passwords.
- **Stop it when nobody is testing:** `sudo systemctl stop mokaco-api-test`. Check memory with
  `systemctl status mokaco-api-test` and disk with `df -h`.

## Google sign-in gate (nginx)

The gate (`docs/GOOGLE_SIGNIN_GATE.md`) needs one nginx change on the VM, made by `deploy/enable-google-gate.sh`.
It writes `/etc/nginx/conf.d/mokaco-gate.conf` and `/etc/nginx/snippets/mokaco-gate.conf`, and adds one line
tagged `# mokaco-gate` to the HTTPS block of `sites-available/mokaco`. Nothing goes into `sites-enabled`.

| Mode | Who goes through the gate | Which API decides |
|---|---|---|
| `--test` | only browsers with the login page's Test switch on | the test API (5079): Settings in `MokaCo_HRMS_Test` |
| `--all` | everyone, and `test.hrms.mokanco.com.lb` too when that site is enabled | production's API (5078); the test copy's switch has no effect |
| `--off` | nobody: the nginx part is removed | — |

```bash
sudo bash ~/src-test/MokaCo.HRMS/deploy/enable-google-gate.sh --test   # while it is tried on test
sudo bash ~/src/MokaCo.HRMS/deploy/enable-google-gate.sh --all         # after "to production"
bash ~/src/MokaCo.HRMS/deploy/enable-google-gate.sh --status           # which mode is on
```

- Nothing changes for users until someone turns the switch on in Settings → Google sign-in. Setting it up
  (Google client ID, roll-out order): `docs/GOOGLE_SIGNIN_SETUP.md`.
- The script changes nothing until all of these hold: the API that decides answers `/api/gate/check` (deploy
  the API first) and has read its settings (`docs/97_google_signin_gate.sql` applied to its database; without
  it the API keeps the gate closed for everyone it asks), the web roots have `gate/index.html` (deploy the
  front end first), and, for `--test`, the Test switch is on (step 7).
- It runs `nginx -t`, reloads, then checks `/health`, `/`, `/__mokaco_gate` and `/api/gate/config` through
  nginx. If anything fails, it puts every file back. A second run changes nothing; `--test` ↔ `--all`
  rewrites only the maps (and the line in `mokaco-test`).
- With the gate in nginx, the app's pages and the gate's files are sent with `Cache-Control: no-cache`, so a
  browser cannot skip the gate with a copy it kept. A missing file under `/gate/` is a 404.
- `enable-env-switch.sh --undo` puts back the whole site as it was before the switch, so the gate line goes
  too. Run `enable-google-gate.sh --off` first; it also takes the line out of the copy `--undo` puts back.
- It warns when `sites-enabled/mokaco-api` exists: `api.mokanco.com.lb` would serve the whole API without
  the gate.
- `deploy-api.sh` and `deploy-web.sh` keep working with the gate on: `/health` always passes, and `/`
  answers 200 with the gate page.
- The API that decides must keep running. If it does not answer, the browsers it decides for get a 500 page
  from nginx. Under `--test`, keep `mokaco-api-test` running, or run `--off` before you stop it (`/env/prod`
  still leaves test). Before deploying a production build without the gate (a revert), run `--off`.
  `--status` warns when the API that decides does not answer or cannot read its settings.
- During the `--test` trial production has no 97 yet, so `refresh-test-db.sh` brings back a copy without it.
  Apply 97 again with `apply-sql-test.sh` after each refresh.
- Enabling `test.hrms.mokanco.com.lb` (step 8) after `--all` leaves it outside the gate: run `--all` again.
  `--status` warns until you do.

**Locked out** (Google down, a wrong client ID):
```bash
bash ~/src/MokaCo.HRMS/deploy/google-gate-emergency-off.sh          # production's switch off, in SQL
bash ~/src/MokaCo.HRMS/deploy/google-gate-emergency-off.sh --test   # the test copy's switch
sudo bash ~/src/MokaCo.HRMS/deploy/enable-google-gate.sh --off      # and, if needed, the nginx part
```
The site opens with the normal login within 20 seconds. Under `--all` only production's switch counts, so
run it without `--test`. If `google-gate-emergency-off.sh` says 97 is not applied, the switch cannot help:
run `--off`.

## Never on test

- A real mail server or WhatsApp token. Once the test API has a channel, it queues mail for every closed request
  in the copy. To test e-mail, point `SmtpHost` at a local catcher such as Mailpit on 127.0.0.1.
- An address (`PullIp`) on a device that is a real terminal.
- The live merchant `MOKANDCO`, or production's JWT key.
- An `/iclock` location in the test site.
