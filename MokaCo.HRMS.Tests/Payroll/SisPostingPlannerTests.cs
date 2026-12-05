using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Services.Payroll.Sis;

namespace MokaCo.HRMS.Tests.Payroll;

/// <summary>
/// WHAT A RUN POSTS TO SIS (script 127), without SIS or a database: one row per SIS branch adding up every HRMS branch
/// matched with it (script 133: an unmatched branch is not sent; the no-branch choice takes only staff with no branch),
/// rows of 0 or less shown and not sent, the reference that finds the run
/// again, the day the expenses are dated, the import cells (branch, payment and USD always given), and SIS's refusals
/// named by branch.
/// </summary>
public class SisPostingPlannerTests
{
    private static SisRunHeader Run(string type = "Primary", string period = "2026-11", DateTime? approvedOn = null) => new()
    {
        PayrollRunId = 12,
        PeriodYearMonth = period,
        PeriodStart = DateTime.Parse(period + "-01"),
        PeriodEnd = DateTime.Parse(period + "-01").AddMonths(1).AddDays(-1),
        RunType = type,
        Status = "Approved",
        ApprovedOn = approvedOn ?? new DateTime(2026, 12, 2),
        PayslipCount = 5,
    };

    private static SisBranchCost Cost(int? branchId, string? name, decimal total, int employees = 1) => new()
    {
        BranchId = branchId,
        BranchName = name,
        EmployeeCount = employees,
        TotalUsd = total,
    };

    /// <param name="defaultSis">"Employees with no branch go to" (script 133: only staff with no branch).</param>
    private static SisPlanSettings Settings(int? defaultSis = null, string? defaultName = null, params (int Hrms, int Sis, string Name)[] map) => new(
        "Salaries", "Bank", "PeriodEnd", defaultSis is { } d ? new SisMatch(d, null, defaultName) : null,
        map.ToDictionary(m => m.Hrms, m => new SisMatch(m.Sis, null, m.Name)));

    private static SisLookups Lookups() => new()
    {
        BaseCurrencyCode = "USD",
        Branches =
        [
            new SisBranch { Id = 3, Code = "HAM", Name = "Hamra" },
            new SisBranch { Id = 4, Code = "VER", Name = "Verdun" },
            new SisBranch { Id = 9, Code = null, Name = "Head office", IsHeadOffice = true },
        ],
        Categories = [new SisCategory { Id = 1, Name = "Salaries", IsActive = true }, new SisCategory { Id = 2, Name = "Rent", IsActive = false }],
        Currencies = [new SisCurrency { Id = 1, Code = "USD", IsBase = true, IsActive = true }, new SisCurrency { Id = 2, Code = "LBP", IsActive = true }],
    };

    [Fact]
    public void One_row_per_SIS_branch_adds_up_every_HRMS_branch_mapped_to_it_to_the_cent()
    {
        var costs = new[] { Cost(1, "Hamra HQ", 4444.84m, 2), Cost(2, "Hamra Kiosk", 0.01m), Cost(3, "Verdun", 1837.50m, 2) };
        var plan = SisPostingPlanner.Build(Run(), costs, Settings(null, null, (1, 3, "Hamra"), (2, 3, "Hamra"), (3, 4, "Verdun")), Lookups(), new DateOnly(2026, 11, 30));

        Assert.Empty(plan.Problems);
        Assert.True(plan.Ready);
        Assert.Equal(2, plan.Rows.Count);
        var hamra = plan.Rows[0];
        Assert.Equal(("Hamra", "HAM", 4444.85m, 3, true), (hamra.SisBranchName, hamra.SisBranchCode, hamra.Amount, hamra.EmployeeCount, hamra.Sent));
        Assert.Equal(["Hamra HQ", "Hamra Kiosk"], hamra.HrmsBranches);
        Assert.Equal("HRMS-RUN-12-202611-3", hamra.Reference);
        Assert.Equal("Payroll November 2026 - Hamra", hamra.Description);
        Assert.Equal(("Verdun", 1837.50m, "HRMS-RUN-12-202611-4"), (plan.Rows[1].SisBranchName, plan.Rows[1].Amount, plan.Rows[1].Reference));
        Assert.Equal(6282.35m, plan.TotalUsd);
        Assert.Equal(costs.Sum(c => c.TotalUsd), plan.TotalUsd);       // SIS's total is the HRMS total, cent for cent
    }

    [Fact]
    public void An_unmatched_branch_is_not_sent_and_only_staff_with_no_branch_go_to_the_no_branch_choice()
    {
        var costs = new[] { Cost(1, "Hamra", 100m), Cost(2, "Jbeil", 50m), Cost(null, null, 25m, 2) };

        // script 133: the default SIS branch no longer catches an unmatched HRMS branch - only the staff with no branch
        var withDefault = SisPostingPlanner.Build(Run(), costs, Settings(9, "Head office", (1, 3, "Hamra")), Lookups(), null);
        Assert.False(withDefault.Ready);
        Assert.Equal(["Match the branch Jbeil with SIS first."], withDefault.Problems);
        var head = Assert.Single(withDefault.Rows, r => r.SisBranchId == 9);
        Assert.Equal(25m, head.Amount);
        Assert.Equal(["No branch"], head.HrmsBranches);
        Assert.Equal("Head office", head.SisBranchCode);                 // no code in SIS: its name is sent
        Assert.True(head.SisIsHeadOffice);

        var matched = SisPostingPlanner.Build(Run(), costs, Settings(9, "Head office", (1, 3, "Hamra"), (2, 3, "Hamra")), Lookups(), null);
        Assert.Empty(matched.Problems);
        Assert.Equal(150m, Assert.Single(matched.Rows, r => r.SisBranchId == 3).Amount);

        var without = SisPostingPlanner.Build(Run(), costs, Settings(null, null, (1, 3, "Hamra")), Lookups(), null, ["Sample One", "Sample Two"]);
        Assert.False(without.Ready);
        Assert.Contains("Match the branch Jbeil with SIS first.", without.Problems);
        Assert.Contains("Give a branch to Sample One and Sample Two, or choose where employees with no branch go.", without.Problems);
        var unnamed = SisPostingPlanner.Build(Run(), costs, Settings(null, null, (1, 3, "Hamra"), (2, 3, "Hamra")), Lookups(), null);
        Assert.Equal(["Give a branch to the 2 employees with no branch, or choose where employees with no branch go."], unnamed.Problems);

        // a branch that costs nothing needs no SIS branch
        var nothing = SisPostingPlanner.Build(Run(), [Cost(1, "Hamra", 100m), Cost(2, "Jbeil", 0m)], Settings(null, null, (1, 3, "Hamra")), Lookups(), null);
        Assert.Empty(nothing.Problems);

        // nor one whose total is BELOW 0 (a supplemental run's claw-back): it would never be sent anyway. It used to block
        // the whole posting with "Jbeil has no SIS branch"; it is now a row shown as not sent.
        var clawBack = SisPostingPlanner.Build(Run("Supplemental"), [Cost(1, "Hamra", 100m), Cost(2, "Jbeil", -20m, 2)], Settings(null, null, (1, 3, "Hamra")), Lookups(), null);
        Assert.Empty(clawBack.Problems);
        Assert.True(clawBack.Ready);
        var jbeil = Assert.Single(clawBack.Rows, r => r.SisBranchId is null);
        Assert.Equal((false, -20m, 2, "", ""), (jbeil.Sent, jbeil.Amount, jbeil.EmployeeCount, jbeil.Reference, jbeil.SisBranchName));
        Assert.Equal(["Jbeil"], jbeil.HrmsBranches);
        Assert.Equal("Not sent: no SIS branch, and the total is 0 or less.", jbeil.Note);
        Assert.Equal(100m, clawBack.TotalUsd);
        Assert.Equal("HRMS-RUN-12-202611-3", Assert.Single(SisPostingPlanner.ImportRows(clawBack, Settings())).Reference);
    }

    [Fact]
    public void A_row_of_zero_or_less_is_shown_not_sent_and_a_run_with_nothing_above_zero_is_nothing_to_post()
    {
        var plan = SisPostingPlanner.Build(Run(), [Cost(1, "Hamra", 100m), Cost(2, "Verdun", -5m)], Settings(null, null, (1, 3, "Hamra"), (2, 4, "Verdun")), Lookups(), null);
        Assert.True(plan.Ready);
        var verdun = Assert.Single(plan.Rows, r => r.SisBranchId == 4);
        Assert.False(verdun.Sent);
        Assert.StartsWith("Not sent: the total is 0 or less", verdun.Note);
        Assert.Single(plan.SentRows);
        Assert.Equal(100m, plan.TotalUsd);
        Assert.Single(SisPostingPlanner.ImportRows(plan, Settings()));

        var none = SisPostingPlanner.Build(Run(), [Cost(1, "Hamra", 0m)], Settings(null, null, (1, 3, "Hamra")), Lookups(), null);
        Assert.False(none.Ready);
        Assert.Equal(["Nothing to post: every branch's total is 0 or less."], none.Problems);

        var empty = SisPostingPlanner.Build(Run(), [], Settings(), Lookups(), null);
        Assert.Equal(["Nothing to post: the run has no payslip lines."], empty.Problems);
    }

    [Fact]
    public void Against_SIS_lists_a_lost_branch_a_missing_or_inactive_category_and_USD_are_problems()
    {
        var lookups = Lookups();
        lookups.Branches.RemoveAll(b => b.Id == 4);
        lookups.Currencies.Clear();
        var settings = new SisPlanSettings("Rent", "Bank", "PeriodEnd", null, new Dictionary<int, SisMatch> { [1] = new(4, null, "Verdun") });

        var plan = SisPostingPlanner.Build(Run(), [Cost(1, "Verdun HQ", 10m)], settings, lookups, null);
        Assert.Contains(plan.Problems, p => p.StartsWith("The SIS branch \"Verdun\" (for Verdun HQ) is not one of the SIS user's active branches."));
        Assert.Contains("The SIS expense category \"Rent\" is inactive. Make it active in SIS.", plan.Problems);
        Assert.Contains("SIS has no USD currency. Add it in SIS (Currencies).", plan.Problems);

        var missing = SisPostingPlanner.Build(Run(), [Cost(1, "Verdun HQ", 10m)], settings with { CategoryName = "Wages" }, Lookups(), null);
        Assert.Contains(missing.Problems, p => p.StartsWith("SIS has no expense category \"Wages\"."));

        // the preview (no SIS lists) uses the code and name saved with the match and checks nothing in SIS; with no code
        // saved, the name is what would be sent (script 133: every row carries the code, its name only when it is blank)
        var preview = SisPostingPlanner.Build(Run(), [Cost(1, "Verdun HQ", 10m)], settings, null, null);
        Assert.Empty(preview.Problems);
        Assert.Equal(("Verdun", "Verdun"), (preview.Rows[0].SisBranchName, preview.Rows[0].SisBranchCode));
        var withCode = SisPostingPlanner.Build(Run(), [Cost(1, "Verdun HQ", 10m)],
            settings with { BranchMap = new Dictionary<int, SisMatch> { [1] = new(4, "VER", "Verdun") } }, null, null);
        Assert.Equal(("Verdun", "VER"), (withCode.Rows[0].SisBranchName, withCode.Rows[0].SisBranchCode));
    }

    [Fact]
    public void A_run_without_a_frozen_rate_to_USD_is_a_problem()
    {
        var run = Run();
        run.MissingRate = "LBP";
        var plan = SisPostingPlanner.Build(run, [Cost(1, "Hamra", 10m)], Settings(null, null, (1, 3, "Hamra")), Lookups(), null);
        Assert.Contains("The run has no frozen rate from LBP to USD, so its total cannot be given in USD.", plan.Problems);
    }

    [Fact]
    public void The_date_is_the_period_end_or_the_approval_day_never_after_the_SIS_working_day_or_the_day_it_is_sent()
    {
        // Primary: the month's last day
        Assert.Equal(new DateOnly(2026, 11, 30), SisPostingPlanner.ExpenseDate(Run(), "PeriodEnd", new DateOnly(2026, 12, 2)));
        // ...but an early lock on the 28th cannot be dated after SIS's working day
        Assert.Equal(new DateOnly(2026, 11, 28), SisPostingPlanner.ExpenseDate(Run(), "PeriodEnd", new DateOnly(2026, 11, 28)));
        Assert.Equal(new DateOnly(2026, 11, 30), SisPostingPlanner.ExpenseDate(Run(), "PeriodEnd", null));
        // Supplemental: the approval day (Beirut) - capped too: approved at 01:00 on the 2nd is still the 1st in SIS
        var supplemental = Run("Supplemental", approvedOn: new DateTime(2026, 12, 2));
        Assert.Equal(new DateOnly(2026, 12, 2), SisPostingPlanner.ExpenseDate(supplemental, "PeriodEnd", new DateOnly(2026, 12, 5)));
        Assert.Equal(new DateOnly(2026, 12, 1), SisPostingPlanner.ExpenseDate(supplemental, "PeriodEnd", new DateOnly(2026, 12, 1)));
        // The day it is sent: SIS's working day (null = left to SIS, which takes its working day)
        Assert.Equal(new DateOnly(2026, 12, 9), SisPostingPlanner.ExpenseDate(Run(), "SendDay", new DateOnly(2026, 12, 9)));
        Assert.Null(SisPostingPlanner.ExpenseDate(Run(), "SendDay", null));
    }

    [Fact]
    public void The_preview_date_never_goes_past_today_s_working_day_in_Beirut_which_starts_at_four()
    {
        // 29 Nov 2026 22:30 UTC = 30 Nov 00:30 in Beirut (UTC+2): still the 29th for SIS (its day starts at 04:00)
        var lateNight = new DateTimeOffset(2026, 11, 29, 22, 30, 0, TimeSpan.Zero);
        Assert.Equal(new DateOnly(2026, 11, 29), SisPostingPlanner.BeirutWorkingDay(lateNight));
        Assert.Equal(new DateOnly(2026, 11, 30), SisPostingPlanner.BeirutWorkingDay(new DateTimeOffset(2026, 11, 30, 2, 0, 0, TimeSpan.Zero)));

        // an early lock: the month's last day is still ahead, so the day it would be sent
        Assert.Equal(new DateOnly(2026, 11, 29), SisPostingPlanner.PreviewDate(Run(), "PeriodEnd", lateNight));
        Assert.Equal(new DateOnly(2026, 11, 30), SisPostingPlanner.PreviewDate(Run(), "PeriodEnd", new DateTimeOffset(2026, 12, 3, 9, 0, 0, TimeSpan.Zero)));
        Assert.Null(SisPostingPlanner.PreviewDate(Run(), "SendDay", lateNight));
    }

    [Fact]
    public void References_find_the_run_again_and_descriptions_name_the_month_and_the_branch_within_SIS_limits()
    {
        SisRunHeader R(int id, string period = "2026-11") { var r = Run(period: period); r.PayrollRunId = id; return r; }
        Assert.Equal("HRMS-RUN-7-202611-", SisPostingPlanner.ReferencePrefix(R(7)));
        Assert.Equal("HRMS-RUN-7-202611-31", SisPostingPlanner.Reference(R(7), 31));
        Assert.False(SisPostingPlanner.Reference(R(123), 4).StartsWith(SisPostingPlanner.ReferencePrefix(R(12))));   // run 12 never finds run 123's
        // a run id that comes round again in another month never finds the earlier run's expenses
        Assert.False(SisPostingPlanner.Reference(R(7, "2026-10"), 31).StartsWith(SisPostingPlanner.ReferencePrefix(R(7))));
        Assert.True(SisPostingPlanner.Reference(R(int.MaxValue, "9998-12"), int.MaxValue).Length <= SisPostingPlanner.MaxReference);
        // an unreadable month falls back to the period's end
        var odd = R(7); odd.PeriodYearMonth = "?";
        Assert.Equal("HRMS-RUN-7-202611-", SisPostingPlanner.ReferencePrefix(odd));

        Assert.Equal("Payroll March 2027 (supplemental) - Verdun", SisPostingPlanner.Description(Run("Supplemental", "2027-03"), "Verdun"));
        Assert.Equal(SisPostingPlanner.MaxDescription, SisPostingPlanner.Description(Run(), new string('x', 400)).Length);
    }

    [Theory]
    [InlineData("ar-LB")]
    [InlineData("fr-FR")]
    [InlineData("en-US")]
    public void Every_cell_is_text_SIS_reads_whatever_the_server_s_culture(string culture)
    {
        // SIS's import reads each cell as typed: "1500.00" and yyyy-MM-dd, never "1 500,00", "1,500.00" or Arabic digits
        var before = System.Globalization.CultureInfo.CurrentCulture;
        try
        {
            System.Globalization.CultureInfo.CurrentCulture = new System.Globalization.CultureInfo(culture);
            var plan = SisPostingPlanner.Build(Run(), [Cost(1, "Hamra", 1500m)], Settings(null, null, (1, 3, "Hamra")), Lookups(), new DateOnly(2026, 11, 30));
            var row = Assert.Single(SisPostingPlanner.ImportRows(plan, Settings()));
            Assert.Equal(("1500.00", "2026-11-30"), (row.Amount, row.Date));
            Assert.False(string.IsNullOrWhiteSpace(row.Description));
            Assert.True(row.Description!.Length <= SisPostingPlanner.MaxDescription && row.Reference!.Length <= SisPostingPlanner.MaxReference);
        }
        finally
        {
            System.Globalization.CultureInfo.CurrentCulture = before;
        }
    }

    [Fact]
    public void Import_rows_always_say_the_branch_the_payment_and_USD_with_two_decimals()
    {
        var plan = SisPostingPlanner.Build(Run(), [Cost(1, "Hamra", 1234.5m)], Settings(null, null, (1, 3, "Hamra")), Lookups(), new DateOnly(2026, 11, 30));
        var row = Assert.Single(SisPostingPlanner.ImportRows(plan, Settings()));
        Assert.Equal((1, "2026-11-30", "HAM", "Salaries", "1234.50", "USD", "Bank", "HRMS-RUN-12-202611-3"),
            (row.RowNumber, row.Date, row.Branch, row.Category, row.Amount, row.Currency, row.Payment, row.Reference));
        Assert.Equal("Payroll November 2026 - Hamra", row.Description);

        Assert.Equal("Cash", SisPostingPlanner.ImportRows(plan, Settings() with { PaymentType = "cash" })[0].Payment);
        Assert.Equal("Bank", SisPostingPlanner.PaymentOf(null));
        Assert.Equal("Bank", SisPostingPlanner.PaymentOf("Credit"));     // never on credit, never SIS's default (Cash)
        var undated = SisPostingPlanner.Build(Run(), [Cost(1, "Hamra", 1m)], Settings(null, null, (1, 3, "Hamra")), Lookups(), null);
        Assert.Null(SisPostingPlanner.ImportRows(undated, Settings())[0].Date);
    }

    [Fact]
    public void SIS_refusals_are_named_by_branch_and_a_refused_date_says_what_to_do()
    {
        var plan = SisPostingPlanner.Build(Run(), [Cost(1, "Hamra", 10m), Cost(2, "Verdun", 20m)], Settings(null, null, (1, 3, "Hamra"), (2, 4, "Verdun")), Lookups(), null);
        var answer = new SisImportResult
        {
            Rows =
            [
                new SisImportRowResult { RowNumber = 1, Action = "error", Errors = [new SisImportError { Field = "date", Message = "Monday 30 Nov 2026 is closed for Hamra. Ask a manager to reopen it." }] },
                new SisImportRowResult { RowNumber = 2, Action = "add" },
            ],
            Failed = 1,
        };
        var text = SisPostingPlanner.RefusalText(answer, plan);
        Assert.StartsWith("Hamra: Monday 30 Nov 2026 is closed for Hamra. Ask a manager to reopen it.", text);
        Assert.Contains("back-dating", text);
        Assert.DoesNotContain("Verdun", text);

        var other = SisPostingPlanner.RefusalText(new SisImportResult
        {
            Rows = [new SisImportRowResult { RowNumber = 2, Errors = [new SisImportError { Field = "category", Message = "The category Salaries is inactive." }] }],
        }, plan);
        Assert.Equal("Verdun: The category Salaries is inactive.", other);
        Assert.Equal("SIS did not save the expenses and gave no reason.", SisPostingPlanner.RefusalText(new SisImportResult(), plan));
    }

    [Fact]
    public void The_SIS_address_is_tidied_checked_and_a_test_system_never_reaches_the_live_SIS()
    {
        Assert.Equal(("https://test.82-146-175-34.sslip.io", (string?)null), SisAddress.Normalize(" https://test.82-146-175-34.sslip.io/ "));
        Assert.Equal(((string?)null, (string?)null), SisAddress.Normalize("  "));
        Assert.NotNull(SisAddress.Normalize("sis.mokanco.com.lb").Problem);
        Assert.NotNull(SisAddress.Normalize("http://sis.mokanco.com.lb").Problem);
        Assert.NotNull(SisAddress.Normalize("https://sis.mokanco.com.lb/?x=1").Problem);
        Assert.Null(SisAddress.Normalize("http://localhost:5000").Problem);       // a developer's own SIS

        Assert.Null(SisAddress.Guard(production: true, "https://sis.mokanco.com.lb"));
        Assert.Contains("test system", SisAddress.Guard(production: false, "https://SIS.mokanco.com.lb"));
        Assert.Null(SisAddress.Guard(production: false, "https://test.82-146-175-34.sslip.io"));
        // the live host with a final dot or a port is the same server; so may be any IP address but this computer's own
        Assert.Contains("test system", SisAddress.Guard(production: false, "https://sis.mokanco.com.lb./"));
        Assert.Contains("test system", SisAddress.Guard(production: false, "https://SIS.MOKANCO.COM.LB.:443"));
        Assert.Contains("not by an IP address", SisAddress.Guard(production: false, "https://203.0.113.10"));
        Assert.Contains("not by an IP address", SisAddress.Guard(production: false, "https://[2001:db8::1]"));
        Assert.Null(SisAddress.Guard(production: false, "http://127.0.0.1:5000"));     // a developer's own SIS
        Assert.Null(SisAddress.Guard(production: true, "https://sis.mokanco.com.lb."));
        Assert.Null(SisAddress.Guard(production: true, "https://203.0.113.10"));
        Assert.Equal(SisLinkDefaults.LiveUrl, new SisServerFacts(true).DefaultUrl);
        Assert.Equal(SisLinkDefaults.TestUrl, new SisServerFacts(false).DefaultUrl);
    }
}
