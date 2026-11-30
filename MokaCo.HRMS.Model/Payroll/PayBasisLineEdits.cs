namespace MokaCo.HRMS.Model.Payroll;

// Script 128: the pay basis of a run (attendance or full salary) and of each person in it, and payslip lines edited by
// hand before the Owner approves. Every rule lives in the procedures (payroll.usp_PayBasis_*, payroll.usp_LineEdit_*);
// these are the shapes that travel.

/// <summary>The two pay bases. A run with no basis row reads Attendance (every run made before script 128).</summary>
public static class PayBases
{
    public const string Attendance = "Attendance";
    public const string Full = "Full";

    /// <summary>"Attendance" or "Full" whatever the case typed; null or blank = Attendance; anything else = null (refused).</summary>
    public static string? Normalize(string? basis)
    {
        if (string.IsNullOrWhiteSpace(basis))
            return Attendance;
        var t = basis.Trim();
        if (string.Equals(t, Attendance, StringComparison.OrdinalIgnoreCase)) return Attendance;
        if (string.Equals(t, Full, StringComparison.OrdinalIgnoreCase)) return Full;
        return null;
    }
}

/// <summary>
/// PUT runs/{id}/basis: the run paid by attendance or on full salary, with a reason the Owner reads. The basis is read
/// from <c>payBasis</c> or <c>basis</c> (the person's endpoint's name), whichever is given.
/// </summary>
public class PayrollBasisRequest
{
    public string? PayBasis { get; set; }
    /// <summary>The same as PayBasis, under the name the person's endpoint uses.</summary>
    public string? Basis { get; set; }
    public string? Reason { get; set; }

    /// <summary>The basis as sent, under either name (PayBasis first).</summary>
    public string? Given => string.IsNullOrWhiteSpace(PayBasis) ? Basis : PayBasis;
}

/// <summary>
/// PUT runs/{id}/employees/{employeeId}/basis: one person paid the other way; no basis = back to the run's. The basis is
/// read from <c>basis</c> or <c>payBasis</c> (the run's endpoint's name), whichever is given.
/// </summary>
public class PayrollEmployeeBasisRequest
{
    public string? Basis { get; set; }
    /// <summary>The same as Basis, under the name the run's endpoint uses.</summary>
    public string? PayBasis { get; set; }
    public string? Reason { get; set; }

    /// <summary>The basis as sent, under either name (Basis first).</summary>
    public string? Given => string.IsNullOrWhiteSpace(Basis) ? PayBasis : Basis;
}

/// <summary>
/// PUT runs/{id}/employees/{employeeId}/lines: a line edited by hand, named by its STABLE KEY (kind, record, component
/// type, currency) - never by its id, which every generation renumbers - or, for a line added by hand, by its edit's id.
/// SeenAmount is the figure the editor saw: a line that reads something else now is refused, never overwritten.
/// </summary>
public class PayslipLineEditRequest
{
    public string? SourceType { get; set; }
    public int? SourceId { get; set; }
    /// <summary>Null when the body leaves it out: the procedure then says which line is missing (never "no longer on the payslip").</summary>
    public int? ComponentTypeId { get; set; }
    public string? CurrencyCode { get; set; }
    public int? LineEditId { get; set; }
    public decimal? SeenAmount { get; set; }
    public decimal? Amount { get; set; }
    public string? Reason { get; set; }
}

/// <summary>POST runs/{id}/employees/{employeeId}/lines: a line added by hand.</summary>
public class PayslipLineAddRequest
{
    /// <summary>Null when the body leaves it out: the procedure asks for the type of the line.</summary>
    public int? ComponentTypeId { get; set; }
    public decimal? Amount { get; set; }
    public string? CurrencyCode { get; set; }
    /// <summary>Counts for NSSF and income tax; null = the way the generator counts that kind of line.</summary>
    public bool? InStatutoryBase { get; set; }
    /// <summary>Shown on the payslip as the line's note (the employee reads it; the reason never).</summary>
    public string? Label { get; set; }
    public string? Reason { get; set; }
}

/// <summary>POST line-edits/{lineEditId}/revert: back to the computed figure (an added line goes).</summary>
public class PayslipEditRevertRequest
{
    public string? Reason { get; set; }
}

/// <summary>
/// The answer to every change: saved (always, or the call failed), then regenerated straight after when the caller may
/// prepare payroll. PayslipId is the person's payslip AFTER the regenerate - every generation gives every payslip a new id.
/// </summary>
public class PayrollChangeResult
{
    public int PayrollRunId { get; set; }
    public int? EmployeeId { get; set; }
    public int? LineEditId { get; set; }
    public int? PayslipId { get; set; }
    public bool Regenerated { get; set; }
    /// <summary>Why the run was not regenerated (the generator's own sentence, or that the caller may not); null when it was.</summary>
    public string? RegenerateError { get; set; }
    /// <summary>
    /// The run had never been generated, so nothing was regenerated (a basis set before the first Generate): the change
    /// waits for the first Generate, and nothing reads out of date. RegenerateError is then null.
    /// </summary>
    public bool NotGeneratedYet { get; set; }
    public DateTime? GeneratedAt { get; set; }
}

/// <summary>What one write procedure answers: the run, the person (null for the run), the edit (null for a basis).</summary>
public class PayrollChangeSaved
{
    public int PayrollRunId { get; set; }
    public int? EmployeeId { get; set; }
    public int? LineEditId { get; set; }
}

/// <summary>A person's payslip in a run as it is now (payroll.usp_LineEdit_FindPayslip).</summary>
public class PayslipFound
{
    public int PayslipId { get; set; }
    public DateTime? GeneratedAt { get; set; }
}

/// <summary>Set 1 of payroll.usp_LineEdit_GetForRun: the run's basis and the counts of its changes.</summary>
public class RunChangeSummary
{
    public int PayrollRunId { get; set; }
    public string Status { get; set; } = string.Empty;
    public string RunType { get; set; } = PayrollRunTypes.Primary;
    /// <summary>The generation the list describes. The Approve dialog keeps it and sends it back (expectedGeneratedAt).</summary>
    public DateTime? GeneratedAt { get; set; }
    public string PayBasis { get; set; } = PayBases.Attendance;
    public string? BasisReason { get; set; }
    public string? BasisSetByName { get; set; }
    public DateTime? BasisSetAtUtc { get; set; }
    /// <summary>The person who set the run's basis is paid by this run (a grey note for the Owner).</summary>
    public bool BasisSetByIsPaid { get; set; }
    /// <summary>
    /// ...and gained from it: they are on full salary in this run and attendance would have deducted something from their
    /// own payslip (payroll.fn_PayBasis_FullWaives). Red for the Owner; otherwise the routine run basis stays neutral.
    /// </summary>
    public bool BasisSetByGains { get; set; }
    public int FullCount { get; set; }
    public int OwnBasisCount { get; set; }
    public int EditCount { get; set; }
    public int WaitingCount { get; set; }
    public int NotAppliedCount { get; set; }
    public int ChangedCount { get; set; }
    public int ExemptCount { get; set; }
    /// <summary>A change was saved after the last generation: Approve refuses until the run is regenerated.</summary>
    public bool ChangedSinceGenerated { get; set; }
    /// <summary>The reader is the Owner or the Admin (they may change their own pay).</summary>
    public bool ViewerHasFullAccess { get; set; }
}

/// <summary>A person paid the other way in a run (set 2).</summary>
public class EmployeeBasisRow
{
    public int EmployeeId { get; set; }
    public string? EmployeeName { get; set; }
    public string Basis { get; set; } = PayBases.Attendance;
    public string? Reason { get; set; }
    public string? SetByName { get; set; }
    public DateTime SetAtUtc { get; set; }
    public int? PayslipId { get; set; }
    public bool HasPayslip { get; set; }
    public bool IsExempt { get; set; }
    /// <summary>Set by the person it pays (red for the Owner).</summary>
    public bool ByPersonPaid { get; set; }
}

/// <summary>A current line edit (set 3; also one payslip's edits). State: Applied, Waiting, NotApplied, Changed, Exempt.</summary>
public class LineEditRow
{
    public int LineEditId { get; set; }
    public int EmployeeId { get; set; }
    public string? EmployeeName { get; set; }
    public int? PayslipId { get; set; }
    /// <summary>The line the edit maps to now; null when removed (0) or not applied.</summary>
    public int? PayslipLineId { get; set; }
    public decimal? LineAmount { get; set; }
    public bool IsAdded { get; set; }
    public string SourceType { get; set; } = string.Empty;
    public int? SourceId { get; set; }
    public int ComponentTypeId { get; set; }
    public string? ComponentName { get; set; }
    /// <summary>The type's system code (BASIC, INDEMNITY, UNUSED_LEAVE...): the page's warnings need it.</summary>
    public string? ComponentCode { get; set; }
    public string? Category { get; set; }
    public string CurrencyCode { get; set; } = string.Empty;
    /// <summary>The computed figure the edit was decided against.</summary>
    public decimal? ComputedAtEdit { get; set; }
    /// <summary>What the last generation computed under the edit (null = nothing computed).</summary>
    public decimal? ComputedAmount { get; set; }
    public decimal NewAmount { get; set; }
    public bool? InStatutoryBase { get; set; }
    public string? Label { get; set; }
    public string Reason { get; set; } = string.Empty;
    public string? EditedByName { get; set; }
    public DateTime EditedAtUtc { get; set; }
    public bool ByPersonPaid { get; set; }
    public string State { get; set; } = string.Empty;
    /// <summary>The record's own figure: tips distributed, the expense as approved, what is still owed on the advance.</summary>
    public decimal? SourceLimit { get; set; }
}

/// <summary>A row of the insert-only record of changes (set 4).</summary>
public class EditLogRow
{
    public int EditLogId { get; set; }
    public int? EmployeeId { get; set; }
    public string? EmployeeName { get; set; }
    /// <summary>RunBasis, EmpBasis or Line.</summary>
    public string Kind { get; set; } = string.Empty;
    /// <summary>Set, Cleared, Edited, Confirmed, Added, Changed, Removed or Reverted.</summary>
    public string Action { get; set; } = string.Empty;
    public int? LineEditId { get; set; }
    public string? ComponentName { get; set; }
    public string? SourceType { get; set; }
    public string? CurrencyCode { get; set; }
    public decimal? OldAmount { get; set; }
    public decimal? NewAmount { get; set; }
    public string? OldBasis { get; set; }
    public string? NewBasis { get; set; }
    public string Reason { get; set; } = string.Empty;
    public string? ActedByName { get; set; }
    public DateTime ActedAtUtc { get; set; }
    public bool ByPersonPaid { get; set; }
}

/// <summary>GET runs/{id}/changes: everything changed by hand in a run (the run page's card and the Approve dialog).</summary>
public class PayrollRunChanges
{
    /// <summary>False on a database without script 128: nothing can be changed by hand there yet.</summary>
    public bool Available { get; set; } = true;
    public RunChangeSummary? Run { get; set; }
    public List<EmployeeBasisRow> Employees { get; set; } = [];
    public List<LineEditRow> Edits { get; set; } = [];
    public List<EditLogRow> Log { get; set; } = [];
}

/// <summary>Set 1 of payroll.usp_LineEdit_GetForPayslip: the payslip's pay basis and whether it pays the reader.</summary>
public class PayslipBasisInfo
{
    public int PayslipId { get; set; }
    public int PayrollRunId { get; set; }
    public int EmployeeId { get; set; }
    public string Status { get; set; } = string.Empty;
    public string RunType { get; set; } = PayrollRunTypes.Primary;
    public DateTime? GeneratedAt { get; set; }
    public string RunBasis { get; set; } = PayBases.Attendance;
    public string? OwnBasis { get; set; }
    public string EffectiveBasis { get; set; } = PayBases.Attendance;
    public string? Reason { get; set; }
    public string? SetByName { get; set; }
    public DateTime? SetAtUtc { get; set; }
    public bool OwnBasisByPersonPaid { get; set; }
    /// <summary>The payslip pays the person reading it (no pencil unless they hold every permission).</summary>
    public bool IsViewerOwn { get; set; }
    public bool ViewerHasFullAccess { get; set; }
    public bool IsExempt { get; set; }
}

/// <summary>A line's key on the payslip (set 4): what a save sends back, and the record's own figure for the warnings.</summary>
public class LineKeyRow
{
    public int PayslipLineId { get; set; }
    public int ComponentTypeId { get; set; }
    public string? ComponentCode { get; set; }
    public decimal? SourceLimit { get; set; }
}

/// <summary>GET payslips/{id}/changes (payroll readers only; never the employee).</summary>
public class PayslipChanges
{
    public bool Available { get; set; } = true;
    public PayslipBasisInfo? Basis { get; set; }
    public List<LineEditRow> Edits { get; set; } = [];
    public List<EditLogRow> Log { get; set; } = [];
    public List<LineKeyRow> LineKeys { get; set; } = [];
}

/// <summary>payroll.usp_LineEdit_GetMarks: one row per payslip, merged into the run's grid.</summary>
public class PayslipEditMarks
{
    public int PayslipId { get; set; }
    public int EmployeeId { get; set; }
    public string Basis { get; set; } = PayBases.Attendance;
    public bool BasisIsOwn { get; set; }
    public string? BasisReason { get; set; }
    public int EditCount { get; set; }
    public int WaitingCount { get; set; }
    public int NotAppliedCount { get; set; }
    public int ChangedCount { get; set; }
    public bool IsViewerOwn { get; set; }
}

/// <summary>payroll.usp_PayBasis_GetForPayslip: safe for the employee reading their own payslip (no reason, no name).</summary>
public class PayslipBasisPlain
{
    public int PayslipId { get; set; }
    public string? PayBasis { get; set; }
    public string? RunBasis { get; set; }
}

/// <summary>payroll.usp_LineEdit_GetExtraBase: what the statutory report's wage base adds per payslip.</summary>
public class StatutoryExtraBase
{
    public int PayslipId { get; set; }
    public int EmployeeId { get; set; }
    public decimal ManualBasePrimary { get; set; }
    public decimal ExitBasePrimary { get; set; }
}

/// <summary>
/// Script 130 (payroll.usp_PayBasis_GetPeople): one person a primary run pays, their pay basis in it, and the readiness
/// counts of their own month - what would refuse Generate if they were paid by attendance. The run page lists them before
/// the first Generate, and the pay basis dialog warns from it before somebody whose month is not ready is set to attendance.
/// </summary>
public class PayrollRunPerson
{
    public int EmployeeId { get; set; }
    public string EmployeeName { get; set; } = string.Empty;
    public string? BranchName { get; set; }
    /// <summary>Their pay basis in the run: their own, else the run's.</summary>
    public string Basis { get; set; } = PayBases.Attendance;
    public bool IsOwn { get; set; }
    public string? OwnReason { get; set; }
    /// <summary>Their payslip once the run is generated.</summary>
    public int? PayslipId { get; set; }
    public DateTime? CountedUpTo { get; set; }
    public int UnprocessedPunches { get; set; }
    public int OpenAnomalies { get; set; }
    public int PendingCorrections { get; set; }
    public int RosteredDaysWithNoRecord { get; set; }
    public int UndecidedExitVariances { get; set; }
    public int UndecidedAnomalies { get; set; }
    public int UndecidedUnrosteredDays { get; set; }
    public bool UnrosteredDaysBlock { get; set; }
    public bool IsReady { get; set; }
    /// <summary>The row pays the person reading: the page offers no change of it unless they hold every permission.</summary>
    public bool IsViewerOwn { get; set; }
}

/// <summary>The people of a run (script 130); Available = false on a database without the script.</summary>
public class PayrollRunPeople
{
    public bool Available { get; set; } = true;
    public List<PayrollRunPerson> People { get; set; } = [];
}
