using System.Reflection;
using Moq;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Api.Controllers;
using MokaCo.HRMS.Model.Attendance;
using MokaCo.HRMS.Model.Report;
using MokaCo.HRMS.Repository.Report;
using MokaCo.HRMS.Services.Attendance;
using MokaCo.HRMS.Services.Report;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Tests.Report;

/// <summary>
/// Worked time (Reports > Worked time): worked time from the attendance days, expected time from the standard month
/// (26 x 8 h spread over the calendar days), holidays and leave expect nothing, today is not counted, days not on the
/// roster are apart, and the caller's scope applies to everything.
/// </summary>
public class WorkedTimeReportTests
{
    private static readonly DateTime Nov1 = new(2026, 11, 1);
    private static readonly WorkedTimeStandard Std = new() { StandardDayMinutes = 480, StandardDaysPerMonth = 26 };

    private static List<WorkedTimeEmployeeDay> Employed(int employeeId, string name, DateTime from, DateTime to, string? holidayOn = null,
        int branchId = 7, string branchName = "Hamra", bool rosterShift = false)
    {
        var days = new List<WorkedTimeEmployeeDay>();
        for (var d = from; d <= to; d = d.AddDays(1))
            days.Add(new WorkedTimeEmployeeDay
            {
                EmployeeId = employeeId, FullName = name, DepartmentName = "Bar", WorkDate = d, BranchId = branchId, BranchName = branchName,
                HolidayName = holidayOn == d.ToString("yyyy-MM-dd") ? "Independence Day" : null, HasRosterShift = rosterShift,
            });
        return days;
    }

    private static AttendanceRecord Day(int employeeId, string name, DateTime day, int worked, string status = "Present", bool anomaly = false, int overtime = 0) => new()
    {
        EmployeeId = employeeId, FullName = name, WorkDate = day, Status = status, WorkedMinutes = worked, OvertimeMinutes = overtime,
        FirstInUtc = status is "Absent" or "Leave" ? null : day.AddHours(8), LastOutUtc = status is "Absent" or "Leave" ? null : day.AddHours(16),
        HasAnomaly = anomaly, BranchId = 7, BranchName = "Hamra",
    };

    private static WorkedTimeInput Input(DateTime from, DateTime to, DateTime today) => new()
    {
        From = from, To = to, Today = today, Standard = Std, GeneratedUtc = DateTime.UtcNow,
    };

    [Fact]
    public void Without_a_roster_the_attendance_days_are_the_worked_time_and_the_standard_month_the_target()
    {
        var input = Input(Nov1, Nov1.AddDays(13), Nov1.AddDays(14));
        input.EmployeeDays = Employed(1, "Lina Saab", Nov1, Nov1.AddDays(13));
        input.Records =
        [
            Day(1, "Lina Saab", Nov1, 480, overtime: 0),
            Day(1, "Lina Saab", Nov1.AddDays(1), 450, anomaly: true),
            Day(1, "Lina Saab", Nov1.AddDays(2), 240, status: "RestDay", overtime: 240),
            Day(1, "Lina Saab", Nov1.AddDays(3), 0, status: "Absent"),
        ];

        var report = WorkedTimeReportService.Build(input);

        var row = Assert.Single(report.Rows);
        Assert.Equal(3, row.DaysWorked);              // the absence is not a day worked
        Assert.Equal(1170, row.WorkedMinutes);
        Assert.Equal(390, row.AverageMinutes);
        Assert.Equal(240, row.OvertimeMinutes);
        Assert.Equal(1, row.MissingPunchDays);
        Assert.Equal(14 * 416, row.ExpectedMinutes);  // 26 x 480 / 30 = 416 a calendar day of November
        Assert.Equal(20.1m, row.ProgressPercent);
        Assert.Equal(new DateTime(2026, 11, 14), report.Header.CountedTo);
        Assert.Equal(4, report.Days.Count);
    }

    /* ---- script 117: the length of a day is the person's shift's, not one figure for everybody ---- */

    [Fact]
    public void The_target_follows_each_persons_own_shift_length()
    {
        // Lina works a 7-hour shift, Rami an 8 h 30 one, Maya has no measured day yet: the default day (480).
        var input = Input(Nov1, Nov1.AddDays(13), Nov1.AddDays(14));
        input.EmployeeDays =
        [
            .. Employed(1, "Lina Saab", Nov1, Nov1.AddDays(13)),
            .. Employed(2, "Rami Khoury", Nov1, Nov1.AddDays(13)),
            .. Employed(3, "Maya Haddad", Nov1, Nov1.AddDays(13)),
        ];
        AttendanceRecord On(int id, string name, int dayOffset, int worked, int standard)
        {
            var r = Day(id, name, Nov1.AddDays(dayOffset), worked);
            r.StandardMinutes = standard;
            return r;
        }
        input.Records =
        [
            On(1, "Lina Saab", 0, 420, 420), On(1, "Lina Saab", 1, 420, 420), On(1, "Lina Saab", 2, 400, 510),   // one day on the long shift: the usual one wins
            On(2, "Rami Khoury", 0, 510, 510), On(2, "Rami Khoury", 1, 500, 510),
        ];

        var report = WorkedTimeReportService.Build(input);

        var lina = report.Rows.Single(r => r.EmployeeId == 1);
        var rami = report.Rows.Single(r => r.EmployeeId == 2);
        var maya = report.Rows.Single(r => r.EmployeeId == 3);
        Assert.Equal((420, 510, 480), (lina.StandardDayMinutes, rami.StandardDayMinutes, maya.StandardDayMinutes));
        Assert.Equal(14 * 364, lina.ExpectedMinutes);    // 26 x 420 / 30 = 364 a calendar day of November
        Assert.Equal(14 * 442, rami.ExpectedMinutes);    // 26 x 510 / 30 = 442
        Assert.Equal(14 * 416, maya.ExpectedMinutes);    // 26 x 480 / 30 = 416
    }

    [Fact]
    public void A_day_not_on_the_roster_is_extra_beyond_the_shift_its_punch_fits()
    {
        var input = Input(Nov1, Nov1.AddDays(6), Nov1.AddDays(7));
        input.EmployeeDays = Employed(1, "Lina Saab", Nov1, Nov1.AddDays(6));
        input.PunchDays =
        [
            new WorkedTimePunchDay { EmployeeId = 1, WorkDate = Nov1, BranchId = 7, FirstIn = Nov1.AddHours(14), LastOut = Nov1.AddHours(22), PunchCount = 2, WorkedMinutes = 480, StandardMinutes = 420 },
            // A database without script 117 sends no length: the person's own day, here the one above.
            new WorkedTimePunchDay { EmployeeId = 1, WorkDate = Nov1.AddDays(1), BranchId = 7, FirstIn = Nov1.AddDays(1).AddHours(14), LastOut = Nov1.AddDays(1).AddHours(21.5), PunchCount = 2, WorkedMinutes = 450 },
        ];

        var report = WorkedTimeReportService.Build(input);

        var row = Assert.Single(report.Rows);
        Assert.Equal(2, row.DaysWorked);
        Assert.Equal(60 + 30, row.OvertimeMinutes);      // 480 - 420, then 450 - 420
        Assert.Equal(420, row.StandardDayMinutes);
    }

    [Fact]
    public void Holidays_and_leave_expect_nothing_and_half_a_day_of_leave_half()
    {
        var input = Input(Nov1, Nov1.AddDays(9), Nov1.AddDays(20));
        input.EmployeeDays = Employed(1, "Lina Saab", Nov1, Nov1.AddDays(9), holidayOn: "2026-11-03");
        input.Leave =
        [
            new RosterLeaveDay { EmployeeId = 1, Date = Nov1.AddDays(4), DaysOnLeave = 1m },
            new RosterLeaveDay { EmployeeId = 1, Date = Nov1.AddDays(5), DaysOnLeave = 0.5m },
            new RosterLeaveDay { EmployeeId = 1, Date = Nov1.AddDays(2), DaysOnLeave = 1m }, // on the holiday: the holiday wins
        ];

        var row = Assert.Single(WorkedTimeReportService.Build(input).Rows);

        Assert.Equal(1, row.HolidayDays);
        Assert.Equal(1.5m, row.LeaveDays);
        Assert.Equal((int)Math.Round(7.5m * 416), row.ExpectedMinutes); // 10 days - holiday - 1.5 days of leave
        Assert.Equal(0m, row.ProgressPercent);
    }

    [Fact]
    public void Today_is_not_counted_and_a_period_not_yet_begun_counts_nothing()
    {
        var today = Nov1.AddDays(5);
        var input = Input(Nov1, Nov1.AddDays(29), today);
        input.EmployeeDays = Employed(1, "Lina Saab", Nov1, Nov1.AddDays(29));
        input.Records = [Day(1, "Lina Saab", Nov1, 480), Day(1, "Lina Saab", today, 300)];

        var report = WorkedTimeReportService.Build(input);
        Assert.Equal(today.AddDays(-1), report.Header.CountedTo);
        Assert.Equal(480, report.Rows[0].WorkedMinutes);
        Assert.Equal(5 * 416, report.Rows[0].ExpectedMinutes);

        var future = Input(today, today.AddDays(6), today);
        future.EmployeeDays = Employed(1, "Lina Saab", today, today.AddDays(6));
        var none = WorkedTimeReportService.Build(future);
        Assert.Null(none.Header.CountedTo);
        Assert.Null(none.Rows[0].ProgressPercent);
        Assert.Null(none.Totals.ProgressPercent);
    }

    [Fact]
    public void Days_not_on_the_roster_count_like_any_day_worked_measured_from_their_punches()
    {
        // Day 1 is on the attendance days; day 2 is punched but missing from the approved roster (script 114 measured it:
        // 540 minutes, so 60 beyond the standard day); day 3 has a missing punch.
        var input = Input(Nov1, Nov1.AddDays(6), Nov1.AddDays(10));
        input.EmployeeDays = Employed(1, "Lina Saab", Nov1, Nov1.AddDays(6));
        input.Records = [Day(1, "Lina Saab", Nov1, 480)];
        input.PunchDays =
        [
            new WorkedTimePunchDay { EmployeeId = 1, WorkDate = Nov1.AddDays(1), BranchId = 7, FirstIn = Nov1.AddDays(1).AddHours(8), LastOut = Nov1.AddDays(1).AddHours(17), PunchCount = 2, WorkedMinutes = 540 },
            new WorkedTimePunchDay { EmployeeId = 1, WorkDate = Nov1.AddDays(2), BranchId = 7, FirstIn = Nov1.AddDays(2).AddHours(9), PunchCount = 1, WorkedMinutes = 0, MissingPunch = true },
        ];

        var report = WorkedTimeReportService.Build(input);
        var row = Assert.Single(report.Rows);
        Assert.Equal(3, row.DaysWorked);
        Assert.Equal(1020, row.WorkedMinutes);
        Assert.Equal(60, row.OvertimeMinutes);
        Assert.Equal(1, row.MissingPunchDays);
        Assert.Equal(2, row.NotOnRosterDays);
        Assert.Equal(540, row.NotOnRosterMinutes);
        Assert.Equal(1020, report.Totals.WorkedMinutes);
        Assert.Contains(report.Days, d => d.Kind == "NotOnRoster" && d.WorkedMinutes == 540 && d.OvertimeMinutes == 60);
    }

    [Fact]
    public void A_not_on_roster_day_that_already_has_an_attendance_day_is_not_counted_twice()
    {
        var input = Input(Nov1, Nov1, Nov1.AddDays(5));
        input.EmployeeDays = Employed(1, "Lina Saab", Nov1, Nov1);
        input.Records = [Day(1, "Lina Saab", Nov1, 480)];
        input.PunchDays = [new WorkedTimePunchDay { EmployeeId = 1, WorkDate = Nov1, BranchId = 7, WorkedMinutes = 480, PunchCount = 2 }];

        var row = WorkedTimeReportService.Build(input).Rows[0];
        Assert.Equal(1, row.DaysWorked);
        Assert.Equal(480, row.WorkedMinutes);
    }

    [Fact]
    public void The_scope_applies_to_rows_days_and_totals()
    {
        var input = Input(Nov1, Nov1.AddDays(6), Nov1.AddDays(10));
        input.EmployeeDays = [.. Employed(1, "Lina Saab", Nov1, Nov1.AddDays(6)), .. Employed(2, "Rami Khoury", Nov1, Nov1.AddDays(6))];
        input.Records = [Day(1, "Lina Saab", Nov1, 480), Day(2, "Rami Khoury", Nov1, 300)];
        input.Sees = (id, _) => id == 2;

        var report = WorkedTimeReportService.Build(input);
        Assert.Equal([2], report.Rows.Select(r => r.EmployeeId));
        Assert.All(report.Days, d => Assert.Equal(2, d.EmployeeId));
        Assert.Equal(300, report.Totals.WorkedMinutes);
    }

    [Fact]
    public void Worked_time_means_first_in_to_last_out_with_or_without_an_approved_roster_shift()
    {
        // 08:00-18:00 both days. Without a shift the day's worked time is the whole span (overtime inside it); with an
        // approved 08:00-16:00 shift it is the shift window and the two hours after it are overtime. Same work, same total.
        var input = Input(Nov1, Nov1.AddDays(1), Nov1.AddDays(5));
        input.EmployeeDays = [.. Employed(1, "Lina Saab", Nov1, Nov1), .. Employed(1, "Lina Saab", Nov1.AddDays(1), Nov1.AddDays(1), rosterShift: true)];
        input.Records = [Day(1, "Lina Saab", Nov1, 600, overtime: 120), Day(1, "Lina Saab", Nov1.AddDays(1), 480, overtime: 120)];

        var report = WorkedTimeReportService.Build(input);
        Assert.Equal(1200, report.Rows[0].WorkedMinutes);
        Assert.Equal(240, report.Rows[0].OvertimeMinutes);
        Assert.Equal([600, 600], report.Days.Select(d => d.WorkedMinutes));
    }

    [Fact]
    public void A_day_with_only_its_time_out_is_a_day_worked_at_no_time_and_a_missing_punch()
    {
        // Script 131: the evening's out at 00:40 the next morning placed on the 1st, its in forgotten. The record says
        // Present, out 00:40, 450 worked by the shift's start (held for the missing punch); the report counts the day, no
        // time until the time in is entered, and points to the missing punch.
        var input = Input(Nov1, Nov1.AddDays(1), Nov1.AddDays(5));
        input.EmployeeDays = Employed(1, "Test Person", Nov1, Nov1.AddDays(1), rosterShift: true);
        var outOnly = Day(1, "Test Person", Nov1, 450, anomaly: true);
        outOnly.FirstInUtc = null;
        outOnly.LastOutUtc = Nov1.AddDays(1).AddMinutes(40);
        input.Records = [outOnly, Day(1, "Test Person", Nov1.AddDays(1), 480)];

        var report = WorkedTimeReportService.Build(input);
        var row = report.Rows[0];
        Assert.Equal(2, row.DaysWorked);
        Assert.Equal(1, row.MissingPunchDays);
        Assert.Equal(480, row.WorkedMinutes);
        var day = report.Days.Single(d => d.WorkDate == Nov1);
        Assert.True(day.MissingPunch);
        Assert.Equal(0, day.WorkedMinutes);
        Assert.Equal(0, day.OvertimeMinutes);
    }

    [Fact]
    public void A_day_HR_credited_counts_even_without_a_punch()
    {
        var input = Input(Nov1, Nov1, Nov1.AddDays(5));
        input.EmployeeDays = Employed(1, "Lina Saab", Nov1, Nov1);
        var adjusted = Day(1, "Lina Saab", Nov1, 480, status: "Absent");
        adjusted.IsManual = true;
        input.Records = [adjusted];

        var row = WorkedTimeReportService.Build(input).Rows[0];
        Assert.Equal(1, row.DaysWorked);
        Assert.Equal(480, row.WorkedMinutes);
    }

    [Fact]
    public void The_scope_is_per_day_so_a_transferred_employees_days_elsewhere_stay_out()
    {
        // Lina is in Hamra (7) the 1st-3rd and in Verdun (8) the 4th-6th. The Hamra manager sees only her Hamra days.
        var input = Input(Nov1, Nov1.AddDays(5), Nov1.AddDays(10));
        input.EmployeeDays = [.. Employed(1, "Lina Saab", Nov1, Nov1.AddDays(2)), .. Employed(1, "Lina Saab", Nov1.AddDays(3), Nov1.AddDays(5), branchId: 8, branchName: "Verdun")];
        var verdunDay = Day(1, "Lina Saab", Nov1.AddDays(4), 480);
        verdunDay.BranchId = 8;
        verdunDay.BranchName = "Verdun";
        input.Records = [Day(1, "Lina Saab", Nov1, 480), verdunDay];
        input.Sees = (_, branch) => branch == 7;

        var report = WorkedTimeReportService.Build(input);
        Assert.Equal(480, report.Rows[0].WorkedMinutes);
        Assert.Equal(3 * 416, report.Rows[0].ExpectedMinutes);
        Assert.DoesNotContain(report.Days, d => d.BranchName == "Verdun");
    }

    [Fact]
    public void A_record_off_the_calendar_is_not_counted()
    {
        // The calendar is the employment (and the chosen branch): a record outside it - a removed employee's, a day
        // filed to a branch the person was not in that day under a branch filter - adds neither worked nor expected time.
        var input = Input(Nov1, Nov1.AddDays(1), Nov1.AddDays(5));
        input.EmployeeDays = Employed(1, "Lina Saab", Nov1, Nov1.AddDays(1));
        input.Records = [Day(1, "Lina Saab", Nov1, 480), Day(9, "Removed Person", Nov1, 480)];

        var report = WorkedTimeReportService.Build(input);
        Assert.Equal([1], report.Rows.Select(r => r.EmployeeId));
        Assert.Equal(480, report.Totals.WorkedMinutes);
    }

    [Theory]
    [InlineData(-1)]
    [InlineData(93)] // 94 days
    public async Task A_bad_period_is_refused_before_anything_is_read(int lastDayOffset)
    {
        var reports = new Mock<IReportRepository>(MockBehavior.Strict);
        var service = new WorkedTimeReportService(reports.Object, Mock.Of<IAttendanceService>(), Mock.Of<IRosterService>());
        var ex = await Assert.ThrowsAsync<WorkflowException>(() => service.GetAsync(Nov1, Nov1.AddDays(lastDayOffset), null, null, (_, _) => true));
        Assert.Equal(400, ex.StatusCode);
    }

    [Fact]
    public void The_endpoint_needs_REPORT_VIEW()
    {
        var attr = typeof(ReportsController).GetMethod(nameof(ReportsController.WorkedTime))!.GetCustomAttribute<HasPermissionAttribute>();
        Assert.NotNull(attr);
        Assert.EndsWith("REPORT_VIEW", attr.Policy);
    }
}
