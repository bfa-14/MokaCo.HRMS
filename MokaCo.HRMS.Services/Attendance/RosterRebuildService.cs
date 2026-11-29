using System.Globalization;
using Microsoft.Extensions.Logging;
using MokaCo.HRMS.Model.Attendance;
using MokaCo.HRMS.Repository.Attendance;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Services.Attendance;

/// <summary>
/// Rebuild a past month's roster from attendance (docs/125_roster_rebuild_from_attendance.sql).
///
/// THE DATABASE DECIDES. Which days change and to what, who may, the open roster requests, the paid days and the
/// approval of the month are the procedures' rules; this layer checks the shape of the request (a month, the preview's
/// fingerprint, one choice per day) and turns the procedures' refusals into statuses with their sentence intact.
///
/// TWO STEPS, ONE ACTION. The commit is one transaction (the rows, the log, the month approved). Working the month's
/// days out again and excusing the anomalies come after it, outside that transaction: once the commit is in, a failure
/// there never turns the action into an error — the result says so, and the nightly safety net derives an approved
/// month that was not derived since its approval.
/// </summary>
public class RosterRebuildService : IRosterRebuildService
{
    private readonly IRosterRebuildRepository _repo;
    private readonly ILogger<RosterRebuildService>? _logger;

    public RosterRebuildService(IRosterRebuildRepository repo, ILogger<RosterRebuildService>? logger = null)
    {
        _repo = repo;
        _logger = logger;
    }

    public const string BadMonth = "The month must look like 2026-11.";
    public const string NoPreview = "Open the preview first.";
    public const string ChosenTwice = "The same day was chosen twice.";
    public const string ShiftOrRest = "Choose an active shift or a rest day for each day with one punch.";
    public const string NotAvailable =
        "Rebuilding a roster from attendance is not available yet: the database update for it has not been applied.";

    public async Task<RosterRebuildPreview> PreviewAsync(RosterRebuildPreviewRequest request, int? callerUserId)
    {
        var month = ParseMonth(request.Month) ?? throw new WorkflowException(400, BadMonth);
        return await Run(() => _repo.PreviewAsync(month, request.BranchId, callerUserId));
    }

    public async Task<RosterRebuildResult> CommitAsync(RosterRebuildCommitRequest request, int? callerUserId)
    {
        var month = ParseMonth(request.Month) ?? throw new WorkflowException(400, BadMonth);
        if (string.IsNullOrWhiteSpace(request.PlanHash))
            throw new WorkflowException(400, NoPreview);
        var choices = request.Choices ?? [];
        if (choices.GroupBy(c => (c.EmployeeId, c.WorkDate.Date)).Any(g => g.Count() > 1))
            throw new WorkflowException(400, ChosenTwice);
        if (choices.Any(c => !c.IsRestDay && c.ShiftId is null or <= 0))
            throw new WorkflowException(400, ShiftOrRest);

        var committed = await Run(() => _repo.CommitAsync(month, request.BranchId, request.PlanHash.Trim(),
            RosterRebuildRepository.ChoicesJson(choices), request.ExcuseLateEarly, callerUserId));

        var result = new RosterRebuildResult
        {
            RebuildId = committed.RebuildId,
            MonthDate = committed.MonthDate,
            DaysChanged = committed.DaysChanged,
            DaysChosen = committed.DaysChosen,
            BranchesApproved = committed.BranchesApproved,
            Branches = committed.Branches,
            ExcuseLateEarly = committed.ExcuseLateEarly,
        };

        try
        {
            var finished = await _repo.FinishAsync(committed.RebuildId, callerUserId);
            result.Finished = true;
            result.DaysRederived = finished.DaysRederived;
            result.AnomaliesExcused = finished.AnomaliesExcused;
            result.LateEarlyLeft = finished.LateEarlyLeft;
            result.MissingPunchesLeft = finished.MissingPunchesLeft;
        }
        catch (Exception ex)
        {
            _logger?.LogWarning(ex,
                "Roster rebuild {RebuildId}: saved and approved, but the month could not be worked out again now; the nightly run will do it.",
                committed.RebuildId);
        }
        return result;
    }

    /// <summary>'yyyy-MM' to its first day; null for anything else.</summary>
    public static DateTime? ParseMonth(string? month)
        => month is { Length: 7 }
           && DateTime.TryParseExact(month, "yyyy-MM", CultureInfo.InvariantCulture, DateTimeStyles.None, out var first)
            ? first
            : null;

    /// <summary>
    /// The status of a refusal of script 125's procedures, from its wording (the general workflow rules first). A plan
    /// that moved since the preview, an open roster request, a submission at the same moment: a conflict with what
    /// exists (409). The permission: the wrong person asking (403). An unknown rebuild: 404.
    /// </summary>
    public static int RefusalStatus(string message)
    {
        var general = WorkflowSqlErrors.MapMessage(message).StatusCode;
        if (general != 400)
            return general;
        if (message.StartsWith("The roster or the attendance changed since the preview", StringComparison.OrdinalIgnoreCase)
            || (message.StartsWith("The roster of ", StringComparison.OrdinalIgnoreCase)
                && message.Contains("is waiting for approval", StringComparison.OrdinalIgnoreCase))
            || message.StartsWith("Somebody is submitting or rebuilding this roster", StringComparison.OrdinalIgnoreCase))
            return 409;
        if (message.StartsWith("You do not have the permission to rebuild", StringComparison.OrdinalIgnoreCase))
            return 403;
        if (message.StartsWith("That roster rebuild was not found", StringComparison.OrdinalIgnoreCase))
            return 404;
        return 400;
    }

    private async Task<T> Run<T>(Func<Task<T>> call)
    {
        try
        {
            return await WorkflowSqlErrors.MapAsync(call);
        }
        catch (WorkflowException ex) when (ex.StatusCode == 400 && RefusalStatus(ex.Message) != 400)
        {
            throw new WorkflowException(RefusalStatus(ex.Message), ex.Message);
        }
        catch (MissingScriptException missing)
        {
            // The person reads a plain sentence; the operator reads the file to apply in the server's log.
            _logger?.LogWarning("DATABASE SCRIPT NOT APPLIED: {Script} ({Procedure} is missing). Apply it to this database; no restart is needed.",
                missing.Script, missing.Procedure);
            throw new WorkflowException(503, NotAvailable);
        }
    }
}
