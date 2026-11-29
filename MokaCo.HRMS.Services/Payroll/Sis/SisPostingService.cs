using System.Collections.Concurrent;
using System.Globalization;
using System.Text.Json;
using System.Threading.Channels;
using Microsoft.Extensions.Logging;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Payroll;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Services.Payroll.Sis;

public static class SisTriggers
{
    /// <summary>Right after the Owner's Approve & lock committed.</summary>
    public const string Approve = "Approve";

    /// <summary>"Post to SIS" / "Retry" on the run page.</summary>
    public const string Manual = "Manual";
}

public static class SisPostingStates
{
    public const string NotApproved = "notApproved";
    public const string LinkOff = "linkOff";
    public const string NotSent = "notSent";
    public const string Sending = "sending";
    public const string Posted = "posted";
    public const string Failed = "failed";
    public const string Skipped = "skipped";
}

/// <summary>The rows the run page shows before anything is sent: from the saved map, without asking SIS.</summary>
/// <param name="ExpenseDate">yyyy-MM-dd; null = the day it is sent (decided by SIS).</param>
public sealed record SisPreview(IReadOnlyList<SisPlanRow> Rows, decimal TotalUsd, string? ExpenseDate, IReadOnlyList<string> Problems,
    IReadOnlyList<SisBranchCost> Costs);

/// <summary>The SIS card of the run page.</summary>
/// <param name="State">notApproved | linkOff | notSent | sending | posted | failed | skipped.</param>
/// <param name="CanPost">The run may be posted now (approved, not posted, not being sent, the link on). The page adds the permission.</param>
public sealed record SisRunView(
    int PayrollRunId,
    string RunStatus,
    bool LinkEnabled,
    string State,
    string? Message,
    string? ExpenseNumbers,
    bool CanPost,
    SisPreview? Preview,
    IReadOnlyList<SisPostingAttempt> Attempts);

/// <summary>How a posting ended.</summary>
/// <param name="Status">Posted | Failed | Skipped.</param>
public sealed record SisPostOutcome(string Status, string Message, string? ExpenseNumbers = null);

/// <summary>
/// POSTING AN APPROVED RUN TO SIS (script 127). One posting is one attempt in payroll.SIS_POSTING:
///
///   1. claim the run (payroll.usp_SisPosting_Start): only an approved run, never one already posted, one attempt at a time
///   2. sign in to SIS as the SIS user
///   3. look for the run's references in SIS (HRMS-RUN-{run}-...): found = it was posted already (an attempt that
///      stopped before SIS's answer arrived) - marked Posted, nothing is sent again. SIS has no "send once" key of its own.
///   4. read SIS's lists and working day, build the rows (one per SIS branch), check them
///   5. send them with dryRun = true (SIS checks everything, saves nothing), then dryRun = false: all the rows in ONE
///      import, which SIS saves and posts all together or not at all
///   6. close the attempt: Posted with the expense numbers, Failed with SIS's own sentence, or Skipped
///
/// A FAILURE NEVER TOUCHES PAYROLL: the run was locked before any of this started, in its own transaction.
/// </summary>
public interface ISisPostingService
{
    Task<SisRunView?> GetRunAsync(int payrollRunId);
    Task<SisPostOutcome> PostAsync(int payrollRunId, int? userId, string trigger, CancellationToken cancellationToken = default);
}

public sealed class SisPostingService(
    ISisLinkRepository repo, SisLinkReader reader, ISisClientFactory clients, ISisPostingQueue queue, ILogger<SisPostingService> log)
    : ISisPostingService
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    /// <summary>A Pending attempt older than this stopped half-way (the server restarted): the next one may start.</summary>
    public static readonly TimeSpan StaleAfter = TimeSpan.FromMinutes(15);

    public async Task<SisRunView?> GetRunAsync(int payrollRunId)
    {
        var costs = await repo.GetCostsAsync(payrollRunId);
        if (costs.Header is null) return null;
        var run = costs.Header;
        var state = await reader.ReadAsync();
        var attempts = await repo.GetForRunAsync(payrollRunId);

        var approved = string.Equals(run.Status, "Approved", StringComparison.OrdinalIgnoreCase);
        var posted = attempts.FirstOrDefault(a => a.Status == "Posted");
        var latest = attempts.FirstOrDefault();
        var sending = queue.IsQueued(payrollRunId)
                      || (latest is { Status: "Pending" } && latest.StartedAtUtc > DateTime.UtcNow - StaleAfter);

        var view = !approved ? SisPostingStates.NotApproved
            : posted is not null ? SisPostingStates.Posted
            : sending ? SisPostingStates.Sending
            : latest is { Status: "Failed" } ? SisPostingStates.Failed
            : latest is { Status: "Skipped" } ? SisPostingStates.Skipped
            : latest is { Status: "Pending" } ? SisPostingStates.Failed       // stopped half-way: retry looks in SIS first
            : state.Link.Enabled ? SisPostingStates.NotSent : SisPostingStates.LinkOff;
        var message = view switch
        {
            SisPostingStates.Posted => posted!.Message,
            SisPostingStates.Failed when latest is { Status: "Pending" } => "The last attempt stopped before SIS answered. Retry: it looks in SIS first, so nothing is posted twice.",
            SisPostingStates.Failed or SisPostingStates.Skipped => latest!.Message,
            SisPostingStates.NotSent => "Not sent to SIS yet.",
            SisPostingStates.LinkOff => "Not sent: the SIS link is off.",
            _ => null,
        };

        SisPreview? preview = null;
        if (run.PayslipCount > 0 && (approved || string.Equals(run.Status, "Review", StringComparison.OrdinalIgnoreCase)
                                     || string.Equals(run.Status, "Draft", StringComparison.OrdinalIgnoreCase)))
        {
            var date = SisPostingPlanner.ExpenseDate(run, state.Link.DateRule, null);
            var plan = SisPostingPlanner.Build(run, costs.Branches, state.PlanSettings, null, date);
            preview = new SisPreview(plan.Rows, plan.TotalUsd, date?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), plan.Problems, costs.Branches);
        }

        var canPost = approved && posted is null && !sending && state.Link.Enabled;
        return new SisRunView(payrollRunId, run.Status, state.Link.Enabled, view, message, posted?.ExpenseNumbers, canPost, preview, attempts);
    }

    public async Task<SisPostOutcome> PostAsync(int payrollRunId, int? userId, string trigger, CancellationToken cancellationToken = default)
    {
        var manual = trigger == SisTriggers.Manual;
        var costs = await repo.GetCostsAsync(payrollRunId);
        var run = costs.Header ?? throw new WorkflowException(404, "This payroll run does not exist.");
        if (!string.Equals(run.Status, "Approved", StringComparison.OrdinalIgnoreCase))
            throw new WorkflowException(409, $"Only an approved payroll run is posted to SIS. This run is {run.Status}.");

        var state = await reader.ReadAsync();
        if (!state.Link.Enabled && manual)
            throw new WorkflowException(409, "The SIS link is off. Turn it on in Settings > SIS link first.");

        // 1. the claim: refused for a run already posted or being sent (a second click, the approval's own posting)
        SisPostingStarted started;
        try
        {
            started = await WorkflowSqlErrors.MapAsync(() => repo.StartAsync(payrollRunId, trigger, userId, state.EffectiveUrl, state.Link.CompanyRef));
        }
        catch (WorkflowException ex) when (!manual)
        {
            log.LogInformation("SIS posting of payroll run {Run} after approval not started: {Reason}", payrollRunId, ex.Message);
            return new SisPostOutcome("Skipped", ex.Message);
        }

        if (!state.Link.Enabled)
            return await FinishAsync(started, "Skipped",
                "Not sent: the SIS link was off when the run was approved. Turn it on, then use \"Post to SIS\".", null, null);

        try
        {
            return await SendAsync(started, run, costs.Branches, state, cancellationToken);
        }
        catch (Exception ex) when (ex is not OperationCanceledException || !cancellationToken.IsCancellationRequested)
        {
            // Never leave an attempt Pending for something unexpected; the message carries no secret (never the exception's data).
            log.LogError(ex, "SIS posting of payroll run {Run}, attempt {Attempt}, failed unexpectedly", payrollRunId, started.Attempt);
            var text = ex is SisException sis ? sis.Message : $"The posting stopped on an unexpected error ({ex.GetType().Name}). Retry: it looks in SIS first, so nothing is posted twice.";
            return await FinishAsync(started, "Failed", text, null, null);
        }
    }

    private async Task<SisPostOutcome> SendAsync(SisPostingStarted started, SisRunHeader run, IReadOnlyList<SisBranchCost> costs, SisLinkState state,
        CancellationToken cancellationToken)
    {
        if (state.Problem is not null)
            return await FinishAsync(started, "Failed", state.Problem, null, null);

        var client = clients.Create(state.EffectiveUrl);
        SisPlan plan;
        try
        {
            // 2. sign in
            await client.SignInAsync(state.Link.CompanyRef!, state.Credentials!.Value.Email, state.Credentials.Value.Password, cancellationToken);

            // 3. already in SIS? (an earlier attempt that never heard SIS's answer)
            var found = await client.FindPostedAsync(SisPostingPlanner.ReferencePrefix(run.PayrollRunId), cancellationToken);
            if (found.Count > 0)
                return await FoundAsync(started, found, SisPostingPlanner.Build(run, costs, state.PlanSettings, null, null));

            // 4. the rows, against SIS's lists, dated by the link's rule (never after SIS's working day)
            var lookups = await client.GetLookupsAsync(cancellationToken);
            var day = await client.GetWorkingDayAsync(cancellationToken);
            var date = SisPostingPlanner.ExpenseDate(run, state.Link.DateRule, day?.Day);
            plan = SisPostingPlanner.Build(run, costs, state.PlanSettings, lookups, date);
        }
        catch (SisException ex)
        {
            return await FinishAsync(started, "Failed", ex.Message, null, null);
        }

        if (!plan.Ready)
        {
            var nothing = plan.Problems.All(p => p.StartsWith("Nothing to post", StringComparison.Ordinal));
            return await FinishAsync(started, nothing ? "Skipped" : "Failed", string.Join(" ", plan.Problems), plan, null);
        }

        // 5. SIS checks every row first (saves nothing), then saves and posts them all in one go
        var rows = SisPostingPlanner.ImportRows(plan, state.PlanSettings);
        try
        {
            var check = await client.ImportAsync(rows, dryRun: true, cancellationToken);
            if (check.Failed > 0 || check.Rows.Any(r => r.Errors is { Count: > 0 }))
                return await FinishAsync(started, "Failed", "SIS refused the expenses: " + SisPostingPlanner.RefusalText(check, plan), plan, null);
        }
        catch (SisException ex)
        {
            return await FinishAsync(started, "Failed", ex.Message, plan, null);
        }

        SisImportResult saved;
        try
        {
            saved = await client.ImportAsync(rows, dryRun: false, cancellationToken);
        }
        catch (SisException ex) when (ex.Kind is "Timeout" or "Unreachable" or "Server" or "NotSis")
        {
            // The answer was lost, not necessarily the expenses: the next attempt looks for them in SIS first.
            return await FinishAsync(started, "Failed",
                ex.Message + " SIS may have saved the expenses anyway: Retry looks in SIS first, so nothing is posted twice.", plan, null);
        }
        catch (SisException ex)
        {
            return await FinishAsync(started, "Failed", ex.Message, plan, null);
        }

        if (!saved.Saved)
            return await FinishAsync(started, "Failed", "SIS refused the expenses: " + SisPostingPlanner.RefusalText(saved, plan), plan, null);

        // 6. posted: SIS's numbers, row by row
        var numbers = saved.Rows.Where(r => !string.IsNullOrWhiteSpace(r.Code)).ToDictionary(r => r.RowNumber, r => (r.Code!.Trim(), r.Id));
        var list = string.Join(", ", plan.SentRows.Select(r => numbers.TryGetValue(r.RowNo, out var n) ? n.Item1 : null).Where(n => n is not null));
        var when = plan.ExpenseDate is { } d ? $", dated {d:yyyy-MM-dd}" : string.Empty;
        var message = $"Posted to SIS: {(list.Length > 0 ? list : "the expenses")} ({plan.TotalUsd.ToString("#,##0.00", CultureInfo.InvariantCulture)} USD{when}).";
        return await FinishAsync(started, "Posted", message, plan, numbers, list);
    }

    /// <summary>The run's expenses are in SIS already: Posted, with what SIS holds. Nothing is sent again.</summary>
    /// <param name="preview">The rows as the map reads now: they name the HRMS branches of each reference found.</param>
    private async Task<SisPostOutcome> FoundAsync(SisPostingStarted started, IReadOnlyList<SisExpenseRow> found, SisPlan preview)
    {
        var numbers = string.Join(", ", found.Select(f => f.Number).Where(n => !string.IsNullOrWhiteSpace(n)));
        var total = found.Sum(f => f.Amount);
        SisPlanRow? Planned(SisExpenseRow f) => preview.Rows.FirstOrDefault(r => string.Equals(r.Reference, f.Reference, StringComparison.OrdinalIgnoreCase));
        var rows = found.Select((f, i) => new
        {
            rowNo = i + 1,
            sisBranchId = f.BranchId ?? Planned(f)?.SisBranchId,
            sisBranchName = f.BranchName ?? Planned(f)?.SisBranchName,
            hrmsBranches = Planned(f) is { } p ? string.Join(", ", p.HrmsBranches) : null,
            employeeCount = Planned(f)?.EmployeeCount,
            amount = f.Amount,
            reference = f.Reference,
            description = Planned(f)?.Description,
            sent = true,
            note = "Found in SIS by its reference.",
            expenseNumber = f.Number,
            sisExpenseId = (int?)f.Id,
        }).ToList();
        var message = $"Already in SIS: {(numbers.Length > 0 ? numbers : "the run's expenses")} (found by the run's reference; nothing new was sent).";
        await FinishSafeAsync(started, "Posted", message, null, total, numbers, JsonSerializer.Serialize(rows, Json));
        return new SisPostOutcome("Posted", message, numbers);
    }

    private async Task<SisPostOutcome> FinishAsync(SisPostingStarted started, string status, string message, SisPlan? plan,
        IReadOnlyDictionary<int, (string Number, int? Id)>? numbers, string? expenseNumbers = null)
    {
        string? rowsJson = null;
        if (plan is not null)
            rowsJson = JsonSerializer.Serialize(plan.Rows.Select(r => new
            {
                rowNo = r.RowNo,
                sisBranchId = r.SisBranchId,
                sisBranchName = r.SisBranchName,
                hrmsBranches = string.Join(", ", r.HrmsBranches),
                employeeCount = r.EmployeeCount,
                amount = r.Amount,
                reference = r.Reference,
                description = r.Description,
                sent = r.Sent,
                note = r.Note,
                expenseNumber = numbers is not null && numbers.TryGetValue(r.RowNo, out var n) ? n.Number : null,
                sisExpenseId = numbers is not null && numbers.TryGetValue(r.RowNo, out var m) ? m.Id : null,
            }), Json);

        DateTime? date = plan?.ExpenseDate is { } d ? d.ToDateTime(TimeOnly.MinValue) : null;
        await FinishSafeAsync(started, status, message, date, plan is null ? null : plan.TotalUsd, expenseNumbers, rowsJson);
        if (status != "Posted")
            log.LogWarning("SIS posting of payroll run {Run}, attempt {Attempt}: {Status}. {Message}", started.PayrollRunId, started.Attempt, status, message);
        else
            log.LogInformation("SIS posting of payroll run {Run}, attempt {Attempt}: {Message}", started.PayrollRunId, started.Attempt, message);
        return new SisPostOutcome(status, message, expenseNumbers);
    }

    private async Task FinishSafeAsync(SisPostingStarted started, string status, string message, DateTime? date, decimal? total, string? numbers, string? rowsJson)
    {
        try
        {
            await repo.FinishAsync(started.SisPostingId, status, message, date, total, numbers, rowsJson);
        }
        catch (Exception ex)
        {
            // The attempt stays Pending and is closed as stale by the next one, which looks in SIS first.
            log.LogError(ex, "Could not record the end of SIS posting attempt {Attempt} of payroll run {Run} ({Status})", started.Attempt, started.PayrollRunId, status);
        }
    }
}

/// <summary>
/// The runs waiting to be posted right after their approval: the approval answers at once, a background worker sends
/// them. In memory only: a restart loses what was waiting, and the run page then offers "Post to SIS".
/// </summary>
public interface ISisPostingQueue
{
    /// <returns>False when the run is already waiting.</returns>
    bool Enqueue(int payrollRunId, int? userId);
    bool IsQueued(int payrollRunId);
    ValueTask<(int PayrollRunId, int? UserId)> DequeueAsync(CancellationToken cancellationToken);
    void Done(int payrollRunId);
}

public sealed class SisPostingQueue : ISisPostingQueue
{
    private readonly Channel<(int, int?)> _channel = Channel.CreateUnbounded<(int, int?)>(new UnboundedChannelOptions { SingleReader = true });
    private readonly ConcurrentDictionary<int, byte> _waiting = new();

    public bool Enqueue(int payrollRunId, int? userId)
        => _waiting.TryAdd(payrollRunId, 0) && _channel.Writer.TryWrite((payrollRunId, userId));

    public bool IsQueued(int payrollRunId) => _waiting.ContainsKey(payrollRunId);

    public ValueTask<(int PayrollRunId, int? UserId)> DequeueAsync(CancellationToken cancellationToken)
        => ReadAsync(cancellationToken);

    private async ValueTask<(int, int?)> ReadAsync(CancellationToken cancellationToken) => await _channel.Reader.ReadAsync(cancellationToken);

    public void Done(int payrollRunId) => _waiting.TryRemove(payrollRunId, out _);
}
