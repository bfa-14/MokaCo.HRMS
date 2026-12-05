# The SIS link: what the HRMS sends to SIS, when, and what you see

SIS is the company's invoicing and stock system. The HRMS sends it two things: each approved **payroll run** (as
expenses), and, when you switch it on, the **room bookings** (as income). The HRMS only uses SIS's own web pages for
programs (its API), signed in as a SIS user made for this. Nothing else in SIS is changed by the HRMS.

Everything below is on **Settings > SIS link** (Owner and Admin: permission "SIS link").

## 1. Before anything is sent

1. In SIS, a dedicated SIS user for the HRMS, with these rights, on **all branches**:
   - **Expenses.View** and **Expenses.Post**: to send payroll as expenses and to look for what was already sent;
   - **Controls.BackDate**: payroll is dated the last day of its month, which is usually a day or two before it is sent;
   - **Branches.View**: to read every SIS branch for the matching below (without it the page shows only the branches
     the SIS user may post to, and says so);
   - for the bookings (SIS v33): the rights SIS's booking routes need, most likely the sales invoice, customer payment
     and customer rights (SalesInvoices.\*, CustomerPayments.\*, Customers.\*), and Controls.BackDate for a booking or
     payment dated before SIS's day. **To confirm with SIS v33.**
   - When setting its password, untick "Ask them to choose their own password".
2. In SIS, the **Expenses** module switched on for the company, and the expense category **Salaries** active.
3. For the bookings: in SIS, a payment method **"Whish"** (type Other). SIS has none by default; the SIS administrator
   adds it. The other HRMS payment methods go to SIS's methods of the same name ("Card (MPGS)" goes to "Card"); you can
   change that on the SIS link page.
4. On the SIS link page: the SIS user (typed once, stored encrypted, never shown again), the company, then
   **Test connection**, then switch the link on.

## 2. Branches

Each HRMS branch must be **matched** with its SIS branch (**Branches** on the SIS link page):
- the page shows the HRMS branches beside SIS's and proposes a match where the name or the code is the same (ignoring
  capitals and spaces); you choose the others. A branch can be matched with SIS's head office ("Head office");
- **Employees with no branch go to**: where the cost of staff with no branch is sent. It is used only for them;
- **Bring the branches from SIS** creates in HRMS the SIS branches it lacks (not the head office) and matches them.

**An HRMS branch that is not matched is not sent.** The run says "Match the branch <name> with SIS first." Staff with
no branch, when "Employees with no branch go to" is not chosen, are not sent either: "Give a branch to <names>, or
choose where employees with no branch go." Every row sent to SIS carries the SIS branch's code.

## 3. Payroll

**What**: one expense per SIS branch = what the run costs the company for the staff of the HRMS branches matched with
it (earnings without tips and expense refunds, minus deductions without the employee's NSSF, income tax and advance
repayments, plus the employer's NSSF and end of service), in USD, to the cent. A row of 0 or less is shown, not sent.
Each expense carries the reference `HRMS-RUN-<run>-<yyyyMM>-<SIS branch>`; it never changes between tries.

**When**: right after the Owner approves the run. If the HRMS was restarted at that moment (every update restarts it),
it sends the run by itself within 5 minutes of starting again, but only for runs approved after this version was
installed: an older run is never sent by itself (its salaries may have been typed into SIS by hand).

**Dated**: the last day of the payroll month (a supplemental run: the day it was approved), never after SIS's day. Or,
if you choose it, the day it is sent.

**Every send is checked first**: SIS checks the rows without saving anything, then saves them all together or none.
The HRMS also looks in SIS for the run's reference first, so a run is never posted twice.

On the payroll run page:
- **Not posted to SIS**, with SIS's own words for each row, whenever the run is approved and not posted (a run with
  nothing to post - every branch's total is 0 or less, for example only an expense refund - is settled: it is not
  counted and offers no Send again);
- **Check with SIS**: SIS checks the rows now and says, row by row, whether it would take them. Nothing is saved;
- **Send again**: sends the run (it asks first). If the expenses are already in SIS, the run is marked posted and
  nothing is sent again;
- **Posted** with the SIS expense numbers (EXP-...).

## 4. Bookings (switched off until you switch "Send bookings to SIS" on)

SIS takes bookings from its version 33. Until SIS has them, every booking waits with "SIS does not have bookings yet"
and the HRMS asks SIS again once an hour; nothing is lost and nothing else is sent meanwhile.

On the SIS link page, **Bookings**:
- **Send bookings to SIS** (off by default). The day you first switch it on is kept: only bookings **created from that
  day** are ever sent. Switching it off pauses the sending; switched on again, the bookings made meanwhile are sent too.
- **Bookings belong to**: the HRMS branch of a booking whose room has no branch of its own; and each **room's branch**.
  The branch is then matched with SIS like payroll (section 2).
- **Payment methods**: the SIS payment method each HRMS method is sent as. By default the same name, and the website's
  card ("Card (MPGS)") goes to SIS's "Card". SIS has no "Whish" method of its own: the SIS administrator adds one
  (type Other) before Whish payments can be sent.

What happens, by itself, every minute (nothing is lost when the HRMS restarts: it looks at the bookings themselves):
- **What**: a booking is sent once it is **Confirmed** or **Completed**, about two minutes after the HRMS first sees it
  confirmed (so that a payment taken at the desk
  right after a booking goes with it). It goes as income with its **MC- reference** (SIS's key for it), the guest's name
  and phone, "Room hire: <room>, <day> <from>-<to>, <n> guests", its total and currency, on its branch's SIS **code**,
  dated **the day it was confirmed** (never after SIS's day; an earlier day needs the SIS user's back-dating right).
  SIS checks it first without saving anything; it counts as sent only when SIS says it saved it, or that it already has
  this booking (then nothing is sent twice).
- **Payments**: the first payment recorded before the booking is sent goes **with** it (only a payment that really was
  in the invoice's row is shown "Sent with the invoice"); the others, and every later one, follow one by one, each with its payment method, amount, day and reference. For Whish the reference is the **Whish
  transaction number**: staff must type it for a Whish payment or refund at the desk ("Enter the Whish transaction
  number."), a number already recorded on another payment is refused (naming that booking), and a deposit paid on the
  website carries its Whish order number (MC-XXXXXXXX-A1).
- **Cancelled after it was sent**: SIS cancels the invoice, with the cancellation's reason (after the payments still to
  send). **A booking cancelled before it was ever sent is never sent**, nor one cancelled while it waited after a lost
  answer when SIS's check shows SIS does not have it ("Cancelled before it reached SIS (SIS does not have it): nothing
  more is sent.").
- **No-show**: a booking the HRMS already saw confirmed keeps its invoice when it is marked a no-show; a no-show is also
  sent when it is known to have been confirmed (a staff booking, or one an online payment confirmed). A website booking
  marked a no-show while it was still waiting for confirmation was never confirmed: it is **never sent** ("Not sent: it
  was marked a no-show without being confirmed, so there is nothing to invoice.").
- **Not sent** (points to confirm with SIS v33): a **no-show** sends nothing more after its invoice (the invoice
  stays); **refunds** are not sent (SIS has no way to receive them yet): record them in SIS by hand.
- **Not ready**: a booking whose branch is not matched waits with "Match the branch <name> with SIS first."; with no
  branch at all, "Choose the branch of bookings on the SIS link page." It goes by itself once that is fixed.

In the booking (Bookings, the booking's panel): its SIS state - **Not sent** / **Waiting** (and why: "SIS does not have
bookings yet", the link is off, ...) / **Posted INV-...** with each payment's own number (or "sent with the invoice") /
**Refused: SIS's own words** / **Answer lost: check the payment in SIS before sending it again** - with **Send again**
(SIS link permission, or the booking management permission) and **Check with SIS** (SIS checks the booking now and says
whether it would take it; nothing is saved). The payment lines show "Whish · <number>".

When SIS's answer is lost (no answer, a server error): the booking, or its cancel, is sent again by itself after 3
minutes (SIS skips a booking it already has). **A payment whose answer is lost is never sent again by itself** (SIS
could record it twice): look in SIS first; Send again then asks you to confirm you checked, and sends it (also the
payment meant to go with an invoice SIS already had: it then goes on its own). A refusal by SIS waits for a
person: fix what SIS says, then Send again.

A test copy of the live database comes with "Send bookings to SIS" off, and its first day moved to the day after the
copy, so no booking taken on the live system is ever sent from the test system.

## 5. Nothing is silent

- **Last sends** (on the SIS link page): every send to SIS, checks included - when, what (payroll run or booking),
  the result and SIS's own words.
- **Not posted to SIS: N payroll run(s), M booking(s)**, each with a link to it.
- For the administrator: `deploy/check-sis.sql` reads (and changes nothing) why each of the last payroll runs did or did
  not reach SIS.

The states of a send: **Saved** (SIS saved it), **Not saved** (SIS checked it, or saved nothing without a reason),
**Refused** (SIS said no, with its words), **Not available** (SIS lacks it, or the module is off), **Lost** (no answer
came back: the HRMS looks in SIS before sending again), **Error** (the HRMS itself failed; nothing reached SIS).
