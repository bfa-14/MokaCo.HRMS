# Preparing the ERP merge: read-only exports and backup checks

The HRMS moves into SIS (plan: `docs/plans/ERP_PLAN.md` in the SIS backend repository, phase 0). These are the
commands the owner runs **on the VM**. All of them only read production. Nothing here changes the HRMS, SIS, Caddy,
nginx or the firewall, and nothing restarts.

| File | What it gives | Personal data |
|---|---|---|
| `hrms-live-figures.sql` | `docs/HRMS_FOR_ERP_PLAN.md` Appendix E: row counts, first and last dates, use per month, which switches are on | none: counts, dates, codes |
| `hrms-live-structure.sql` | the whole database structure with the full text of every procedure, function, view and trigger, no data | none expected (see step 3) |
| `hrms-live-setup.sql` | settings, roles and permissions, leave types and tiers, approval tiers, NSSF, tax, component types, request types and their chains, holidays, SIS branch matching | no person; company policy figures (tier salary bands, NSSF, tax, leave days); secrets and contact details masked |
| `restore-check.sql` | after a restore: the copy's row count per table against the live database | none: counts |

## 1. Get the scripts and type the SQL password once

```bash
bash ~/src-test/MokaCo.HRMS/deploy/fetch-code.sh test     # branch dev -> ~/src-test (only the code folder; the test site is unchanged)
S=~/src-test/MokaCo.HRMS/deploy/erp
mkdir -p ~/erp-export && chmod 700 ~/erp-export && cd ~/erp-export
read -rsp "SQL password for sa: " SQLCMDPASSWORD; echo; export SQLCMDPASSWORD
Q="/opt/mssql-tools18/bin/sqlcmd -S 127.0.0.1 -U sa -C -d MokaCo_HRMS"
$Q -Q "SELECT DB_NAME();"                                   # must print MokaCo_HRMS
```

If it says `Login failed`, **stop and ask Reda**; do not try again (house rule). The password stays in this shell only
(step 5 removes it); it is never written to a file.

## 2. Appendix E figures

```bash
$Q -W -s "|" -i $S/hrms-live-figures.sql -o hrms-live-figures.txt
```

No `-b`: a section that fails does not stop the others. A line `not in this database: ...` or a
`Msg 207 ... Invalid column name` is an answer (production differs from the repository there), not a failure.

## 3. The structure, with procedure bodies, no data

```bash
$Q -y 0 -f o:65001 -i $S/hrms-live-structure.sql -o hrms-structure-prod.sql
tail -1 hrms-structure-prod.sql                            # "/* End: N tables, ... procedures ... */"
grep -c "^Msg" hrms-structure-prod.sql                     # must be 0
grep -n -E "@[A-Za-z0-9-]+\.[A-Za-z]|[0-9]{8}" hrms-structure-prod.sql | head   # e-mails / long numbers written inside procedures
```

Procedure texts are code, but production holds procedures the repository never had (a data repair can contain an
e-mail or a phone number). Look at what the last command finds before passing the file on.

## 4. The live set-up

```bash
$Q -W -s "|" -i $S/hrms-live-setup.sql -o hrms-live-setup.txt
grep -c "^Msg" hrms-live-setup.txt                         # a few "Invalid column name" are answers, see step 2
```

## 5. Finish and copy the files to your laptop

```bash
unset SQLCMDPASSWORD
ls -lh ~/erp-export
```

On the laptop: `rsync -avP mokanco-vm:erp-export/ ~/erp-export/`. Read the three files once before giving them to
the merge session. They hold no password, key, name, phone or salary of a person.

## 6. Are the backups and the employee documents copied off the server?

**The database.** A nightly backup runs at 02:30 UTC (`deploy/install-db-backup.sh`): checked, verified, 14 days kept
in `/var/opt/mssql/backup`, with a copy in `/var/backups/mokaco` that the `user` account can read.

```bash
systemctl list-timers mokaco-db-backup.timer --no-pager          # last and next run
sudo journalctl -u mokaco-db-backup -n 12 --no-pager -o cat      # last run: "verified: <size>"
sudo ls -lht /var/opt/mssql/backup | head -5
ls -lht /var/backups/mokaco | head -5
df -h /var/opt/mssql                                             # free space
```

**Off the server: nothing on the server sends them anywhere.** The script only leaves the copy for someone to pull.
Check on the laptop (or wherever the pulls go): `ls -lt ~/mokanco-backups | head`. If the newest file there is not from
the last day or two, the backups are **not** off the server. Pull now: `rsync -avP mokanco-vm:/var/backups/mokaco/ ~/mokanco-backups/`.

**The employee documents** (Documents page) are files in `/var/lib/mokaco/documents`, not in the database
backup. From the backup program's v3 (installed by `deploy/update-prod.sh`), the same nightly job copies them to
`/var/backups/mokaco/documents_<date>.tar.gz` whenever a document was added, changed or removed, and the same `rsync`
pulls them.

```bash
sudo grep -m1 '^# mokaco-db-backup v' /usr/local/sbin/mokaco-db-backup   # must say v3
sudo journalctl -u mokaco-db-backup -n 12 --no-pager -o cat | grep documents
ls -lht /var/backups/mokaco/documents_* | head -3
sudo du -sh /var/lib/mokaco/documents                                    # the folder itself
```

**The server key.** `/etc/mokaco/api.env` holds the key that opens the payment gateway keys and the SIS sign-in saved
in the database. A backup restored on another server cannot open them without it. Keep one copy in a private, safe
place, never in chat or GitHub. The ERP does not need it: SIS gets the keys typed again.

## 7. Try one restore, on the test copy

This replaces whatever is in `MokaCo_HRMS_Test` (the test site's database) with a nightly backup, made safe in
the same run: no e-mail or WhatsApp, no terminals, no website bookings, SIS link off and its sign-in removed.
Production is only read.

```bash
sudo sh -c 'ls -lt /var/opt/mssql/backup/MokaCo_HRMS_2*.bak | head -3'   # pick last night's file
sudo bash ~/src-test/MokaCo.HRMS/deploy/test-env/refresh-test-db.sh /var/opt/mssql/backup/MokaCo_HRMS_<date>_<time>.bak
bash ~/src-test/MokaCo.HRMS/deploy/test-env/update-test.sh        # the scripts the copy lacks, then starts the test API
curl -s http://127.0.0.1:5079/health                               # "environment":"Staging" and "schema":"ok"
/opt/mssql-tools18/bin/sqlcmd -S 127.0.0.1 -U sa -C -W -s "|" \
    -v LIVE=MokaCo_HRMS COPY=MokaCo_HRMS_Test -i ~/src-test/MokaCo.HRMS/deploy/erp/restore-check.sql
```

`refresh-test-db.sh` asks the SQL password and asks before replacing. Both scripts stop with the reason if something
is wrong. In the last command's list, these are normal: rows added since the backup, `security.REFRESH_TOKEN` and
`booking.GATEWAY_CONFIG` (emptied by the safety step), and tables only in the copy (scripts the test side has).
**A table missing from the copy, or much smaller, is not.** To prove the off-server copy too, copy that file from the
laptop back into `/var/opt/mssql/backup/` and restore it the same way.
