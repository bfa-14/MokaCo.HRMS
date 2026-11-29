using System.Data;
using Dapper;
using Microsoft.Data.SqlClient;
using MokaCo.HRMS.Repository.Payroll;
using MokaCo.HRMS.Tests.Attendance;

namespace MokaCo.HRMS.Tests.Payroll;

/// <summary>
/// ONE LOCK ORDER FOR EVERY PAYROLL WRITER (script 128): the run row first, then its payslips. Generate, the pay basis and
/// the line edits take the run row (UPDLOCK, HOLDLOCK) before they touch a payslip. Two writers took the payslips first and
/// the run row last - production's supplemental generator (DELETE PAYSLIP ... UPDATE PAYROLL_RUN) and script 124's
/// hr.usp_Employee_SetExempt - so one of them arriving while a save or a Generate held the run row deadlocked (1205).
///
/// TWO REAL SESSIONS, so the rows they share are COMMITTED (a fresh person, a run of 2096 written directly) and removed at
/// the end; the writer under test runs inside an outer transaction that is rolled back, so nothing it does stays. Session A
/// holds the run row as the other writer does, session B starts the writer under test and is seen waiting on A; then A does
/// that writer's next step - it reads or deletes the run's payslips. With the order right, B is waiting on the run row and
/// holds no payslip: A goes through and B finishes after A ends. With the old order B has already deleted the payslip and
/// waits on the run row: A waits on B, and SQL Server ends one of them (1205) - the test fails.
/// </summary>
[Collection(DatabaseCollection.Name)]
public class PayrollLockOrderDbTests
{
    private const string Mark = "ZZ lock order 128";

    private sealed record Seed(int Employee, int Branch, int Hr, int Run);

    private sealed class ExemptAnswer
    {
        public bool Changed { get; set; }
        public int PayslipsRemoved { get; set; }
    }

    /// <summary>Null on a database without script 128 or without an HR user.</summary>
    private static async Task<Seed?> SeedAsync(SqlConnection db, string runType, string period)
    {
        if (await db.ExecuteScalarAsync<int?>("SELECT OBJECT_ID('payroll.usp_LineEdit_LockRun')") is null) return null;
        var hr = await db.QuerySingleOrDefaultAsync<int?>(
            "SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'HR') = 1 ORDER BY UserId");
        if (hr is null) return null;
        await CleanAsync(db);   // what a run that stopped half-way left behind
        var row = await db.QuerySingleAsync<(int Employee, int Branch, int Run)>(
            """
            INSERT INTO hr.BRANCH (Name, IsActive) VALUES (@Mark, 1);
            DECLARE @B INT = SCOPE_IDENTITY();
            INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate, ApprovalTier, PreferredLanguage)
            VALUES (@B, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId),
                    (SELECT TOP 1 PositionId FROM hr.POSITION ORDER BY PositionId), @Mark, '2024-01-01', 5, 'en');
            DECLARE @E INT = SCOPE_IDENTITY();
            INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, [Status], PrimaryCurrency, Notes, CreatedByUserId, RunType)
            VALUES (@Period, CAST(@Period + '-01' AS DATE), EOMONTH(CAST(@Period + '-01' AS DATE)), 'Draft', 'USD', @Mark, @Hr, @RunType);
            DECLARE @R INT = SCOPE_IDENTITY();
            INSERT INTO payroll.PAYSLIP (PayrollRunId, EmployeeId, EmployeeName, BranchName) VALUES (@R, @E, @Mark, @Mark);
            IF @RunType = 'Supplemental'
                INSERT INTO payroll.PAYROLL_ADJUSTMENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, TargetPeriod, Reason, CreatedByUserId)
                VALUES (@E, (SELECT TOP 1 ComponentTypeId FROM hr.COMPONENT_TYPE WHERE Category = 'Earning' AND IsActive = 1 AND SystemCode IS NULL
                             ORDER BY ComponentTypeId), 50, 'USD', @Period, @Mark, @Hr);
            SELECT @E, @B, @R;
            """, new { Mark, Period = period, RunType = runType, Hr = hr.Value });
        return new Seed(row.Employee, row.Branch, hr.Value, row.Run);
    }

    /// <summary>Removes every row the tests wrote (they all carry <see cref="Mark"/>).</summary>
    private static Task CleanAsync(SqlConnection db) => db.ExecuteAsync(
        """
        DECLARE @runs TABLE (Id INT PRIMARY KEY);
        INSERT INTO @runs SELECT PayrollRunId FROM payroll.PAYROLL_RUN WHERE Notes = @Mark;
        DELETE FROM payroll.PAYROLL_ADJUSTMENT WHERE Reason = @Mark;
        DELETE FROM payroll.PAYSLIP WHERE PayrollRunId IN (SELECT Id FROM @runs);
        DELETE FROM payroll.PAYROLL_RUN_EVENT WHERE PayrollRunId IN (SELECT Id FROM @runs);
        DELETE FROM payroll.PAYROLL_RUN_RATE WHERE PayrollRunId IN (SELECT Id FROM @runs);
        DELETE FROM payroll.PAYROLL_RUN WHERE PayrollRunId IN (SELECT Id FROM @runs);
        DELETE FROM hr.EMPLOYEE_BRANCH_HISTORY WHERE EmployeeId IN (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = @Mark);
        DELETE FROM hr.EMPLOYEE WHERE FullName = @Mark;
        DELETE FROM hr.BRANCH WHERE Name = @Mark;
        """, new { Mark });

    private static async Task<SqlConnection> OpenAsync()
    {
        var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        return db;
    }

    /// <summary>Waits until session <paramref name="waiter"/> is blocked by session <paramref name="holder"/> (15 s at most).</summary>
    private static async Task WaitBlockedAsync(short waiter, short holder, Task running)
    {
        await using var watch = await OpenAsync();
        for (var i = 0; i < 150; i++)
        {
            if (running.IsCompleted) await running;   // the writer failed (or finished) without waiting: say why
            var blockedBy = await watch.ExecuteScalarAsync<short?>(
                "SELECT blocking_session_id FROM sys.dm_exec_requests WHERE session_id = @waiter", new { waiter });
            if (blockedBy == holder) return;
            await Task.Delay(100);
        }
        Assert.Fail("The writer under test never waited on the session holding the run row.");
    }

    /// <summary>A's step, its failure kept (a deadlock victim, a lock timeout) instead of thrown past B still running.</summary>
    private static async Task<(Exception? Failed, T? Value)> StepAsync<T>(Func<Task<T>> step)
    {
        try { return (null, await step()); }
        catch (SqlException ex) { return (ex, default); }
    }

    /// <summary>Ends A (rolled back), then waits for B and rolls it back too; B's failure is kept, not thrown.</summary>
    private static async Task<(Exception? Failed, T? Value)> EndBothAsync<T>(SqlTransaction txA, Task<T> b, SqlTransaction txB)
    {
        try { await txA.RollbackAsync(); } catch (Exception) { /* already ended by the server (a deadlock victim) */ }
        (Exception?, T?) answer;
        try { answer = (null, await b); }
        catch (Exception ex) { answer = (ex, default); }
        try { await txB.RollbackAsync(); } catch (Exception) { /* already ended by the server */ }
        return answer;
    }

    [DbFact]
    public async Task A_supplementals_regenerate_waits_for_the_run_row_before_it_deletes_a_payslip()
    {
        await using var setup = await OpenAsync();
        var seed = await SeedAsync(setup, "Supplemental", "2096-03");
        if (seed is null) return;
        try
        {
            // A: what usp_LineEdit_Save holds first - the run row
            await using var a = await OpenAsync();
            await using var txA = (SqlTransaction)await a.BeginTransactionAsync();
            var spidA = await a.ExecuteScalarAsync<short>("SELECT @@SPID", transaction: txA);
            await a.ExecuteAsync("SELECT PayrollRunId FROM payroll.PAYROLL_RUN WITH (UPDLOCK, HOLDLOCK) WHERE PayrollRunId = @Run", new { seed.Run }, txA);

            // B: the API's supplemental regenerate (production's generator, the exempt clean-up, the edits), rolled back at the end
            await using var b = await OpenAsync();
            var spidB = await b.ExecuteScalarAsync<short>("SELECT @@SPID");
            await using var txB = (SqlTransaction)await b.BeginTransactionAsync();
            var regenerate = Task.Run(() => PayrollRepository.GenerateSupplementalAsync(b, txB, seed.Run, seed.Hr));
            await WaitBlockedAsync(spidB, spidA, regenerate);

            // A: what the save reads next under its lock - the person's payslip. B must not hold it.
            var (failed, payslip) = await StepAsync(() => a.ExecuteScalarAsync<int?>(
                "SET LOCK_TIMEOUT 10000; SELECT PayslipId FROM payroll.PAYSLIP WHERE PayrollRunId = @Run AND EmployeeId = @Employee",
                new { seed.Run, seed.Employee }, txA, commandTimeout: 30));
            var (bFailed, result) = await EndBothAsync(txA, regenerate, txB);   // B goes on once A has ended

            Assert.True(failed is null && bFailed is null, $"A deadlock or a wait: the save's read: {failed?.Message}; the regenerate: {bFailed?.Message}");
            Assert.NotNull(payslip);
            Assert.Equal(1, result!.PayslipCount);
        }
        finally
        {
            await CleanAsync(setup);
        }
    }

    [DbFact]
    public async Task No_salary_attendance_or_roster_locks_the_open_run_before_it_deletes_the_payslip()
    {
        await using var setup = await OpenAsync();
        var seed = await SeedAsync(setup, "Primary", "2096-04");
        if (seed is null) return;
        try
        {
            // A: what usp_PayrollRun_Generate holds first - the run row
            await using var a = await OpenAsync();
            await using var txA = (SqlTransaction)await a.BeginTransactionAsync();
            var spidA = await a.ExecuteScalarAsync<short>("SELECT @@SPID", transaction: txA);
            await a.ExecuteAsync("SELECT PayrollRunId FROM payroll.PAYROLL_RUN WITH (UPDLOCK, HOLDLOCK) WHERE PayrollRunId = @Run", new { seed.Run }, txA);

            // B: turning "No salary, attendance or roster" on (script 124), inside a transaction rolled back at the end
            await using var b = await OpenAsync();
            var spidB = await b.ExecuteScalarAsync<short>("SELECT @@SPID");
            await using var txB = (SqlTransaction)await b.BeginTransactionAsync();
            var setExempt = Task.Run(() => b.QuerySingleAsync<ExemptAnswer>(
                "hr.usp_Employee_SetExempt", new { EmployeeId = seed.Employee, IsExempt = true, CallerUserId = (int?)null },
                txB, commandType: CommandType.StoredProcedure, commandTimeout: 60));
            await WaitBlockedAsync(spidB, spidA, setExempt);

            // A: what Generate does next under its lock - it deletes the run's payslips. B must not hold one.
            var (failed, deleted) = await StepAsync(() => a.ExecuteAsync(
                "SET LOCK_TIMEOUT 10000; DELETE FROM payroll.PAYSLIP WHERE PayrollRunId = @Run", new { seed.Run }, txA, commandTimeout: 30));
            // A rolled back: the payslip is back, for B to remove
            var (bFailed, answer) = await EndBothAsync(txA, setExempt, txB);

            Assert.True(failed is null && bFailed is null, $"A deadlock or a wait: Generate's delete: {failed?.Message}; the setting: {bFailed?.Message}");
            Assert.Equal(1, deleted);
            Assert.True(answer!.Changed);
            Assert.Equal(1, answer.PayslipsRemoved);
        }
        finally
        {
            await CleanAsync(setup);
        }
    }
}
