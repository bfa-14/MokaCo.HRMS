# HRMS changes since the ERP plan

Every change to the HRMS made after the description the ERP plan was built from (`docs/HRMS_FOR_ERP_PLAN.md` and
`docs/HRMS_SCHEMA.sql`, 4 December 2026). The ERP merge session reads this file at every phase and ports what touches
the area it works on.

**Rules for this file.**
- From 5 December 2026 the HRMS takes fixes only; new HR features are built in SIS.
- One line per change to a rule, a table, a procedure, a setting or a screen, committed in the same commit as the
  change. The area key is the one used in `docs/HRMS_FOR_ERP_PLAN.md` (header table: `HR_PEOPLE`, `ATT_INGEST`,
  `ATT_DAILY`, `ATT_ROSTER`, `LEAVE_TIME_REQ`, `WORKFLOW_ENGINE`, `REQ_MONEY`, `PAYROLL`, `BOOKING_CORE`, `BOOKING_PAY`,
  `SIS_LINK`, `REPORTS`, `CORE_SETTINGS_NOTIF`, `SECURITY`, `MISC_UI`, `TECH_OPS`, `DATA`).
- "Released" says where the change is: `dev` (the test site) or `main` (production code). A database script reaches
  production's database only when the owner runs `deploy/update-prod.sh`.
- When an answer to the merge corrects `docs/HRMS_FOR_ERP_PLAN.md`, the correction is listed here too.
- No names, phone numbers, salaries, passwords or keys.

## Where things stood on 4 December 2026 (the plan's starting point)

| Repository | `main` (production code) | `dev` (test site) |
|---|---|---|
| API (`MokaCo.HRMS`) | `e04c522`: numbered scripts through 131 | `48e3786`: adds 132 (table feedback from the website) and 133 (SIS link: every send kept and never silent, branches matched, bookings to SIS) |
| Web (`mokaco-web-mantine`) | `acf1f01a` | `ae8d79c7`: the Table feedback page and the SIS link screens of 133 |

Both `dev` additions are described in `docs/HRMS_FOR_ERP_PLAN.md`; they went to `main` on 5 December (below). Whether
production's database has script 131 is not confirmed (`docs/HRMS_FOR_ERP_PLAN.md` §12.1 question 3;
`deploy/check-scripts.sql` answers it).

## Changes

| Date | Area | What changed | Script or file | Released |
|---|---|---|---|---|
| 2026-12-05 | TECH_OPS | The nightly backup (program v3) also copies the employee documents folder (files on disk, not in the database backup) to `/var/backups/mokaco/documents_<date>.tar.gz` when it changed; copies older than 14 days are removed, never the newest. `update-prod.sh` installs v3 in place of v2. Nothing sends backups off the VM (correction of the handoff, which said it did). No rule, table, procedure, setting or screen changed. | `deploy/install-db-backup.sh`, `deploy/update-prod.sh` | `main` |
| 2026-12-05 | SIS_LINK, BOOKING_CORE | Released to production code: scripts 132 (table feedback) and 133 (SIS link: every send kept, branches matched, bookings to SIS, off until switched on), as described in `docs/HRMS_FOR_ERP_PLAN.md`. Nothing new: the release of what was on `dev` on 4 December. | `docs/132_*.sql`, `docs/133_*.sql` and their API / web code | `main` |
| 2026-12-08 | CORE_SETTINGS_NOTIF | Asked by the owner by name (a new rule, not a fix). Two settings, Settings > Preferences, bool, created `false`: `ListsShowLeavers` (true = people who have left are listed again in the roster, Daily attendance and the employee dropdowns) and `ListsShowExempt` (true = people set to "No salary, attendance or roster", the owner, are listed again; they still get no roster, attendance day or payslip). `GET /api/settings/ui` gives both to every signed-in user (`listsShowLeavers`, `listsShowExempt`); the Settings page shows them as switches and a save refreshes the lists at once. Already so, unchanged: the employee list never returns a removed person; payroll pays only the days a person was employed and never an exempt person. | `docs/134_lists_leave_out_leavers.sql`, `SettingsController.cs`, `Model/Core/Setting.cs`; web `src/types/settings.ts`, `src/settings/*`, `SettingsPage.tsx`, `SystemSettingRow.tsx` | `main` |
| 2026-12-08 | ATT_ROSTER | The roster grid lists only people employed on at least one day of the month shown and not exempt (unless the settings above say otherwise); anyone with a saved or draft cell of the month always stays. The "Shift leaders" card leaves out people removed, whose last day is before today (Beirut) or exempt (new `hr.usp_Employee_GetGoneIds`; filtered in the API because `usp_AutoRoster_GetLeaders` is script 123's): a removed stored leader made the card impossible to save ("Somebody on the shift leaders list was not found"). The planner's own read of the leaders is unchanged. | `docs/134_*.sql`, `AutoRosterService.cs`, `AutoRosterRepository.cs`, `Repository/HR/GoneEmployees.cs`; web `RosterPage.tsx`, `src/hr/listPeople.ts` | `main` |
| 2026-12-08 | ATT_DAILY, ATT_INGEST, REPORTS | Daily attendance's people: employed on a day of the range shown and not exempt (the chosen person and anyone with a row in the range stay). Devices (PIN enrolment): people not gone before today (the owner stays: he is enrolled). Leave balance report's dropdown: employed between 1 January and the end of the "as of" month, not exempt. All follow the two settings. | web `DailyAttendancePage.tsx`, `DevicesPage.tsx`, `LeaveBalanceReportPage.tsx` | `main` |
| 2026-12-08 | WORKFLOW_ENGINE, LEAVE_TIME_REQ, REQ_MONEY | "Raise for somebody else": people not gone before today and not exempt (a SEPARATION also lists people who left, for their settlement; the caller and the chosen person stay). Branch managers: people not gone before today (the owner stays; the current manager stays). A tip split's "Add participant" never offers an exempt person. Swap partners (`GET /api/employees/{id}/swap-counterparts`) leave exempt people out in the API (`hr.usp_Employee_GetSwapCounterparts` is script 106's); the requester's own row stays. | `EmployeeRepository.cs`; web `newRequestShared.ts`, `BranchManagersPage.tsx`, `DecidePopup.tsx` | `main` |
| 2026-12-08 | PAYROLL | "Add for all employees" (`POST /api/payroll/adjustments/bulk`) no longer leaves a row for exempt people: in one transaction the API reads the last adjustment id (`payroll.usp_Adjustment_GetLastId`), calls production's `usp_Adjustment_CreateBulk` (unchanged) and deletes the rows that call made for exempt people (`payroll.usp_Adjustment_DropExemptBulk`: same component, period, reason and creator, not applied, no request, no run corrected); the count shown is lowered by them. Deploy guard marker: `payroll.usp_Adjustment_DropExemptBulk` (`Scripts.Required`, `deploy/check-scripts.sql`). | `docs/134_*.sql`, `PayrollRepository.cs`, `Common/Scripts.cs`, `deploy/check-scripts.sql` | `main` |

## Also added, nothing to port

Files that change nothing in the running HRMS (no rule, table, procedure, setting or screen).

| Date | What | Files | Released |
|---|---|---|---|
| 2026-12-05 | The description the plan was built from, now kept in the repository so its corrections are tracked | `docs/HRMS_FOR_ERP_PLAN.md`, `docs/HRMS_SCHEMA.sql` | `main` |
| 2026-12-05 | Read-only exports for phase 0 (Appendix E figures, the live structure with procedure bodies, the live set-up), a restore check, and the owner's commands, including the backup and documents checks | `deploy/erp/` | `main` |
