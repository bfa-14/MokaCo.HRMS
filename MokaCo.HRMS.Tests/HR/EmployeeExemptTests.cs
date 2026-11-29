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
using MokaCo.HRMS.Model.HR;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Repository.HR;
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

    [DbFact]
    public async Task The_procedures_give_exactly_the_columns_the_models_read()
    {
        Assert.Equal(PropertiesOf<EmployeeExemptResult>(), await ColumnsOf("hr.usp_Employee_SetExempt"));
        Assert.Equal(PropertiesOf<EmployeeExemptChange>(), await ColumnsOf("hr.usp_Employee_GetExemptHistory"));
        Assert.Contains("IsExempt", await ColumnsOf("hr.usp_Employee_GetAll"));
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
}
