using MokaCo.HRMS.Model.Attendance;

namespace MokaCo.HRMS.Repository.Attendance;

/// <summary>
/// Script 125: rebuild a past month's roster from attendance. The procedures own every rule (who may, which days, the
/// open requests, the paid days, the approval); a refusal arrives as a SqlException with the procedure's sentence. A
/// call made before the script was applied throws <see cref="Common.MissingScriptException"/>.
/// </summary>
public interface IRosterRebuildRepository
{
    /// <summary>attendance.usp_RosterRebuild_Preview: writes nothing.</summary>
    Task<RosterRebuildPreview> PreviewAsync(DateTime monthDate, int? branchId, int? callerUserId);

    /// <summary>attendance.usp_RosterRebuild_Commit: one transaction (rows, log, decisions, the month approved).</summary>
    Task<RosterRebuildCommitted> CommitAsync(DateTime monthDate, int? branchId, string planHash, string? choicesJson,
        bool excuseLateEarly, int? callerUserId);

    /// <summary>
    /// attendance.usp_RosterRebuild_Finish: the months derived again, the late arrivals, early departures and half-day
    /// absences excused when asked, the attribution checked. Re-runnable ("Try again").
    /// </summary>
    Task<RosterRebuildFinished> FinishAsync(int rebuildId, int? callerUserId);

    /// <summary>attendance.usp_RosterRebuild_FinishPending: the nightly net for runs whose finish never completed.</summary>
    Task<RosterRebuildPendingResult> FinishPendingAsync();

    /// <summary>attendance.usp_RosterRebuild_GetDaysToCheck: the run's days to check, named (as its last finish found them).</summary>
    Task<IReadOnlyList<RosterRebuildDayToCheck>> GetDaysToCheckAsync(int rebuildId, int? callerUserId);
}
