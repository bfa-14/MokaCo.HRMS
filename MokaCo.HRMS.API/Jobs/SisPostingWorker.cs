using MokaCo.HRMS.Services.Payroll.Sis;

namespace MokaCo.HRMS.Api.Jobs;

/// <summary>
/// POSTS EACH APPROVED PAYROLL RUN TO SIS, right after its approval committed (script 127).
///
/// The approval only puts the run in <see cref="ISisPostingQueue"/> and answers at once: locking payroll never waits for
/// SIS, and a SIS that is down, slow or refusing never undoes or blocks it. This worker then signs in to SIS and posts
/// the run (<see cref="ISisPostingService"/>), records how it went on the run's posting log, and wakes the run page.
///
/// FAILURE POLICY: nothing escapes. A posting that fails is a Failed attempt with SIS's own sentence, retried from the
/// run page; an exception that escaped ExecuteAsync would end the worker for the life of the process. A posting in
/// flight is not cancelled by a shutdown (SIS could save what HRMS never hears about): the host's own shutdown limit
/// ends it, and its attempt, left Pending, is closed by the next one, which looks in SIS first.
/// </summary>
public sealed class SisPostingWorker(ISisPostingQueue queue, IServiceScopeFactory scopes, ILiveNotifier live, ILogger<SisPostingWorker> log)
    : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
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
                log.LogError(ex, "SIS posting after the approval of payroll run {Run} could not run; the run page offers Post to SIS", next.PayrollRunId);
            }
            finally
            {
                queue.Done(next.PayrollRunId);
                await live.NotifyAsync("payroll");
            }
        }
    }
}
