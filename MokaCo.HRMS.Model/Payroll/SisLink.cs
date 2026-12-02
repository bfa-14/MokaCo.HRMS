namespace MokaCo.HRMS.Model.Payroll;

/* ============================================================================================================
   SCRIPT 127 - EACH APPROVED PAYROLL RUN POSTED TO THE SIS EXPENSES. The rows the procedures return, and what the
   pages send. Nothing here ever carries the SIS user's password: the cipher is opened by the API alone.
   ============================================================================================================ */

/// <summary>payroll.SIS_LINK as payroll.usp_SisLink_Get returns it.</summary>
public sealed class SisLinkRow
{
    public bool Enabled { get; set; }
    /// <summary>NULL = this server's default address.</summary>
    public string? BaseUrl { get; set; }
    /// <summary>The SIS company: its id, or its code.</summary>
    public string? CompanyRef { get; set; }
    public string CategoryName { get; set; } = "Salaries";
    /// <summary>Bank | Cash.</summary>
    public string PaymentType { get; set; } = "Bank";
    /// <summary>PeriodEnd | SendDay.</summary>
    public string DateRule { get; set; } = "PeriodEnd";
    public int? DefaultSisBranchId { get; set; }
    public string? DefaultSisBranchName { get; set; }
    /// <summary>The SIS user's e-mail and password, encrypted. Opened by the API, never sent anywhere.</summary>
    public byte[]? CredentialsCipher { get; set; }
    public DateTime? CredentialsAtUtc { get; set; }
    public string? CredentialsBy { get; set; }
    public DateTime? ModifiedAtUtc { get; set; }
    public string? ModifiedBy { get; set; }
    /// <summary>One of SIS's testing-site databases (sent as X-SIS-Database); null = none (production, the main one).</summary>
    public string? DatabaseKey { get; set; }
    /// <summary>When SIS refused the saved SIS user's password: nothing signs in with it until the SIS user or the
    /// settings are saved again (null = not refused).</summary>
    public DateTime? SignInRefusedAtUtc { get; set; }
}

/// <summary>One HRMS branch and the SIS branch its staff are posted to (null = none).</summary>
public sealed class SisBranchMapRow
{
    public int BranchId { get; set; }
    public string BranchName { get; set; } = string.Empty;
    public bool BranchIsActive { get; set; }
    public int? SisBranchId { get; set; }
    public string? SisBranchName { get; set; }
}

public sealed record SisLinkStore(SisLinkRow Link, IReadOnlyList<SisBranchMapRow> Branches);

/// <summary>The run, as payroll.usp_SisPosting_Costs describes it.</summary>
public sealed class SisRunHeader
{
    public int PayrollRunId { get; set; }
    public string PeriodYearMonth { get; set; } = string.Empty;
    public DateTime PeriodStart { get; set; }
    public DateTime PeriodEnd { get; set; }
    public string RunType { get; set; } = "Primary";
    public string Status { get; set; } = string.Empty;
    public string PrimaryCurrency { get; set; } = "USD";
    public DateTime? ApprovedAtUtc { get; set; }
    /// <summary>The day it was approved, in Beirut.</summary>
    public DateTime? ApprovedOn { get; set; }
    public int PayslipCount { get; set; }
    /// <summary>A currency of the run's lines with no frozen rate to USD; null when every line converts.</summary>
    public string? MissingRate { get; set; }
}

/// <summary>What a run costs for one HRMS branch, in USD (payroll.usp_SisPosting_Costs).</summary>
public sealed class SisBranchCost
{
    /// <summary>Null = employees with no branch.</summary>
    public int? BranchId { get; set; }
    public string? BranchName { get; set; }
    public int EmployeeCount { get; set; }
    public decimal EarningsUsd { get; set; }
    public decimal DeductionsUsd { get; set; }
    public decimal EmployerCostUsd { get; set; }
    /// <summary>EarningsUsd - DeductionsUsd + EmployerCostUsd.</summary>
    public decimal TotalUsd { get; set; }
    public decimal TipsUsd { get; set; }
    public decimal RefundsUsd { get; set; }
    public decimal WithheldUsd { get; set; }
    public decimal AdvancesUsd { get; set; }
}

public sealed record SisRunCosts(SisRunHeader? Header, IReadOnlyList<SisBranchCost> Branches);

/// <summary>One attempt of the posting log (payroll.SIS_POSTING).</summary>
public sealed class SisPostingAttempt
{
    public int SisPostingId { get; set; }
    public int PayrollRunId { get; set; }
    public int Attempt { get; set; }
    /// <summary>Pending | Posted | Failed | Skipped.</summary>
    public string Status { get; set; } = string.Empty;
    /// <summary>Approve | Manual.</summary>
    public string Trigger { get; set; } = string.Empty;
    public string? BaseUrl { get; set; }
    public string? CompanyRef { get; set; }
    public DateTime? ExpenseDate { get; set; }
    public decimal? TotalUsd { get; set; }
    public string? ExpenseNumbers { get; set; }
    public string? Message { get; set; }
    public int? UserId { get; set; }
    public string? UserName { get; set; }
    public DateTime StartedAtUtc { get; set; }
    public DateTime? FinishedAtUtc { get; set; }
    /// <summary>SIS's answer to the real import was lost: SIS may still be saving it, so no new attempt starts before this.</summary>
    public DateTime? RetryAfterUtc { get; set; }
    public List<SisPostingRowRecord> Rows { get; set; } = [];
}

/// <summary>One expense row of an attempt (payroll.SIS_POSTING_ROW): what was sent, or would have been.</summary>
public sealed class SisPostingRowRecord
{
    public int SisPostingId { get; set; }
    public int RowNo { get; set; }
    public int? SisBranchId { get; set; }
    public string? SisBranchName { get; set; }
    public string? HrmsBranches { get; set; }
    public int? EmployeeCount { get; set; }
    public decimal Amount { get; set; }
    public string? Reference { get; set; }
    public string? Description { get; set; }
    /// <summary>False: not sent (its total is 0 or less: SIS takes only amounts above 0).</summary>
    public bool Sent { get; set; } = true;
    public string? Note { get; set; }
    public string? ExpenseNumber { get; set; }
    public int? SisExpenseId { get; set; }
    /// <summary>Script 133: SIS's action for the row (add | error | skip); null = SIS never answered it.</summary>
    public string? SisAction { get; set; }
    /// <summary>Script 133: SIS's "field: message" lines for the row, joined with a line break; null = none.</summary>
    public string? SisErrors { get; set; }
    /// <summary>Script 133: SIS's own message for the row.</summary>
    public string? SisMessage { get; set; }
    /// <summary>Script 133: the row's SIS branch is SIS's head office, as the branch map says (not stored: set by the run page's reader).</summary>
    public bool SisIsHeadOffice { get; set; }
}

/// <summary>A new attempt, as payroll.usp_SisPosting_Start claims it.</summary>
public sealed class SisPostingStarted
{
    public int SisPostingId { get; set; }
    public int PayrollRunId { get; set; }
    public int Attempt { get; set; }
}

/* ---- what the pages send ---------------------------------------------------------------------------------- */

/// <summary>Settings > SIS link: everything but the SIS user.</summary>
public sealed class SisLinkSaveRequest
{
    public bool Enabled { get; set; }
    /// <summary>Blank = this server's default address.</summary>
    public string? BaseUrl { get; set; }
    public string? CompanyRef { get; set; }
    public string? CategoryName { get; set; }
    public string? PaymentType { get; set; }
    public string? DateRule { get; set; }
    public int? DefaultSisBranchId { get; set; }
    public string? DefaultSisBranchName { get; set; }
    /// <summary>One of SIS's testing-site databases (X-SIS-Database); blank = none (production, the main one).</summary>
    public string? DatabaseKey { get; set; }
}

/// <summary>The SIS user. Typed once; never shown again.</summary>
public sealed class SisCredentialsRequest
{
    public string? Email { get; set; }
    public string? Password { get; set; }
}

public sealed class SisBranchMapItem
{
    public int BranchId { get; set; }
    public int? SisBranchId { get; set; }
    public string? SisBranchName { get; set; }
}

public sealed class SisBranchMapRequest
{
    public List<SisBranchMapItem> Items { get; set; } = [];
}

/* ============================================================================================================
   SCRIPT 133 - A SEND TO SIS IS NEVER SILENT; BRANCHES MATCHED WITH SIS. The rows its procedures return, and what the
   pages send. Never a token, a password or a cipher.
   ============================================================================================================ */

/// <summary>One HRMS branch and the SIS branch it is matched with, with SIS's code and head-office flag (sis.usp_BranchMap_Get).</summary>
public sealed class SisBranchMatchRow
{
    public int BranchId { get; set; }
    public string BranchName { get; set; } = string.Empty;
    public bool BranchIsActive { get; set; }
    public int? SisBranchId { get; set; }
    public string? SisBranchCode { get; set; }
    public string? SisBranchName { get; set; }
    public bool SisIsHeadOffice { get; set; }
    /// <summary>Current employees whose branch this is today.</summary>
    public int EmployeeCount { get; set; }
}

/// <summary>"Employees with no branch go to" (the link's default SIS branch), and how many current employees have none.</summary>
public sealed class SisNoBranchRow
{
    public int? DefaultSisBranchId { get; set; }
    public string? DefaultSisBranchCode { get; set; }
    public string? DefaultSisBranchName { get; set; }
    public bool DefaultSisIsHeadOffice { get; set; }
    public int EmployeesWithoutBranch { get; set; }
}

public sealed record SisBranchMatchStore(IReadOnlyList<SisBranchMatchRow> Branches, SisNoBranchRow NoBranch);

/// <summary>SIS's answer for one row of a posting attempt (payroll.SIS_POSTING_ROW's columns added by script 133).</summary>
public sealed class SisPostingRowResult
{
    public int SisPostingId { get; set; }
    public int RowNo { get; set; }
    public string? SisAction { get; set; }
    public string? SisErrors { get; set; }
    public string? SisMessage { get; set; }
}

/// <summary>One row of sis.SEND_LOG (sis.usp_SendLog_GetRecent / _Get).</summary>
public sealed class SisSendLogRow
{
    public int SendId { get; set; }
    public string Kind { get; set; } = string.Empty;
    public int? RunId { get; set; }
    public int? PostingId { get; set; }
    public int? BookingId { get; set; }
    public string? BookingRef { get; set; }
    public int? PaymentId { get; set; }
    public int? UserId { get; set; }
    public string? UserName { get; set; }
    public DateTime StartedUtc { get; set; }
    public DateTime? FinishedUtc { get; set; }
    public bool DryRun { get; set; }
    public string? Host { get; set; }
    public string? Path { get; set; }
    public int? HttpStatus { get; set; }
    public bool? Saved { get; set; }
    public string? Outcome { get; set; }
    public string? Message { get; set; }
    /// <summary>The run's month (yyyy-MM), when the send is about a payroll run.</summary>
    public string? RunPeriod { get; set; }
    public string? RunType { get; set; }
    /// <summary>Only from sis.usp_SendLog_Get: the body sent (never a header or a token).</summary>
    public string? RequestJson { get; set; }
    /// <summary>Only from sis.usp_SendLog_Get: SIS's answer (at most 64 000 characters).</summary>
    public string? ResponseJson { get; set; }
}

/// <summary>An approved run the sweep posts (sis.usp_PayrollSweep_GetDue).</summary>
public sealed class SisSweepDue
{
    public int PayrollRunId { get; set; }
    public int? ApprovedByUserId { get; set; }
    public DateTime? ApprovedAtUtc { get; set; }
}

/// <summary>sis.usp_Summary_Get: the counts.</summary>
public sealed class SisSummaryCounts
{
    public int PayrollCount { get; set; }
    public int BookingCount { get; set; }
    public DateTime? LinkSinceUtc { get; set; }
}

/// <summary>sis.usp_Summary_Get: an approved run without a Posted attempt.</summary>
public sealed class SisSummaryRun
{
    public int PayrollRunId { get; set; }
    public string? PeriodYearMonth { get; set; }
    public string? RunType { get; set; }
    public DateTime? ApprovedAtUtc { get; set; }
    /// <summary>The latest attempt's status (null = none).</summary>
    public string? LastStatus { get; set; }
    public DateTime? LastStartedAtUtc { get; set; }
    public string? LastMessage { get; set; }
}

/// <summary>sis.usp_Summary_Get: a booking whose send to SIS is not done.</summary>
public sealed class SisSummaryBooking
{
    public int BookingId { get; set; }
    public string? BookingRef { get; set; }
    public string? State { get; set; }
    public string? LastMessage { get; set; }
}

public sealed record SisSummaryStore(SisSummaryCounts Counts, IReadOnlyList<SisSummaryRun> Runs, IReadOnlyList<SisSummaryBooking> Bookings);

/// <summary>One match of PUT /api/sis/branches: an HRMS branch and the SIS branch it goes to (as SIS showed it).</summary>
public sealed class SisBranchMatchItem
{
    public int BranchId { get; set; }
    public int? SisBranchId { get; set; }
    public string? SisBranchCode { get; set; }
    public string? SisBranchName { get; set; }
    public bool IsHeadOffice { get; set; }
}

/// <summary>PUT /api/sis/branches: the whole map, and "Employees with no branch go to" (null = not chosen).</summary>
public sealed class SisBranchesSaveRequest
{
    public List<SisBranchMatchItem> Items { get; set; } = [];
    public SisBranchMatchItem? NoBranch { get; set; }
}
