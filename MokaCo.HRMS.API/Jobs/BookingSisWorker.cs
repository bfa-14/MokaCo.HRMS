using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Services.Booking.Sis;
using MokaCo.HRMS.Services.Payroll.Sis;

namespace MokaCo.HRMS.Api.Jobs;

/// <summary>
/// SENDS THE BOOKINGS TO SIS (script 133), every minute while "Send bookings to SIS" is on. It is a POLL, not a queue: each
/// round looks at the data itself (sis.usp_Bookings_Sync: bookings now confirmed, their payments, cancellations), so a
/// restart (every deploy) loses nothing and no live booking table or procedure needs a trigger. The rules are
/// <see cref="IBookingSisService"/>'s: the invoice once (SIS says "skip" to a booking it has), later payments once (a lost
/// answer is never sent again by itself), the cancel after the payments; 3 minutes after a lost answer, an hour after SIS's
/// "not found".
///
/// FAILURE POLICY, as the payroll worker: nothing escapes and nothing is ONLY a line in the server's log. Each send's outcome
/// is on its booking's row and in the send log; a failure of the round itself (the sign-in, the database) is an Error row of
/// the send log with the sentence - the same sentence at most once an hour, so a SIS that is down for a day does not fill
/// the log. A send in flight is not cancelled by a shutdown (CancellationToken.None); the next round picks up after it.
/// </summary>
public sealed class BookingSisWorker(IServiceScopeFactory scopes, ILiveNotifier live, ILogger<BookingSisWorker> log) : BackgroundService
{
    public static readonly TimeSpan Every = TimeSpan.FromMinutes(1);

    /// <summary>The same failure sentence is recorded in the send log at most this often.</summary>
    public static readonly TimeSpan SameErrorEvery = TimeSpan.FromHours(1);

    private string? _lastError;
    private DateTime _lastErrorAtUtc;
    private bool _missingScriptSaid;

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(30), stoppingToken);   // the database may still be waking after a restart
        }
        catch (OperationCanceledException)
        {
            return;
        }

        while (!stoppingToken.IsCancellationRequested)
        {
            await RoundAsync(stoppingToken);
            try
            {
                await Task.Delay(Every, stoppingToken);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }

    /// <summary>One round. Never throws.</summary>
    public async Task RoundAsync(CancellationToken stoppingToken)
    {
        try
        {
            using var scope = scopes.CreateScope();
            var sis = scope.ServiceProvider.GetRequiredService<IBookingSisService>();
            if (await sis.ProcessDueAsync(stoppingToken) > 0)
                await live.NotifyAsync("bookings");
            _lastError = null;
        }
        catch (MissingScriptException)
        {
            if (!_missingScriptSaid)
                log.LogInformation("Bookings are not sent to SIS on this database: docs/133_sis_sends_branches_bookings.sql is not applied");
            _missingScriptSaid = true;
        }
        catch (Exception ex)
        {
            // the sentence only, never the exception's data (it could quote a secret)
            var message = ex is SisException sisError
                ? $"Bookings could not be sent to SIS this time: {sisError.Message} The HRMS tries again in a minute."
                : $"The automatic send of bookings to SIS stopped on an unexpected error ({ex.GetType().Name}). The HRMS tries again in a minute.";
            log.LogError(ex, "The round of bookings sent to SIS failed; it tries again in a minute");
            var now = DateTime.UtcNow;
            if (message != _lastError || now - _lastErrorAtUtc > SameErrorEvery)
            {
                _lastError = message;
                _lastErrorAtUtc = now;
                await RecordAsync(message);
            }
        }
    }

    private async Task RecordAsync(string message)
    {
        try
        {
            using var scope = scopes.CreateScope();
            await scope.ServiceProvider.GetRequiredService<IBookingSisService>().RecordWorkerErrorAsync(message);
        }
        catch (Exception record)
        {
            log.LogError(record, "Could not record the failed round of bookings sent to SIS in the send log");
        }
    }
}
