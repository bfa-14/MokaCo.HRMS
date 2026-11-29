using System.Data;
using Dapper;
using Microsoft.Data.SqlClient;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Payroll;
using MokaCo.HRMS.Tests.Attendance;

namespace MokaCo.HRMS.Tests.Payroll;

/// <summary>
/// Script 128 through the repository's own code, against the real procedures. Every test runs INSIDE A TRANSACTION THAT
/// IS ROLLED BACK, in months of 2099; the procedures' clock is injected. The SQL scenarios (tests/qa3/payroll/11 and 12)
/// hold the figures; these hold what only the C# side can get wrong: the approval's DATETIME2, the late error after
/// Create's answer, the supplemental's edits in the generator's transaction, the employee-safe basis.
/// </summary>
[Collection(DatabaseCollection.Name)]
public class PayBasisLineEditDbTests
{
    private sealed class Fixture : IAsyncDisposable
    {
        public SqlConnection Db { get; }
        public SqlTransaction Tx { get; }
        public int Hr { get; private set; }
        public int Owner { get; private set; }
        public int Employee { get; private set; }
        private Fixture(SqlConnection db, SqlTransaction tx) { Db = db; Tx = tx; }

        /// <summary>Null on a database without script 128, or without an HR and an Owner to act as.</summary>
        public static async Task<Fixture?> OpenAsync()
        {
            var db = new SqlConnection(DbFactAttribute.ConnectionString);
            await db.OpenAsync();
            var f = new Fixture(db, db.BeginTransaction());
            var marker = await db.ExecuteScalarAsync<int?>("SELECT OBJECT_ID('payroll.usp_LineEdit_GetForPayslip')", transaction: f.Tx);
            var hr = await db.QuerySingleOrDefaultAsync<int?>(
                "SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'HR') = 1 ORDER BY UserId", transaction: f.Tx);
            var owner = await db.QuerySingleOrDefaultAsync<int?>(
                "SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'Owner') = 1 ORDER BY UserId", transaction: f.Tx);
            if (marker is null || hr is null || owner is null) { await f.DisposeAsync(); return null; }
            f.Hr = hr.Value; f.Owner = owner.Value;
            f.Employee = await db.QuerySingleAsync<int>(
                """
                INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'ZZ Script 128 Branch', 1);
                DECLARE @B INT = SCOPE_IDENTITY();
                INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate, ApprovalTier, PreferredLanguage)
                VALUES (@B, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId),
                        (SELECT TOP 1 PositionId FROM hr.POSITION ORDER BY PositionId), N'ZZ Script 128 Test', '2024-01-01', 5, 'en');
                DECLARE @E INT = SCOPE_IDENTITY();
                INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom)
                VALUES (@E, (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC'), 1300, 'USD', '2024-01-01');
                SELECT @E;
                """, transaction: f.Tx);
            return f;
        }

        /// <summary>A primary run of 2099-07, generated and in Review.</summary>
        public async Task<int> ReviewedRunAsync()
        {
            var run = await Db.QuerySingleAsync<int>("payroll.usp_PayrollRun_Create",
                new { PeriodYearMonth = "2099-07", CreatedByUserId = Hr, Notes = "ZZ script 128", RunType = "Primary", AsOfDate = new DateTime(2099, 8, 2) },
                Tx, commandType: CommandType.StoredProcedure);
            await Db.ExecuteAsync("payroll.usp_PayrollRun_Generate", new { PayrollRunId = run, ActedByUserId = Hr, AsOfDate = new DateTime(2099, 8, 2) },
                Tx, commandType: CommandType.StoredProcedure, commandTimeout: 300);
            await Db.ExecuteAsync("payroll.usp_PayrollRun_SendToReview", new { PayrollRunId = run, ActedByUserId = Hr }, Tx, commandType: CommandType.StoredProcedure);
            return run;
        }

        /// <summary>The run's GeneratedAt as the run page reads it (usp_PayrollRun_Get, set 1).</summary>
        public async Task<DateTime> GeneratedAtAsync(int run)
        {
            using var multi = await Db.QueryMultipleAsync("payroll.usp_PayrollRun_Get", new { PayrollRunId = run }, Tx, commandType: CommandType.StoredProcedure);
            var header = await multi.ReadSingleAsync<PayrollRunHeader>();
            return header.GeneratedAt!.Value;
        }

        public async ValueTask DisposeAsync()
        {
            try { await Tx.RollbackAsync(); } catch { /* already rolled back by an aborted batch */ }
            await Db.DisposeAsync();
        }
    }

    [DbFact]
    public async Task The_approval_with_the_generation_read_back_passes_as_DATETIME2()
    {
        await using var f = await Fixture.OpenAsync();
        if (f is null) return;
        var run = await f.ReviewedRunAsync();
        var shown = await f.GeneratedAtAsync(run);

        var result = await PayrollRepository.ApproveAsync(f.Db, f.Tx, run, f.Owner, allowEarlyLock: true, expectedGeneratedAt: shown);

        Assert.Equal("Approved", result!.Status);
    }

    /// <summary>
    /// Script 129: a draft that reads out of date is not sent to review (the Owner used to learn it at Approve); once
    /// regenerated it goes, through production's procedure. Through the repository's own call, inside the test's transaction.
    /// </summary>
    [DbFact]
    public async Task A_run_out_of_date_is_not_sent_to_review_and_goes_once_regenerated()
    {
        await using var f = await Fixture.OpenAsync();
        if (f is null) return;
        if (await f.Db.ExecuteScalarAsync<int?>("SELECT OBJECT_ID('payroll.usp_PayBasis_GetPeople')", transaction: f.Tx) is null) return;
        var asOf = new DateTime(2099, 8, 2);
        var run = await f.Db.QuerySingleAsync<int>("payroll.usp_PayrollRun_Create",
            new { PeriodYearMonth = "2099-07", CreatedByUserId = f.Hr, Notes = "ZZ script 129", RunType = "Primary", AsOfDate = asOf },
            f.Tx, commandType: CommandType.StoredProcedure);
        await f.Db.ExecuteAsync("payroll.usp_PayrollRun_Generate", new { PayrollRunId = run, ActedByUserId = f.Hr, AsOfDate = asOf },
            f.Tx, commandType: CommandType.StoredProcedure, commandTimeout: 300);
        await f.Db.ExecuteAsync("payroll.usp_PayBasis_SetEmployee",
            new { PayrollRunId = run, EmployeeId = f.Employee, Basis = "Full", Reason = "ZZ trains abroad", ActedByUserId = f.Hr },
            f.Tx, commandType: CommandType.StoredProcedure);

        var refused = await Assert.ThrowsAsync<SqlException>(() => PayrollRepository.SendToReviewAsync(f.Db, f.Tx, run, f.Hr));
        Assert.Equal("A change was saved after the run was last generated. Regenerate the run, check it, then send it to review.",
            refused.Errors[0].Message);
        Assert.Equal("Draft", await f.Db.ExecuteScalarAsync<string>("SELECT [Status] FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @run", new { run }, f.Tx));

        await f.Db.ExecuteAsync("payroll.usp_PayrollRun_Generate", new { PayrollRunId = run, ActedByUserId = f.Hr, AsOfDate = asOf },
            f.Tx, commandType: CommandType.StoredProcedure, commandTimeout: 300);
        var sent = await PayrollRepository.SendToReviewAsync(f.Db, f.Tx, run, f.Hr);
        Assert.Equal("Review", sent!.Status);
    }

    [DbFact]
    public async Task One_tick_off_the_generation_shown_is_refused()
    {
        await using var f = await Fixture.OpenAsync();
        if (f is null) return;
        var run = await f.ReviewedRunAsync();
        var shown = await f.GeneratedAtAsync(run);

        var refused = await Assert.ThrowsAsync<SqlException>(() =>
            PayrollRepository.ApproveAsync(f.Db, f.Tx, run, f.Owner, allowEarlyLock: false, expectedGeneratedAt: shown.AddTicks(-1)));

        Assert.StartsWith("The run was regenerated after you opened it", refused.Errors[0].Message);
    }

    [DbFact]
    public async Task Sent_as_Dappers_default_datetime_the_generation_would_never_match()
    {
        await using var f = await Fixture.OpenAsync();
        if (f is null) return;
        var run = await f.ReviewedRunAsync();
        var shown = await f.GeneratedAtAsync(run);
        if (shown == new DateTime(shown.Ticks - shown.Ticks % TimeSpan.TicksPerSecond)) return;   // a whole second: datetime would hold it

        // the anonymous object sends a DateTime as SQL datetime (3.33 ms): why the repository names DbType.DateTime2 (handoff §11)
        var refused = await Assert.ThrowsAsync<SqlException>(() => f.Db.ExecuteAsync("payroll.usp_PayrollRun_Approve",
            new { PayrollRunId = run, ActedByUserId = f.Owner, ExpectedGeneratedAt = shown }, f.Tx, commandType: CommandType.StoredProcedure));

        Assert.StartsWith("The run was regenerated after you opened it", refused.Errors[0].Message);
    }

    [DbFact]
    public async Task Reading_the_first_answer_and_draining_raises_an_error_that_comes_after_it()
    {
        await using var f = await Fixture.OpenAsync();
        if (f is null) return;
        await f.Db.ExecuteAsync(
            """
            CREATE PROCEDURE dbo.usp_ZZ128_AnswerThenRefuse AS
            BEGIN
                SET NOCOUNT ON;
                SELECT 41 AS PayrollRunId, '2099-07' AS PeriodYearMonth, 'Draft' AS [Status], 'USD' AS PrimaryCurrency;
                RAISERROR('The run was created by attendance; set it to full salary on its page.', 16, 1);
            END
            """, transaction: f.Tx);

        var late = await Assert.ThrowsAsync<SqlException>(() =>
            PayrollRepository.ReadFirstAndDrainAsync<PayrollRunCreated>(f.Db, "dbo.usp_ZZ128_AnswerThenRefuse", new { }, f.Tx));

        Assert.Equal("The run was created by attendance; set it to full salary on its page.", late.Errors[0].Message);
    }

    [DbFact]
    public async Task A_run_created_on_full_salary_answers_Creates_row_and_holds_its_basis()
    {
        await using var f = await Fixture.OpenAsync();
        if (f is null) return;

        var created = await PayrollRepository.ReadFirstAndDrainAsync<PayrollRunCreated>(f.Db, "payroll.usp_PayBasis_CreateRun",
            new { PeriodYearMonth = "2099-07", CreatedByUserId = f.Hr, Reason = "ZZ the attendance system was down", AsOfDate = new DateTime(2099, 8, 2) }, f.Tx);

        Assert.NotNull(created);
        Assert.Equal("Draft", created.Status);
        Assert.Equal("Full", await f.Db.ExecuteScalarAsync<string>(
            "SELECT PayBasis FROM payroll.PAYROLL_RUN_BASIS WHERE PayrollRunId = @run", new { run = created.PayrollRunId }, f.Tx));
        // the runs list marks it (the second review of 128)
        Assert.Contains(created.PayrollRunId, await f.Db.QueryAsync<int>(PayrollRepository.FullRunsProcedure, transaction: f.Tx,
            commandType: CommandType.StoredProcedure));
    }

    [DbFact]
    public async Task The_employee_safe_basis_of_a_payslip_on_full_salary_says_Full_and_nothing_else()
    {
        await using var f = await Fixture.OpenAsync();
        if (f is null) return;
        var run = await f.ReviewedRunAsync();
        await f.Db.QueryAsync("payroll.usp_PayBasis_SetEmployee",
            new { PayrollRunId = run, EmployeeId = f.Employee, Basis = "Full", Reason = "ZZ", ActedByUserId = f.Hr }, f.Tx, commandType: CommandType.StoredProcedure);
        var payslip = await f.Db.ExecuteScalarAsync<int>("SELECT PayslipId FROM payroll.PAYSLIP WHERE PayrollRunId = @run AND EmployeeId = @e",
            new { run, e = f.Employee }, f.Tx);

        var plain = await f.Db.QuerySingleAsync<PayslipBasisPlain>("payroll.usp_PayBasis_GetForPayslip", new { PayslipId = payslip }, f.Tx,
            commandType: CommandType.StoredProcedure);
        var columns = (await f.Db.QueryAsync<string>(
            "SELECT name FROM sys.dm_exec_describe_first_result_set_for_object(OBJECT_ID('payroll.usp_PayBasis_GetForPayslip'), 0)", transaction: f.Tx)).ToList();

        Assert.Equal(("Full", "Attendance"), (plain.PayBasis, plain.RunBasis));
        Assert.Equal(["PayslipId", "PayBasis", "RunBasis"], columns);          // no reason, no name: the employee may read it
    }

    /// <summary>
    /// The run put on full salary by somebody it pays (HR, every month) is red for the Owner only when they gained from it:
    /// on full salary themselves, with something attendance would have deducted from them (the second review of 128).
    /// Set 1 of the changes carries both flags; the run page reads them by name.
    /// </summary>
    [DbFact]
    public async Task The_run_on_full_salary_is_red_only_when_its_setter_gained_from_it()
    {
        await using var f = await Fixture.OpenAsync();
        if (f is null) return;
        var run = await f.ReviewedRunAsync();
        await f.Db.ExecuteAsync("UPDATE hr.EMPLOYEE SET UserId = NULL WHERE UserId = @hr; UPDATE hr.EMPLOYEE SET UserId = @hr WHERE EmployeeId = @e;",
            new { hr = f.Hr, e = f.Employee }, f.Tx);
        await f.Db.QueryAsync("payroll.usp_PayBasis_SetRun",
            new { PayrollRunId = run, PayBasis = "Full", Reason = "ZZ the whole month", ActedByUserId = f.Hr }, f.Tx, commandType: CommandType.StoredProcedure);
        await f.Db.ExecuteAsync("payroll.usp_PayrollRun_Generate", new { PayrollRunId = run, ActedByUserId = f.Hr, AsOfDate = new DateTime(2099, 8, 2) },
            f.Tx, commandType: CommandType.StoredProcedure, commandTimeout: 300);

        async Task<RunChangeSummary> SummaryAsync()
        {
            using var multi = await f.Db.QueryMultipleAsync("payroll.usp_LineEdit_GetForRun", new { PayrollRunId = run, ViewerUserId = f.Owner }, f.Tx,
                commandType: CommandType.StoredProcedure);
            return await multi.ReadSingleAsync<RunChangeSummary>();
        }

        var plain = await SummaryAsync();
        Assert.Equal((true, false), (plain.BasisSetByIsPaid, plain.BasisSetByGains));   // a grey note: HR lost nothing to attendance

        await f.Db.ExecuteAsync(
            """
            DECLARE @WD INT, @RT INT, @Ri INT, @Lt INT;
            SELECT TOP 1 @WD = WorkflowDefinitionId, @RT = RequestTypeId FROM workflow.WORKFLOW_DEFINITION ORDER BY WorkflowDefinitionId;
            INSERT INTO hr.LEAVE_TYPE (Name, IsPaid) VALUES (N'ZZ Script 128 Unpaid', 0); SET @Lt = SCOPE_IDENTITY();
            INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title)
            VALUES (@RT, @WD, @e, @owner, 'Approved', N'ZZ unpaid');
            SET @Ri = SCOPE_IDENTITY();
            INSERT INTO workflow.LEAVE_REQUEST (RequestInstanceId, EmployeeId, LeaveTypeId, FromDate, ToDate, DaysRequested, DaysApproved, ApprovedToDate, PaidSnapshot)
            VALUES (@Ri, @e, @Lt, '2099-07-14', '2099-07-15', 2, 2, '2099-07-15', 0);
            """, new { e = f.Employee, owner = f.Owner }, f.Tx);

        var gained = await SummaryAsync();
        Assert.Equal((true, true), (gained.BasisSetByIsPaid, gained.BasisSetByGains));   // two unpaid days paid: red
    }

    [DbFact]
    public async Task A_supplemental_generated_the_APIs_way_applies_a_saved_edit()
    {
        await using var f = await Fixture.OpenAsync();
        if (f is null) return;
        var bonus = await f.Db.QuerySingleAsync<int>(
            """
            INSERT INTO hr.COMPONENT_TYPE (Name, Category, [Sign], IsStanding, IsBasicSalary, IsActive) VALUES (N'ZZ 128 Bonus', 'Earning', 1, 0, 0, 1);
            DECLARE @ct INT = SCOPE_IDENTITY();
            INSERT INTO payroll.PAYROLL_ADJUSTMENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, TargetPeriod, Reason, CreatedByUserId)
            VALUES (@e, @ct, 150, 'USD', '2098-07', N'ZZ bonus', @hr);
            SELECT @ct;
            """, new { e = f.Employee, hr = f.Hr }, f.Tx);
        var run = await f.Db.QuerySingleAsync<int>("payroll.usp_PayrollRun_Create",
            new { PeriodYearMonth = "2098-07", CreatedByUserId = f.Hr, Notes = "ZZ sup", RunType = "Supplemental", AsOfDate = new DateTime(2099, 9, 2) },
            f.Tx, commandType: CommandType.StoredProcedure);
        await PayrollRepository.GenerateSupplementalAsync(f.Db, f.Tx, run, f.Hr);
        var adjustment = await f.Db.ExecuteScalarAsync<int>(
            "SELECT PayrollAdjustmentId FROM payroll.PAYROLL_ADJUSTMENT WHERE EmployeeId = @e AND TargetPeriod = '2098-07'", new { e = f.Employee }, f.Tx);
        await f.Db.QueryAsync("payroll.usp_LineEdit_Save", new
        {
            PayrollRunId = run, EmployeeId = f.Employee, SourceType = "Adjustment", SourceId = adjustment, ComponentTypeId = bonus, CurrencyCode = "USD",
            SeenAmount = 150m, NewAmount = 90m, Reason = "ZZ lower", ActedByUserId = f.Hr,
        }, f.Tx, commandType: CommandType.StoredProcedure);

        var result = await PayrollRepository.GenerateSupplementalAsync(f.Db, f.Tx, run, f.Hr);

        Assert.Equal(run, result!.PayrollRunId);
        Assert.Equal(90m, await f.Db.ExecuteScalarAsync<decimal>(
            "SELECT NetUsd FROM payroll.PAYSLIP WHERE PayrollRunId = @run AND EmployeeId = @e", new { run, e = f.Employee }, f.Tx));
        Assert.Equal("Applied", await f.Db.ExecuteScalarAsync<string>(
            "SELECT [State] FROM payroll.fn_LineEdit_ForRun(@run)", new { run }, f.Tx));
    }
}
