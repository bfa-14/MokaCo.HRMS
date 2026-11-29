using System.Globalization;
using MokaCo.HRMS.Model.Payroll;

namespace MokaCo.HRMS.Services.Payroll.Sis;

/// <summary>One expense row of a posting: one per SIS branch.</summary>
/// <param name="SisBranchId">Null: HRMS branches with no SIS branch whose total is 0 or less (shown, never sent).</param>
/// <param name="Sent">False: its total is 0 or less, and SIS takes only amounts above 0 - it is shown, not sent.</param>
public sealed record SisPlanRow(
    int RowNo,
    int? SisBranchId,
    string SisBranchName,
    string? SisBranchCode,
    IReadOnlyList<string> HrmsBranches,
    int EmployeeCount,
    decimal Amount,
    string Reference,
    string Description,
    bool Sent,
    string? Note);

/// <summary>What a run would post: its rows, and every reason it cannot be posted as it stands (none = it can).</summary>
public sealed record SisPlan(IReadOnlyList<SisPlanRow> Rows, IReadOnlyList<string> Problems, DateOnly? ExpenseDate)
{
    public IReadOnlyList<SisPlanRow> SentRows => Rows.Where(r => r.Sent).ToList();
    public decimal TotalUsd => Rows.Where(r => r.Sent).Sum(r => r.Amount);
    public bool Ready => Problems.Count == 0 && Rows.Any(r => r.Sent);
}

/// <summary>The link's choices the planner reads (payroll.SIS_LINK and payroll.SIS_BRANCH_MAP).</summary>
public sealed record SisPlanSettings(
    string CategoryName,
    string PaymentType,
    string DateRule,
    int? DefaultSisBranchId,
    string? DefaultSisBranchName,
    IReadOnlyDictionary<int, (int SisBranchId, string? SisBranchName)> BranchMap);

/// <summary>
/// WHAT A RUN POSTS TO SIS - pure, so every rule is tested without SIS or a database.
///
///   one row per SIS BRANCH: the employment cost (payroll.usp_SisPosting_Costs: earnings without tips and refunds, minus
///   deductions without the employee's NSSF, tax and advance repayments, plus the employer's cost) of every HRMS branch
///   mapped to it; a branch with no SIS branch goes to the default SIS branch, and with none that is a problem to fix -
///   unless its total is 0 or less, which would never be sent anyway: then it is a row shown as not sent.
///   A row of 0 or less is shown and not sent (SIS refuses amounts of 0 or less).
///   reference  HRMS-RUN-{run}-{yyyyMM}-{SIS branch id}: how the run is found in SIS again before a retry. The month is in it
///              because run ids can come round again (a test reset, a renumbering, a test copy of the live data posting to
///              a test SIS that kept earlier runs): a run id alone could find another run's expenses.
///   date       the period's last day (Primary) or the day it was approved (Supplemental), never after SIS's working day;
///              or, when the link says so, the day it is sent (SIS's working day)
///
/// With SIS's lists (a real posting) each SIS branch, the category and USD are checked against them and each row
/// carries the SIS branch's code; without them (the preview on the run page) the names saved in the map are used.
/// </summary>
public static class SisPostingPlanner
{
    public const string ReferenceStart = "HRMS-RUN-";
    public const int MaxReference = 100;
    public const int MaxDescription = 300;

    /// <summary>"HRMS-RUN-12-202611-": every expense of run 12 (November 2026), whatever SIS branch it went to.</summary>
    public static string ReferencePrefix(SisRunHeader run)
        => string.Create(CultureInfo.InvariantCulture, $"{ReferenceStart}{run.PayrollRunId}-{MonthKey(run)}-");

    /// <summary>"HRMS-RUN-12-202611-3": run 12 of November 2026, SIS branch 3. At most 37 characters (SIS takes 100).</summary>
    public static string Reference(SisRunHeader run, int sisBranchId)
        => string.Create(CultureInfo.InvariantCulture, $"{ReferencePrefix(run)}{sisBranchId}");

    /// <summary>yyyyMM of the run's month (its PeriodYearMonth, or its period end when that cannot be read).</summary>
    private static string MonthKey(SisRunHeader run)
        => DateTime.TryParseExact(run.PeriodYearMonth + "-01", "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var first)
            ? first.ToString("yyyyMM", CultureInfo.InvariantCulture)
            : run.PeriodEnd.ToString("yyyyMM", CultureInfo.InvariantCulture);

    /// <summary>"Payroll November 2026 - Hamra", "Payroll November 2026 (supplemental) - Hamra"; at most 300 characters.</summary>
    public static string Description(SisRunHeader run, string sisBranchName)
    {
        var month = DateTime.TryParseExact(run.PeriodYearMonth + "-01", "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var first)
            ? first.ToString("MMMM yyyy", CultureInfo.InvariantCulture)
            : run.PeriodYearMonth;
        var kind = IsSupplemental(run) ? " (supplemental)" : string.Empty;
        var text = $"Payroll {month}{kind} - {sisBranchName}";
        return text.Length <= MaxDescription ? text : text[..MaxDescription];
    }

    public static bool IsSupplemental(SisRunHeader run) => string.Equals(run.RunType, "Supplemental", StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// The day the expenses are dated. PeriodEnd: a Primary run's last day, a Supplemental's approval day (Beirut).
    /// SendDay: SIS's working day. Never after SIS's working day when SIS says what it is (SIS refuses a future date,
    /// and its day starts at 04:00, so just after midnight in Beirut it is still yesterday there). Null = left to SIS.
    /// </summary>
    public static DateOnly? ExpenseDate(SisRunHeader run, string dateRule, DateOnly? sisWorkingDay)
    {
        if (string.Equals(dateRule, SisLinkDefaults.DateSendDay, StringComparison.OrdinalIgnoreCase))
            return sisWorkingDay;

        DateOnly? wanted = IsSupplemental(run)
            ? (run.ApprovedOn is { } approved ? DateOnly.FromDateTime(approved) : sisWorkingDay)
            : DateOnly.FromDateTime(run.PeriodEnd);
        if (wanted is null) return null;
        return sisWorkingDay is { } today && wanted > today ? today : wanted;
    }

    /// <summary>
    /// SIS's working day as SIS works it out without asking it: today in Beirut, where the day starts at 04:00 (just
    /// after midnight it is still yesterday there).
    /// </summary>
    public static DateOnly BeirutWorkingDay(DateTimeOffset now)
        => DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(now, MokaCo.HRMS.Services.Booking.BeirutTime.Zone).DateTime.AddHours(-4));

    /// <summary>
    /// The date the run page shows (and its Post / Retry confirmation names) before anything is sent: the date rule's day,
    /// never after today's working day in Beirut - what SIS does with a day still ahead (a run locked before its month
    /// ends is posted dated the day it is sent). Null = the day it is sent (the SendDay rule, or a supplemental not
    /// approved yet).
    /// </summary>
    public static DateOnly? PreviewDate(SisRunHeader run, string dateRule, DateTimeOffset now)
    {
        if (string.Equals(dateRule, SisLinkDefaults.DateSendDay, StringComparison.OrdinalIgnoreCase)) return null;
        var wanted = ExpenseDate(run, dateRule, null);
        if (wanted is null) return null;
        var today = BeirutWorkingDay(now);
        return wanted > today ? today : wanted;
    }

    public static SisPlan Build(SisRunHeader run, IReadOnlyList<SisBranchCost> costs, SisPlanSettings settings, SisLookups? sis, DateOnly? expenseDate)
    {
        var problems = new List<string>();
        if (run.MissingRate is { Length: > 0 } missing)
            problems.Add($"The run has no frozen rate from {missing} to USD, so its total cannot be given in USD.");

        /* 1. every HRMS branch to its SIS branch (or the default one) */
        var groups = new Dictionary<int, Group>();
        var unsent = new List<SisBranchCost>();      // no SIS branch, but 0 or less: shown, never sent, nothing to fix
        foreach (var cost in costs)
        {
            int? target = null;
            string? savedName = null;
            if (cost.BranchId is { } branchId && settings.BranchMap.TryGetValue(branchId, out var mapped))
                (target, savedName) = (mapped.SisBranchId, mapped.SisBranchName);
            else if (settings.DefaultSisBranchId is { } fallback)
                (target, savedName) = (fallback, settings.DefaultSisBranchName);

            var hrmsName = cost.BranchName ?? (cost.BranchId is null ? "No branch" : $"Branch {cost.BranchId}");
            if (target is null)
            {
                if (cost.TotalUsd <= 0)
                    unsent.Add(cost);
                else
                    problems.Add(cost.BranchId is null
                        ? $"{Count(cost.EmployeeCount, "employee has", "employees have")} no branch. Choose a default SIS branch on the SIS link page."
                        : $"{hrmsName} has no SIS branch. Choose one on the SIS link page (or a default SIS branch).");
                continue;
            }

            if (!groups.TryGetValue(target.Value, out var group))
                groups[target.Value] = group = new Group(savedName ?? $"SIS branch {target}");
            group.Hrms.Add(hrmsName);
            group.Employees += cost.EmployeeCount;
            group.Amount += cost.TotalUsd;
        }

        /* 2. against SIS's own lists, when there are some */
        if (sis is not null)
        {
            var category = sis.Categories.FirstOrDefault(c => string.Equals(c.Name?.Trim(), settings.CategoryName.Trim(), StringComparison.OrdinalIgnoreCase));
            if (category is null)
                problems.Add($"SIS has no expense category \"{settings.CategoryName}\". Add it in SIS (Expense categories) or change the category on the SIS link page.");
            else if (!category.IsActive)
                problems.Add($"The SIS expense category \"{category.Name}\" is inactive. Make it active in SIS.");

            var usd = sis.Currencies.FirstOrDefault(c => string.Equals(c.Code?.Trim(), SisLinkDefaults.Currency, StringComparison.OrdinalIgnoreCase));
            if (usd is null)
                problems.Add("SIS has no USD currency. Add it in SIS (Currencies).");
            else if (!usd.IsActive)
                problems.Add("USD is inactive in SIS. Activate it in SIS (Currencies).");
        }

        /* 3. the rows, by SIS branch name */
        var rows = new List<SisPlanRow>();
        var no = 0;
        foreach (var (sisBranchId, group) in groups.OrderBy(g => g.Value.Name, StringComparer.OrdinalIgnoreCase).ThenBy(g => g.Key))
        {
            var name = group.Name;
            string? code = null;
            if (sis is not null)
            {
                var branch = sis.Branches.FirstOrDefault(b => b.Id == sisBranchId);
                if (branch is null)
                    problems.Add($"The SIS branch \"{name}\" (for {string.Join(", ", group.Hrms)}) is not one of the SIS user's active branches. Choose another on the SIS link page, or give the SIS user that branch.");
                else
                {
                    name = branch.Name ?? name;
                    code = !string.IsNullOrWhiteSpace(branch.Code) ? branch.Code.Trim() : branch.Name?.Trim();
                }
            }

            var amount = decimal.Round(group.Amount, 2, MidpointRounding.AwayFromZero);
            var sent = amount > 0;
            rows.Add(new SisPlanRow(++no, sisBranchId, name, code, group.Hrms, group.Employees, amount,
                Reference(run, sisBranchId), Description(run, name), sent,
                sent ? null : "Not sent: the total is 0 or less, and SIS takes only amounts above 0."));
        }

        foreach (var cost in unsent)
        {
            var hrmsName = cost.BranchName ?? (cost.BranchId is null ? "No branch" : $"Branch {cost.BranchId}");
            rows.Add(new SisPlanRow(++no, null, string.Empty, null, [hrmsName], cost.EmployeeCount,
                decimal.Round(cost.TotalUsd, 2, MidpointRounding.AwayFromZero), string.Empty, string.Empty, false,
                "Not sent: no SIS branch, and the total is 0 or less."));
        }

        if (problems.Count == 0 && rows.Count > 0 && !rows.Any(r => r.Sent))
            problems.Add("Nothing to post: every branch's total is 0 or less.");
        if (problems.Count == 0 && rows.Count == 0)
            problems.Add("Nothing to post: the run has no payslip lines.");

        return new SisPlan(rows, problems, expenseDate);
    }

    /// <summary>The import rows SIS is sent: every cell as text. Branch, payment and currency are always given (blank would mean SIS's defaults: its default branch, Cash).</summary>
    public static IReadOnlyList<SisImportRow> ImportRows(SisPlan plan, SisPlanSettings settings)
        => plan.SentRows.Select(r => new SisImportRow
        {
            RowNumber = r.RowNo,
            Date = plan.ExpenseDate?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
            Branch = r.SisBranchCode ?? r.SisBranchName,
            Category = settings.CategoryName.Trim(),
            Amount = r.Amount.ToString("0.00", CultureInfo.InvariantCulture),
            Currency = SisLinkDefaults.Currency,
            Payment = PaymentOf(settings.PaymentType),
            Description = r.Description,
            Reference = r.Reference,
        }).ToList();

    public static string PaymentOf(string? paymentType)
        => string.Equals(paymentType, SisLinkDefaults.PaymentCash, StringComparison.OrdinalIgnoreCase) ? SisLinkDefaults.PaymentCash : SisLinkDefaults.PaymentBank;

    /// <summary>What SIS refused, row by row, named by SIS branch: "Hamra: Sunday 30 Nov 2026 is closed for Hamra. Ask a manager to reopen it."</summary>
    public static string RefusalText(SisImportResult result, SisPlan plan)
    {
        var lines = new List<string>();
        foreach (var row in result.Rows.Where(r => r.Errors is { Count: > 0 }))
        {
            var name = plan.Rows.FirstOrDefault(p => p.RowNo == row.RowNumber)?.SisBranchName ?? $"Row {row.RowNumber}";
            foreach (var error in row.Errors!)
                if (!string.IsNullOrWhiteSpace(error.Message))
                    lines.Add($"{name}: {error.Message!.Trim()}");
        }
        var text = lines.Count == 0 ? "SIS did not save the expenses and gave no reason." : string.Join(" ", lines.Distinct().Take(8));
        if (result.Rows.Any(r => r.Errors?.Any(e => string.Equals(e.Field, "date", StringComparison.OrdinalIgnoreCase)) == true))
            text += " The day must be open in SIS, and an earlier day needs the SIS user's back-dating permission; or choose \"the day it is sent\" on the SIS link page.";
        return text;
    }

    /// <summary>SIS's words for a day closed by its daily closing: "Sunday 30 Nov 2026 is closed for Hamra. Ask a manager to reopen it."</summary>
    public const string ClosedDayWords = " is closed for ";

    /// <summary>
    /// The real import refused because a day is CLOSED in SIS (its daily closing; nobody may post on it, not even with
    /// back-dating, and the dry run never says so): what to tell HR and the owner, with SIS's own words - who in SIS can
    /// reopen it, and what to do after. Null when no row was refused for a closed day.
    /// </summary>
    public static string? ClosedDayText(SisImportResult result, SisPlan plan)
    {
        var closed = result.Rows
            .SelectMany(r => r.Errors ?? [])
            .Select(e => e.Message?.Trim())
            .OfType<string>()
            .Where(m => m.Contains(ClosedDayWords, StringComparison.OrdinalIgnoreCase))
            .Distinct()
            .ToList();
        if (closed.Count == 0) return null;
        var date = plan.ExpenseDate is { } d ? d.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) : "the expense date";
        return $"{ClosedDayStart}{string.Join(" ", closed.Take(4))}{ClosedDayEnd} Nothing was saved in SIS, and nothing is "
               + $"retried by itself. Ask the SIS manager (a SIS user with the Daily Closing \"Reopen\" permission) to reopen {date} for the branch named, "
               + "then press Retry; or choose \"the day it is sent\" on the SIS link page and press Retry.";
    }

    /// <summary>How <see cref="ClosedDayText"/> starts, and what closes SIS's own words in it.</summary>
    public const string ClosedDayStart = "SIS did not save the expenses: the day is closed in SIS (";
    public const string ClosedDayEnd = ").";

    /// <summary>
    /// The figures of a closed-day refusal, for the run page's own words (English or Arabic): SIS's words, and the date
    /// that was sent. Null when the message is not one.
    /// </summary>
    public static IReadOnlyDictionary<string, string>? ClosedDayArgs(string? message, DateTime? expenseDate)
    {
        if (message is null || !message.StartsWith(ClosedDayStart, StringComparison.Ordinal)) return null;
        var end = message.IndexOf(ClosedDayEnd + " Nothing was saved in SIS", ClosedDayStart.Length, StringComparison.Ordinal);
        if (end < 0) return null;
        return new Dictionary<string, string>
        {
            ["sisText"] = message[ClosedDayStart.Length..end],
            ["date"] = expenseDate is { } d ? d.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) : string.Empty,
        };
    }

    private static string Count(int n, string one, string many) => n == 1 ? $"1 {one}" : $"{n} {many}";

    /// <summary>The HRMS branches going to one SIS branch, and what they add up to.</summary>
    private sealed class Group(string name)
    {
        public string Name { get; } = name;
        public List<string> Hrms { get; } = [];
        public int Employees { get; set; }
        public decimal Amount { get; set; }
    }
}
