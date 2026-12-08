namespace MokaCo.HRMS.Repository.Common;

/// <summary>
/// A numbered script and an object that only it creates, late in the script. Scripts are applied with
/// sqlcmd -b (it stops at the first error), so the object is there once the script has run. Only it, in
/// production too: never an object the script merely redefines (production carries procedures the repo
/// never had; see Scripts.Required, 99).
/// </summary>
public sealed record ScriptMarker(string Script, string Object);

/// <summary>The numbered scripts whose absence the API survives (<see cref="MissingScriptException"/>), by the path an operator applies.</summary>
public static class Scripts
{
    /// <summary>
    /// QA3 unit G: session stamps, the checked token procedures, ending sessions, clearing login
    /// failures, the caller scope for summaries and reports.
    /// </summary>
    public const string Security105 = "docs/105_qa3_security.sql";

    /// <summary>
    /// Days with punches that the approved roster does not know: the list, the decision, the two
    /// permissions and the eighth payroll-readiness count. Without it the readiness reads fall back to
    /// script 103's answer and the list to script 87's (nothing can be decided).
    /// </summary>
    public const string Unrostered108 = "docs/108_unrostered_days.sql";
    public const string PayslipShortDays109 = "docs/109_payslip_short_days.sql";
    public const string DayReports110 = "docs/110_day_reports.sql";
    public const string BookingPermissions111 = "docs/111_booking_rooms_report_permissions.sql";
    /// <summary>The Worked time report's calendar: who was employed which day, in which branch, and the holidays.</summary>
    public const string WorkedTime113 = "docs/113_worked_time_report.sql";
    /// <summary>The Worked time report counts the days missing from an approved roster, measured from their punches.</summary>
    public const string WorkedTimePunchDays114 = "docs/114_worked_time_punch_days.sql";
    /// <summary>The drink recipes: the book an admin uploads, stored in the database, and its two permissions.</summary>
    public const string RecipeBook115 = "docs/115_recipe_book.sql";
    /// <summary>The auto-roster's fixed rotation: the branch's start date and shifts, and each person's line.</summary>
    public const string RosterRotation116 = "docs/116_roster_rotation.sql";

    /// <summary>Shift hours by date (attendance.SHIFT_HOURS), the day's length from its shift, the setting StandardWorkDayHours removed.</summary>
    public const string ShiftHours117 = "docs/117_shift_hours_by_date.sql";

    /// <summary>Whish as a second way to pay the booking deposit: the attempt id, the payer's phone, the switch.</summary>
    public const string BookingWhish118 = "docs/118_booking_whish.sql";

    /// <summary>The gateways' keys and mode (encrypted, entered in HRMS), the payment log, the payments page, the gateway tests.</summary>
    public const string PaymentGateways119 = "docs/119_payment_gateways.sql";

    /// <summary>A website booking that must be paid online starts Pending whatever BookingAutoConfirm says: its payment confirms it.</summary>
    public const string DepositBeforeConfirm120 = "docs/120_booking_deposit_before_confirm.sql";

    /// <summary>A booking waiting for its online deposit is held from creation, announced only when paid, released when not.</summary>
    public const string UnpaidNeverStays121 = "docs/121_booking_unpaid_never_stays.sql";

    /// <summary>The shift change log (who changed a shift's hours, name or active, from what to what, and when), kept for good.</summary>
    public const string ShiftChangeLog122 = "docs/122_shift_change_log.sql";

    /// <summary>
    /// The auto-roster's shift leaders for every method (the branch's own list beside the rotation's Lead 1 / Lead 2),
    /// the shifts' dated hours over the planning window, and the setting RosterNewHireSixDayMonths.
    /// </summary>
    public const string RosterLeaders123 = "docs/123_roster_leaders.sql";

    /// <summary>
    /// "No salary, attendance or roster" (hr.EMPLOYEE.IsExempt): the setting, its permission EMP_EXEMPT_SET, the change log,
    /// and the writers and readers that leave such a person out (no roster, no attendance day, no payslip). The API also
    /// calls payroll.usp_PayrollRun_DropExemptPayslips right after the supplemental generator (production's own).
    /// </summary>
    public const string OwnerExemption124 = "docs/124_owner_exemption.sql";

    /// <summary>
    /// Rebuild a past month's roster from attendance (the owner's action, permission ROSTER_REBUILD): the plan, its
    /// preview, the commit that writes it, logs it and approves the month, and the finish that derives the days again.
    /// </summary>
    public const string RosterRebuild125 = "docs/125_roster_rebuild_from_attendance.sql";

    /// <summary>
    /// The Owner and Admin roles always hold every permission: the checks in the database read
    /// security.vw_RolePermissionEffective, and what a role grants is saved by security.usp_Role_SavePermissions, which
    /// refuses the two; only the Owner gives or takes the Owner role (security.usp_User_AssertOwnerRoleChange). Without
    /// it the API still gives the two every permission (the token's full-access claim), saves a role's permissions with
    /// the replace from before it, and lets whoever manages users give the Owner role, as before.
    /// </summary>
    public const string OwnerAdminFullAccess126 = "docs/126_owner_admin_full_access.sql";

    /// <summary>
    /// Each approved payroll run posted to the SIS expenses: the SIS link (settings, encrypted SIS user, branch map, the
    /// testing site's database key, a refused password's block), the run's employment cost per branch, the posting log,
    /// the permission SIS_LINK_ADMIN.
    /// </summary>
    public const string SisPayrollPosting127 = "docs/127_sis_payroll_posting.sql";

    /// <summary>
    /// Full salary or attendance per payroll run and per person, and payslip lines edited by hand before the Owner approves:
    /// the pay basis tables, the line edits and their insert-only record, the permissions PAYROLL_BASIS_SET and
    /// PAYROLL_LINE_EDIT, Generate, Approve, readiness and the fingerprints redefined, the readers of the changes.
    /// </summary>
    public const string PayBasisLineEdits128 = "docs/128_pay_basis_and_line_edits.sql";

    /// <summary>Script 128's marker, also asked on the connection before Approve is sent @ExpectedGeneratedAt.</summary>
    public const string PayBasisLineEdits128Marker = "payroll.usp_LineEdit_GetForPayslip";

    /// <summary>
    /// Script 128 polished: the readiness counts of each person a run pays (the run's people before the first Generate, the
    /// pay basis dialog's warning, the readiness refusal naming who holds a run back), a run that reads out of date not sent
    /// to review, and Approve's sentence for a run regenerated after the Owner's list was read.
    /// </summary>
    public const string PayBasisPolish130 = "docs/130_pay_basis_polish.sql";

    /// <summary>
    /// Punches on the right day: a punch placed on its own day or the day before and read as an IN, an OUT or not at all
    /// (attendance.PUNCH_PLACEMENT, a block in production's fn_AttributedWorkDate, fn_DayPunchRoles), the automatic rule
    /// (off until the setting PunchAutoFrom is filled), the "Check the punches" anomaly that holds overtime, giving a manual
    /// day back to the machine, a time out the next morning, and the processor wrapped (usp_Attendance_ProcessPunches).
    /// </summary>
    public const string PunchPlacement131 = "docs/131_punch_placement.sql";

    /// <summary>
    /// Table feedback from the website (the QR card's "How was your visit?"): booking.WEBSITE_FEEDBACK, the day limit per
    /// address hash, the mail queued to the setting FeedbackEmailTo through the bookings mailbox, the staff list and its
    /// permission FEEDBACK_VIEW. Without it POST /api/public/feedback answers 503 unavailable (the website then offers
    /// WhatsApp) and the staff list 503.
    /// </summary>
    public const string WebsiteFeedback132 = "docs/132_website_feedback.sql";

    /// <summary>
    /// A send to SIS is never silent: schema sis, the send log (one row per POST of data to SIS, dry runs included), SIS's
    /// answer per row of a payroll posting, the branch map with SIS's codes ("Employees with no branch go to" only for staff
    /// with no branch), the payroll sweep after a restart, the summary of Settings > SIS link - and the bookings sent to SIS
    /// as income (booking.SIS_BOOKING / SIS_BOOKING_PAYMENT, the rooms' branches, the payment method map, the Whish
    /// transaction number with its trigger). Without it the payroll posting works as before (no log, no per-row answers),
    /// bookings are not sent, a Whish payment needs no number, and the new pages answer 503.
    /// </summary>
    public const string SisSends133 = "docs/133_sis_sends_branches_bookings.sql";

    /// <summary>
    /// People who left, people removed and the owner left out of the lists: the two settings (ListsShowLeavers,
    /// ListsShowExempt), who is gone (the shift leaders card) and "Add for all employees" without exempt people.
    /// </summary>
    public const string ListsLeaveOut134 = "docs/134_lists_leave_out_leavers.sql";

    /// <summary>
    /// QA3 DEPLOY GUARD: every numbered script this build of the API calls, in apply order, each with the
    /// object it is checked by. SchemaCheck looks for them at startup; while one is missing the log names
    /// it and /health says "schema":"behind" (deploy-test.sh refuses that, deploy-api.sh warns). A new
    /// numbered script whose procedures the API calls goes on this list in the same commit. Markers are
    /// procedures: OBJECT_ID shows a login only what it holds a permission on, and the API's login executes.
    /// </summary>
    public static readonly IReadOnlyList<ScriptMarker> Required =
    [
        new("docs/98_qa3_security.sql", "hr.usp_Scope_CallerSees"),
        // Not hr.usp_LeaveYear_Undo: production had its own before QA3 (the 7 Oct handover names it), so 99
        // read as applied there when it had never run. hr.usp_LeaveLedger_Reprice is new in 99.
        new("docs/99_qa3_leave.sql", "hr.usp_LeaveLedger_Reprice"),
        new("docs/100_qa3_attendance.sql", "attendance.usp_DevicePunchQuarantine_Dismiss"),
        new("docs/101_qa3_workflow.sql", "workflow.usp_Request_GetDelegateCandidates"),
        new("docs/102_qa3_roster.sql", "attendance.usp_Roster_GetLeaveDays"),
        // QA3 unit E: the staleness read, the summaries' short days and the full-precision rate writes; the
        // marker is the last procedure the script creates.
        new("docs/103_qa3_payroll.sql", "core.usp_ExchangeRate_SetRate"),
        new("docs/104_qa3_booking.sql", "core.usp_Email_GetBookingSenders"),
        new(Security105, "hr.usp_Scope_CallerEmployees"),
        new("docs/106_qa3_webhr.sql", "hr.usp_Employee_GetSwapCounterparts"),
        new("docs/107_qa3_tier_chains.sql", "workflow.usp_TierChains_Align"),
        // The last procedure the script creates (the API's readiness read).
        new(Unrostered108, "attendance.usp_PayrollReadiness_Get"),
        new(PayslipShortDays109, "payroll.usp_Payslip_ShortDays"),
        new(DayReports110, "attendance.usp_DayReport_Decide"),
        new(BookingPermissions111, "security.usp_Permission_Holders"),
        new(WorkedTime113, "report.usp_Report_WorkedTime_Days"),
        new(WorkedTimePunchDays114, "report.usp_Report_WorkedTime_PunchDays"),
        new(RecipeBook115, "core.usp_PrepBook_Get"),
        new(RosterRotation116, "attendance.usp_RosterRotation_Get"),
        // The last procedure the script creates: a run that stopped half-way still reads as missing.
        new(ShiftHours117, "report.usp_Report_WorkedTime_PunchDaysByShift"),
        new(BookingWhish118, "booking.usp_Booking_SetWhishPayer"),
        // The last procedure the script creates.
        new(PaymentGateways119, "booking.usp_GatewayTest_List"),
        // A function, and the only object the script adds (it otherwise redefines usp_Booking_Create). deploy/check-scripts.sql
        // checks the procedure's own text, so a run that stopped between the two still reads as missing there.
        new(DepositBeforeConfirm120, "booking.fn_NewBookingStatus"),
        // As for 120: the function is the only object it adds; check-scripts.sql reads the procedure's own text.
        new(UnpaidNeverStays121, "booking.fn_DepositHoldUntil"),
        // The last object the script creates; the change log's triggers come before it. As for 120: check-scripts.sql
        // also reads the three procedures it redefines, so re-running script 100, 110 or 117 shows 122 as missing again.
        new(ShiftChangeLog122, "attendance.usp_Shift_GetChanges"),
        // The last procedure the script creates: a run that stopped half-way, or an earlier copy of the script (before
        // the picker's candidates), still reads as missing.
        new(RosterLeaders123, "attendance.usp_AutoRoster_GetLeaderCandidates"),
        // The last procedure the script creates. deploy/check-scripts.sql also reads IsExempt in the procedures it redefines
        // (the day rule, the roster guard, readiness, payroll Create and Approve...), its roster trigger and the
        // supplemental clean-up, so re-running 103, 108 or 117 - or a later script built on their bodies - shows 124 as missing again.
        new(OwnerExemption124, "hr.usp_Employee_SetExempt"),
        // The last procedure the script creates, after it edits four procedures in place (usp_RosterMonth_Get,
        // usp_RosterApproval_Create, usp_Reversal_UndoEffects, usp_Anomaly_Decide): a run that stopped half-way still reads
        // as missing. check-scripts.sql also reads the four edited procedures for the script's blocks (usp_Anomaly_Decide
        // carries two) and the plan and the finish for their latest rules (the 1st's punch set aside as last month's night's
        // out, the excuses taken back), so a database with an earlier copy of 125 reads it as missing there.
        new(RosterRebuild125, "attendance.usp_RosterRebuild_GetDaysToCheck"),
        // The last procedure the script creates, after it has aligned the live permission checks: a run that stopped
        // half-way still reads as missing. check-scripts.sql also asks security.fn_FullAccess_Pending() whether a later
        // script put an old check back (a function: the API's login may not see it, so it is not the marker).
        new(OwnerAdminFullAccess126, "security.usp_Role_SavePermissions"),
        // The last procedure the script creates, and one no earlier copy of the script had (those ended with
        // usp_SisPosting_GetForRun, and their Finish had no @RetryAfterSeconds): a run that stopped half-way, or a
        // database with an earlier copy, reads as missing - /health says "behind" and applying 127 again fixes it.
        new(SisPayrollPosting127, "payroll.usp_SisLink_SignInRefused"),
        // The last procedure the script creates. check-scripts.sql also reads 'script 128' in Generate, fn_PayslipInputs,
        // Approve, AssertReady and 127's usp_SisPosting_Costs, and its lock-order block in 124's hr.usp_Employee_SetExempt, so
        // re-running 103, 108 or 117 shows 128 as missing again. 124 and 127 refuse to run again over 128 (124's guard does
        // not know Approve's @ExpectedGeneratedAt; 127 does not own 128's cost reader) and apply nothing.
        new(PayBasisLineEdits128, PayBasisLineEdits128Marker),
        // The last procedure the script creates. check-scripts.sql also reads 'script 130' in AssertReady and Approve, so
        // re-running 103 (which puts back older copies of both) shows 130 as missing again - with 124, 126 and 128, and 124
        // and 128 then refuse to run over what 103 left: restore the backup update-prod.sh took rather than count on them.
        // 108 and 124 refuse to run over 130 and apply nothing. Without 130 the API sends a run to review through
        // production's procedure, as before.
        new(PayBasisPolish130, "payroll.usp_PayBasis_GetPeople"),
        // The last procedure the script creates, after its in-place blocks (fn_AttributedWorkDate, usp_Anomaly_Decide, the two
        // 122 procedures, the rebuild plan), the redefined day rule and anomaly sync and CK_AttAnomaly_Type: a run that stopped
        // half-way, or a database whose text the script did not recognise (its OWNER CHECK line, nothing applied), reads as
        // missing. check-scripts.sql also reads every block and 'PunchCheck' in the constraint, so re-running 124 (which stops
        // at its guard now) or an older script that puts back an old body shows 131 as missing again. Without 131 the API
        // processes punches through production's usp_Attendance_ProcessRawLogs, as before.
        new(PunchPlacement131, "attendance.usp_PunchCheck_Decide"),
        // The last procedure the script creates, and only objects of its own (it edits nothing production has): a run that
        // stopped half-way, or a database whose names it refused (its OWNER CHECK line, nothing applied), reads as missing.
        new(WebsiteFeedback132, "booking.usp_WebsiteFeedback_Add"),
        // The last procedure the script creates, and only objects of its own (new objects, and nullable columns added to the
        // SIS link's own tables, and one new trigger on booking.BOOKING_PAYMENT; nothing redefined): a run that stopped
        // half-way, or a database whose names it refused (its OWNER CHECK line, nothing applied), reads as missing. The
        // bookings part comes before it in the script, so the marker stands for it too.
        new(SisSends133, "sis.usp_Summary_Get"),
        // The last procedure the script creates, and only objects of its own (two settings rows and three new procedures;
        // nothing redefined): a run that stopped half-way, or a database whose names it refused (its OWNER CHECK line,
        // nothing applied), reads as missing. Without 134 the API reads nobody as gone and the bulk call is as before.
        new(ListsLeaveOut134, "payroll.usp_Adjustment_DropExemptBulk"),
    ];
}
