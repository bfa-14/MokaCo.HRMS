# Table feedback on the website (mokanco-lb): the API's side

The QR table card's page (`mokanco.com.lb/qr-verdun`) ends in **"How was your visit?"**: 1 to 5 stars and an optional
line. The website POSTs the answer to the HRMS API, which stores it, e-mails it to the owner and shows it to staff in
HRMS. This file is the contract **as the API implements it** (HRMS script 132,
`MokaCo.HRMS.API/Controllers/PublicFeedbackController.cs`). Until the API answers, the site keeps its WhatsApp link.

## The call

```
POST https://mokanco.com.lb/api/public/feedback
Content-Type: application/json

{ "stars": 4, "text": "optional", "source": "qr-verdun" }

200 { "ok": true }
```

Same address as the booking calls: nginx on the website's server passes this one exact path to the API (see "nginx"
below), so the browser calls its own origin. Anonymous: no name, no phone, no token.

| Field | Rule |
|---|---|
| `stars` | Required. A whole number from 1 to 5 (`4.0` counts as 4; `"4"` as text does not). Anything else is `400 invalid_input`, `field: "stars"`. |
| `text` | Optional (a string or `null`). The API trims it, turns new lines, tabs and other spaces into one space, removes other control characters, the right-to-left override characters and half of a broken emoji (what `slice()` leaves when it cuts through one), collapses runs of spaces, and **cuts** it at 1000 characters (it never refuses a long text). Empty = no text. |
| `source` | Optional (a string or `null`). Trimmed, lower case, only `a-z`, `0-9`, `-` and `_` kept, at most 40 characters. Empty = `"unknown"`. Use one source per card (`qr-verdun`, later `qr-hamra`...): staff filter by it. |

Other fields are ignored. Property names are read in any case.

## Answers and refusals

Every refusal is `{ "error", "code" }` (and `"field"` for a 400). **Show `error` as it stands**: it is written for the
guest.

| HTTP | `code` | `error` (the exact sentence) | What the site does |
|---|---|---|---|
| 200 | | `{ "ok": true }` | thank-you |
| 400 | `invalid_input` | `Please choose from 1 to 5 stars.` (`field: "stars"`) | let the guest pick the stars |
| 400 | `invalid_input` | `Sorry, we could not read your feedback. Please try again.` (`field` null, or `"text"` / `"source"` when that one was not a string) | a bug on our side: show it |
| 429 | `rate_limited` | `Thank you! You have sent us several messages in a minute. Please wait a minute and try again.` | show it; header `Retry-After: 60` |
| 429 | `rate_limited` | `Thank you! We have already received a lot of feedback from you today. Please try again tomorrow.` | show it; header `Retry-After: 3600` |
| 503 | `unavailable` | `Sorry, we could not send your feedback right now.` | show the WhatsApp fallback |
| 401 | `unauthorized` | `Not allowed.` | not seen through nginx (see below) |

- **Send `Content-Type: application/json`** (a `charset` is fine). Any other content type - `text/plain`, a form,
  none - is the second 400, and so is a body that is not a JSON object (not JSON at all, not UTF-8, empty, more than
  16 KB). The content type is not a formality: nginx gives every request on this path the site's own `Origin`, so a
  `text/plain` form on another site, which a browser posts without asking first, would otherwise be accepted as ours.
  A JSON POST from another site needs the browser's preflight, which the API refuses.
- **503** means the database is down or does not have script 132 yet (also just after the API started while the
  database was down). The feedback was NOT stored: the WhatsApp link is the right answer.
- **401** comes from the same door as the booking API: the request must carry an `Origin` listed in the HRMS setting
  `BookingCorsOrigins` (or the server key `X-Booking-Key`). nginx sets `Origin: https://mokanco.com.lb` on this path,
  so the website does not meet it as long as that origin is in the setting; a direct call to the API from another
  origin does.
- Online booking being paused (`BookingWebsiteEnabled = 0`) does **not** stop feedback.

## Limits (per visitor address)

- **5 a minute**: the API's rate limiter (in memory). The sixth in a minute is the first 429.
- **20 in 24 hours**: counted in the database from the stored feedback, so a restart of the API does not reset it. The
  21st in any 24 hours from the same address is the second 429. Another address is not affected.

The address is the visitor's real one (nginx sends it as `X-Forwarded-For`; the API trusts that header only from
nginx on the same machine). It is **never stored and never logged**: the database keeps only a keyed hash of it
(HMAC-SHA256 with a key derived from the server's own secret), which is useless anywhere else.

## What happens to a feedback

In one database transaction (`booking.usp_WebsiteFeedback_Add`):

1. A row in `booking.WEBSITE_FEEDBACK`: stars, the cleaned text, the source, the time (UTC), the address hash.
2. One e-mail per address of the HRMS setting **FeedbackEmailTo** (Settings > Advanced > Booking; one or more
   addresses separated by `;` or `,`, at most 200 characters in all; empty = stored only, no e-mail; it starts as
   `noreply@mokanco.com.lb` until the owner changes it). The mail is queued in the outbox and sent by the API's e-mail worker within a minute, **from the bookings
   mailbox** (`BookingFromEmail`, `bookings@mokanco.com.lb`), as booking mail is. The guest never waits for the mail
   server; a mail that fails is retried by the worker and never turns into an error for the guest.

The mail (plain text):

```
Subject: Table feedback · 4/5 · qr-verdun

Stars:  4/5
Says:   Lovely flat white
Where:  qr-verdun
When:   2026-11-26 14:32 (Beirut)
```

`Says:` is `—` when there is no text. On the **test system** (any API that is not the production one) the subject
starts with `[TEST] `, and the test system writes only to its test recipients (Settings > Notifications, the mail
guard), whatever FeedbackEmailTo says.

## Staff side (HRMS)

HRMS shows it on **Bookings > Table feedback**, from `GET /api/feedback?from=2026-11-01&to=2026-11-30&source=&stars=`
with the permission **FEEDBACK_VIEW** ("View table feedback", card Booking on Security > Role permissions; the Owner and
the Admin always hold it). `from` and `to` are Beirut days of the years 2000 to 2100, both included, at most 366 days;
`source` and `stars` filter.

```json
{
  "items": [ { "id": 1, "stars": 4, "text": "Lovely flat white", "source": "qr-verdun", "createdUtc": "2026-11-26T12:32:00Z" } ],
  "summary": { "count": 12, "average": 4.25, "byStars": { "1": 0, "2": 1, "3": 1, "4": 4, "5": 6 } },
  "sources": [ "qr-verdun" ],
  "truncated": false
}
```

Newest first, at most 2000 rows (`truncated: true` when more matched); the summary counts the whole filtered period;
`sources` is every source ever stored. `average` is `null` when the period has none. Never the address hash.

## nginx (HRMS `deploy/deploy-site.sh`)

The website's nginx site passes only the public booking paths to the API. Script 132's deploy adds this one exact
path. Once the API with script 132 is deployed, run the script **from the synced HRMS copy** on the VM:
`bash ~/src/MokaCo.HRMS/deploy/deploy-site.sh` (a `~/deploy-site.sh` in the home folder is an older copy nothing
updates, and writes the site without this path). The script also rebuilds the website from `~/src/mokanco-lb`, so
sync that copy first: an outdated one would put an older website back. Then check, on the VM: the call below must
answer 400 `invalid_input` (no stars, nothing stored); a 404 means nginx still lacks the path.

```bash
curl --resolve mokanco.com.lb:443:127.0.0.1 -sk -X POST https://mokanco.com.lb/api/public/feedback \
     -H 'Content-Type: application/json' -d '{}'
```

The block it writes:

```nginx
location = /api/public/feedback {
    proxy_pass           http://127.0.0.1:5078;
    proxy_http_version   1.1;
    client_max_body_size 16k;
    proxy_set_header     Host              $host;
    proxy_set_header     Origin            https://mokanco.com.lb;
    proxy_set_header     X-Forwarded-For   $mokaco_client_ip;
    proxy_set_header     X-Forwarded-Proto $mokaco_proto;
}
```

A body over 16 KB is refused by nginx itself (413). The site's Content-Security-Policy already allows it
(`connect-src 'self'`).

## Checking it with curl

On the VM, through nginx (works before DNS):

```bash
R=(--resolve mokanco.com.lb:443:127.0.0.1 -sk)
# a feedback: 200 {"ok":true}
curl "${R[@]}" -X POST https://mokanco.com.lb/api/public/feedback \
     -H 'Content-Type: application/json' -d '{"stars":5,"text":"curl check","source":"qr-test"}'
# no stars: 400 {"error":"Please choose from 1 to 5 stars.","code":"invalid_input","field":"stars"}
curl "${R[@]}" -X POST https://mokanco.com.lb/api/public/feedback -H 'Content-Type: application/json' -d '{"text":"x"}'
# not JSON: 400 invalid_input
curl "${R[@]}" -X POST https://mokanco.com.lb/api/public/feedback -H 'Content-Type: application/json' -d 'hello'
# not application/json (what another site's form would send): 400 invalid_input, nothing stored
curl "${R[@]}" -X POST https://mokanco.com.lb/api/public/feedback -H 'Content-Type: text/plain' -d '{"stars":5}'
# the limit counts every request, refused ones too: the four above used four of this minute's five, so wait a minute
sleep 60
# then five go through and the sixth in the minute is 429 rate_limited with Retry-After: 60: 200 200 200 200 200 429
for i in 1 2 3 4 5 6; do curl "${R[@]}" -o /dev/null -w '%{http_code} ' -X POST https://mokanco.com.lb/api/public/feedback \
     -H 'Content-Type: application/json' -d '{"stars":4,"source":"qr-test"}'; done; echo
```

Every accepted check (each 200) stores a feedback and, while FeedbackEmailTo is filled, mails it: use
`"source":"qr-test"` so staff can tell them apart. The 400s and the 429 store nothing; only a stored feedback counts
toward the address's 20 a day. Directly against the API on the VM (no nginx) add
`-H 'Origin: https://mokanco.com.lb'`, or the answer is 401.
