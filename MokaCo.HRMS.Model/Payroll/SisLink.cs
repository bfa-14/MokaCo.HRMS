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
