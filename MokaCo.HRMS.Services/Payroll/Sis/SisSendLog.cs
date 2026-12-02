using Microsoft.Extensions.Logging;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Repository.Payroll;

namespace MokaCo.HRMS.Services.Payroll.Sis;

/// <summary>
/// THE SEND LOG (sis.SEND_LOG, script 133) as <see cref="SisClient"/> writes it around every POST of data to SIS. While the
/// script is not applied nothing is logged and the sends go on as before (a missing script never stops the posting);
/// any other failure to write the start row stops the send (<see cref="ISisSendLog.StartAsync"/>). Finishing never throws:
/// the send happened, and a row left unfinished reads "stopped before SIS answered".
/// </summary>
public sealed class SisSendLog(ISisSendsRepository repo, ILogger<SisSendLog>? log = null) : ISisSendLog
{
    public async Task<int?> StartAsync(SisSendContext context, bool dryRun, string host, string path, string requestJson)
    {
        try
        {
            return await repo.StartSendAsync(context.Kind, dryRun, host, path, requestJson,
                context.RunId, context.PostingId, context.BookingId, context.PaymentId, context.UserId);
        }
        catch (MissingScriptException)
        {
            return null;
        }
        catch (Exception ex)
        {
            log?.LogError(ex, "Could not write the SIS send log's row for a {Kind} send; nothing was sent to SIS", context.Kind);
            throw;
        }
    }

    public async Task FinishAsync(int sendId, string outcome, int? httpStatus, bool? saved, string? responseJson, string message)
    {
        try
        {
            await repo.FinishSendAsync(sendId, outcome, httpStatus, saved, responseJson, message);
        }
        catch (Exception ex)
        {
            log?.LogError(ex, "Could not finish SIS send log row {SendId} ({Outcome}); it reads as stopped before SIS answered", sendId, outcome);
        }
    }

    public async Task ErrorAsync(SisSendContext context, string message)
    {
        try
        {
            await repo.ErrorSendAsync(context.Kind, message, context.RunId, context.BookingId, context.PaymentId, context.UserId);
        }
        catch (MissingScriptException)
        {
            log?.LogWarning("SIS {Kind} send failed and the send log does not exist here (script 133): {Message}", context.Kind, message);
        }
        catch (Exception ex)
        {
            log?.LogError(ex, "Could not write the SIS send log's error row for a {Kind} send: {Message}", context.Kind, message);
        }
    }
}
