using System.Data;
using Dapper;
using Microsoft.Data.SqlClient;
using MokaCo.HRMS.Model.Attendance;
using MokaCo.HRMS.Repository.Attendance;

namespace MokaCo.HRMS.Tests.Attendance;

/// <summary>
/// Script 131 against the database the API uses (skipped without one): the drop-in procedures take the old ones'
/// parameters, and the repository reads the real result sets into the HTTP contract's shapes - the owner's case (an
/// approved Evening 15:00-23:00, the time in forgotten, the time out 00:40 stored as a check-in) placed by the automatic
/// rule, a dry run that writes nothing. Everything is seeded INSIDE A TRANSACTION THAT IS ROLLED BACK.
/// </summary>
[Collection(DatabaseCollection.Name)]
public class PunchPlacementDbTests
{
    private static readonly DateTime Day = new(2026, 8, 10);

    private static async Task AssertScriptAsync(SqlConnection db, SqlTransaction? tx)
        => Assert.True(await db.ExecuteScalarAsync<int>(
            "SELECT CASE WHEN OBJECT_ID('attendance.usp_PunchCheck_Decide') IS NULL THEN 0 ELSE 1 END", transaction: tx) == 1,
            "apply docs/131_punch_placement.sql");

    [DbFact]
    public async Task The_processor_and_the_re_derive_take_the_old_procedures_parameters()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await AssertScriptAsync(db, null);

        async Task<HashSet<string>> ParametersAsync(string procedure)
            => (await db.QueryAsync<string>("SELECT name FROM sys.parameters WHERE object_id = OBJECT_ID(@p)", new { p = procedure }))
               .ToHashSet(StringComparer.OrdinalIgnoreCase);

        var processor = await ParametersAsync("attendance.usp_Attendance_ProcessRawLogs");
        var wrapper = await ParametersAsync("attendance.usp_Attendance_ProcessPunches");
        Assert.Subset(wrapper, processor);
        Assert.Contains("@LateDaysOut", wrapper);
        Assert.Superset(new HashSet<string>(["@From", "@To", "@WorkDate"], StringComparer.OrdinalIgnoreCase),
            await ParametersAsync("attendance.usp_Attendance_ReprocessDays"));
        Assert.Superset(new HashSet<string>(["@From", "@To", "@EmployeeId"], StringComparer.OrdinalIgnoreCase),
            await ParametersAsync("report.usp_Report_WorkedTime_PunchDaysRead"));
    }

    [DbFact]
    public async Task The_owner_s_case_reads_into_the_contract_s_shapes_and_a_dry_run_writes_nothing()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        await AssertScriptAsync(db, tx);

        var seed = await db.QuerySingleAsync<(int EmployeeId, int UserId)>(
            """
            UPDATE core.SETTING SET SettingValue = N'2026-08-01' WHERE SettingKey = 'PunchAutoFrom';
            INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'ZZ 131 Test Branch', 1);
            DECLARE @B INT = SCOPE_IDENTITY();
            DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
            DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.POSITION ORDER BY PositionId);
            INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate, ApprovalTier, PreferredLanguage)
            VALUES (@B, @Dep, @Pos, N'ZZ 131 Owner Case', '2024-01-01', 5, 'en');
            DECLARE @E INT = SCOPE_IDENTITY();
            INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
            VALUES (N'ZZ 131 Evening 15-23', '15:00', '23:00', NULL, 0, 30, 1);
            DECLARE @S INT = SCOPE_IDENTITY();
            IF NOT EXISTS (SELECT 1 FROM attendance.SHIFT_HOURS WHERE ShiftId = @S)
                INSERT INTO attendance.SHIFT_HOURS (ShiftId, EffectiveFrom, StartTime, EndTime, CrossesMidnight, BreakMinutes, GraceMinutes, Note)
                VALUES (@S, '2000-01-01', '15:00', '23:00', 0, 30, NULL, N'ZZ 131 test');
            INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay)
            VALUES (@E, @S, '2026-08-09', 0), (@E, @S, '2026-08-10', 0), (@E, @S, '2026-08-11', 0), (@E, @S, '2026-08-12', 0);
            INSERT INTO attendance.ROSTER_MONTH (BranchId, MonthDate, [Status], ApprovedAt) VALUES (@B, '2026-08-01', 'Approved', SYSUTCDATETIME());
            INSERT INTO attendance.DEVICE (SerialNumber, BranchId, IsActive, [Name]) VALUES ('ZZ-131-DEV', @B, 1, N'ZZ 131 test');
            DECLARE @D INT = SCOPE_IDENTITY();
            INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash)
            SELECT @D, 'ZZ131', @E, p.T, p.K, 'Test', CONVERT(VARCHAR(64), NEWID())
            FROM (VALUES (CAST('2026-08-09 14:56' AS DATETIME2), CAST(0 AS SMALLINT)), (CAST('2026-08-09 23:04' AS DATETIME2), 1),
                         (CAST('2026-08-11 00:40' AS DATETIME2), 0), (CAST('2026-08-11 14:55' AS DATETIME2), 0),
                         (CAST('2026-08-11 23:05' AS DATETIME2), 1)) p(T, K);
            SELECT @E AS EmployeeId,
                   (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId) AS UserId;
            """, transaction: tx);
        await db.ExecuteAsync("attendance.usp_PunchPlacement_AutoRange",
            new { From = new DateTime(2026, 8, 9), To = new DateTime(2026, 8, 12), EmployeeId = seed.EmployeeId },
            tx, commandType: CommandType.StoredProcedure, commandTimeout: 120);

        var day = await PunchPlacementRepository.GetDayOnAsync(db, tx, seed.EmployeeId, Day, null);

        Assert.Equal([Day.AddDays(-1), Day, Day.AddDays(1)], day.Days.Select(d => d.WorkDate));
        var tenth = day.Days[1];
        Assert.Equal(("Present", (DateTime?)null, (DateTime?)new DateTime(2026, 8, 11, 0, 40, 0)), (tenth.Status, tenth.FirstInUtc, tenth.LastOutUtc));
        var out040 = Assert.Single(day.Punches, p => p.PunchTimeUtc == new DateTime(2026, 8, 11, 0, 40, 0));
        Assert.Equal((Day, "OUT", "Placement", 0), (out040.CountsOn, out040.ReadAs, out040.ForcedBy, out040.PunchType));
        Assert.NotNull(out040.Placement);
        Assert.Equal(("Auto", "OUT", "B"), (out040.Placement!.Source, out040.Placement.Role, out040.Placement.ReasonCode));
        Assert.StartsWith("B: ", out040.Placement.Reason);
        Assert.DoesNotContain(day.Punches, p => p.PunchTimeUtc >= new DateTime(2026, 8, 11, 12, 0, 0));   // the window ends at noon of the next day
        Assert.Equal("ZZ 131 Owner Case", day.FullName);
        Assert.Equal(new DateTime(2026, 8, 1), day.AutoFrom);

        // "Keep it on 11 Aug", as a preview: the before and after of every day it touches, nothing written.
        var preview = await PunchPlacementRepository.PlaceOnAsync(db, tx, new PunchPlacementRequest
        {
            EmployeeId = seed.EmployeeId, RawLogId = out040.RawLogId, WorkDate = Day.AddDays(1), Role = null, DryRun = true,
        }, seed.UserId);

        Assert.True(preview.DryRun);
        var placed = Assert.Single(preview.Placed);
        Assert.Equal((out040.RawLogId, Day.AddDays(1), (string?)null), (placed.RawLogId, placed.WorkDate, placed.Role));
        var tenthChange = Assert.Single(preview.Days, d => d.WorkDate == Day);
        Assert.Equal(new DateTime(2026, 8, 11, 0, 40, 0), tenthChange.Before!.LastOutUtc);
        Assert.Contains("MissingPunch", tenthChange.Before.Anomalies);
        Assert.Contains(preview.Days, d => d.WorkDate == Day.AddDays(1));
        Assert.Equal(preview.Days.OrderBy(d => d.WorkDate).Select(d => d.WorkDate), preview.Days.Select(d => d.WorkDate));

        var again = await PunchPlacementRepository.GetDayOnAsync(db, tx, seed.EmployeeId, Day, null);
        Assert.Equal("Auto", Assert.Single(again.Punches, p => p.RawLogId == out040.RawLogId).Placement?.Source);
        Assert.Equal(tenth.LastOutUtc, again.Days[1].LastOutUtc);

        var checks = await PunchPlacementRepository.GetChecksOnAsync(db, tx, new DateTime(2026, 8, 1), new DateTime(2026, 8, 31), null, null);
        Assert.DoesNotContain(checks, c => c.EmployeeId == seed.EmployeeId);
    }
}
