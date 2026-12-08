using System.Data;
using System.Reflection;
using Dapper;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Routing;
using Microsoft.Data.SqlClient;
using Moq;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Api.Controllers;
using MokaCo.HRMS.Api.Hubs;
using MokaCo.HRMS.Model.Attendance;
using MokaCo.HRMS.Model.HR;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Attendance;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Repository.HR;
using MokaCo.HRMS.Repository.Payroll;
using MokaCo.HRMS.Services.Attendance;
using MokaCo.HRMS.Services.HR;
using MokaCo.HRMS.Services.Workflow;
using MokaCo.HRMS.Tests.Attendance;

namespace MokaCo.HRMS.Tests.HR;

/// <summary>
/// Script 124, "No salary, attendance or roster" (hr.EMPLOYEE.IsExempt) through the API: its own permission
/// (EMP_EXEMPT_SET, never the edit form's), the note rule, the live signal only when something changed, the rows the
/// API drops from the stale unnumbered reports. Against a real database (skipped without one), inside transactions
/// that are rolled back: the procedures give the columns the models read, turning it on removes the unpaid roster and
/// attendance and refuses a new roster day, and the readers the API serves leave the person out.
/// </summary>
[Collection(DatabaseCollection.Name)]
public class EmployeeExemptTests
{
    private const int Caller = 31;
    private const string NoRoster = "has no roster: the employee is set to \"No salary, attendance or roster\".";

    private static T Attr<T>(string method) where T : Attribute
        => typeof(EmployeesController).GetMethod(method)!.GetCustomAttribute<T>()
           ?? throw new InvalidOperationException($"{method} has no {typeof(T).Name}.");

    private static EmployeesController Controller(IEmployeeService employees, ILiveNotifier live) =>
        new(employees, Mock.Of<ILeaveRequestService>(), Mock.Of<IRosterService>(), Mock.Of<IOvertimeService>(),
            Mock.Of<IExpenseService>(), Mock.Of<ISalaryComponentService>(), live)
        { ControllerContext = TestPrincipal.For(Caller) };

    /* ---- the routes and who may ---- */

    [Fact]
    public void Changing_it_takes_its_own_permission_and_reading_the_changes_takes_EMP_VIEW()
    {
        Assert.Equal("{id:int}/exempt", Attr<HttpPutAttribute>(nameof(EmployeesController.SetExempt)).Template);
        Assert.Contains("EMP_EXEMPT_SET", Attr<HasPermissionAttribute>(nameof(EmployeesController.SetExempt)).Policy);
        Assert.DoesNotContain("EMP_EDIT", Attr<HasPermissionAttribute>(nameof(EmployeesController.SetExempt)).Policy);
        Assert.Equal(ScopeTarget.Employee, Attr<InCallerScopeAttribute>(nameof(EmployeesController.SetExempt)).Target);

        Assert.Equal("{id:int}/exempt-history", Attr<HttpGetAttribute>(nameof(EmployeesController.GetExemptHistory)).Template);
        Assert.Contains("EMP_VIEW", Attr<HasPermissionAttribute>(nameof(EmployeesController.GetExemptHistory)).Policy);
        Assert.Equal(ScopeTarget.Employee, Attr<InCallerScopeAttribute>(nameof(EmployeesController.GetExemptHistory)).Target);
    }

    [Fact]
    public async Task The_answer_is_what_was_done_and_the_pages_hear_of_it_only_when_something_changed()
    {
        var service = new Mock<IEmployeeService>(MockBehavior.Strict);
        var on = new EmployeeExemptResult { EmployeeId = 7, IsExempt = true, Changed = true, RosterDaysRemoved = 12, AttendanceDaysRemoved = 20, PayslipsRemoved = 1 };
        var again = new EmployeeExemptResult { EmployeeId = 7, IsExempt = true, Changed = false };
        service.SetupSequence(s => s.SetExemptAsync(7, It.Is<EmployeeExemptRequest>(r => r.IsExempt), Caller)).ReturnsAsync(on).ReturnsAsync(again);
        var live = new Mock<ILiveNotifier>();
        var controller = Controller(service.Object, live.Object);

        var first = Assert.IsType<OkObjectResult>(await controller.SetExempt(7, new EmployeeExemptRequest { IsExempt = true }));
        Assert.Same(on, first.Value);
        live.Verify(l => l.NotifyAsync(It.Is<string[]>(t => t.Contains("hr") && t.Contains("attendance") && t.Contains("payroll"))), Times.Once);

        var second = Assert.IsType<OkObjectResult>(await controller.SetExempt(7, new EmployeeExemptRequest { IsExempt = true }));
        Assert.Same(again, second.Value);
        live.Verify(l => l.NotifyAsync(It.IsAny<string[]>()), Times.Once);       // a no-op says nothing
    }

    /* ---- the service: the note ---- */

    [Fact]
    public async Task A_blank_note_is_no_note_and_a_too_long_one_is_refused_before_the_database()
    {
        var repo = new Mock<IEmployeeRepository>(MockBehavior.Strict);
        repo.Setup(r => r.SetExemptAsync(4, true, null, Caller)).ReturnsAsync(new EmployeeExemptResult { EmployeeId = 4, IsExempt = true, Changed = true });
        repo.Setup(r => r.SetExemptAsync(4, false, "Back on the payroll", Caller)).ReturnsAsync(new EmployeeExemptResult { EmployeeId = 4, Changed = true });
        var service = new EmployeeService(repo.Object);

        Assert.True((await service.SetExemptAsync(4, new EmployeeExemptRequest { IsExempt = true, Note = "   " }, Caller)).Changed);
        Assert.True((await service.SetExemptAsync(4, new EmployeeExemptRequest { IsExempt = false, Note = "  Back on the payroll " }, Caller)).Changed);

        var tooLong = await Assert.ThrowsAsync<WorkflowException>(() =>
            service.SetExemptAsync(4, new EmployeeExemptRequest { IsExempt = true, Note = new string('x', EmployeeService.ExemptNoteMaxLength + 1) }, Caller));
        Assert.Equal(400, tooLong.StatusCode);
        repo.Verify(r => r.SetExemptAsync(It.IsAny<int>(), It.IsAny<bool>(), It.Is<string?>(n => n != null && n.Length > 400), It.IsAny<int?>()), Times.Never);
    }

    /* ---- the stale reports: the API drops the rows ---- */

    private sealed record Row(int EmployeeId, string Name);

    [Fact]
    public void The_rows_of_exempt_people_are_dropped_and_the_others_keep_their_order()
    {
        var rows = new[] { new Row(3, "Carla"), new Row(1, "Amal"), new Row(9, "the owner"), new Row(2, "Bilal") };

        Assert.Equal([3, 1, 2], ExemptEmployees.Without(rows, new HashSet<int> { 9, 40 }, r => r.EmployeeId).Select(r => r.EmployeeId));
        Assert.Equal([3, 1, 9, 2], ExemptEmployees.Without(rows, new HashSet<int>(), r => r.EmployeeId).Select(r => r.EmployeeId));
    }

    [Fact]
    public void The_roster_bulk_list_loses_the_exempt_people_and_says_how_many()
    {
        // generate-bulk {employeeIds:[4844,10]} with 4844 exempt answered "employeesProcessed": 2 for one person rostered
        Assert.Equal(("10", 1), ExemptEmployees.SplitIds("4844,10", new HashSet<int> { 4844 }));
        Assert.Equal(("3,1,2", 0), ExemptEmployees.SplitIds(" 3, 1,2,3 ,", new HashSet<int>()));
        Assert.Equal(("", 1), ExemptEmployees.SplitIds("9,9", new HashSet<int> { 9 }));
        Assert.Equal(("", 0), ExemptEmployees.SplitIds("", new HashSet<int> { 9 }));
    }

    [Fact]
    public void The_punches_of_exempt_people_and_the_unresolved_punches_of_their_pins_are_dropped()
    {
        static RawPunch P(long id, int? employee, int device, string pin) => new() { RawLogId = id, EmployeeId = employee, DeviceId = device, EnrollPin = pin };
        var rows = new[]
        {
            P(1, 3, 1, "0003"), P(2, 9, 1, "0009"),             // a worker, the owner
            P(3, null, 1, "0009"),                               // the owner's PIN on device 1, reaching nobody
            P(4, null, 2, "0009"),                               // the same PIN on another device: somebody else's
            P(5, null, 1, "9"),                                  // '9' is not '0009'
            P(6, null, 1, "0777"),                               // a PIN nobody is enrolled on
            P(7, null, 1, "0009 "),                              // the owner's PIN with a trailing blank, as SQL Server compares it
        };
        var exempt = new HashSet<int> { 9 };
        var pins = new HashSet<(int DeviceId, string Pin)> { (1, "0009") };

        Assert.Equal([1L, 4, 5, 6], ExemptEmployees.WithoutPunches(rows, exempt, pins).Select(r => r.RawLogId));
        Assert.Equal([1L, 2, 3, 4, 5, 6, 7], ExemptEmployees.WithoutPunches(rows, new HashSet<int>(), new HashSet<(int, string)>()).Select(r => r.RawLogId));
    }

    [Fact]
    public void The_model_reads_IsExempt_from_the_employee_row_and_the_list()
    {
        Assert.NotNull(typeof(Employee).GetProperty(nameof(Employee.IsExempt)));
        Assert.NotNull(typeof(EmployeeListItem).GetProperty(nameof(EmployeeListItem.IsExempt)));
        Assert.Contains(Scripts.Required, m => m.Script == Scripts.OwnerExemption124 && m.Object == "hr.usp_Employee_SetExempt");
    }

    /* ---- against a real database ---- */

    private static async Task<List<string>> ColumnsOf(string procedure)
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        return (await db.QueryAsync<string>(
            "SELECT name FROM sys.dm_exec_describe_first_result_set_for_object(OBJECT_ID(@p), 0) ORDER BY column_ordinal",
            new { p = procedure })).ToList();
    }

    private static List<string> PropertiesOf<T>() => typeof(T).GetProperties().Select(p => p.Name).ToList();

    private static async Task<List<string>> ColumnsOfNoOpSetExempt()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        var someone = await db.ExecuteScalarAsync<int>("SELECT TOP 1 EmployeeId FROM hr.EMPLOYEE WHERE IsExempt = 0 ORDER BY EmployeeId", transaction: tx);
        await using var reader = await db.ExecuteReaderAsync("hr.usp_Employee_SetExempt",
            new { EmployeeId = someone, IsExempt = false, CallerUserId = (int?)null, Note = (string?)null }, tx, commandType: CommandType.StoredProcedure);
        var names = Enumerable.Range(0, reader.FieldCount).Select(reader.GetName).ToList();
        await reader.CloseAsync();
        await tx.RollbackAsync();
        return names;
    }

    [DbFact]
    public async Task The_procedures_give_exactly_the_columns_the_models_read()
    {
        // SetExempt takes the punch processor's lock (sp_getapplock), which SQL Server's metadata discovery cannot read
        // through: its columns are read from a real answer instead (a no-op for somebody it is already off for).
        Assert.Equal(PropertiesOf<EmployeeExemptResult>(), await ColumnsOfNoOpSetExempt());
        Assert.Equal(PropertiesOf<EmployeeExemptChange>(), await ColumnsOf("hr.usp_Employee_GetExemptHistory"));
        // appended LAST: a SQL caller that reads the list by position keeps the columns it had
        Assert.Equal("IsExempt", (await ColumnsOf("hr.usp_Employee_GetAll")).Last());
        Assert.Equal(["EmployeeId"], await ColumnsOf("hr.usp_Employee_GetExemptIds"));

        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        Assert.Equal(1, await db.ExecuteScalarAsync<int>(
            "SELECT COUNT(*) FROM security.PERMISSION WHERE Code = 'EMP_EXEMPT_SET' AND Module = 'HR'"));
    }

    [DbFact]
    public async Task An_unknown_employee_is_refused_by_its_sentence_as_a_400()
    {
        var repo = new EmployeeRepository(new SqlConnectionFactory(DbFactAttribute.ConnectionString));

        var sql = await Assert.ThrowsAsync<SqlException>(() => repo.SetExemptAsync(-1, true, null, null));
        Assert.Equal("Employee not found.", sql.Errors[0].Message);
        var mapped = await Assert.ThrowsAsync<WorkflowException>(() => new EmployeeService(repo).SetExemptAsync(-1, new EmployeeExemptRequest { IsExempt = true }, 1));
        Assert.Equal(400, mapped.StatusCode);
        Assert.Empty(await repo.GetExemptHistoryAsync(-1));
        Assert.NotNull(await ExemptEmployees.ReadAsync(new SqlConnection(DbFactAttribute.ConnectionString)));
    }

    /// <summary>A branch, a shift, an approved month in 2099 and two people rostered and recorded on the 1st-3rd; all rolled back.</summary>
    private sealed class Seed : IAsyncDisposable
    {
        public SqlConnection Db { get; } = new(DbFactAttribute.ConnectionString);
        public SqlTransaction Tx { get; private set; } = null!;
        public int Branch, Shift, Owner, Worker;

        public static async Task<Seed> OpenAsync()
        {
            var s = new Seed();
            await s.Db.OpenAsync();
            s.Tx = s.Db.BeginTransaction();
            var ids = await s.Db.QuerySingleAsync<(int Branch, int Shift, int Owner, int Worker)>(
                """
                DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
                DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
                INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'ZZ Exempt Branch', 1); DECLARE @B INT = SCOPE_IDENTITY();
                INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
                VALUES (N'ZZ Exempt 08-16', '08:00', '16:00', NULL, 0, 0, 1); DECLARE @S INT = SCOPE_IDENTITY();
                INSERT INTO attendance.ROSTER_MONTH (BranchId, MonthDate, [Status], ApprovedAt) VALUES (@B, '2099-08-01', 'Approved', '2026-01-01');
                INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'ZZ Exempt Owner', '2020-01-01');
                DECLARE @O INT = SCOPE_IDENTITY();
                INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'ZZ Exempt Worker', '2020-01-01');
                DECLARE @W INT = SCOPE_IDENTITY();
                INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay)
                SELECT e.Id, @S, d.D, 0 FROM (VALUES (@O), (@W)) e(Id) CROSS JOIN (VALUES (CAST('2099-08-01' AS DATE)), ('2099-08-02'), ('2099-08-03')) d(D);
                INSERT INTO attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate, ShiftAssignmentId, [Status], DayFraction, StandardMinutes, WorkedMinutes, [Source], BranchId)
                SELECT sa.EmployeeId, sa.WorkDate, sa.ShiftAssignmentId, 'Present', 1, 480, 480, 'Device', @B
                FROM attendance.SHIFT_ASSIGNMENT sa WHERE sa.EmployeeId IN (@O, @W);
                SELECT @B AS Branch, @S AS Shift, @O AS Owner, @W AS Worker;
                """, transaction: s.Tx);
            (s.Branch, s.Shift, s.Owner, s.Worker) = ids;
            return s;
        }

        public Task<EmployeeExemptResult> SetAsync(int employeeId, bool on) => Db.QuerySingleAsync<EmployeeExemptResult>(
            "hr.usp_Employee_SetExempt", new { EmployeeId = employeeId, IsExempt = on, CallerUserId = (int?)null, Note = "ZZ test" },
            Tx, commandType: CommandType.StoredProcedure);

        public async ValueTask DisposeAsync()
        {
            if (Tx.Connection is not null) await Tx.RollbackAsync();
            await Db.DisposeAsync();
        }
    }

    [DbFact]
    public async Task Turning_it_on_removes_the_unpaid_roster_and_attendance_and_a_new_roster_day_is_refused()
    {
        await using var s = await Seed.OpenAsync();

        var on = await s.SetAsync(s.Owner, true);

        Assert.True(on.Changed);
        Assert.Equal(3, on.RosterDaysRemoved);
        Assert.Equal(3, on.AttendanceDaysRemoved);
        Assert.Equal(0, await s.Db.ExecuteScalarAsync<int>("SELECT COUNT(*) FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @e", new { e = s.Owner }, s.Tx));
        Assert.Equal(0, await s.Db.ExecuteScalarAsync<int>("SELECT COUNT(*) FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @e", new { e = s.Owner }, s.Tx));
        Assert.Equal(3, await s.Db.ExecuteScalarAsync<int>("SELECT COUNT(*) FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @e", new { e = s.Worker }, s.Tx));

        var history = (await s.Db.QueryAsync<EmployeeExemptChange>("hr.usp_Employee_GetExemptHistory", new { EmployeeId = s.Owner }, s.Tx,
            commandType: CommandType.StoredProcedure)).ToList();
        var change = Assert.Single(history);
        Assert.True(change.IsExempt);
        Assert.Equal("ZZ test", change.Note);
        Assert.Equal(3, change.RosterDaysRemoved);

        var list = await s.Db.QueryAsync<EmployeeListItem>("hr.usp_Employee_GetAll", new { CallerUserId = (int?)null }, s.Tx, commandType: CommandType.StoredProcedure);
        Assert.True(list.Single(e => e.EmployeeId == s.Owner).IsExempt);
        Assert.False(list.Single(e => e.EmployeeId == s.Worker).IsExempt);
        var profile = await s.Db.QuerySingleAsync<EmployeeProfile>("hr.usp_Employee_GetProfile", new { EmployeeId = s.Owner }, s.Tx, commandType: CommandType.StoredProcedure);
        Assert.True(profile.IsExempt);

        var refused = await Assert.ThrowsAsync<SqlException>(() => s.Db.ExecuteAsync("attendance.usp_ShiftAssignment_Upsert",
            new { EmployeeId = s.Owner, WorkDate = new DateTime(2099, 8, 20), ShiftId = s.Shift, IsRestDay = false, CallerUserId = (int?)null, Quiet = true },
            s.Tx, commandType: CommandType.StoredProcedure));
        Assert.Equal($"ZZ Exempt Owner {NoRoster}", refused.Errors[0].Message);
        Assert.Equal(400, WorkflowSqlErrors.MapMessage(refused.Errors[0].Message).StatusCode);
    }

    [DbFact]
    public async Task The_planner_and_the_leave_balance_leave_the_person_out()
    {
        await using var s = await Seed.OpenAsync();
        await s.SetAsync(s.Owner, true);

        // the auto-roster's context: result set 3 is the staff
        using (var multi = await s.Db.QueryMultipleAsync("attendance.usp_AutoRoster_GetContext",
                   new { BranchId = s.Branch, MonthDate = new DateTime(2099, 8, 1), LookbackWeeks = 0, CallerUserId = (int?)null }, s.Tx,
                   commandType: CommandType.StoredProcedure))
        {
            await multi.ReadAsync();      // header
            await multi.ReadAsync();      // settings
            var staff = (await multi.ReadAsync<(int EmployeeId, string FullName)>()).Select(r => r.EmployeeId).ToList();
            Assert.Contains(s.Worker, staff);
            Assert.DoesNotContain(s.Owner, staff);
        }

        using (var multi = await s.Db.QueryMultipleAsync("report.usp_Report_LeaveBalance",
                   new { AsOfYearMonth = "2099-08", EmployeeId = (int?)null, BranchId = s.Branch }, s.Tx, commandType: CommandType.StoredProcedure))
        {
            await multi.ReadAsync();
            var people = (await multi.ReadAsync<(int EmployeeId, string FullName)>()).Select(r => r.EmployeeId).Distinct().ToList();
            Assert.DoesNotContain(s.Owner, people);
        }
    }

    /* ---- review fixes: nothing of the person is left, whoever writes ---- */

    [DbFact]
    public async Task Turning_it_on_also_removes_a_day_with_a_correction_request_pending_or_closed()
    {
        await using var s = await Seed.OpenAsync();
        await s.Db.ExecuteAsync(
            """
            DECLARE @U INT = (SELECT TOP 1 UserId FROM security.[USER] ORDER BY UserId);
            INSERT INTO attendance.ATTENDANCE_CORRECTION (AttendanceId, RequestedBy, Reason, ApprovalStatus)
            SELECT AttendanceId, @U, N'ZZ old', 'Rejected' FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @o AND WorkDate = '2099-08-01';
            INSERT INTO attendance.ATTENDANCE_CORRECTION (AttendanceId, RequestedBy, Reason, ApprovalStatus)
            SELECT AttendanceId, @U, N'ZZ waiting', 'Pending' FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @o AND WorkDate = '2099-08-02';
            """, new { o = s.Owner }, s.Tx);

        var on = await s.SetAsync(s.Owner, true);

        Assert.Equal(3, on.AttendanceDaysRemoved);
        Assert.Equal(3, on.RosterDaysRemoved);
        Assert.Equal(2, on.RequestsClosed);
        Assert.Equal(0, await s.Db.ExecuteScalarAsync<int>("SELECT COUNT(*) FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @e", new { e = s.Owner }, s.Tx));
        Assert.Equal(0, await s.Db.ExecuteScalarAsync<int>("SELECT COUNT(*) FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @e", new { e = s.Owner }, s.Tx));
        Assert.Equal(0, await s.Db.ExecuteScalarAsync<int>(
            "SELECT COUNT(*) FROM attendance.ATTENDANCE_CORRECTION WHERE Reason IN (N'ZZ old', N'ZZ waiting')", transaction: s.Tx));
        var change = Assert.Single(await s.Db.QueryAsync<EmployeeExemptChange>("hr.usp_Employee_GetExemptHistory",
            new { EmployeeId = s.Owner }, s.Tx, commandType: CommandType.StoredProcedure));
        Assert.Equal(2, change.RequestsClosed);
    }

    [DbFact]
    public async Task A_stray_roster_row_can_still_be_removed_and_a_writer_that_skips_the_guard_is_refused_by_name()
    {
        await using var s = await Seed.OpenAsync();
        // a row written just before the setting (a writer racing the clean-up), then the setting itself
        var stray = await s.Db.ExecuteScalarAsync<int>(
            """
            INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@o, @sh, '2099-11-02', 0);
            DECLARE @id INT = SCOPE_IDENTITY();
            UPDATE hr.EMPLOYEE SET IsExempt = 1 WHERE EmployeeId = @o;
            SELECT @id;
            """, new { o = s.Owner, sh = s.Shift }, s.Tx);

        // the Roster page's delete goes through the guard, which no longer refuses the person by name
        await s.Db.ExecuteAsync("attendance.usp_ShiftAssignment_Delete", new { ShiftAssignmentId = stray, CallerUserId = (int?)null },
            s.Tx, commandType: CommandType.StoredProcedure);
        Assert.Equal(0, await s.Db.ExecuteScalarAsync<int>("SELECT COUNT(*) FROM attendance.SHIFT_ASSIGNMENT WHERE ShiftAssignmentId = @id", new { id = stray }, s.Tx));

        // a direct INSERT (a rebuild, a swap, an import) is refused by the table's trigger, as a sentence the API shows
        var refused = await Assert.ThrowsAsync<SqlException>(() => s.Db.ExecuteAsync(
            "INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@o, @sh, '2099-11-04', 0)",
            new { o = s.Owner, sh = s.Shift }, s.Tx));
        Assert.Equal(50000, refused.Errors[0].Number);
        Assert.Equal($"ZZ Exempt Owner {NoRoster}", refused.Errors[0].Message);
        Assert.Equal(400, WorkflowSqlErrors.Translate(refused.Errors.Cast<SqlError>().Select(e => (e.Number, e.Message)))!.StatusCode);
    }

    /// <summary>A supplemental run for 2098-07 with an unpaid adjustment for the (exempt) owner and one for the worker.</summary>
    private static async Task<(int Run, int Hr)> SupplementalAsync(Seed s)
    {
        await s.SetAsync(s.Owner, true);
        var hr = await s.Db.ExecuteScalarAsync<int>(
            """
            SELECT TOP 1 UserId FROM security.[USER] u
            WHERE payroll.fn_UserHasRole(u.UserId, N'HR') = 1 OR payroll.fn_UserHasRole(u.UserId, N'Admin') = 1 ORDER BY UserId
            """, transaction: s.Tx);
        await s.Db.ExecuteAsync(
            """
            DECLARE @Basic INT = (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC');
            INSERT INTO payroll.PAYROLL_ADJUSTMENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, TargetPeriod, Reason, CreatedByUserId)
            VALUES (@o, @Basic, 100, 'USD', '2098-07', N'ZZ bonus', @hr), (@w, @Basic, 50, 'USD', '2098-07', N'ZZ bonus', @hr);
            """, new { o = s.Owner, w = s.Worker, hr }, s.Tx);
        var run = await s.Db.QuerySingleAsync<int>("payroll.usp_PayrollRun_Create",
            new { PeriodYearMonth = "2098-07", CreatedByUserId = hr, Notes = "ZZ sup", RunType = "Supplemental", AsOfDate = new DateTime(2099, 9, 2) },
            s.Tx, commandType: CommandType.StoredProcedure);
        return (run, hr);
    }

    [DbFact]
    public async Task A_supplemental_run_generated_through_the_API_pays_the_worker_and_not_the_exempt_person()
    {
        await using var s = await Seed.OpenAsync();
        var (run, hr) = await SupplementalAsync(s);

        var result = await PayrollRepository.GenerateSupplementalAsync(s.Db, s.Tx, run, hr);

        Assert.NotNull(result);
        Assert.Equal(run, result.PayrollRunId);
        var slips = (await s.Db.QueryAsync<int>("SELECT EmployeeId FROM payroll.PAYSLIP WHERE PayrollRunId = @run", new { run }, s.Tx)).ToList();
        Assert.Contains(s.Worker, slips);
        Assert.DoesNotContain(s.Owner, slips);
        Assert.Equal(slips.Count, result.PayslipCount);
        // his adjustment is not paid: it stays for later
        Assert.Equal(1, await s.Db.ExecuteScalarAsync<int>(
            "SELECT COUNT(*) FROM payroll.PAYROLL_ADJUSTMENT WHERE EmployeeId = @o AND TargetPeriod = '2098-07' AND AppliedToPayslipId IS NULL",
            new { o = s.Owner }, s.Tx));
    }

    /// <summary>
    /// Script 134: production's "Add for all employees" (payroll.usp_Adjustment_CreateBulk) replaced, inside the test's
    /// transaction (rolled back), by one that gives the seed's owner and worker a row each and answers 2.
    /// </summary>
    private static async Task StubCreateBulkAsync(Seed s)
    {
        if (await s.Db.ExecuteScalarAsync<int?>("SELECT OBJECT_ID('payroll.usp_Adjustment_CreateBulk')", transaction: s.Tx) is not null)
            await s.Db.ExecuteAsync("EXEC sp_rename N'payroll.usp_Adjustment_CreateBulk', N'usp_Adjustment_CreateBulk_ZZ';", transaction: s.Tx);
        await s.Db.ExecuteAsync(
            $"""
            CREATE PROCEDURE payroll.usp_Adjustment_CreateBulk @ComponentTypeId INT, @Amount DECIMAL(18,2), @CurrencyCode CHAR(3),
                @TargetPeriod CHAR(7), @Reason NVARCHAR(300), @CreatedByUserId INT, @BranchId INT = NULL
            AS BEGIN
                SET NOCOUNT ON;
                INSERT INTO payroll.PAYROLL_ADJUSTMENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, TargetPeriod, Reason, CreatedByUserId)
                SELECT e.EmployeeId, @ComponentTypeId, @Amount, @CurrencyCode, @TargetPeriod, @Reason, @CreatedByUserId
                FROM hr.EMPLOYEE e WHERE e.EmployeeId IN ({s.Owner}, {s.Worker});
                SELECT @@ROWCOUNT AS EmployeesGiven;
            END
            """, transaction: s.Tx);
    }

    [DbFact]
    public async Task Add_for_all_employees_takes_the_exempt_owners_new_row_out_and_counts_only_the_others()
    {
        await using var s = await Seed.OpenAsync();
        await s.SetAsync(s.Owner, true);
        var (hr, basic) = await s.Db.QuerySingleAsync<(int, int)>(
            """
            SELECT (SELECT TOP 1 UserId FROM security.[USER] u
                    WHERE payroll.fn_UserHasRole(u.UserId, N'HR') = 1 OR payroll.fn_UserHasRole(u.UserId, N'Admin') = 1 ORDER BY UserId),
                   (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC');
            """, transaction: s.Tx);
        // a row of his made before the call, with the same values, is not the call's: it stays
        await s.Db.ExecuteAsync(
            """
            INSERT INTO payroll.PAYROLL_ADJUSTMENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, TargetPeriod, Reason, CreatedByUserId)
            VALUES (@o, @basic, 25, 'USD', '2098-06', N'ZZ everybody', @hr);
            """, new { o = s.Owner, basic, hr }, s.Tx);
        await StubCreateBulkAsync(s);
        var request = new PayrollAdjustmentBulkRequest
        {
            ComponentTypeId = basic, Amount = 25, CurrencyCode = "USD", TargetPeriod = "2098-06", Reason = "ZZ everybody",
        };

        var result = await PayrollRepository.CreateAdjustmentsBulkAsync(s.Db, s.Tx, request, hr);

        Assert.NotNull(result);
        Assert.Equal(1, result.EmployeesGiven);
        var rows = (await s.Db.QueryAsync<int>(
            "SELECT EmployeeId FROM payroll.PAYROLL_ADJUSTMENT WHERE TargetPeriod = '2098-06' AND Reason = N'ZZ everybody' ORDER BY PayrollAdjustmentId",
            transaction: s.Tx)).ToList();
        Assert.Equal([s.Owner, s.Worker], rows);
    }

    [DbFact]
    public async Task Add_for_all_employees_keeps_everybody_while_nobody_is_exempt()
    {
        await using var s = await Seed.OpenAsync();
        var (hr, basic) = await s.Db.QuerySingleAsync<(int, int)>(
            """
            SELECT (SELECT TOP 1 UserId FROM security.[USER] ORDER BY UserId),
                   (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC');
            """, transaction: s.Tx);
        await StubCreateBulkAsync(s);
        var request = new PayrollAdjustmentBulkRequest
        {
            ComponentTypeId = basic, Amount = 10, CurrencyCode = "USD", TargetPeriod = "2098-06", Reason = "ZZ everybody",
        };

        var result = await PayrollRepository.CreateAdjustmentsBulkAsync(s.Db, s.Tx, request, hr);

        Assert.Equal(2, result?.EmployeesGiven);
        Assert.Equal(2, await s.Db.ExecuteScalarAsync<int>(
            "SELECT COUNT(*) FROM payroll.PAYROLL_ADJUSTMENT WHERE TargetPeriod = '2098-06' AND Reason = N'ZZ everybody'", transaction: s.Tx));
    }

    [DbFact]
    public async Task The_owner_is_never_offered_as_a_swap_partner_but_keeps_his_own_row()
    {
        await using var s = await Seed.OpenAsync();
        var before = await EmployeeRepository.ReadSwapCounterpartsAsync(s.Db, s.Tx, s.Worker, null);
        Assert.Contains(before, r => r.EmployeeId == s.Owner);

        await s.SetAsync(s.Owner, true);

        var after = await EmployeeRepository.ReadSwapCounterpartsAsync(s.Db, s.Tx, s.Worker, null);
        Assert.Contains(after, r => r.EmployeeId == s.Worker && r.IsRequester);
        Assert.DoesNotContain(after, r => r.EmployeeId == s.Owner);
        var own = await EmployeeRepository.ReadSwapCounterpartsAsync(s.Db, s.Tx, s.Owner, null);
        Assert.Contains(own, r => r.EmployeeId == s.Owner && r.IsRequester);
    }

    /// <summary>
    /// Production's supplemental generator replaced, inside the test's transaction (rolled back), by one that answers
    /// 41 payslips and 7 warnings, and that pays the exempt owner too when <paramref name="paysOwner"/> is set.
    /// </summary>
    private static async Task StubGeneratorAsync(Seed s, bool paysOwner)
    {
        await s.Db.ExecuteAsync("EXEC sp_rename N'payroll.usp_PayrollRun_GenerateSupplemental', N'usp_PayrollRun_GenerateSupplemental_ZZ';",
            transaction: s.Tx);
        var pay = paysOwner
            ? $"INSERT INTO payroll.PAYSLIP (PayrollRunId, EmployeeId, EmployeeName) VALUES (@PayrollRunId, {s.Owner}, N'ZZ Exempt Owner');"
            : "";
        await s.Db.ExecuteAsync(
            $"""
            CREATE PROCEDURE payroll.usp_PayrollRun_GenerateSupplemental @PayrollRunId INT, @ActedByUserId INT
            AS BEGIN
                SET NOCOUNT ON;
                {pay}
                SELECT @PayrollRunId AS PayrollRunId, 41 AS PayslipCount, 7 AS PayslipsWithWarnings;
            END
            """, transaction: s.Tx);
    }

    [DbFact]
    public async Task The_generators_own_answer_stands_when_nobody_exempt_was_taken_out()
    {
        await using var s = await Seed.OpenAsync();
        var (run, hr) = await SupplementalAsync(s);
        await StubGeneratorAsync(s, paysOwner: false);

        var result = await PayrollRepository.GenerateSupplementalAsync(s.Db, s.Tx, run, hr);

        Assert.NotNull(result);
        Assert.Equal((run, 41, 7), (result.PayrollRunId, result.PayslipCount, result.PayslipsWithWarnings));
    }

    [DbFact]
    public async Task The_clean_ups_answer_replaces_the_generators_when_it_took_a_payslip_out()
    {
        await using var s = await Seed.OpenAsync();
        var (run, hr) = await SupplementalAsync(s);
        await StubGeneratorAsync(s, paysOwner: true);

        var result = await PayrollRepository.GenerateSupplementalAsync(s.Db, s.Tx, run, hr);

        Assert.NotNull(result);
        Assert.Equal((run, 0, 0), (result.PayrollRunId, result.PayslipCount, result.PayslipsWithWarnings));
        Assert.Equal(0, await s.Db.ExecuteScalarAsync<int>("SELECT COUNT(*) FROM payroll.PAYSLIP WHERE PayrollRunId = @run", new { run }, s.Tx));
    }

    [DbFact]
    public async Task A_run_that_still_pays_somebody_exempt_is_never_approved()
    {
        await using var s = await Seed.OpenAsync();
        var (run, _) = await SupplementalAsync(s);
        var owner = await s.Db.ExecuteScalarAsync<int>(
            """
            INSERT INTO payroll.PAYSLIP (PayrollRunId, EmployeeId, EmployeeName) VALUES (@run, @o, N'ZZ Exempt Owner');
            UPDATE payroll.PAYROLL_RUN SET [Status] = 'Review', GeneratedAt = SYSUTCDATETIME() WHERE PayrollRunId = @run;
            SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'Owner') = 1 ORDER BY UserId;
            """, new { run, o = s.Owner }, s.Tx);

        var refused = await Assert.ThrowsAsync<SqlException>(() => s.Db.ExecuteAsync("payroll.usp_PayrollRun_Approve",
            new { PayrollRunId = run, ActedByUserId = owner }, s.Tx, commandType: CommandType.StoredProcedure));
        Assert.Equal("This run pays somebody set to \"No salary, attendance or roster\" (ZZ Exempt Owner). Regenerate the run, then approve it.",
            refused.Errors[0].Message);
        Assert.Equal(400, WorkflowSqlErrors.MapMessage(refused.Errors[0].Message).StatusCode);
    }

    [DbFact]
    public async Task The_leave_overlay_and_the_raw_punch_list_leave_the_person_out()
    {
        await using var s = await Seed.OpenAsync();
        await s.Db.ExecuteAsync(
            """
            DECLARE @U INT = (SELECT TOP 1 UserId FROM security.[USER] ORDER BY UserId);
            DECLARE @LT INT = (SELECT RequestTypeId FROM workflow.REQUEST_TYPE WHERE Code = 'LEAVE_REQUEST');
            DECLARE @LDef INT = (SELECT TOP 1 WorkflowDefinitionId FROM workflow.WORKFLOW_DEFINITION WHERE RequestTypeId = @LT
                                 ORDER BY CASE WHEN [Status] = 'Active' THEN 0 ELSE 1 END, WorkflowDefinitionId DESC);
            DECLARE @Annual INT = (SELECT TOP 1 LeaveTypeId FROM hr.LEAVE_TYPE ORDER BY CASE WHEN Name = N'Annual' THEN 0 ELSE 1 END, LeaveTypeId);
            DECLARE @rid INT, @e INT, @i INT = 0;
            WHILE @i < 2
            BEGIN
                SET @e = CASE WHEN @i = 0 THEN @o ELSE @w END;
                INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title, ClosedAt)
                VALUES (@LT, @LDef, @e, @U, 'Approved', N'ZZ leave', SYSUTCDATETIME());
                SET @rid = SCOPE_IDENTITY();
                INSERT INTO workflow.LEAVE_REQUEST (RequestInstanceId, EmployeeId, LeaveTypeId, FromDate, ToDate, DaysRequested, IsDiscretionary)
                VALUES (@rid, @e, @Annual, '2099-08-10', '2099-08-10', 1, 0);
                SET @i += 1;
            END
            INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom)
            SELECT e.EmployeeId, e.BranchId, e.HireDate FROM hr.EMPLOYEE e WHERE e.EmployeeId IN (@o, @w)
              AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE_BRANCH_HISTORY h WHERE h.EmployeeId = e.EmployeeId);
            INSERT INTO attendance.DEVICE (SerialNumber, BranchId, [Name]) VALUES (CONCAT('ZZ-EX-', @b), @b, N'ZZ exempt device');
            DECLARE @Dev INT = SCOPE_IDENTITY();
            INSERT INTO attendance.EMPLOYEE_DEVICE (EmployeeId, DeviceId, EnrollPin) VALUES (@o, @Dev, 'ZZEX1');
            INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
            VALUES (@Dev, 'ZZEX1', @o, '2099-08-11T08:00:00', 0, 'Device', CONVERT(VARCHAR(64), NEWID()), 1),
                   (@Dev, 'ZZEX2', @w, '2099-08-11T08:05:00', 0, 'Device', CONVERT(VARCHAR(64), NEWID()), 1),
                   (@Dev, 'ZZEX9', NULL, '2099-08-11T08:10:00', 0, 'Device', CONVERT(VARCHAR(64), NEWID()), 0),
                   (@Dev, 'ZZEX1', NULL, '2099-08-12T08:15:00', 0, 'Device', CONVERT(VARCHAR(64), NEWID()), 0);
            """, new { o = s.Owner, w = s.Worker, b = s.Branch }, s.Tx);

        // before the setting both are listed (the procedures themselves are not filtered)
        var leaveBefore = (await RosterRepository.ReadLeaveDaysAsync(s.Db, s.Tx, new DateTime(2099, 8, 10), new DateTime(2099, 8, 10), s.Branch, null)).ToList();
        Assert.Contains(leaveBefore, l => l.EmployeeId == s.Owner);
        Assert.Contains(await IngestionRepository.ReadPunchesAsync(s.Db, s.Tx, new DateTime(2099, 8, 12), new DateTime(2099, 8, 12), null, true),
            p => p.EmployeeId is null && p.EnrollPin == "ZZEX1");

        await s.SetAsync(s.Owner, true);

        var leave = (await RosterRepository.ReadLeaveDaysAsync(s.Db, s.Tx, new DateTime(2099, 8, 10), new DateTime(2099, 8, 10), s.Branch, null)).ToList();
        Assert.Contains(leave, l => l.EmployeeId == s.Worker);
        Assert.DoesNotContain(leave, l => l.EmployeeId == s.Owner);

        var punches = (await IngestionRepository.ReadPunchesAsync(s.Db, s.Tx, new DateTime(2099, 8, 11), new DateTime(2099, 8, 12), null, false)).ToList();
        Assert.Contains(punches, p => p.EmployeeId == s.Worker);
        Assert.Contains(punches, p => p.EmployeeId is null && p.EnrollPin == "ZZEX9");       // a PIN nobody is enrolled on stays listed
        Assert.DoesNotContain(punches, p => p.EmployeeId == s.Owner);
        Assert.DoesNotContain(punches, p => p.EnrollPin == "ZZEX1");                          // nor one on his PIN that reached nobody
        Assert.DoesNotContain(await IngestionRepository.ReadPunchesAsync(s.Db, s.Tx, new DateTime(2099, 8, 12), new DateTime(2099, 8, 12), null, true),
            p => p.EnrollPin == "ZZEX1");
        // the punch is still stored, for audit
        Assert.Equal(1, await s.Db.ExecuteScalarAsync<int>("SELECT COUNT(*) FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @o", new { o = s.Owner }, s.Tx));
    }
}
