using MokaCo.HRMS.Model.Payroll;

namespace MokaCo.HRMS.Repository.Payroll;

/// <summary>
/// Dapper access to the payroll schema. Every method is one stored procedure, and every RULE those
/// procedures enforce is left to them: the attendance gate, the lock on an approved run, the bound
/// on a monthly deduction, the refusal to delete a consumed adjustment. Nothing is re-checked here.
/// </summary>
public interface IPayrollRepository
{
    // --- runs ---
    Task<IEnumerable<PayrollRunListItem>> GetRunsAsync();

    /// <summary>
    /// Creates a run for a period. Refuses when a live run already exists for it, when attendance is
    /// not ready, or when a currency in play has no rate on file — each with its own sentence.
    /// </summary>
    Task<PayrollRunCreated?> CreateRunAsync(
        string periodYearMonth, int createdByUserId, string? notes, string? runType);

    /// <summary>The run page in one round trip: header, frozen rates, totals, history.</summary>
    Task<PayrollRunDetail> GetRunAsync(int payrollRunId);

    /// <summary>The run's payslips, with each person's pay basis and edits merged in (script 128; defaults without it).</summary>
    Task<IEnumerable<PayslipListItem>> GetRunPayslipsAsync(int payrollRunId, int? viewerUserId = null);

    /// <summary>
    /// Rebuilds every payslip in the run from the data as it stands. Destructive and repeatable while
    /// Draft or Review; a locked run refuses, and that refusal is the point.
    /// </summary>
    Task<PayrollRunGenerateResult?> GenerateAsync(int payrollRunId, int actedByUserId);

    /// <summary>
    /// The off-cycle generator: pays approved, unconsumed adjustments for the period and computes no
    /// statutory contributions. Refuses — in its own words — when the primary is not locked, when
    /// there is nothing to pay, or when another supplemental is already open.
    /// </summary>
    Task<PayrollRunGenerateResult?> GenerateSupplementalAsync(int payrollRunId, int actedByUserId);

    Task<PayrollRunStatusResult?> SendToReviewAsync(int payrollRunId, int actedByUserId);

    /// <summary>
    /// THE LOCK. One transaction stamps the run, marks expenses reimbursed, reduces advance balances
    /// and consumes adjustments — and refuses outright on a run that is already closed, which is what
    /// makes it safe to press twice.
    /// </summary>
    /// <remarks>Script 128: <paramref name="expectedGeneratedAt"/> (sent as DATETIME2, only where the script is applied) is the
    /// generation the Owner's list of changes showed; the procedure refuses a run regenerated since.</remarks>
    Task<PayrollRunStatusResult?> ApproveAsync(int payrollRunId, int actedByUserId, bool allowEarlyLock = false, DateTime? expectedGeneratedAt = null);

    /// <summary>payroll.usp_PayrollRun_GetStaleness: what changed since the run was generated (QA3 PAY-5).</summary>
    Task<PayrollRunStaleness?> GetStalenessAsync(int payrollRunId);

    Task<PayrollRunStatusResult?> CancelAsync(int payrollRunId, int actedByUserId, string? reason);

    /// <summary>Approved runs only — the procedure refuses a draft, because a draft still changes.</summary>
    Task<IEnumerable<PaymentSheetRow>> GetPaymentSheetAsync(int payrollRunId);

    /// <summary>The attendance gate for a period, read on its own so the panel can explain a refusal first.</summary>
    Task<PayrollReadiness?> GetReadinessAsync(string periodYearMonth);

    // --- payslips ---
    /// <summary>
    /// The payslip and its lines, with each request-backed line's RequestInstanceId resolved so the
    /// document can link every figure to the request that produced it.
    /// </summary>
    Task<PayslipDetail> GetPayslipAsync(int payslipId);

    /// <summary>Script 109: the days behind the payslip's short-days line. Throws MissingScriptException without it.</summary>
    Task<IEnumerable<PayslipShortDay>> GetPayslipShortDaysAsync(int payslipId);

    Task<PayslipPaymentResult?> SetPaymentAsync(
        int payslipId, string paymentMethod, string? paymentReference, int actedByUserId);

    /// <summary>
    /// The caller's own salary standing for the current period — one row, or null when the month
    /// has not been generated. Keyed by USER, not employee: the procedure resolves the link itself,
    /// so a caller cannot ask about somebody else by changing a number.
    /// </summary>
    Task<MyPayslipStatus?> GetMyStatusAsync(int userId);

    /// <summary>
    /// The statutory sheet for a run — per employee, in the run's PRIMARY currency because a
    /// contribution base is one legal figure rather than a pair.
    /// </summary>
    Task<IEnumerable<StatutoryReportRow>> GetStatutoryReportAsync(int payrollRunId);

    // --- payslips, read from the other side ---
    /// <summary>The signed-in user's own payslips. APPROVED runs only — the procedure joins on it.</summary>
    Task<IEnumerable<MyPayslip>> GetMyPayslipsAsync(int userId);

    /// <summary>One employee's payslips across every run, drafts included — the HR tab.</summary>
    Task<IEnumerable<EmployeePayslip>> GetPayslipsForEmployeeAsync(int employeeId);

    /// <summary>
    /// "Was this request ever paid?" Null means not yet — which the controller answers as a 404, so
    /// the request pages can render the badge only on a hit.
    /// </summary>
    Task<PayslipLineLookup?> LookupLineAsync(string sourceType, int sourceId);

    // --- advances ---
    Task<IEnumerable<SalaryAdvance>> GetAdvancesAsync(int? employeeId, bool openOnly);

    // Creation lives in ISalaryAdvanceRepository (workflow.usp_SalaryAdvance_Create): the ledger row
    // is written by the final approval of a request, and payroll.usp_Advance_Create refuses.

    /// <summary>
    /// Reschedules what comes off each month. Deliberately NOT a request: it changes the pace of
    /// recovery, never what is owed, and holding up a hardship reschedule for two signatures would
    /// punish the person already short of money.
    /// </summary>
    Task<SalaryAdvanceMonthlyResult?> UpdateAdvanceMonthlyAsync(
        int salaryAdvanceId, decimal monthlyDeduction, int actedByUserId);

    // --- adjustments ---
    Task<IEnumerable<PayrollAdjustment>> GetAdjustmentsAsync(string targetPeriod);

    // Creation of ONE adjustment lives in IPayrollAdjustmentRepository
    // (workflow.usp_PayrollAdjustment_Create): the row is written by the final approval of a
    // request, and payroll.usp_Adjustment_Create refuses. The bulk create below is the single
    // exception, and it is a different act — see its own note.

    /// <summary>
    /// One adjustment for every active employee — payroll.usp_Adjustment_CreateBulk.
    ///
    /// The procedure owns all of it: who counts as active (not deleted, and not terminated before
    /// the target period starts), the branch narrowing, and the skip that makes a re-run safe. It
    /// returns the number of rows it wrote, which is why this is a Query and not an Execute.
    /// </summary>
    Task<PayrollAdjustmentBulkResult?> CreateAdjustmentsBulkAsync(
        PayrollAdjustmentBulkRequest request, int createdByUserId);

    Task<PayrollAdjustmentDeleteResult?> DeleteAdjustmentAsync(int payrollAdjustmentId, int actedByUserId);

    // --- reference ---
    /// <summary>The component catalogue the adjustment form picks from, IsStanding included.</summary>
    Task<IEnumerable<PayrollComponentType>> GetComponentTypesAsync();

    // --- script 128: the pay basis and payslip lines edited by hand ---
    /// <summary>
    /// A primary run created on FULL SALARY (payroll.usp_PayBasis_CreateRun). Throws <see cref="PayBasisNotSetException"/>
    /// when the run was created but its basis could not be written (it then exists, paid by attendance).
    /// </summary>
    Task<PayrollRunCreated?> CreateRunWithBasisAsync(string periodYearMonth, int createdByUserId, string? notes, string? reason);
    Task<PayrollChangeSaved?> SetRunBasisAsync(int payrollRunId, string payBasis, string? reason, int actedByUserId);
    /// <param name="basis">Attendance, Full, or null = back to the run's.</param>
    Task<PayrollChangeSaved?> SetEmployeeBasisAsync(int payrollRunId, int employeeId, string? basis, string? reason, int actedByUserId);
    Task<PayrollChangeSaved?> SaveLineEditAsync(int payrollRunId, int employeeId, PayslipLineEditRequest request, int actedByUserId);
    Task<PayrollChangeSaved?> AddLineAsync(int payrollRunId, int employeeId, PayslipLineAddRequest request, int actedByUserId);
    Task<PayrollChangeSaved?> RevertEditAsync(int lineEditId, string? reason, int actedByUserId);
    /// <summary>A person's payslip in a run as it is now (every generation renumbers them); null when none.</summary>
    Task<PayslipFound?> FindPayslipAsync(int payrollRunId, int employeeId);
    Task<PayrollRunChanges> GetRunChangesAsync(int payrollRunId, int? viewerUserId);
    /// <summary>Script 130: the run's people, their pay basis and the readiness counts of their month.</summary>
    Task<PayrollRunPeople> GetRunPeopleAsync(int payrollRunId, int? viewerUserId);
    Task<PayslipChanges> GetPayslipChangesAsync(int payslipId, int? viewerUserId);
}
