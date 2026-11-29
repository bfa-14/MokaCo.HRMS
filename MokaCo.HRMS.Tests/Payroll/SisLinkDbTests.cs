using System.Data;
using System.Transactions;
using Dapper;
using Microsoft.Data.SqlClient;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Repository.Payroll;
using MokaCo.HRMS.Services.Booking.Payments;
using MokaCo.HRMS.Services.Payroll.Sis;
using MokaCo.HRMS.Services.Workflow;
using MokaCo.HRMS.Tests.Attendance;

namespace MokaCo.HRMS.Tests.Payroll;

/// <summary>
/// The SIS link's repository against the real procedures of docs/127 (the column names and types Dapper maps, the
/// refusals as sentences), inside a TransactionScope that is never completed: everything written is rolled back.
/// Skipped, with the reason, when no database is reachable.
/// </summary>
[Collection(DatabaseCollection.Name)]
public class SisLinkDbTests
{
    private sealed class Factory(string cs) : IDbConnectionFactory
    {
        public IDbConnection Create() => new SqlConnection(cs);
    }

    private static TransactionScope Scope() => new(TransactionScopeOption.Required,
        new TransactionOptions { IsolationLevel = System.Transactions.IsolationLevel.ReadCommitted }, TransactionScopeAsyncFlowOption.Enabled);

    [DbFact]
    public async Task The_link_the_credentials_and_the_map_round_trip_through_the_procedures()
    {
        using var scope = Scope();
        var repo = new SisLinkRepository(new Factory(DbFactAttribute.ConnectionString));
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        var (user, branch) = await db.QuerySingleAsync<(int, int)>(
            """
            UPDATE payroll.SIS_LINK SET [Enabled] = 0, CredentialsCipher = NULL WHERE LinkId = 1;
            INSERT INTO hr.BRANCH (Name) VALUES (N'QA3 SIS Repo');
            SELECT (SELECT TOP 1 UserId FROM security.[USER] ORDER BY UserId), CAST(SCOPE_IDENTITY() AS INT);
            """);
        await db.CloseAsync();

        var protector = new GatewayKeyProtector("a-made-up-server-signing-key-for-tests-only-0123456789");
        await repo.SaveCredentialsAsync(SisCredentials.Protect(protector, "hrms@example.com", "not-a-real-password"), user);
        await repo.SaveLinkAsync(new SisLinkSaveRequest
        {
            Enabled = true, BaseUrl = "https://test.82-146-175-34.sslip.io", CompanyRef = "MOKA", CategoryName = "Salaries",
            PaymentType = "Bank", DateRule = "SendDay", DefaultSisBranchId = 9, DefaultSisBranchName = "Head office",
        }, user);
        await repo.SaveBranchMapAsync($$"""[{"branchId":{{branch}},"sisBranchId":3,"sisBranchName":"Hamra"}]""", user);

        var store = await repo.GetLinkAsync();
        Assert.True(store.Link.Enabled);
        Assert.Equal(("https://test.82-146-175-34.sslip.io", "MOKA", "SendDay", 9), (store.Link.BaseUrl, store.Link.CompanyRef, store.Link.DateRule, store.Link.DefaultSisBranchId));
        Assert.Equal(("hrms@example.com", "not-a-real-password"), SisCredentials.Open(protector, store.Link.CredentialsCipher));
        Assert.NotNull(store.Link.CredentialsAtUtc);
        var mapped = Assert.Single(store.Branches, b => b.BranchId == branch);
        Assert.Equal((3, "Hamra", true), (mapped.SisBranchId, mapped.SisBranchName, mapped.BranchIsActive));

        await repo.DeleteCredentialsAsync(user);
        var removed = await repo.GetLinkAsync();
        Assert.False(removed.Link.Enabled);
        Assert.Null(removed.Link.CredentialsCipher);

        // turning the link on without a SIS user is the procedure's refusal, as a sentence
        var refusal = await Assert.ThrowsAsync<WorkflowException>(() => WorkflowSqlErrors.MapAsync(async () =>
        {
            await repo.SaveLinkAsync(new SisLinkSaveRequest { Enabled = true, CompanyRef = "MOKA", CategoryName = "Salaries" }, user);
            return true;
        }));
        Assert.Equal("Save the SIS user's e-mail and password before turning the link on.", refusal.Message);
    }

    [DbFact]
    public async Task A_refused_password_is_marked_for_the_link_as_it_was_read_and_saving_again_lifts_it()
    {
        using var scope = Scope();
        var repo = new SisLinkRepository(new Factory(DbFactAttribute.ConnectionString));
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        var user = await db.ExecuteScalarAsync<int>(
            "UPDATE payroll.SIS_LINK SET [Enabled] = 0, CredentialsCipher = NULL, SignInRefusedAtUtc = NULL WHERE LinkId = 1; SELECT TOP 1 UserId FROM security.[USER] ORDER BY UserId;");
        await db.CloseAsync();
        var protector = new GatewayKeyProtector("a-made-up-server-signing-key-for-tests-only-0123456789");
        await repo.SaveCredentialsAsync(SisCredentials.Protect(protector, "hrms@example.com", "not-a-real-password"), user);
        await repo.SaveLinkAsync(new SisLinkSaveRequest { CompanyRef = "MOKA", CategoryName = "Salaries", DatabaseKey = "gamma" }, user);
        var read = (await repo.GetLinkAsync()).Link;
        Assert.Equal(("gamma", (DateTime?)null), (read.DatabaseKey, read.SignInRefusedAtUtc));

        // a SIS user saved after the read is a new one: not marked
        Assert.False(await repo.MarkSignInRefusedAsync([1, 2, 3], read.ModifiedAtUtc));
        // the settings saved after the read: not marked either (the DATETIME2 is compared to the tick)
        Assert.False(await repo.MarkSignInRefusedAsync(read.CredentialsCipher!, read.ModifiedAtUtc!.Value.AddTicks(1)));
        Assert.True(await repo.MarkSignInRefusedAsync(read.CredentialsCipher!, read.ModifiedAtUtc));
        Assert.False(await repo.MarkSignInRefusedAsync(read.CredentialsCipher!, read.ModifiedAtUtc));   // once
        Assert.NotNull((await repo.GetLinkAsync()).Link.SignInRefusedAtUtc);

        await repo.SaveCredentialsAsync(SisCredentials.Protect(protector, "hrms@example.com", "a-new-password"), user);
        Assert.Null((await repo.GetLinkAsync()).Link.SignInRefusedAtUtc);
        var again = (await repo.GetLinkAsync()).Link;
        Assert.True(await repo.MarkSignInRefusedAsync(again.CredentialsCipher!, again.ModifiedAtUtc));
        await repo.SaveLinkAsync(new SisLinkSaveRequest { CompanyRef = "MOKA", CategoryName = "Salaries" }, user);
        var saved = (await repo.GetLinkAsync()).Link;
        Assert.Equal(((DateTime?)null, (string?)null), (saved.SignInRefusedAtUtc, saved.DatabaseKey));

        // the procedure refuses a key SIS could not know
        var refusal = await Assert.ThrowsAsync<WorkflowException>(() => WorkflowSqlErrors.MapAsync(async () =>
        {
            await repo.SaveLinkAsync(new SisLinkSaveRequest { CompanyRef = "MOKA", CategoryName = "Salaries", DatabaseKey = "gamma db" }, user);
            return true;
        }));
        Assert.StartsWith("The SIS database key is a short name", refusal.Message);
    }

    [DbFact]
    public async Task A_run_s_costs_and_its_posting_log_map_into_the_models()
    {
        using var scope = Scope();
        var repo = new SisLinkRepository(new Factory(DbFactAttribute.ConnectionString));
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        var run = await db.QuerySingleAsync<int>(
            """
            INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, [Status], PrimaryCurrency, CreatedByUserId, CreatedAt, RunType, ApprovedAt, LockedAt)
            VALUES ('2099-05', '2099-05-01', '2099-05-31', 'Approved', 'USD', (SELECT TOP 1 UserId FROM security.[USER] ORDER BY UserId), SYSUTCDATETIME(), 'Primary',
                    '2099-06-01T21:30:00', '2099-06-01T21:30:00');
            SELECT CAST(SCOPE_IDENTITY() AS INT);
            """);
        await db.CloseAsync();

        var costs = await repo.GetCostsAsync(run);
        Assert.NotNull(costs.Header);
        Assert.Equal(("2099-05", new DateTime(2099, 5, 31), "Approved", "Primary", 0), (costs.Header!.PeriodYearMonth, costs.Header.PeriodEnd, costs.Header.Status, costs.Header.RunType, costs.Header.PayslipCount));
        Assert.Equal(new DateTime(2099, 6, 2), costs.Header.ApprovedOn);          // 21:30 UTC on 1 June is 2 June in Beirut
        Assert.Null(costs.Header.MissingRate);
        Assert.Empty(costs.Branches);

        var started = await repo.StartAsync(run, SisTriggers.Approve, null, "https://test.82-146-175-34.sslip.io", "MOKA");
        Assert.Equal((run, 1), (started.PayrollRunId, started.Attempt));
        await repo.FinishAsync(started.SisPostingId, "Posted", "Posted to SIS: EXP-2099-00001 (10.00 USD).", new DateTime(2099, 5, 31), 10m, "EXP-2099-00001",
            """[{"rowNo":1,"sisBranchId":3,"sisBranchName":"Hamra","hrmsBranches":"A, B","employeeCount":2,"amount":10.00,"reference":"HRMS-RUN-1-209905-3","description":"Payroll May 2099 - Hamra","sent":true,"expenseNumber":"EXP-2099-00001","sisExpenseId":41}]""");

        var attempt = Assert.Single(await repo.GetForRunAsync(run));
        Assert.Equal(("Posted", "Approve", "EXP-2099-00001", 10m, new DateTime(2099, 5, 31)), (attempt.Status, attempt.Trigger, attempt.ExpenseNumbers, attempt.TotalUsd, attempt.ExpenseDate));
        var row = Assert.Single(attempt.Rows);
        Assert.Equal((3, "Hamra", "A, B", 2, 10m, "HRMS-RUN-1-209905-3", true, "EXP-2099-00001", 41),
            (row.SisBranchId, row.SisBranchName, row.HrmsBranches, row.EmployeeCount, row.Amount, row.Reference, row.Sent, row.ExpenseNumber, row.SisExpenseId));

        // a run posted once refuses another attempt, in a sentence
        var again = await Assert.ThrowsAsync<WorkflowException>(() => WorkflowSqlErrors.MapAsync(() => repo.StartAsync(run, SisTriggers.Manual, null, null, null)));
        Assert.Equal("This run is already posted to SIS (EXP-2099-00001). A run is posted once.", again.Message);
    }

    [DbFact]
    public async Task A_lost_answer_waits_before_the_next_attempt_and_the_log_goes_with_its_run()
    {
        using var scope = Scope();
        var repo = new SisLinkRepository(new Factory(DbFactAttribute.ConnectionString));
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        var run = await db.QuerySingleAsync<int>(
            """
            INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, [Status], PrimaryCurrency, CreatedByUserId, CreatedAt, RunType, ApprovedAt, LockedAt)
            VALUES ('2099-04', '2099-04-01', '2099-04-30', 'Approved', 'USD', (SELECT TOP 1 UserId FROM security.[USER] ORDER BY UserId), SYSUTCDATETIME(), 'Primary',
                    SYSUTCDATETIME(), SYSUTCDATETIME());
            SELECT CAST(SCOPE_IDENTITY() AS INT);
            """);

        var started = await repo.StartAsync(run, SisTriggers.Approve, null, null, null);
        await repo.FinishAsync(started.SisPostingId, "Failed", "SIS did not answer in time.", null, null, null, null, retryAfterSeconds: 180);

        var attempt = Assert.Single(await repo.GetForRunAsync(run));
        Assert.InRange(attempt.RetryAfterUtc!.Value, DateTime.UtcNow.AddSeconds(160), DateTime.UtcNow.AddSeconds(200));
        var wait = await Assert.ThrowsAsync<WorkflowException>(() => WorkflowSqlErrors.MapAsync(() => repo.StartAsync(run, SisTriggers.Manual, null, null, null)));
        Assert.Equal("SIS may still be saving the last attempt. Retry in 3 min: it looks in SIS first, so nothing is posted twice.", wait.Message);

        // deleting the run (as a reset does, its own rows first) takes its posting log with it
        var left = await db.QuerySingleAsync<int>(
            """
            DELETE FROM payroll.PAYROLL_RUN_RATE WHERE PayrollRunId = @run;
            DELETE FROM payroll.PAYROLL_RUN_EVENT WHERE PayrollRunId = @run;
            DELETE FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @run;
            SELECT COUNT(*) FROM payroll.SIS_POSTING WHERE PayrollRunId = @run;
            """, new { run });
        Assert.Equal(0, left);
    }
}
