using System.Data;
using Dapper;
using Microsoft.Data.SqlClient;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Common;

namespace MokaCo.HRMS.Repository.Payroll;

/// <summary>
/// Dapper access for payroll via payroll.usp_* (and the attendance readiness gate).
///
/// THE PROCEDURES ARE THE AUTHORITY. They decide whether a month may become a run, whether a run may
/// be regenerated, what a payslip line is worth, and what approving does to the advances and expenses
/// behind it. This class carries parameters in and rows out, and re-derives none of it — a second
/// opinion here would be a second opinion about what people are paid.
///
/// The one query below that is not a procedure call resolves request-backed payslip lines to their
/// RequestInstanceId. It is a pure read over columns that already exist, added rather than changing
/// usp_Payslip_Get; see <see cref="GetPayslipAsync"/>.
/// </summary>
public class PayrollRepository : IPayrollRepository
{
    private readonly IDbConnectionFactory _factory;
    public PayrollRepository(IDbConnectionFactory factory) => _factory = factory;

    /// <summary>One row of the payslip-line → request resolution below.</summary>
    private sealed class LineRequestLink
    {
        public int PayslipLineId { get; set; }
        public int RequestInstanceId { get; set; }
    }

    // ───────────────────────────────── runs ─────────────────────────────────

    public async Task<IEnumerable<PayrollRunListItem>> GetRunsAsync()
    {
        using var db = _factory.Create();
        var runs = (await db.QueryAsync<PayrollRunListItem>(
            "payroll.usp_PayrollRun_GetList",
            commandType: CommandType.StoredProcedure)).ToList();
        // SCRIPT 128: the months paid on full salary carry a mark (production's list procedure is not redefined)
        try
        {
            MarkFullSalary(runs, await db.QueryAsync<int>(FullRunsProcedure, commandType: CommandType.StoredProcedure));
        }
        catch (SqlException ex) when (MissingScriptException.IsMissingObject(ex.Number))
        {
            // an API ahead of the database: the list without the mark
        }
        return runs;
    }

    /// <summary>Script 128: the runs paid on full salary.</summary>
    public const string FullRunsProcedure = "payroll.usp_PayBasis_GetFullRuns";

    /// <summary>Sets PayBasis = "Full" on the listed runs paid on full salary; the others keep null.</summary>
    public static void MarkFullSalary(IEnumerable<PayrollRunListItem> runs, IEnumerable<int> fullRunIds)
    {
        var full = fullRunIds.ToHashSet();
        foreach (var run in runs)
            run.PayBasis = full.Contains(run.PayrollRunId) ? PayBases.Full : null;
    }

    public async Task<PayrollRunCreated?> CreateRunAsync(
        string periodYearMonth, int createdByUserId, string? notes, string? runType)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<PayrollRunCreated>(
            "payroll.usp_PayrollRun_Create",
            new
            {
                PeriodYearMonth = periodYearMonth,
                CreatedByUserId = createdByUserId,
                Notes = notes,
                // Primary or Supplemental, already normalised by the service (script 78, BUG-18); the
                // procedure also treats NULL as Primary, so an older caller cannot reach the wrong path.
                RunType = runType,
            },
            commandType: CommandType.StoredProcedure);
    }

    /// <summary>
    /// The four result sets of usp_PayrollRun_Get, READ IN ORDER AND ALL OF THEM.
    ///
    /// Dapper's GridReader is a forward-only cursor over the open stream: skipping a set shifts every
    /// set after it onto the wrong model, silently, and the page would render as blank cards rather
    /// than as an error. Header is single-or-default because a missing run is a 404, not a failure.
    /// </summary>
    public async Task<PayrollRunDetail> GetRunAsync(int payrollRunId)
    {
        using var db = _factory.Create();
        using var multi = await db.QueryMultipleAsync(
            "payroll.usp_PayrollRun_Get",
            new { PayrollRunId = payrollRunId },
            commandType: CommandType.StoredProcedure);

        return new PayrollRunDetail
        {
            Header = await multi.ReadSingleOrDefaultAsync<PayrollRunHeader>(),
            Rates = (await multi.ReadAsync<PayrollRunRate>()).ToList(),
            Totals = await multi.ReadSingleOrDefaultAsync<PayrollRunTotals>(),
            Events = (await multi.ReadAsync<PayrollRunEvent>()).ToList(),
        };
    }

    public async Task<IEnumerable<PayslipListItem>> GetRunPayslipsAsync(int payrollRunId, int? viewerUserId = null)
    {
        using var db = _factory.Create();
        var rows = (await db.QueryAsync<PayslipListItem>(
            "payroll.usp_PayrollRun_GetPayslips",
            new { PayrollRunId = payrollRunId },
            commandType: CommandType.StoredProcedure)).ToList();

        // SCRIPT 128: each person's pay basis and edits, merged by employee (production's reader is left as it is).
        // Without the script the defaults stand: attendance, no edits.
        try
        {
            var marks = (await db.QueryAsync<PayslipEditMarks>(
                "payroll.usp_LineEdit_GetMarks",
                new { PayrollRunId = payrollRunId, ViewerUserId = viewerUserId },
                commandType: CommandType.StoredProcedure)).ToDictionary(m => m.EmployeeId);
            foreach (var row in rows)
            {
                if (!marks.TryGetValue(row.EmployeeId, out var m)) continue;
                row.PayBasis = m.Basis;
                row.BasisIsOwn = m.BasisIsOwn;
                row.BasisReason = m.BasisReason;
                row.EditCount = m.EditCount;
                row.WaitingCount = m.WaitingCount;
                row.NotAppliedCount = m.NotAppliedCount;
                row.ChangedCount = m.ChangedCount;
                row.IsViewerOwn = m.IsViewerOwn;
            }
        }
        catch (SqlException ex) when (MissingScriptException.IsMissingObject(ex.Number))
        {
        }
        return rows;
    }

    public async Task<PayrollRunGenerateResult?> GenerateAsync(int payrollRunId, int actedByUserId)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<PayrollRunGenerateResult>(
            "payroll.usp_PayrollRun_Generate",
            new { PayrollRunId = payrollRunId, ActedByUserId = actedByUserId },
            commandType: CommandType.StoredProcedure,
            // Rebuilds every payslip and every line for the whole company in one transaction;
            // comfortably past the 30s default on a full month.
            commandTimeout: 300);
    }

    /// <summary>
    /// The OFF-CYCLE generator. A separate procedure, not a flag on the primary one: it pays
    /// approved, unconsumed adjustments and computes no statutory contributions, so the two share a
    /// name and nothing else.
    /// </summary>
    public async Task<PayrollRunGenerateResult?> GenerateSupplementalAsync(int payrollRunId, int actedByUserId)
    {
        using var db = _factory.Create();
        db.Open();
        using var tx = db.BeginTransaction();
        var result = await GenerateSupplementalAsync(db, tx, payrollRunId, actedByUserId);
        tx.Commit();
        return result;
    }

    /// <summary>The procedure that takes the payslips of exempt people out of a supplemental run (script 124).</summary>
    public const string DropExemptPayslipsProcedure = "payroll.usp_PayrollRun_DropExemptPayslips";

    /// <summary>
    /// The supplemental generator and, in the SAME transaction, script 124's clean-up. The generator is production's own
    /// procedure (no numbered script defines it, so it is not redefined: trap 13) and pays whoever has an unpaid
    /// adjustment for the period - somebody set to "No salary, attendance or roster" too. Right after it,
    /// payroll.usp_PayrollRun_DropExemptPayslips takes their payslips out and answers the run's counts as they now are.
    /// That answer replaces the generator's only when it removed a payslip (its warning count follows script 117's rule,
    /// which production's generator may not share); otherwise, and without script 124, the generator's answer stands.
    /// Public so a test can run both inside its own transaction and roll them back.
    /// </summary>
    public static async Task<PayrollRunGenerateResult?> GenerateSupplementalAsync(IDbConnection db, IDbTransaction tx, int payrollRunId, int actedByUserId)
    {
        // SCRIPT 128: the run row first, in this transaction - the lock order of every payroll writer (Generate, the pay
        // basis, the line edits lock the run row, then read the payslips). Production's generator deletes the payslips
        // first and updates the run last, so a save arriving between the two deadlocked with it (error 1205).
        if (await db.ExecuteScalarAsync<int?>("SELECT OBJECT_ID(@name)", new { name = LockRunProcedure }, tx) is not null)
            await db.ExecuteAsync(LockRunProcedure, new { PayrollRunId = payrollRunId }, tx, commandType: CommandType.StoredProcedure, commandTimeout: 300);

        var generated = await db.QuerySingleOrDefaultAsync<PayrollRunGenerateResult>(
            "payroll.usp_PayrollRun_GenerateSupplemental",
            new { PayrollRunId = payrollRunId, ActedByUserId = actedByUserId },
            tx,
            commandType: CommandType.StoredProcedure,
            commandTimeout: 300);
        var result = generated;
        var hasCleanUp = await db.ExecuteScalarAsync<int?>(
            "SELECT OBJECT_ID(@name)", new { name = DropExemptPayslipsProcedure }, tx) is not null;
        if (hasCleanUp)
        {
            var cleaned = await db.QuerySingleAsync<DropExemptPayslipsAnswer>(
                DropExemptPayslipsProcedure,
                new { PayrollRunId = payrollRunId, ActedByUserId = actedByUserId },
                tx,
                commandType: CommandType.StoredProcedure);
            if (cleaned.PayslipsRemoved > 0 || generated is null)
                result = new PayrollRunGenerateResult
                {
                    PayrollRunId = cleaned.PayrollRunId,
                    PayslipCount = cleaned.PayslipCount,
                    PayslipsWithWarnings = cleaned.PayslipsWithWarnings,
                };
        }

        // SCRIPT 128: HR's edits of the supplemental's lines, applied third in the same transaction (production's
        // generator is not redefined). A run with no edit is left exactly as the generator made it; its counts replace
        // the answer only when an edit was applied.
        var hasEdits = await db.ExecuteScalarAsync<int?>(
            "SELECT OBJECT_ID(@name)", new { name = ApplySupplementalEditsProcedure }, tx) is not null;
        if (hasEdits)
        {
            var applied = await db.QuerySingleAsync<ApplySupplementalAnswer>(
                ApplySupplementalEditsProcedure,
                new { PayrollRunId = payrollRunId, ActedByUserId = actedByUserId },
                tx,
                commandType: CommandType.StoredProcedure,
                commandTimeout: 300);
            if (applied.EditsApplied > 0 || result is null)
                result = new PayrollRunGenerateResult
                {
                    PayrollRunId = applied.PayrollRunId,
                    PayslipCount = applied.PayslipCount,
                    PayslipsWithWarnings = applied.PayslipsWithWarnings,
                };
        }
        return result;
    }

    /// <summary>The procedure that applies HR's edits to a supplemental run, after its generator (script 128).</summary>
    public const string ApplySupplementalEditsProcedure = "payroll.usp_LineEdit_ApplySupplemental";

    /// <summary>Script 128: locks the run row inside the caller's transaction (the supplemental's regenerate takes it first).</summary>
    public const string LockRunProcedure = "payroll.usp_LineEdit_LockRun";

    /// <summary>payroll.usp_LineEdit_ApplySupplemental's one row: the run's counts as they now are, and the edits it applied.</summary>
    private sealed class ApplySupplementalAnswer
    {
        public int PayrollRunId { get; set; }
        public int PayslipCount { get; set; }
        public int PayslipsWithWarnings { get; set; }
        public int EditsApplied { get; set; }
    }

    /// <summary>payroll.usp_PayrollRun_DropExemptPayslips's one row: the run's counts as they now are, and what it removed.</summary>
    private sealed class DropExemptPayslipsAnswer
    {
        public int PayrollRunId { get; set; }
        public int PayslipCount { get; set; }
        public int PayslipsWithWarnings { get; set; }
        public int PayslipsRemoved { get; set; }
    }

    public async Task<PayrollRunStatusResult?> SendToReviewAsync(int payrollRunId, int actedByUserId)
    {
        using var db = _factory.Create();
        db.Open();
        return await SendToReviewAsync(db, null, payrollRunId, actedByUserId);
    }

    /// <summary>Script 130: production's send to review behind the checks Approve makes (a run out of date is refused).</summary>
    public const string SendToReviewCheckedProcedure = "payroll.usp_PayrollRun_SendToReviewChecked";

    /// <summary>
    /// Sends a draft to review on an open connection (public so a test can run it inside its own transaction). SCRIPT 130:
    /// through payroll.usp_PayrollRun_SendToReviewChecked, which refuses a run that reads out of date (a change saved after
    /// the last generation, what the payslips were computed from) before calling production's procedure; a database
    /// without the script gets production's procedure itself, as before. Comparing every payslip's inputs takes the
    /// time Approve's comparison takes, so it gets Approve's timeout.
    /// </summary>
    public static async Task<PayrollRunStatusResult?> SendToReviewAsync(IDbConnection db, IDbTransaction? tx, int payrollRunId, int actedByUserId)
    {
        var args = new { PayrollRunId = payrollRunId, ActedByUserId = actedByUserId };
        try
        {
            return await ReadFirstAndDrainAsync<PayrollRunStatusResult>(db, SendToReviewCheckedProcedure, args, tx, commandTimeout: 300);
        }
        catch (SqlException ex) when (ex.Number == MissingScriptException.ProcedureNotFound
                                      && ex.Message.Contains("usp_PayrollRun_SendToReviewChecked", StringComparison.OrdinalIgnoreCase))
        {
            return await db.QuerySingleOrDefaultAsync<PayrollRunStatusResult>(
                "payroll.usp_PayrollRun_SendToReview", args, tx, commandType: CommandType.StoredProcedure);
        }
    }

    public async Task<PayrollRunStatusResult?> ApproveAsync(int payrollRunId, int actedByUserId, bool allowEarlyLock = false,
        DateTime? expectedGeneratedAt = null)
    {
        using var db = _factory.Create();
        db.Open();
        return await ApproveAsync(db, null, payrollRunId, actedByUserId, allowEarlyLock, expectedGeneratedAt);
    }

    /// <summary>
    /// The approval on an open connection (public so a test can run it inside its own transaction). SCRIPT 128: the
    /// generation the Owner's list of changes showed goes AS DATETIME2 (handoff §11, the Dapper trap) - Dapper sends a DateTime as SQL
    /// datetime (3.33 ms), which never equals the stored DATETIME2(7) - and only where the script is applied, so a new API
    /// still approves on a database without it (the procedure would not know the parameter).
    /// </summary>
    public static async Task<PayrollRunStatusResult?> ApproveAsync(IDbConnection db, IDbTransaction? tx, int payrollRunId, int actedByUserId,
        bool allowEarlyLock, DateTime? expectedGeneratedAt)
    {
        var args = new DynamicParameters(new { PayrollRunId = payrollRunId, ActedByUserId = actedByUserId, AllowEarlyLock = allowEarlyLock });
        if (expectedGeneratedAt is not null
            && await db.ExecuteScalarAsync<int?>("SELECT OBJECT_ID(@name)", new { name = Scripts.PayBasisLineEdits128Marker }, tx) is not null)
            args.Add("ExpectedGeneratedAt", expectedGeneratedAt.Value, DbType.DateTime2);
        return await db.QuerySingleOrDefaultAsync<PayrollRunStatusResult>(
            "payroll.usp_PayrollRun_Approve",
            args,
            tx,
            commandType: CommandType.StoredProcedure,
            // Compares every payslip's inputs with the data now, then stamps expenses, reduces advances,
            // consumes adjustments, stamps settlements and settles leave payouts in the same transaction.
            commandTimeout: 300);
    }

    /// <summary>
    /// The two result sets of usp_PayrollRun_GetStaleness, read in order: the run (status, period end,
    /// the attendance cut-off of its last generation), then one row per employee and changed source.
    /// Null when the run does not exist.
    /// </summary>
    public async Task<PayrollRunStaleness?> GetStalenessAsync(int payrollRunId)
    {
        using var db = _factory.Create();
        using var multi = await db.QueryMultipleAsync(
            "payroll.usp_PayrollRun_GetStaleness",
            new { PayrollRunId = payrollRunId },
            commandType: CommandType.StoredProcedure,
            // Recomputes the fingerprint of every payslip in the run.
            commandTimeout: 120);

        var head = await multi.ReadSingleOrDefaultAsync<PayrollRunStaleness>();
        var items = (await multi.ReadAsync<PayrollRunStaleInput>()).ToList();
        if (head is null) return null;
        head.Items = items;
        return head;
    }

    public async Task<PayrollRunStatusResult?> CancelAsync(int payrollRunId, int actedByUserId, string? reason)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<PayrollRunStatusResult>(
            "payroll.usp_PayrollRun_Cancel",
            // Passed through even when blank: the procedure's "A reason is required to cancel a
            // payroll run." names what is missing better than any guess made here.
            new { PayrollRunId = payrollRunId, ActedByUserId = actedByUserId, Reason = reason },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<PaymentSheetRow>> GetPaymentSheetAsync(int payrollRunId)
    {
        using var db = _factory.Create();
        return await db.QueryAsync<PaymentSheetRow>(
            "payroll.usp_PayrollRun_GetPaymentSheet",
            new { PayrollRunId = payrollRunId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<StatutoryReportRow>> GetStatutoryReportAsync(int payrollRunId)
    {
        using var db = _factory.Create();
        var rows = (await db.QueryAsync<StatutoryReportRow>(
            "payroll.usp_PayrollRun_GetStatutoryReport",
            new { PayrollRunId = payrollRunId },
            commandType: CommandType.StoredProcedure)).ToList();

        // SCRIPT 128: production's report counts its wage base over Salary, Overtime, Leave and Attendance lines; the
        // generator also counts the exit-permission deductions and the lines added by hand that count for NSSF and tax.
        // Added here per payslip, so the base matches what NSSF and tax were computed on (past runs included).
        try
        {
            var extra = (await db.QueryAsync<StatutoryExtraBase>(
                "payroll.usp_LineEdit_GetExtraBase",
                new { PayrollRunId = payrollRunId },
                commandType: CommandType.StoredProcedure)).ToDictionary(x => x.PayslipId);
            foreach (var row in rows)
            {
                if (!extra.TryGetValue(row.PayslipId, out var x) || (x.ManualBasePrimary == 0 && x.ExitBasePrimary == 0)) continue;
                row.WageBasePrimary = (row.WageBasePrimary ?? 0) + x.ManualBasePrimary + x.ExitBasePrimary;
            }
        }
        catch (SqlException ex) when (MissingScriptException.IsMissingObject(ex.Number))
        {
        }
        return rows;
    }

    public async Task<IEnumerable<MyPayslip>> GetMyPayslipsAsync(int userId)
    {
        using var db = _factory.Create();
        return await db.QueryAsync<MyPayslip>(
            "payroll.usp_Payslip_GetMine",
            // The USER id, not an employee id: the procedure resolves the person through
            // hr.EMPLOYEE.UserId, so nobody can read another's pay by changing a number.
            new { UserId = userId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<EmployeePayslip>> GetPayslipsForEmployeeAsync(int employeeId)
    {
        using var db = _factory.Create();
        return await db.QueryAsync<EmployeePayslip>(
            "payroll.usp_Payslip_GetForEmployee",
            new { EmployeeId = employeeId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<PayslipLineLookup?> LookupLineAsync(string sourceType, int sourceId)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<PayslipLineLookup>(
            "payroll.usp_PayslipLine_Lookup",
            new { SourceType = sourceType, SourceId = sourceId },
            commandType: CommandType.StoredProcedure);
    }

    /// <summary>
    /// Script 108's answer (the unrostered days among the counts); script 103's eleven columns on a
    /// database that does not have 108 yet.
    /// </summary>
    public async Task<PayrollReadiness?> GetReadinessAsync(string periodYearMonth)
    {
        using var db = _factory.Create();
        try
        {
            return await db.QuerySingleOrDefaultAsync<PayrollReadiness>(
                "attendance.usp_PayrollReadiness_Get",
                new { PeriodYearMonth = periodYearMonth },
                commandType: CommandType.StoredProcedure);
        }
        catch (SqlException ex) when (MissingScriptException.IsMissingObject(ex.Number))
        {
            return await db.QuerySingleOrDefaultAsync<PayrollReadiness>(
                "attendance.usp_Attendance_PayrollReadiness",
                new { PeriodYearMonth = periodYearMonth },
                commandType: CommandType.StoredProcedure);
        }
    }

    // ─────────────────────────────── payslips ───────────────────────────────

    /// <summary>
    /// A payslip line's SourceId is the id in the SOURCE's own table — an ExpenseReimbursementId for
    /// an expense, an OvertimeRequestId for overtime — while every request page is keyed by
    /// RequestInstanceId. This maps one to the other for the lines that have a request behind them.
    ///
    /// The types listed are exactly the ones the generator writes with a typed-table id. Salary,
    /// Advance and Adjustment lines also carry a SourceId, but it points at a salary component, an
    /// advance or an adjustment — none of which is a request — so they are absent by design and
    /// resolve to null.
    /// </summary>
    private const string ResolveLineRequestsSql = @"
SELECT l.PayslipLineId, x.RequestInstanceId
FROM payroll.PAYSLIP_LINE l
CROSS APPLY (SELECT CASE l.SourceType
        WHEN 'Overtime'   THEN (SELECT o.RequestInstanceId FROM workflow.OVERTIME_REQUEST o     WHERE o.OvertimeRequestId      = l.SourceId)
        WHEN 'Tip'        THEN (SELECT t.RequestInstanceId FROM workflow.TIP_DISTRIBUTION t     WHERE t.TipDistributionId      = l.SourceId)
        WHEN 'Expense'    THEN (SELECT e.RequestInstanceId FROM workflow.EXPENSE_REIMBURSEMENT e WHERE e.ExpenseReimbursementId = l.SourceId)
        WHEN 'Separation' THEN (SELECT s.RequestInstanceId FROM workflow.SEPARATION s           WHERE s.SeparationId           = l.SourceId)
        WHEN 'Leave'      THEN (SELECT r.RequestInstanceId FROM workflow.LEAVE_REQUEST r        WHERE r.LeaveRequestId         = l.SourceId)
    END AS RequestInstanceId) x
WHERE l.PayslipId = @PayslipId AND l.SourceId IS NOT NULL AND x.RequestInstanceId IS NOT NULL;";

    public async Task<IEnumerable<PayslipShortDay>> GetPayslipShortDaysAsync(int payslipId)
    {
        using var db = _factory.Create();
        return await MissingScriptException.GuardAsync(Scripts.PayslipShortDays109, "payroll.usp_Payslip_ShortDays",
            () => db.QueryAsync<PayslipShortDay>("payroll.usp_Payslip_ShortDays", new { PayslipId = payslipId },
                commandType: CommandType.StoredProcedure));
    }

    public async Task<PayslipDetail> GetPayslipAsync(int payslipId)
    {
        using var db = _factory.Create();

        PayslipDetail detail;
        using (var multi = await db.QueryMultipleAsync(
            "payroll.usp_Payslip_Get",
            new { PayslipId = payslipId },
            commandType: CommandType.StoredProcedure))
        {
            detail = new PayslipDetail
            {
                Payslip = await multi.ReadSingleOrDefaultAsync<Payslip>(),
                Lines = (await multi.ReadAsync<PayslipLine>()).ToList(),
            };
        }

        if (detail.Payslip is null)
            return detail;

        // SCRIPT 128: the pay basis, safe for the employee reading their own payslip (no reason, no name).
        try
        {
            var basis = await db.QuerySingleOrDefaultAsync<PayslipBasisPlain>(
                "payroll.usp_PayBasis_GetForPayslip", new { PayslipId = payslipId }, commandType: CommandType.StoredProcedure);
            detail.Payslip.PayBasis = basis?.PayBasis;
            detail.Payslip.RunBasis = basis?.RunBasis;
        }
        catch (SqlException ex) when (MissingScriptException.IsMissingObject(ex.Number))
        {
        }

        if (detail.Lines.Count == 0)
            return detail;

        // EVERY FIGURE IS TRACEABLE. Resolved in a second read rather than by changing
        // usp_Payslip_Get, so the procedure the rest of the system relies on stays as written.
        var resolved = await db.QueryAsync<LineRequestLink>(
            ResolveLineRequestsSql, new { PayslipId = payslipId });

        var byLine = resolved.ToDictionary(r => r.PayslipLineId, r => r.RequestInstanceId);
        foreach (var line in detail.Lines)
        {
            if (byLine.TryGetValue(line.PayslipLineId, out var requestInstanceId))
                line.RequestInstanceId = requestInstanceId;
        }

        return detail;
    }

    public async Task<PayslipPaymentResult?> SetPaymentAsync(
        int payslipId, string paymentMethod, string? paymentReference, int actedByUserId)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<PayslipPaymentResult>(
            "payroll.usp_Payslip_SetPayment",
            new
            {
                PayslipId = payslipId,
                PaymentMethod = paymentMethod,
                PaymentReference = paymentReference,
                ActedByUserId = actedByUserId,
            },
            commandType: CommandType.StoredProcedure);
    }

    // ────────────────────────── the caller's own salary ──────────────────────────
    // KEYED BY USER ID, WHICH THE PROCEDURE RESOLVES TO AN EMPLOYEE ITSELF. No employee id crosses
    // the wire, so there is no parameter for a caller to change in order to read somebody else's
    // pay — the question these two answer is only ever "mine".

    public async Task<MyPayslipStatus?> GetMyStatusAsync(int userId)
    {
        using var db = _factory.Create();
        // QuerySingleOrDefault, not Single: no row is the ordinary answer before the month is
        // generated, and the controller turns it into null rather than an error.
        return await db.QuerySingleOrDefaultAsync<MyPayslipStatus>(
            "payroll.usp_Payslip_GetMyStatus",
            new { UserId = userId },
            commandType: CommandType.StoredProcedure);
    }

    // ─────────────────────────────── advances ───────────────────────────────

    public async Task<IEnumerable<SalaryAdvance>> GetAdvancesAsync(int? employeeId, bool openOnly)
    {
        using var db = _factory.Create();
        return await db.QueryAsync<SalaryAdvance>(
            "payroll.usp_Advance_GetList",
            new { EmployeeId = employeeId, OpenOnly = openOnly },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<SalaryAdvanceMonthlyResult?> UpdateAdvanceMonthlyAsync(
        int salaryAdvanceId, decimal monthlyDeduction, int actedByUserId)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<SalaryAdvanceMonthlyResult>(
            "payroll.usp_Advance_UpdateMonthly",
            new
            {
                SalaryAdvanceId = salaryAdvanceId,
                MonthlyDeduction = monthlyDeduction,
                ActedByUserId = actedByUserId,
            },
            commandType: CommandType.StoredProcedure);
    }

    // ────────────────────────────── adjustments ─────────────────────────────

    public async Task<IEnumerable<PayrollAdjustment>> GetAdjustmentsAsync(string targetPeriod)
    {
        using var db = _factory.Create();
        return await db.QueryAsync<PayrollAdjustment>(
            "payroll.usp_Adjustment_GetForPeriod",
            new { TargetPeriod = targetPeriod },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<PayrollAdjustmentBulkResult?> CreateAdjustmentsBulkAsync(
        PayrollAdjustmentBulkRequest request, int createdByUserId)
    {
        using var db = _factory.Create();
        db.Open();
        using var tx = db.BeginTransaction();
        var result = await CreateAdjustmentsBulkAsync(db, tx, request, createdByUserId);
        tx.Commit();
        return result;
    }

    /// <summary>The procedure that takes the rows of exempt people out of "Add for all employees" (script 134).</summary>
    public const string DropExemptBulkProcedure = "payroll.usp_Adjustment_DropExemptBulk";

    /// <summary>
    /// "Add for all employees" and, in the SAME transaction, script 134's clean-up. payroll.usp_Adjustment_CreateBulk is
    /// production's own (no numbered script defines it: trap 13) and gives somebody set to "No salary, attendance or
    /// roster" a row too, which no run would ever pay. With script 134 the highest adjustment id is read first, and
    /// payroll.usp_Adjustment_DropExemptBulk then deletes the rows this call made for such people; the count the page shows
    /// is lowered by them. Without script 134 the procedure's own answer stands, as before. Public so a test can run it
    /// inside its own transaction and roll it back.
    /// </summary>
    public static async Task<PayrollAdjustmentBulkResult?> CreateAdjustmentsBulkAsync(
        IDbConnection db, IDbTransaction tx, PayrollAdjustmentBulkRequest request, int createdByUserId)
    {
        var hasCleanUp = await db.ExecuteScalarAsync<int?>(
            "SELECT OBJECT_ID(@name)", new { name = DropExemptBulkProcedure }, tx) is not null;
        var lastId = hasCleanUp
            ? await db.QuerySingleAsync<int>("payroll.usp_Adjustment_GetLastId", transaction: tx, commandType: CommandType.StoredProcedure)
            : 0;

        var result = await db.QuerySingleOrDefaultAsync<PayrollAdjustmentBulkResult>(
            "payroll.usp_Adjustment_CreateBulk",
            new
            {
                request.ComponentTypeId,
                request.Amount,
                request.CurrencyCode,
                request.TargetPeriod,
                request.Reason,
                CreatedByUserId = createdByUserId,
                request.BranchId,
            },
            tx,
            commandType: CommandType.StoredProcedure);
        if (!hasCleanUp)
            return result;

        var dropped = await db.QuerySingleAsync<int>(
            DropExemptBulkProcedure,
            new
            {
                AfterId = lastId,
                request.ComponentTypeId,
                request.TargetPeriod,
                request.Reason,
                CreatedByUserId = createdByUserId,
            },
            tx,
            commandType: CommandType.StoredProcedure);
        if (dropped > 0 && result is not null)
            result.EmployeesGiven = Math.Max(0, result.EmployeesGiven - dropped);
        return result;
    }

    public async Task<PayrollAdjustmentDeleteResult?> DeleteAdjustmentAsync(int payrollAdjustmentId, int actedByUserId)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<PayrollAdjustmentDeleteResult>(
            "payroll.usp_Adjustment_Delete",
            new { PayrollAdjustmentId = payrollAdjustmentId, ActedByUserId = actedByUserId },
            commandType: CommandType.StoredProcedure);
    }

    // ─────────────────────────────── reference ──────────────────────────────

    /// <summary>
    /// The component catalogue, with IsStanding. A plain read over hr.COMPONENT_TYPE rather than
    /// hr.usp_ComponentType_GetAll, which does not return that column — and the flag is the whole
    /// point of the list: it is what separates a component a person is assigned from one a payroll
    /// run produces.
    /// </summary>
    public async Task<IEnumerable<PayrollComponentType>> GetComponentTypesAsync()
    {
        const string sql = @"
SELECT ComponentTypeId, Name, Category, [Sign], IsStanding, SystemCode, IsActive
FROM hr.COMPONENT_TYPE
ORDER BY Category, Name;";

        using var db = _factory.Create();
        return await db.QueryAsync<PayrollComponentType>(sql);
    }
    // ───────────────── script 128: the pay basis and payslip lines edited by hand ─────────────────
    // Every rule is the procedures' (payroll.usp_PayBasis_*, payroll.usp_LineEdit_*). A write can wait on a run that is
    // being generated (they take its lock), so each gets Generate's timeout.

    private const string Script128 = Scripts.PayBasisLineEdits128;

    /// <summary>
    /// Reads the FIRST result set of a procedure, then every result set after it, so an error raised after the first one
    /// reaches the caller (handoff §11): SqlClient raises it only when the reader moves past the rows that came before it.
    /// Public so a test can prove it with a procedure that answers a row and then refuses.
    /// </summary>
    public static async Task<T?> ReadFirstAndDrainAsync<T>(IDbConnection db, string procedure, object args, IDbTransaction? tx = null, int? commandTimeout = null)
    {
        using var reader = await db.ExecuteReaderAsync(procedure, args, tx, commandTimeout, CommandType.StoredProcedure);
        var parser = reader.GetRowParser<T>();
        var first = default(T);
        if (reader.Read())
            first = parser(reader);
        while (reader.Read()) { }
        while (reader.NextResult())
            while (reader.Read()) { }
        return first;
    }

    public async Task<PayrollRunCreated?> CreateRunWithBasisAsync(string periodYearMonth, int createdByUserId, string? notes, string? reason)
    {
        using var db = _factory.Create();
        db.Open();
        // Create's answer streams first; the basis is written after it, in a transaction of its own. A refusal there comes
        // after the answer: read everything, then make sure the basis row is really there.
        var created = await MissingScriptException.GuardAsync(Script128, "payroll.usp_PayBasis_CreateRun",
            () => ReadFirstAndDrainAsync<PayrollRunCreated>(db, "payroll.usp_PayBasis_CreateRun",
                new { PeriodYearMonth = periodYearMonth, CreatedByUserId = createdByUserId, Notes = notes, Reason = reason },
                commandTimeout: 300));
        if (created is null)
            return null;
        var basis = await db.QuerySingleOrDefaultAsync<RunChangeSummary>(
            "payroll.usp_LineEdit_GetForRun", new { created.PayrollRunId, ViewerUserId = createdByUserId },
            commandType: CommandType.StoredProcedure);
        if (basis is null || basis.PayBasis != PayBases.Full)
            throw new PayBasisNotSetException(created.PayrollRunId);
        return created;
    }

    public Task<PayrollChangeSaved?> SetRunBasisAsync(int payrollRunId, string payBasis, string? reason, int actedByUserId)
        => WriteAsync("payroll.usp_PayBasis_SetRun",
            new { PayrollRunId = payrollRunId, PayBasis = payBasis, Reason = reason, ActedByUserId = actedByUserId });

    public Task<PayrollChangeSaved?> SetEmployeeBasisAsync(int payrollRunId, int employeeId, string? basis, string? reason, int actedByUserId)
        => WriteAsync("payroll.usp_PayBasis_SetEmployee",
            new { PayrollRunId = payrollRunId, EmployeeId = employeeId, Basis = basis, Reason = reason, ActedByUserId = actedByUserId });

    public Task<PayrollChangeSaved?> SaveLineEditAsync(int payrollRunId, int employeeId, PayslipLineEditRequest request, int actedByUserId)
        => WriteAsync("payroll.usp_LineEdit_Save", new
        {
            PayrollRunId = payrollRunId,
            EmployeeId = employeeId,
            request.SourceType,
            request.SourceId,
            ComponentTypeId = request.LineEditId is null ? request.ComponentTypeId : (int?)null,
            request.CurrencyCode,
            request.LineEditId,
            request.SeenAmount,
            NewAmount = request.Amount,
            request.Reason,
            ActedByUserId = actedByUserId,
        });

    public Task<PayrollChangeSaved?> AddLineAsync(int payrollRunId, int employeeId, PayslipLineAddRequest request, int actedByUserId)
        => WriteAsync("payroll.usp_LineEdit_Add", new
        {
            PayrollRunId = payrollRunId,
            EmployeeId = employeeId,
            request.ComponentTypeId,
            request.Amount,
            request.CurrencyCode,
            request.InStatutoryBase,
            request.Label,
            request.Reason,
            ActedByUserId = actedByUserId,
        });

    public Task<PayrollChangeSaved?> RevertEditAsync(int lineEditId, string? reason, int actedByUserId)
        => WriteAsync("payroll.usp_LineEdit_Revert", new { LineEditId = lineEditId, Reason = reason, ActedByUserId = actedByUserId });

    private async Task<PayrollChangeSaved?> WriteAsync(string procedure, object args)
    {
        using var db = _factory.Create();
        return await MissingScriptException.GuardAsync(Script128, procedure,
            () => db.QuerySingleOrDefaultAsync<PayrollChangeSaved>(procedure, args, commandType: CommandType.StoredProcedure, commandTimeout: 300));
    }

    public async Task<PayslipFound?> FindPayslipAsync(int payrollRunId, int employeeId)
    {
        using var db = _factory.Create();
        try
        {
            return await db.QuerySingleOrDefaultAsync<PayslipFound>(
                "payroll.usp_LineEdit_FindPayslip", new { PayrollRunId = payrollRunId, EmployeeId = employeeId },
                commandType: CommandType.StoredProcedure);
        }
        catch (SqlException ex) when (MissingScriptException.IsMissingObject(ex.Number))
        {
            return null;
        }
    }

    /// <summary>The four result sets of payroll.usp_LineEdit_GetForRun, in order; Available = false without script 128.</summary>
    public async Task<PayrollRunChanges> GetRunChangesAsync(int payrollRunId, int? viewerUserId)
    {
        using var db = _factory.Create();
        try
        {
            using var multi = await db.QueryMultipleAsync(
                "payroll.usp_LineEdit_GetForRun", new { PayrollRunId = payrollRunId, ViewerUserId = viewerUserId },
                commandType: CommandType.StoredProcedure, commandTimeout: 120);
            return new PayrollRunChanges
            {
                Run = await multi.ReadSingleOrDefaultAsync<RunChangeSummary>(),
                Employees = (await multi.ReadAsync<EmployeeBasisRow>()).ToList(),
                Edits = (await multi.ReadAsync<LineEditRow>()).ToList(),
                Log = (await multi.ReadAsync<EditLogRow>()).ToList(),
            };
        }
        catch (SqlException ex) when (MissingScriptException.IsMissingObject(ex.Number))
        {
            return new PayrollRunChanges { Available = false };
        }
    }

    /// <summary>Script 130: the run's people (none for a supplemental), the reader's own row marked; Available = false without the script.</summary>
    public async Task<PayrollRunPeople> GetRunPeopleAsync(int payrollRunId, int? viewerUserId)
    {
        using var db = _factory.Create();
        try
        {
            var people = await db.QueryAsync<PayrollRunPerson>(
                "payroll.usp_PayBasis_GetPeople", new { PayrollRunId = payrollRunId, ViewerUserId = viewerUserId },
                commandType: CommandType.StoredProcedure, commandTimeout: 120);
            return new PayrollRunPeople { People = people.ToList() };
        }
        catch (SqlException ex) when (MissingScriptException.IsMissingObject(ex.Number))
        {
            return new PayrollRunPeople { Available = false };
        }
    }

    /// <summary>The four result sets of payroll.usp_LineEdit_GetForPayslip, in order; Available = false without script 128.</summary>
    public async Task<PayslipChanges> GetPayslipChangesAsync(int payslipId, int? viewerUserId)
    {
        using var db = _factory.Create();
        try
        {
            using var multi = await db.QueryMultipleAsync(
                "payroll.usp_LineEdit_GetForPayslip", new { PayslipId = payslipId, ViewerUserId = viewerUserId },
                commandType: CommandType.StoredProcedure);
            return new PayslipChanges
            {
                Basis = await multi.ReadSingleOrDefaultAsync<PayslipBasisInfo>(),
                Edits = (await multi.ReadAsync<LineEditRow>()).ToList(),
                Log = (await multi.ReadAsync<EditLogRow>()).ToList(),
                LineKeys = (await multi.ReadAsync<LineKeyRow>()).ToList(),
            };
        }
        catch (SqlException ex) when (MissingScriptException.IsMissingObject(ex.Number))
        {
            return new PayslipChanges { Available = false };
        }
    }
}

/// <summary>
/// The run was created (usp_PayrollRun_Create answered) but its full-salary row is not there: the second step of
/// payroll.usp_PayBasis_CreateRun failed after the answer. The run exists, paid by attendance.
/// </summary>
public sealed class PayBasisNotSetException : Exception
{
    public int PayrollRunId { get; }

    public PayBasisNotSetException(int payrollRunId)
        : base("The run was created by attendance; set it to full salary on its page.")
        => PayrollRunId = payrollRunId;
}
