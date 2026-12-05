using MokaCo.HRMS.Services.Payroll.Sis;

namespace MokaCo.HRMS.Api.Jobs;

/// <summary>
/// POSTS EACH APPROVED PAYROLL RUN TO SIS, right after its approval committed (script 127).
///
/// The approval only puts the run in <see cref="ISisPostingQueue"/> and answers at once: locking payroll never waits for
/// SIS, and a SIS that is down, slow or refusing never undoes or blocks it. This worker then signs in to SIS and posts
/// the run (<see cref="ISisPostingService"/>), records how it went on the run's posting log, and wakes the run page.
///
/// THE SWEEP (script 133): the queue lives in memory, so a restart of the API (every deploy) lost what was waiting. At
/// start and every 5 minutes the worker posts the approved runs that have no posting attempt at all and were approved
/// after script 133 first ran (never an older run: it may have been entered in SIS by hand; it keeps "Send again").
///
/// FAILURE POLICY: nothing escapes, and nothing is ONLY a line in the server's log. A posting that fails is a Failed
/// attempt with SIS's own sentence, sent again from the run page; a failure around it (the database, a bug) is an Error
/// row of the SIS send log with the sentence. An exception that escaped ExecuteAsync would end the worker for the life of
/// the process. A posting in flight is not cancelled by a shutdown (SIS could save what HRMS never hears about): the
/// host's own shutdown limit ends it, and its attempt, left Pending, is closed by the next one, which looks in SIS first.
/// </summary>
public sealed class SisPostingWorker(ISisPostingQueue queue, IServiceScopeFactory scopes, ILiveNotifier live, ILogger<SisPostingWorker> log)
    : BackgroundService
{
    /// <summary>How often the sweep looks for approved runs with no posting attempt.</summary>
    public static readonly TimeSpan SweepEvery = TimeSpan.FromMinutes(5);

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        var sweep = SweepLoopAsync(stoppingToken);
        await QueueLoopAsync(stoppingToken);
        await sweep;
    }

    private async Task QueueLoopAsync(CancellationToken stoppingToken)
    {
        while (!stoppingToken.IsCancellationRequested)
        {
            (int PayrollRunId, int? UserId) next;
            try
            {
                next = await queue.DequeueAsync(stoppingToken);
            }
            catch (OperationCanceledException)
            {
                return;
            }

            try
            {
                using var scope = scopes.CreateScope();
                var posting = scope.ServiceProvider.GetRequiredService<ISisPostingService>();
                var outcome = await posting.PostAsync(next.PayrollRunId, next.UserId, SisTriggers.Approve, CancellationToken.None);
                log.LogInformation("SIS posting after the approval of payroll run {Run}: {Status}", next.PayrollRunId, outcome.Status);
            }
            catch (Exception ex)
            {
                log.LogError(ex, "SIS posting after the approval of payroll run {Run} could not run; the run page offers Send again", next.PayrollRunId);
                await RecordAsync(next.PayrollRunId, null, ex);          // automatic: the send log names no user
            }
            finally
            {
                queue.Done(next.PayrollRunId);
                await live.NotifyAsync("payroll");
            }
        }
    }

    /// <summary>At start, then every <see cref="SweepEvery"/>: the approved runs the queue lost (script 133).</summary>
    private async Task SweepLoopAsync(CancellationToken stoppingToken)
    {
        // a short pause at start: the approvals queued just before a restart are gone, and the database may still be waking
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(20), stoppingToken);
        }
        catch (OperationCanceledException)
        {
            return;
        }

        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                using var scope = scopes.CreateScope();
                var posting = scope.ServiceProvider.GetRequiredService<ISisPostingService>();
                if (await posting.SweepAsync(stoppingToken) > 0)
                    await live.NotifyAsync("payroll");
            }
            catch (Exception ex)
            {
                // the sweep itself failed (the database): it tries again at the next round; each run's failure is recorded by the sweep
                log.LogError(ex, "The SIS sweep of approved payroll runs could not run; it tries again in {Minutes} minutes", SweepEvery.TotalMinutes);
            }

            try
            {
                await Task.Delay(SweepEvery, stoppingToken);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }

    /// <summary>A failure around a posting, in the SIS send log (never only a log line). Never throws.</summary>
    private async Task RecordAsync(int payrollRunId, int? userId, Exception ex)
    {
        try
        {
            using var scope = scopes.CreateScope();
            var posting = scope.ServiceProvider.GetRequiredService<ISisPostingService>();
            await posting.RecordWorkerErrorAsync(payrollRunId, userId, SisPostingService.WorkerErrorMessage(ex));
        }
        catch (Exception record)
        {
            log.LogError(record, "Could not record the failed SIS posting of payroll run {Run} in the send log", payrollRunId);
        }
    }
}
