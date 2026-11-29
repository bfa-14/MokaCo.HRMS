using System.Collections.Concurrent;
using System.Globalization;
using System.Text.Json;
using System.Threading.Channels;
using Microsoft.Data.SqlClient;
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

/// <summary>
/// The fixed sentences of the run page's SIS card: the page shows its own words for them (English or Arabic) with the
/// figures of the answer; any other message (SIS's refusals) is shown as it comes.
/// </summary>
public static class SisMessageCodes
{
    public const string Posted = "posted";
    public const string AlreadyInSis = "alreadyInSis";
    public const string NotSent = "notSent";
    public const string LinkOff = "linkOff";
    public const string LinkOffAtApproval = "linkOffAtApproval";
    public const string StoppedHalfWay = "stoppedHalfWay";

    /// <summary>The real import refused a day closed in SIS; the figures (SIS's words, the date) are in MessageArgs.</summary>
    public const string ClosedDay = "closedDay";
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
/// <param name="MessageCode">One of <see cref="SisMessageCodes"/> when <paramref name="Message"/> is a fixed sentence the page words itself; null otherwise.</param>
/// <param name="CanPost">The run may be posted now (approved, not posted, not being sent, the link on, no wait after a lost answer). The page adds the permission.</param>
/// <param name="RetryAfterUtc">SIS's answer to the last real import was lost: no new attempt before this (SIS may still be saving it).</param>
/// <param name="SisAddress">Where a posting would go now (the link's address, or this server's default).</param>
/// <param name="ApprovedOn">The day the run was approved, in Beirut (the confirmation of "Post to SIS" names it).</param>
/// <param name="LinkProblem">What stops every sign-in to SIS right now (a refused password, no SIS user, ...), for a run that
/// is not posted yet: "Post to SIS" is not offered while it lasts.</param>
/// <param name="MessageArgs">The figures of a <paramref name="MessageCode"/> sentence that the page words itself (closedDay: sisText, date).</param>
public sealed record SisRunView(
    int PayrollRunId,
    string RunStatus,
    bool LinkEnabled,
    string State,
    string? Message,
    string? MessageCode,
    string? ExpenseNumbers,
    bool CanPost,
    DateTime? RetryAfterUtc,
    string SisAddress,
    DateTime? ApprovedOn,
    SisPreview? Preview,
    IReadOnlyList<SisPostingAttempt> Attempts,
    string? LinkProblem = null,
    IReadOnlyDictionary<string, string>? MessageArgs = null);

/// <summary>How a posting ended.</summary>
/// <param name="Status">Posted | Failed | Skipped.</param>
public sealed record SisPostOutcome(string Status, string Message, string? ExpenseNumbers = null);

/// <summary>
/// POSTING AN APPROVED RUN TO SIS (script 127). One posting is one attempt in payroll.SIS_POSTING:
///
///   1. claim the run (payroll.usp_SisPosting_Start): only an approved run, never one already posted, one attempt at a time
///   2. sign in to SIS as the SIS user, once (a 401 later renews the session with its refresh token; a refused password
///      is marked, and nothing signs in with it again - not even this run's Retry - until the SIS user is saved again)
///   3. look for the run's references in SIS (HRMS-RUN-{run}-{yyyyMM}-...): found = it was posted already (an attempt that
///      stopped before SIS's answer arrived) - marked Posted, nothing is sent again, but only when what SIS holds adds up
///      to the run's total; anything else is Failed with a sentence to check SIS. SIS has no "send once" key of its own.
///   4. read SIS's lists and working day, build the rows (one per SIS branch), check them
///   5. send them with dryRun = true (SIS checks everything, saves nothing), then dryRun = false: all the rows in ONE
///      import, which SIS saves and posts all together or not at all
///   6. close the attempt: Posted with the expense numbers, Failed with SIS's own sentence, or Skipped
///   7. sign out of SIS, whatever happened (every sign-in is a 7-day session in SIS)
///
/// A FAILURE NEVER TOUCHES PAYROLL: the run was locked before any of this started, in its own transaction.
/// AN ATTEMPT THAT STARTS IS ALWAYS FINISHED: callers pass CancellationToken.None (a posting stopped half-way could leave
/// expenses in SIS that HRMS never hears about); if one is cancelled all the same, the attempt is closed as Failed.
/// When SIS's answer to the real import is lost, the attempt waits <see cref="SisPostingService.LostAnswerWait"/> before a
/// new one may start: SIS may still be saving it, and a search would not see it yet.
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

    /// <summary>After a lost answer to the real import, no new attempt for this long: SIS may still be saving it.</summary>
    public static readonly TimeSpan LostAnswerWait = TimeSpan.FromMinutes(3);

    public const string LinkOffAtApprovalMessage =
        "Not sent: the SIS link was off when the run was approved. Turn it on, then use \"Post to SIS\".";
    public const string StoppedHalfWayMessage =
        "The last attempt stopped before SIS answered. Retry: it looks in SIS first, so nothing is posted twice.";
    public const string AlreadyInSisStart = "Already in SIS: ";

    private const string AlreadyPostedStart = "This run is already posted to SIS";
    private const string BeingSentStart = "This run is being sent to SIS right now";
    private const string StillSavingStart = "SIS may still be saving the last attempt";
    private const string BeingSentMessage = "This run is being sent to SIS right now. Wait a moment and look again.";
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
        var now = DateTime.UtcNow;
        var sending = queue.IsQueued(payrollRunId)
                      || (latest is { Status: "Pending" } && latest.StartedAtUtc > now - StaleAfter);
        var retryAfter = attempts.Where(a => a.RetryAfterUtc > now).Max(a => a.RetryAfterUtc);

        var view = !approved ? SisPostingStates.NotApproved
            : posted is not null ? SisPostingStates.Posted
            : sending ? SisPostingStates.Sending
            : latest is { Status: "Failed" } ? SisPostingStates.Failed
            : latest is { Status: "Skipped" } ? SisPostingStates.Skipped
            : latest is { Status: "Pending" } ? SisPostingStates.Failed       // stopped half-way: retry looks in SIS first
            : state.Link.Enabled ? SisPostingStates.NotSent : SisPostingStates.LinkOff;
        var (message, code) = view switch
        {
            SisPostingStates.Posted => (posted!.Message,
                (posted.Message ?? string.Empty).StartsWith(AlreadyInSisStart, StringComparison.Ordinal) ? SisMessageCodes.AlreadyInSis : SisMessageCodes.Posted),
            SisPostingStates.Failed when latest is { Status: "Pending" } => (StoppedHalfWayMessage, SisMessageCodes.StoppedHalfWay),
            SisPostingStates.Failed or SisPostingStates.Skipped => (latest!.Message,
                latest.Message == LinkOffAtApprovalMessage ? SisMessageCodes.LinkOffAtApproval
                : SisPostingPlanner.ClosedDayArgs(latest.Message, latest.ExpenseDate) is not null ? SisMessageCodes.ClosedDay
                : null),
            SisPostingStates.NotSent => ("Not sent to SIS yet.", SisMessageCodes.NotSent),
            SisPostingStates.LinkOff => ("Not sent: the SIS link is off.", SisMessageCodes.LinkOff),
            _ => ((string?)null, (string?)null),
        };

        SisPreview? preview = null;
        if (run.PayslipCount > 0 && (approved || string.Equals(run.Status, "Review", StringComparison.OrdinalIgnoreCase)
                                     || string.Equals(run.Status, "Draft", StringComparison.OrdinalIgnoreCase)))
        {
            // never after today's working day in Beirut: a run locked before its month ends is posted dated the day it is sent
            var date = SisPostingPlanner.PreviewDate(run, state.Link.DateRule, DateTimeOffset.UtcNow);
            var plan = SisPostingPlanner.Build(run, costs.Branches, state.PlanSettings, null, date);
            preview = new SisPreview(plan.Rows, plan.TotalUsd, date?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), plan.Problems, costs.Branches);
        }

        // a problem that stops every sign-in (a refused password, no SIS user...) offers no Post / Retry: each click would
        // only log one more failed attempt with the same sentence
        var linkProblem = approved && posted is null && state.Link.Enabled ? state.Problem : null;
        var canPost = approved && posted is null && !sending && state.Link.Enabled && retryAfter is null && state.Problem is null;
        var args = code == SisMessageCodes.ClosedDay ? SisPostingPlanner.ClosedDayArgs(latest!.Message, latest.ExpenseDate) : null;
        return new SisRunView(payrollRunId, run.Status, state.Link.Enabled, view, message, code, posted?.ExpenseNumbers, canPost,
            retryAfter, state.EffectiveUrl, run.ApprovedOn, preview, attempts, linkProblem, args);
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
        // A person's post with a link that cannot sign in (a refused password, no SIS user...): refused before any attempt
        // is claimed, so the log does not fill with failed attempts that sent nothing. The approval's own posting still
        // records its attempt (Failed, with the reason), so the run page says why it was not sent.
        if (manual && state.Problem is not null)
            throw new WorkflowException(409, state.Problem);

        // 1. the claim: refused for a run already posted or being sent (a second click, the approval's own posting)
        SisPostingStarted started;
        try
        {
            started = await StartAsync(payrollRunId, trigger, userId, state);
        }
        catch (WorkflowException ex) when (!manual)
        {
            log.LogInformation("SIS posting of payroll run {Run} after approval not started: {Reason}", payrollRunId, ex.Message);
            return new SisPostOutcome("Skipped", ex.Message);
        }

        if (!state.Link.Enabled)
            return await FinishAsync(started, "Skipped", LinkOffAtApprovalMessage, null, null);

        try
        {
            return await SendAsync(started, run, costs.Branches, state, cancellationToken);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            // Stopped from outside (callers pass None, so this is a caller that did not): SIS may have saved the expenses,
            // so the attempt is closed with the wait of a lost answer, and the next one looks in SIS first.
            log.LogWarning("SIS posting of payroll run {Run}, attempt {Attempt}, was stopped before SIS answered", payrollRunId, started.Attempt);
            await FinishSafeAsync(started, "Failed",
                "The posting was stopped before SIS answered. SIS may have saved the expenses anyway: Retry looks in SIS first, so nothing is posted twice.",
                null, null, null, null, LostAnswerSeconds);
            throw;
        }
        catch (Exception ex)
        {
            // Never leave an attempt Pending for something unexpected; the message carries no secret (never the exception's data).
            log.LogError(ex, "SIS posting of payroll run {Run}, attempt {Attempt}, failed unexpectedly", payrollRunId, started.Attempt);
            var text = ex is SisException sis ? sis.Message : $"The posting stopped on an unexpected error ({ex.GetType().Name}). Retry: it looks in SIS first, so nothing is posted twice.";
            return await FinishAsync(started, "Failed", text, null, null);
        }
    }

    private static int LostAnswerSeconds => (int)LostAnswerWait.TotalSeconds;

    /// <summary>
    /// payroll.usp_SisPosting_Start, its refusals as 409 (what exists now refuses the post, not the request): already
    /// posted, being sent, still waiting after a lost answer. Two posts at the same instant can also meet the filtered
    /// unique indexes (2601 / 2627) or a deadlock (1205): said in the same words, never as a database error.
    /// </summary>
    private async Task<SisPostingStarted> StartAsync(int payrollRunId, string trigger, int? userId, SisLinkState state)
    {
        try
        {
            return await WorkflowSqlErrors.MapAsync(() => repo.StartAsync(payrollRunId, trigger, userId, state.EffectiveUrl, state.Link.CompanyRef));
        }
        catch (WorkflowException ex) when (ex.Message.StartsWith(AlreadyPostedStart, StringComparison.Ordinal)
                                           || ex.Message.StartsWith(BeingSentStart, StringComparison.Ordinal)
                                           || ex.Message.StartsWith(StillSavingStart, StringComparison.Ordinal))
        {
            throw new WorkflowException(409, ex.Message);
        }
        catch (WorkflowException ex) when (ex.Message == WorkflowSqlErrors.DecidedAMomentAgo)
        {
            throw new WorkflowException(409, BeingSentMessage);
        }
        catch (SqlException ex) when (StartRace(ex.Errors.Cast<SqlError>().Select(e => e.Number)) is { } race)
        {
            var attempts = await repo.GetForRunAsync(payrollRunId);
            throw race(attempts);
        }
    }

    /// <summary>The unique indexes of the posting log (UX_SIS_POSTING_Posted / _Pending) caught a second claim; null for any other error.</summary>
    public static Func<IReadOnlyList<SisPostingAttempt>, WorkflowException>? StartRace(IEnumerable<int> numbers)
        => numbers.Any(n => n is 2601 or 2627)
            ? attempts => new WorkflowException(409, attempts.FirstOrDefault(a => a.Status == "Posted") is { } posted
                ? $"{AlreadyPostedStart} ({(string.IsNullOrWhiteSpace(posted.ExpenseNumbers) ? "see the log" : posted.ExpenseNumbers)}). A run is posted once."
                : BeingSentMessage)
            : null;

    private async Task<SisPostOutcome> SendAsync(SisPostingStarted started, SisRunHeader run, IReadOnlyList<SisBranchCost> costs, SisLinkState state,
        CancellationToken cancellationToken)
    {
        if (state.Problem is not null)
            return await FinishAsync(started, "Failed", state.Problem, null, null);

        var client = clients.Create(state.EffectiveUrl, state.Link.DatabaseKey);
        try
        {
            return await SendWithAsync(client, started, run, costs, state, cancellationToken);
        }
        finally
        {
            // 7. every sign-in is a 7-day session in SIS: end it, whatever happened (never throws)
            await client.SignOutAsync(CancellationToken.None);
        }
    }

    private async Task<SisPostOutcome> SendWithAsync(ISisClient client, SisPostingStarted started, SisRunHeader run, IReadOnlyList<SisBranchCost> costs,
        SisLinkState state, CancellationToken cancellationToken)
    {
        SisPlan plan;
        try
        {
            // 2. sign in, once (a refused password is marked: nothing signs in with it again until it is saved again)
            await reader.SignInAsync(client, state, cancellationToken);

            // 3. already in SIS? (an earlier attempt that never heard SIS's answer)
            var found = await client.FindPostedAsync(SisPostingPlanner.ReferencePrefix(run), cancellationToken);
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
            // The answer was lost, not necessarily the expenses: SIS may still be saving them, so the next attempt waits a
            // few minutes (a search would not see an import that is still running), then looks for them in SIS first.
            return await FinishAsync(started, "Failed",
                ex.Message + " SIS may have saved the expenses anyway: Retry looks in SIS first, so nothing is posted twice.", plan, null,
                retryAfterSeconds: LostAnswerSeconds);
        }
        catch (SisException ex)
        {
            return await FinishAsync(started, "Failed", ex.Message, plan, null);
        }

        if (!saved.Saved)
        {
            // A day closed in SIS shows only here: SIS checks closed days when it really saves, never in a dry run. Nothing
            // tries again by itself: the day must be reopened in SIS (or the date rule changed) before a person retries.
            var closed = SisPostingPlanner.ClosedDayText(saved, plan);
            return await FinishAsync(started, "Failed", closed ?? "SIS refused the expenses: " + SisPostingPlanner.RefusalText(saved, plan), plan, null);
        }

        // 6. posted: SIS's numbers, row by row
        var numbers = saved.Rows.Where(r => !string.IsNullOrWhiteSpace(r.Code)).ToDictionary(r => r.RowNumber, r => (r.Code!.Trim(), r.Id));
        var list = string.Join(", ", plan.SentRows.Select(r => numbers.TryGetValue(r.RowNo, out var n) ? n.Item1 : null).Where(n => n is not null));
        var when = plan.ExpenseDate is { } d ? $", dated {d:yyyy-MM-dd}" : string.Empty;
        var message = $"Posted to SIS: {(list.Length > 0 ? list : "the expenses")} ({Money(plan.TotalUsd)} USD{when}).";
        return await FinishAsync(started, "Posted", message, plan, numbers, list);
    }

    private static string Money(decimal amount) => amount.ToString("#,##0.00", CultureInfo.InvariantCulture);

    /// <summary>
    /// SIS holds posted expenses with this run's references (HRMS-RUN-{run}-{yyyyMM}-): an earlier attempt saved them and
    /// never heard SIS's answer. Posted, with what SIS holds, and nothing is sent again - BUT ONLY WHEN THEY ADD UP TO THIS
    /// RUN'S TOTAL (to the cent). Anything else is another run's expenses under a reference that came round again (run ids
    /// can be reused: a test reset, a renumbering, a test copy posting to a test SIS that kept earlier runs) or expenses
    /// changed in SIS: Failed, nothing sent, with a sentence to check them in SIS.
    /// </summary>
    /// <param name="preview">The rows as the map reads now: they name the HRMS branches of each reference found, and the total.</param>
    private async Task<SisPostOutcome> FoundAsync(SisPostingStarted started, IReadOnlyList<SisExpenseRow> found, SisPlan preview)
    {
        // in the order a direct posting lists them (the plan's rows), not SIS's list order (newest first)
        int Order(SisExpenseRow f) => preview.Rows.FirstOrDefault(r => string.Equals(r.Reference, f.Reference, StringComparison.OrdinalIgnoreCase))?.RowNo ?? int.MaxValue;
        found = found.OrderBy(Order).ThenBy(f => f.Number, StringComparer.Ordinal).ThenBy(f => f.Id).ToList();
        var numbers = string.Join(", ", found.Select(f => f.Number).Where(n => !string.IsNullOrWhiteSpace(n)));
        var total = found.Sum(f => f.Amount);
        var inUsd = found.All(f => f.CurrencyCode is null || string.Equals(f.CurrencyCode.Trim(), SisLinkDefaults.Currency, StringComparison.OrdinalIgnoreCase));
        if (!inUsd || Math.Abs(total - preview.TotalUsd) > 0.01m)
        {
            var held = inUsd ? $"{Money(total)} USD" : "amounts not in USD";
            return await FinishAsync(started, "Failed",
                $"SIS already has expenses with this run's reference ({(numbers.Length > 0 ? numbers : "no number")}: {held}) that do not match this run "
                + $"({Money(preview.TotalUsd)} USD). Nothing was sent. Check them in SIS: they may belong to an earlier run with the same number.", null, null);
        }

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
        var message = $"{AlreadyInSisStart}{(numbers.Length > 0 ? numbers : "the run's expenses")} (found by the run's reference; nothing new was sent).";
        // the date the expenses carry in SIS (one posting dates them all alike; the first one's otherwise)
        DateTime? date = found.Select(f => DateOnly.TryParseExact((f.ExpenseDate ?? string.Empty).Length >= 10 ? f.ExpenseDate![..10] : f.ExpenseDate,
                                                                  "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var d) ? d : (DateOnly?)null)
                              .FirstOrDefault(d => d is not null)?.ToDateTime(TimeOnly.MinValue);
        await FinishSafeAsync(started, "Posted", message, date, total, numbers, JsonSerializer.Serialize(rows, Json));
        return new SisPostOutcome("Posted", message, numbers);
    }

    private async Task<SisPostOutcome> FinishAsync(SisPostingStarted started, string status, string message, SisPlan? plan,
        IReadOnlyDictionary<int, (string Number, int? Id)>? numbers, string? expenseNumbers = null, int? retryAfterSeconds = null)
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
        await FinishSafeAsync(started, status, message, date, plan is null ? null : plan.TotalUsd, expenseNumbers, rowsJson, retryAfterSeconds);
        if (status != "Posted")
            log.LogWarning("SIS posting of payroll run {Run}, attempt {Attempt}: {Status}. {Message}", started.PayrollRunId, started.Attempt, status, message);
        else
            log.LogInformation("SIS posting of payroll run {Run}, attempt {Attempt}: {Message}", started.PayrollRunId, started.Attempt, message);
        return new SisPostOutcome(status, message, expenseNumbers);
    }

    private async Task FinishSafeAsync(SisPostingStarted started, string status, string message, DateTime? date, decimal? total, string? numbers, string? rowsJson,
        int? retryAfterSeconds = null)
    {
        try
        {
            await repo.FinishAsync(started.SisPostingId, status, message, date, total, numbers, rowsJson, retryAfterSeconds);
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
