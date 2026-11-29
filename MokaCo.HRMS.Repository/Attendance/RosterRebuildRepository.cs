using System.Data;
using System.Text.Json;
using Dapper;
using MokaCo.HRMS.Model.Attendance;
using MokaCo.HRMS.Repository.Common;

namespace MokaCo.HRMS.Repository.Attendance;

/// <summary>Dapper access for script 125's three procedures (see <see cref="IRosterRebuildRepository"/>).</summary>
public class RosterRebuildRepository : IRosterRebuildRepository
{
    private readonly IDbConnectionFactory _factory;
    public RosterRebuildRepository(IDbConnectionFactory factory) => _factory = factory;

    /* The plan reads a whole month of punches (under a second for 60 people on a test machine); the finish derives every day of the month again
       and excuses the anomalies (about 12 s for 60 people on a test machine): well past Dapper's 30-second default on a
       big month, so both get room. */
    private const int PlanTimeoutSeconds = 120;
    private const int FinishTimeoutSeconds = 900;

    public Task<RosterRebuildPreview> PreviewAsync(DateTime monthDate, int? branchId, int? callerUserId)
        => MissingScriptException.GuardAsync(Scripts.RosterRebuild125, "attendance.usp_RosterRebuild_Preview", async () =>
        {
            using var db = _factory.Create();
            using var grid = await db.QueryMultipleAsync(
                "attendance.usp_RosterRebuild_Preview",
                new { MonthDate = monthDate.Date, BranchId = branchId, CallerUserId = callerUserId },
                commandType: CommandType.StoredProcedure,
                commandTimeout: PlanTimeoutSeconds);
            return new RosterRebuildPreview
            {
                Summary = await grid.ReadSingleAsync<RosterRebuildSummary>(),
                Branches = (await grid.ReadAsync<RosterRebuildBranch>()).ToList(),
                Employees = (await grid.ReadAsync<RosterRebuildEmployee>()).ToList(),
                Days = (await grid.ReadAsync<RosterRebuildDay>()).ToList(),
                Shifts = (await grid.ReadAsync<RosterRebuildShift>()).ToList(),
            };
        });

    public Task<RosterRebuildCommitted> CommitAsync(DateTime monthDate, int? branchId, string planHash, string? choicesJson,
        bool excuseLateEarly, int? callerUserId)
        => MissingScriptException.GuardAsync(Scripts.RosterRebuild125, "attendance.usp_RosterRebuild_Commit", async () =>
        {
            using var db = _factory.Create();
            return await db.QuerySingleAsync<RosterRebuildCommitted>(
                "attendance.usp_RosterRebuild_Commit",
                new
                {
                    MonthDate = monthDate.Date,
                    BranchId = branchId,
                    PlanHash = planHash,
                    ChoicesJson = choicesJson,
                    ExcuseLateEarly = excuseLateEarly,
                    CallerUserId = callerUserId,
                },
                commandType: CommandType.StoredProcedure,
                commandTimeout: PlanTimeoutSeconds);
        });

    public Task<RosterRebuildFinished> FinishAsync(int rebuildId, int? callerUserId)
        => MissingScriptException.GuardAsync(Scripts.RosterRebuild125, "attendance.usp_RosterRebuild_Finish", async () =>
        {
            using var db = _factory.Create();
            using var grid = await db.QueryMultipleAsync(
                "attendance.usp_RosterRebuild_Finish",
                new { RebuildId = rebuildId, CallerUserId = callerUserId },
                commandType: CommandType.StoredProcedure,
                commandTimeout: FinishTimeoutSeconds);
            return await LastRowAsync<RosterRebuildFinished>(grid)
                   ?? throw new InvalidOperationException("attendance.usp_RosterRebuild_Finish returned no row.");
        });

    public Task<RosterRebuildPendingResult> FinishPendingAsync()
        => MissingScriptException.GuardAsync(Scripts.RosterRebuild125, "attendance.usp_RosterRebuild_FinishPending", async () =>
        {
            using var db = _factory.Create();
            using var grid = await db.QueryMultipleAsync(
                "attendance.usp_RosterRebuild_FinishPending",
                commandType: CommandType.StoredProcedure,
                commandTimeout: FinishTimeoutSeconds * 4);
            return await LastRowAsync<RosterRebuildPendingResult>(grid) ?? new RosterRebuildPendingResult();
        });

    public Task<IReadOnlyList<RosterRebuildDayToCheck>> GetDaysToCheckAsync(int rebuildId, int? callerUserId)
        => MissingScriptException.GuardAsync(Scripts.RosterRebuild125, "attendance.usp_RosterRebuild_GetDaysToCheck", async () =>
        {
            using var db = _factory.Create();
            var rows = await db.QueryAsync<RosterRebuildDayToCheck>(
                "attendance.usp_RosterRebuild_GetDaysToCheck",
                new { RebuildId = rebuildId, CallerUserId = callerUserId },
                commandType: CommandType.StoredProcedure);
            return (IReadOnlyList<RosterRebuildDayToCheck>)rows.ToList();
        });

    /// <summary>
    /// The finish RUNS attendance.usp_Anomaly_DecideAll instead of capturing it (trap 14: an INSERT...EXEC around it breaks
    /// as soon as anything it calls captures a procedure), so decide-all's own result sets come first: the answer is the
    /// row of the LAST result set. Every set is read to the end so the command completes.
    /// </summary>
    public static async Task<T?> LastRowAsync<T>(SqlMapper.GridReader grid) where T : class
    {
        T? last = null;
        while (!grid.IsConsumed)
        {
            var rows = (await grid.ReadAsync<T>()).ToList();
            if (rows.Count > 0)
                last = rows[^1];
        }
        return last;
    }

    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);

    private sealed record ChoiceRow(int EmployeeId, string WorkDate, int? ShiftId, bool IsRestDay);

    /// <summary>
    /// @ChoicesJson as the procedure reads it: [{"employeeId":1,"workDate":"2026-11-03","shiftId":2,"isRestDay":false}].
    /// A rest day carries no shift. Null when there is nothing to send.
    /// </summary>
    public static string? ChoicesJson(IEnumerable<RosterRebuildChoice>? choices)
    {
        var rows = (choices ?? []).Select(c => new ChoiceRow(
            c.EmployeeId, c.WorkDate.ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture),
            c.IsRestDay ? null : c.ShiftId, c.IsRestDay)).ToList();
        return rows.Count == 0 ? null : JsonSerializer.Serialize(rows, JsonOptions);
    }
}
