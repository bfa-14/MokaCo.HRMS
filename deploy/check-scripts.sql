/* ============================================================================
   deploy/check-scripts.sql - which numbered scripts of docs/ this database has. READ-ONLY: it changes
   nothing, so it is safe on production.

   Run it against the database to check, e.g. on the VM:
     sqlcmd -S 127.0.0.1 -U sa -C -d MokaCo_HRMS      -i deploy/check-scripts.sql     (production)
     sqlcmd -S 127.0.0.1 -U sa -C -d MokaCo_HRMS_Test -i deploy/check-scripts.sql     (test)

   Each script is recognised by something only it creates, or, for a script that only rewrites existing
   procedures, by words its version puts in them and later scripts keep. The last lines list what is
   missing, in apply order. Admin tools (91, 92, 94, 95) are reported but never needed by the API.
   A marker must be something the script INTRODUCES: production carries objects the repo never defined. 99 was first
   checked by hr.usp_LeaveYear_Undo, which production already had, so 99 read as applied there when it never ran (21 Oct).
   Written after the QA3 roll-out on test, which found the test copy without 74, 79, 80, 88-90, 93, 96, 97.
   ============================================================================ */
SET NOCOUNT ON;

DECLARE @S TABLE (No INT PRIMARY KEY, Script NVARCHAR(60), Applied BIT, Admin BIT DEFAULT 0, CheckedBy NVARCHAR(200));
DECLARE @def NVARCHAR(MAX);

/* 126: not only its marker - none of the checks it edited may hold its old text again (a later script that redefined
   one from an older copy undoes it; running 126 again fixes it). What needs a person is printed as an OWNER CHECK below.
   Dynamic SQL: the function does not exist before 126. */
DECLARE @fa126 BIT = 0, @fa126Owner NVARCHAR(MAX) = NULL;
IF OBJECT_ID('security.usp_Role_SavePermissions') IS NOT NULL AND OBJECT_ID('security.fn_FullAccess_Pending') IS NOT NULL
    EXEC sp_executesql
        N'SELECT @a = IIF(EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() WHERE Fixable = 1), 0, 1),
                 @o = (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), Name), N'', '') WITHIN GROUP (ORDER BY Name)
                       FROM security.fn_FullAccess_Pending() WHERE Fixable = 0);',
        N'@a BIT OUTPUT, @o NVARCHAR(MAX) OUTPUT', @a = @fa126 OUTPUT, @o = @fa126Owner OUTPUT;

INSERT INTO @S (No, Script, Applied, CheckedBy) VALUES
 (51, N'51_email_notifications.sql',              IIF(OBJECT_ID('core.usp_Email_QueueClosedRequests') IS NOT NULL, 1, 0), N'core.usp_Email_QueueClosedRequests'),
 (70, N'70_ref_data_delete_rules.sql',            IIF(OBJECT_ID('hr.usp_Branch_Delete') IS NOT NULL, 1, 0), N'hr.usp_Branch_Delete'),
 (71, N'71_employee_contact_required.sql',        IIF(CHARINDEX(N'Phone number and e-mail are required', ISNULL(OBJECT_DEFINITION(OBJECT_ID('hr.usp_Employee_Create')), N'')) > 0, 1, 0), N'usp_Employee_Create requires phone and e-mail'),
 (72, N'72_roster_submit_guard_and_clear.sql',    IIF(COL_LENGTH('attendance.ROSTER_MONTH', 'LastChangedUtc') IS NOT NULL, 1, 0), N'ROSTER_MONTH.LastChangedUtc'),
 (73, N'73_leave_balance_and_users.sql',          IIF(OBJECT_ID('security.usp_User_SetRoles') IS NOT NULL, 1, 0), N'security.usp_User_SetRoles'),
 (74, N'74_booking_refund_check.sql',             IIF(EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_PAY_Amount' AND definition LIKE N'%IsRefund%'), 1, 0), N'CK_PAY_Amount allows refunds'),
 (75, N'75_roster_approval_applies_and_locks.sql', IIF(CHARINDEX(N'ROSTER_APPROVAL', ISNULL(OBJECT_DEFINITION(OBJECT_ID('workflow.usp_Request_ApplyApprovalEffects')), N'')) > 0, 1, 0), N'approval effects apply rosters'),
 (76, N'76_attendance_single_day_rule.sql',       IIF(OBJECT_ID('attendance.usp_Attendance_ReprocessDay') IS NOT NULL, 1, 0), N'attendance.usp_Attendance_ReprocessDay'),
 (77, N'77_attendance_tolerance_anomalies.sql',   IIF(OBJECT_ID('attendance.ATTENDANCE_ANOMALY') IS NOT NULL, 1, 0), N'attendance.ATTENDANCE_ANOMALY'),
 (78, N'78_payroll_rest_days_rate_precision.sql', IIF(OBJECT_ID('payroll.fn_ToPrimary') IS NOT NULL, 1, 0), N'payroll.fn_ToPrimary'),
 (79, N'79_booking_guest_cancel_phone.sql',       IIF(OBJECT_ID('booking.fn_PhoneDigits') IS NOT NULL, 1, 0), N'booking.fn_PhoneDigits'),
 (80, N'80_booking_expire_holds_refs.sql',        IIF(CHARINDEX(N'inserted.BookingRef', ISNULL(OBJECT_DEFINITION(OBJECT_ID('booking.usp_Booking_ExpireHolds')), N'')) > 0, 1, 0), N'expired holds return their references'),
 (81, N'81_payroll_run_timing.sql',               IIF(CHARINDEX(N'An open supplemental for this period already exists', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.usp_PayrollRun_Create')), N'')) > 0, 1, 0), N'one open supplemental per period'),
 (82, N'82_qa2_foundation.sql',                   IIF(OBJECT_ID('core.usp_Holiday_GetAll') IS NOT NULL AND OBJECT_ID('payroll.fn_IsPeriodPaid') IS NOT NULL, 1, 0), N'core.usp_Holiday_GetAll, payroll.fn_IsPeriodPaid'),
 (83, N'83_qa2_attendance.sql',                   IIF(OBJECT_ID('attendance.usp_DevicePunchQuarantine_GetAll') IS NOT NULL, 1, 0), N'attendance.usp_DevicePunchQuarantine_GetAll'),
 (84, N'84_qa2_leaves.sql',                       IIF(OBJECT_ID('attendance.usp_Attendance_RecomputeLeaveRange') IS NOT NULL, 1, 0), N'attendance.usp_Attendance_RecomputeLeaveRange'),
 (85, N'85_qa2_rosters.sql',                      IIF(CHARINDEX(N'fn_EmployeeBranchOn(c.EmployeeId, c.WorkDate) = rm.BranchId', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.trg_ShiftAssignment_Modified')), N'')) > 0, 1, 0), N'roster changes follow the branch of the day'),
 (86, N'86_qa2_payroll.sql',                      IIF(COL_LENGTH('attendance.ATTENDANCE_RECORD', 'ExitUnpaidDays') IS NOT NULL, 1, 0), N'ATTENDANCE_RECORD.ExitUnpaidDays'),
 (87, N'87_branch_scoping_role_hygiene.sql',      IIF(OBJECT_ID('hr.fn_CallerScope') IS NOT NULL, 1, 0), N'hr.fn_CallerScope'),
 (88, N'88_booking_online_deposit.sql',           IIF(OBJECT_ID('booking.usp_Booking_SetPaymentSession') IS NOT NULL AND COL_LENGTH('core.EMAIL_OUTBOX', 'SmtpAccount') IS NOT NULL, 1, 0), N'booking.usp_Booking_SetPaymentSession, EMAIL_OUTBOX.SmtpAccount'),
 (89, N'89_booking_midnight_start.sql',           IIF(CHARINDEX(N'@PrevDow', ISNULL(OBJECT_DEFINITION(OBJECT_ID('booking.usp_Booking_Validate')), N'')) > 0, 1, 0), N'usp_Booking_Validate checks the previous night'),
 (90, N'90_currency_delete_unused.sql',           IIF(OBJECT_ID('core.usp_Currency_Delete') IS NOT NULL, 1, 0), N'core.usp_Currency_Delete'),
 (93, N'93_identity_cache_off.sql',               IIF(EXISTS (SELECT 1 FROM sys.database_scoped_configurations WHERE name = 'IDENTITY_CACHE' AND TRY_CONVERT(INT, value) = 0), 1, 0), N'IDENTITY_CACHE = OFF'),
 (96, N'96_auto_roster.sql',                      IIF(OBJECT_ID('attendance.usp_AutoRoster_Commit') IS NOT NULL AND OBJECT_ID('attendance.usp_RosterRhythm_Save') IS NOT NULL, 1, 0), N'attendance.usp_AutoRoster_Commit'),
 (97, N'97_google_signin_gate.sql',               IIF(OBJECT_ID('security.usp_Gate_SignOutEveryone') IS NOT NULL, 1, 0), N'security.usp_Gate_SignOutEveryone'),
 (98, N'98_qa3_security.sql',                     IIF(OBJECT_ID('hr.usp_Scope_CallerSees') IS NOT NULL, 1, 0), N'hr.usp_Scope_CallerSees'),
 (99, N'99_qa3_leave.sql',                        IIF(COL_LENGTH('workflow.LEAVE_REQUEST', 'ApprovedToDate') IS NOT NULL AND OBJECT_ID('hr.usp_LeaveLedger_Reprice') IS NOT NULL
                                                     AND CHARINDEX(N'the stale copy still read it', ISNULL(OBJECT_DEFINITION(OBJECT_ID('report.usp_Report_LeaveBalance')), N'')) > 0, 1, 0),
                                                 N'LEAVE_REQUEST.ApprovedToDate, hr.usp_LeaveLedger_Reprice, and its usp_Report_LeaveBalance'),
 (100, N'100_qa3_attendance.sql',                 IIF(OBJECT_ID('attendance.usp_DevicePunchQuarantine_Dismiss') IS NOT NULL, 1, 0), N'attendance.usp_DevicePunchQuarantine_Dismiss'),
 (101, N'101_qa3_workflow.sql',                   IIF(OBJECT_ID('workflow.usp_Request_GetDelegateCandidates') IS NOT NULL, 1, 0), N'workflow.usp_Request_GetDelegateCandidates'),
 (102, N'102_qa3_roster.sql',                     IIF(OBJECT_ID('attendance.usp_Roster_GetLeaveDays') IS NOT NULL, 1, 0), N'attendance.usp_Roster_GetLeaveDays'),
 (103, N'103_qa3_payroll.sql',                    IIF(OBJECT_ID('core.usp_ExchangeRate_SetRate') IS NOT NULL, 1, 0), N'core.usp_ExchangeRate_SetRate'),
 (104, N'104_qa3_booking.sql',                    IIF(OBJECT_ID('core.usp_Email_GetBookingSenders') IS NOT NULL, 1, 0), N'core.usp_Email_GetBookingSenders'),
 (105, N'105_qa3_security.sql',                   IIF(OBJECT_ID('hr.usp_Scope_CallerEmployees') IS NOT NULL, 1, 0), N'hr.usp_Scope_CallerEmployees'),
 (106, N'106_qa3_webhr.sql',                      IIF(OBJECT_ID('hr.usp_Employee_GetSwapCounterparts') IS NOT NULL, 1, 0), N'hr.usp_Employee_GetSwapCounterparts'),
 (107, N'107_qa3_tier_chains.sql',                IIF(OBJECT_ID('workflow.usp_TierChains_Align') IS NOT NULL, 1, 0), N'workflow.usp_TierChains_Align'),
 (108, N'108_unrostered_days.sql',                IIF(OBJECT_ID('attendance.usp_PayrollReadiness_Get') IS NOT NULL, 1, 0), N'attendance.usp_PayrollReadiness_Get'),
 (109, N'109_payslip_short_days.sql',            IIF(OBJECT_ID('payroll.usp_Payslip_ShortDays') IS NOT NULL, 1, 0), N'payroll.usp_Payslip_ShortDays'),
 (110, N'110_day_reports.sql',                    IIF(OBJECT_ID('attendance.usp_DayReport_Decide') IS NOT NULL, 1, 0), N'attendance.usp_DayReport_Decide'),
 (111, N'111_booking_rooms_report_permissions.sql', IIF(OBJECT_ID('security.usp_Permission_Holders') IS NOT NULL, 1, 0), N'security.usp_Permission_Holders'),
 (112, N'112_my_branch_shifts_permission.sql',     IIF(EXISTS (SELECT 1 FROM security.PERMISSION WHERE Code = 'SHIFTS_VIEW_BRANCH'), 1, 0), N'permission SHIFTS_VIEW_BRANCH'),
 (113, N'113_worked_time_report.sql',              IIF(OBJECT_ID('report.usp_Report_WorkedTime_Days') IS NOT NULL, 1, 0), N'report.usp_Report_WorkedTime_Days'),
 (114, N'114_worked_time_punch_days.sql',          IIF(OBJECT_ID('report.usp_Report_WorkedTime_PunchDays') IS NOT NULL, 1, 0), N'report.usp_Report_WorkedTime_PunchDays'),
 (115, N'115_recipe_book.sql',                     IIF(OBJECT_ID('core.usp_PrepBook_Get') IS NOT NULL, 1, 0), N'core.usp_PrepBook_Get'),
 (116, N'116_roster_rotation.sql',                 IIF(OBJECT_ID('attendance.usp_RosterRotation_Get') IS NOT NULL, 1, 0), N'attendance.usp_RosterRotation_Get'),
 (117, N'117_shift_hours_by_date.sql',             IIF(OBJECT_ID('report.usp_Report_WorkedTime_PunchDaysByShift') IS NOT NULL, 1, 0), N'report.usp_Report_WorkedTime_PunchDaysByShift'),
 (118, N'118_booking_whish.sql',                   IIF(OBJECT_ID('booking.usp_Booking_SetWhishPayer') IS NOT NULL, 1, 0), N'booking.usp_Booking_SetWhishPayer'),
 (119, N'119_payment_gateways.sql',                IIF(OBJECT_ID('booking.usp_GatewayTest_List') IS NOT NULL, 1, 0), N'booking.usp_GatewayTest_List'),
 (120, N'120_booking_deposit_before_confirm.sql',  IIF(OBJECT_ID('booking.fn_NewBookingStatus') IS NOT NULL AND CHARINDEX(N'fn_NewBookingStatus', ISNULL(OBJECT_DEFINITION(OBJECT_ID('booking.usp_Booking_Create')), N'')) > 0, 1, 0), N'usp_Booking_Create calls booking.fn_NewBookingStatus'),
 (121, N'121_booking_unpaid_never_stays.sql',      IIF(OBJECT_ID('booking.fn_DepositHoldUntil') IS NOT NULL AND CHARINDEX(N'fn_DepositHoldUntil', ISNULL(OBJECT_DEFINITION(OBJECT_ID('booking.usp_Booking_Create')), N'')) > 0, 1, 0), N'usp_Booking_Create calls booking.fn_DepositHoldUntil'),
 (122, N'122_shift_change_log.sql',                IIF(OBJECT_ID('attendance.usp_Shift_GetChanges') IS NOT NULL AND OBJECT_ID('attendance.tr_SHIFT_HOURS_ChangeLog') IS NOT NULL
                                                       AND CHARINDEX(N'fn_ShiftHoursOn', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_Correction_Create')), N'')) > 0
                                                       AND CHARINDEX(N'fn_ShiftHoursOn', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_DayReport_Create')), N'')) > 0
                                                       AND EXISTS (SELECT 1 FROM sys.parameters WHERE object_id = OBJECT_ID('attendance.usp_Shift_RederiveDays') AND name = N'@Failed'), 1, 0),
       N'usp_Shift_GetChanges, the change log trigger, usp_Correction_Create and usp_DayReport_Create call fn_ShiftHoursOn, usp_Shift_RederiveDays has @Failed'),
 (123, N'123_roster_leaders.sql',                  IIF(OBJECT_ID('attendance.usp_AutoRoster_GetLeaderCandidates') IS NOT NULL, 1, 0), N'attendance.usp_AutoRoster_GetLeaderCandidates'),
 (124, N'124_owner_exemption.sql',                 IIF(OBJECT_ID('hr.usp_Employee_SetExempt') IS NOT NULL AND COL_LENGTH('hr.EMPLOYEE', 'IsExempt') IS NOT NULL
                                                       AND CHARINDEX(N'IsExempt', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_Attendance_ComputeDay')), N'')) > 0
                                                       AND CHARINDEX(N'IsExempt', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_Roster_AssertEditable')), N'')) > 0
                                                       AND CHARINDEX(N'IsExempt', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.fn_PayrollReadiness')), N'')) > 0
                                                       AND CHARINDEX(N'IsExempt', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.fn_RunEmployees')), N'')) > 0
                                                       AND CHARINDEX(N'IsExempt', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_Attendance_ManualUpsert')), N'')) > 0
                                                       AND CHARINDEX(N'IsExempt', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.fn_UnrosteredDays')), N'')) > 0
                                                       AND CHARINDEX(N'IsExempt', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_ShiftAssignment_Upsert')), N'')) > 0
                                                       AND CHARINDEX(N'IsExempt', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.usp_PayrollRun_Approve')), N'')) > 0
                                                       AND CHARINDEX(N'IsExempt', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.usp_PayrollRun_Create')), N'')) > 0
                                                       AND OBJECT_ID('attendance.trg_ShiftAssignment_NoExempt') IS NOT NULL
                                                       AND OBJECT_ID('payroll.usp_PayrollRun_DropExemptPayslips') IS NOT NULL
                                                       AND OBJECT_ID('hr.usp_Employee_GetExemptPins') IS NOT NULL
                                                       AND COL_LENGTH('hr.EMPLOYEE_EXEMPT_LOG', 'RequestsClosed') IS NOT NULL, 1, 0),
       N'hr.usp_Employee_SetExempt, IsExempt, the roster trigger, usp_PayrollRun_DropExemptPayslips, usp_Employee_GetExemptPins, and 10 redefined procedures read IsExempt'),
 (125, N'125_roster_rebuild_from_attendance.sql',  IIF(OBJECT_ID('attendance.usp_RosterRebuild_GetDaysToCheck') IS NOT NULL
                                                       AND CHARINDEX(N'script 125 (rebuild approval)', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_RosterMonth_Get')), N'')) > 0
                                                       AND CHARINDEX(N'script 125 (rebuild approval)', ISNULL(OBJECT_DEFINITION(OBJECT_ID('workflow.usp_RosterApproval_Create')), N'')) > 0
                                                       AND CHARINDEX(N'script 125 (rebuild approval)', ISNULL(OBJECT_DEFINITION(OBJECT_ID('workflow.usp_Reversal_UndoEffects')), N'')) > 0
                                                      AND CHARINDEX(N'script 125 (lone punch)', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_Anomaly_Decide')), N'')) > 0
                                                      AND CHARINDEX(N'script 125 (late arrival on a lone punch)', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_Anomaly_Decide')), N'')) > 0
                                                      AND EXISTS (SELECT 1 FROM sys.extended_properties WHERE class = 1 AND minor_id = 0 AND name = N'MokaCo125ViewGrants'
                                                                    AND major_id = OBJECT_ID('attendance.ROSTER_REBUILD_CHECK'))
                                                      AND CHARINDEX(N'PrevNightOutWorked', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.fn_RosterRebuild_Plan')), N'')) > 0
                                                      AND CHARINDEX(N'WHAT THE EXCUSE-ALL MUST NOT EXCUSE', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_RosterRebuild_Finish')), N'')) > 0, 1, 0),
       N'usp_RosterRebuild_GetDaysToCheck; its blocks in usp_RosterMonth_Get, usp_RosterApproval_Create, usp_Reversal_UndoEffects, usp_Anomaly_Decide (two); the view grants; the 29 Nov plan and finish'),
 (126, N'126_owner_admin_full_access.sql',         @fa126,
       N'security.usp_Role_SavePermissions, and no check it edited holds its old text (security.fn_FullAccess_Pending): a later script put one back, run 126 again'),
 (127, N'127_sis_payroll_posting.sql',             IIF(OBJECT_ID('payroll.usp_SisLink_SignInRefused') IS NOT NULL
                                                       AND CHARINDEX(N'RetryAfterUtc', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.usp_SisPosting_GetForRun')), N'')) > 0
                                                       AND CHARINDEX(N'DatabaseKey', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.usp_SisLink_Save')), N'')) > 0, 1, 0),
       N'payroll.usp_SisLink_SignInRefused (earlier copies of the script lack it); usp_SisPosting_GetForRun returns RetryAfterUtc, usp_SisLink_Save takes DatabaseKey'),
 (128, N'128_pay_basis_and_line_edits.sql',        IIF(OBJECT_ID('payroll.usp_LineEdit_GetForPayslip') IS NOT NULL
                                                       AND CHARINDEX(N'script 128', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.usp_PayrollRun_Generate')), N'')) > 0
                                                       AND CHARINDEX(N'script 128', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.fn_PayslipInputs')), N'')) > 0
                                                       AND CHARINDEX(N'script 128', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.usp_PayrollRun_Approve')), N'')) > 0
                                                       AND CHARINDEX(N'script 128', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.usp_PayrollRun_AssertReady')), N'')) > 0
                                                       AND CHARINDEX(N'script 128', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.usp_SisPosting_Costs')), N'')) > 0
                                                       AND CHARINDEX(N'script 128 (lock order)', ISNULL(OBJECT_DEFINITION(OBJECT_ID('hr.usp_Employee_SetExempt')), N'')) > 0
                                                       AND OBJECT_ID('payroll.usp_LineEdit_LockRun') IS NOT NULL
                                                       AND COL_LENGTH('payroll.PAYSLIP_LINE_EDIT', 'SourceLimitAtApproval') IS NOT NULL, 1, 0),
       N'usp_LineEdit_GetForPayslip; script 128 in Generate, fn_PayslipInputs, Approve, AssertReady, usp_SisPosting_Costs and SetExempt'),
 (129, N'129_live_role_checks_full_access.sql',    IIF(EXISTS (SELECT 1 FROM sys.extended_properties WHERE class = 0 AND name = N'MokaCo129'), 1, 0),
       N'the database mark MokaCo129 (the live server''s own SendToReview, salary and cancel checks let the Owner and Admin pass)'),
 (130, N'130_pay_basis_polish.sql',                IIF(OBJECT_ID('payroll.usp_PayBasis_GetPeople') IS NOT NULL
                                                       AND EXISTS (SELECT 1 FROM sys.parameters WHERE object_id = OBJECT_ID('payroll.usp_PayBasis_GetPeople')
                                                                     AND name = N'@ViewerUserId')
                                                       AND OBJECT_ID('payroll.usp_PayrollRun_SendToReviewChecked') IS NOT NULL
                                                       AND CHARINDEX(N'script 130', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.usp_PayrollRun_AssertReady')), N'')) > 0
                                                       AND CHARINDEX(N'script 130', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.usp_PayrollRun_Approve')), N'')) > 0, 1, 0),
       N'usp_PayBasis_GetPeople with @ViewerUserId (an earlier copy of the script lacks it), usp_PayrollRun_SendToReviewChecked; script 130 in AssertReady and Approve'),
 (131, N'131_punch_placement.sql',                 IIF(OBJECT_ID('attendance.usp_PunchCheck_Decide') IS NOT NULL
                                                       AND CHARINDEX(N'script 131 (punch placement)', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.fn_AttributedWorkDate')), N'')) > 0
                                                       AND CHARINDEX(N'script 131', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_Attendance_ComputeDay')), N'')) > 0
                                                       AND CHARINDEX(N'script 131', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_Attendance_SyncAnomalies')), N'')) > 0
                                                       AND CHARINDEX(N'script 131 (punch check)', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_Anomaly_Decide')), N'')) > 0
                                                       AND CHARINDEX(N'script 131 (out the next morning)', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_Correction_Create')), N'')) > 0
                                                       AND CHARINDEX(N'script 131 (report: out the next morning)', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_DayReport_Create')), N'')) > 0
                                                       AND CHARINDEX(N'script 131 (punch placement)', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.fn_RosterRebuild_Plan')), N'')) > 0
                                                       AND CHARINDEX(N'script 131 (punch placement)', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.fn_RosterRebuild_AttributionGaps')), N'')) > 0
                                                       AND EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_AttAnomaly_Type'
                                                                     AND parent_object_id = OBJECT_ID('attendance.ATTENDANCE_ANOMALY') AND definition LIKE N'%''PunchCheck''%'), 1, 0),
       N'usp_PunchCheck_Decide; script 131 in fn_AttributedWorkDate, ComputeDay, SyncAnomalies, Anomaly_Decide, Correction_Create, DayReport_Create (2nd), rebuild Plan, AttributionGaps; PunchCheck in CK'),
 (132, N'132_website_feedback.sql',                IIF(OBJECT_ID('booking.usp_WebsiteFeedback_Add') IS NOT NULL
                                                       AND OBJECT_ID('booking.usp_WebsiteFeedback_GetList') IS NOT NULL
                                                       AND COL_LENGTH('booking.WEBSITE_FEEDBACK', 'IpHash') IS NOT NULL
                                                       AND EXISTS (SELECT 1 FROM security.PERMISSION WHERE Code = 'FEEDBACK_VIEW'), 1, 0),
       N'booking.usp_WebsiteFeedback_Add, _GetList, WEBSITE_FEEDBACK.IpHash, permission FEEDBACK_VIEW'),
 (133, N'133_sis_sends_branches_bookings.sql',     IIF(OBJECT_ID('sis.usp_Summary_Get') IS NOT NULL
                                                       AND OBJECT_ID('sis.SEND_LOG') IS NOT NULL
                                                       AND COL_LENGTH('sis.SETTINGS', 'InstalledAtUtc') IS NOT NULL
                                                       AND COL_LENGTH('payroll.SIS_POSTING_ROW', 'SisErrors') IS NOT NULL
                                                       AND COL_LENGTH('payroll.SIS_BRANCH_MAP', 'SisBranchCode') IS NOT NULL
                                                       AND OBJECT_ID('sis.usp_PayrollSweep_GetDue') IS NOT NULL
                                                       AND OBJECT_ID('booking.SIS_BOOKING') IS NOT NULL
                                                       AND OBJECT_ID('booking.trg_BOOKING_PAYMENT_WhishNo') IS NOT NULL
                                                       AND OBJECT_ID('sis.usp_Bookings_MarkNotAvailable') IS NOT NULL, 1, 0),
       N'sis.usp_Summary_Get, SEND_LOG, SETTINGS, SIS_POSTING_ROW.SisErrors, SisBranchCode, PayrollSweep, SIS_BOOKING, WhishNo trigger'),
 (134, N'134_lists_leave_out_leavers.sql',         IIF(OBJECT_ID('payroll.usp_Adjustment_DropExemptBulk') IS NOT NULL
                                                       AND OBJECT_ID('payroll.usp_Adjustment_GetLastId') IS NOT NULL
                                                       AND OBJECT_ID('hr.usp_Employee_GetGoneIds') IS NOT NULL
                                                       AND EXISTS (SELECT 1 FROM core.SETTING WHERE SettingKey = 'ListsShowLeavers')
                                                       AND EXISTS (SELECT 1 FROM core.SETTING WHERE SettingKey = 'ListsShowExempt'), 1, 0),
       N'payroll.usp_Adjustment_DropExemptBulk, _GetLastId, hr.usp_Employee_GetGoneIds, settings ListsShowLeavers, ListsShowExempt');

INSERT INTO @S (No, Script, Applied, Admin, CheckedBy) VALUES
 (91, N'91_admin_reseed_identities.sql',          IIF(OBJECT_ID('dbo.usp_Admin_ReseedIdentities') IS NOT NULL, 1, 0), 1, N'admin tool'),
 (92, N'92_admin_prune_workflow_versions.sql',    IIF(OBJECT_ID('dbo.usp_Admin_PruneWorkflowVersions') IS NOT NULL, 1, 0), 1, N'admin tool'),
 (94, N'94_admin_renumber_users.sql',             IIF(OBJECT_ID('dbo.usp_Admin_RenumberUsers') IS NOT NULL, 1, 0), 1, N'admin tool'),
 (95, N'95_admin_renumber_ids.sql',               IIF(OBJECT_ID('dbo.usp_Admin_RenumberIds') IS NOT NULL, 1, 0), 1, N'admin tool');

SELECT CONCAT(LEFT(CONCAT(Script, REPLICATE(N' ', 44)), 44),
              CASE WHEN Applied = 1 THEN N'yes      ' WHEN Admin = 1 THEN N'no (admin tool, optional)' ELSE N'MISSING  ' END,
              CASE WHEN Applied = 0 AND Admin = 0 THEN CONCAT(N'  (checked by ', CheckedBy, N')') ELSE N'' END) AS [Script                                      applied]
FROM @S ORDER BY No;

DECLARE @Missing NVARCHAR(MAX) = (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), Script), N' ') WITHIN GROUP (ORDER BY No) FROM @S WHERE Applied = 0 AND Admin = 0);
PRINT CONCAT(N'Database: ', DB_NAME(), N'. Booking tables of the base: ',
             IIF(OBJECT_ID('booking.BOOKING') IS NOT NULL AND COL_LENGTH('booking.BOOKING_BLOCK', 'EndMin') IS NOT NULL, N'present', N'MISSING (the booking scripts cannot apply)'));
IF @fa126Owner IS NOT NULL
    PRINT CONCAT(N'126 OWNER CHECK: these do not let the Owner and Admin through as script 126 expects - ', @fa126Owner,
                 N'. Run EXEC security.usp_FullAccess_Align for the reasons and the lines to change (docs/MOKACO_HANDOFF.md, trap 38).');
PRINT CONCAT(N'Missing, in apply order: ', ISNULL(@Missing, N'none'));
