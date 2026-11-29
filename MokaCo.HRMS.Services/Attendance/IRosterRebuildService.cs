using MokaCo.HRMS.Model.Attendance;

namespace MokaCo.HRMS.Services.Attendance;

/// <summary>
/// Script 125: rebuild a past month's roster from attendance — the owner's action (permission ROSTER_REBUILD). The
/// preview writes nothing; the commit writes the roster, logs every day and approves the month in one transaction,
/// then derives the days again and (when asked) excuses the month's late arrivals, early departures and half-day absences.
/// Refusals are <see cref="Workflow.WorkflowException"/>s with the procedure's sentence.
/// </summary>
public interface IRosterRebuildService
{
    Task<RosterRebuildPreview> PreviewAsync(RosterRebuildPreviewRequest request, int? callerUserId);
    Task<RosterRebuildResult> CommitAsync(RosterRebuildCommitRequest request, int? callerUserId);

    /// <summary>"Try again": the finish of a committed run (re-runnable).</summary>
    Task<RosterRebuildResult> FinishAsync(int rebuildId, int? callerUserId);

    /// <summary>The nightly net: finishes every recent run whose finish never completed.</summary>
    Task<RosterRebuildPendingResult> FinishPendingAsync();
}
