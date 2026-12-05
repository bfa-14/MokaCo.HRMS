using System.Data;
using Dapper;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Common;

namespace MokaCo.HRMS.Repository.Payroll;

/// <summary>
/// Script 133, through its procedures only: the send log (one row per POST of data to SIS), the branch map with SIS's
/// codes, SIS's answer per row of a posting attempt, the payroll sweep and the summary of Settings > SIS link. Every call
/// throws <see cref="MissingScriptException"/> while the script is not applied, so a caller can carry on as before it.
/// </summary>
public interface ISisSendsRepository
{
    /// <returns>The new row's id.</returns>
    Task<int> StartSendAsync(string kind, bool dryRun, string? host, string? path, string? requestJson,
        int? runId, int? postingId, int? bookingId, int? paymentId, int? userId);
    Task FinishSendAsync(int sendId, string outcome, int? httpStatus, bool? saved, string? responseJson, string? message);
    /// <summary>A worker failure: a finished Error row with the sentence (no host: nothing was sent).</summary>
    Task ErrorSendAsync(string kind, string message, int? runId, int? bookingId, int? paymentId, int? userId);
    Task<IReadOnlyList<SisSendLogRow>> GetRecentSendsAsync(int take, int? runId, int? bookingId);
    Task<SisSendLogRow?> GetSendAsync(int sendId);

    Task<SisBranchMatchStore> GetBranchMapAsync();
    /// <param name="mapJson">[{ branchId, sisBranchId, sisBranchCode, sisBranchName, isHeadOffice }]</param>
    /// <param name="noBranch">"Employees with no branch go to"; ignored when <paramref name="setNoBranch"/> is false.</param>
    Task SaveBranchMapAsync(string mapJson, bool setNoBranch, SisBranchMatchItem? noBranch, int? userId);
    /// <summary>The staff of a run with no branch on the period's last day: their names.</summary>
    Task<IReadOnlyList<string>> GetNoBranchNamesAsync(int payrollRunId);

    /// <param name="resultsJson">[{ rowNo, sisAction, sisErrors, sisMessage }]</param>
    Task SetRowResultsAsync(int sisPostingId, string resultsJson);
    Task<IReadOnlyList<SisPostingRowResult>> GetRowResultsAsync(int payrollRunId);

    Task<IReadOnlyList<SisSweepDue>> GetSweepDueAsync(int take);
    Task<SisSummaryStore> GetSummaryAsync(int take);
}

public sealed class SisSendsRepository(IDbConnectionFactory factory) : ISisSendsRepository
{
    private const string Script = Scripts.SisSends133;

    public Task<int> StartSendAsync(string kind, bool dryRun, string? host, string? path, string? requestJson,
        int? runId, int? postingId, int? bookingId, int? paymentId, int? userId)
        => MissingScriptException.GuardAsync(Script, "sis.usp_SendLog_Start", async () =>
        {
            using var db = factory.Create();
            var args = new DynamicParameters(new
            {
                Kind = kind, DryRun = dryRun, Host = Cut(host, 200), Path = Cut(path, 200), RequestJson = requestJson,
                RunId = runId, PostingId = postingId, BookingId = bookingId, PaymentId = paymentId, UserId = userId,
            });
            args.Add("SendId", dbType: DbType.Int32, direction: ParameterDirection.Output);
            await db.ExecuteAsync("sis.usp_SendLog_Start", args, commandType: CommandType.StoredProcedure);
            return args.Get<int?>("SendId") ?? throw new InvalidOperationException("sis.usp_SendLog_Start gave no row id.");
        });

    public Task FinishSendAsync(int sendId, string outcome, int? httpStatus, bool? saved, string? responseJson, string? message)
        => MissingScriptException.GuardAsync(Script, "sis.usp_SendLog_Finish", async () =>
        {
            using var db = factory.Create();
            await db.ExecuteAsync("sis.usp_SendLog_Finish", new
            {
                SendId = sendId, Outcome = outcome, HttpStatus = httpStatus, Saved = saved,
                ResponseJson = Cut(responseJson, 64000), Message = Cut(message, 2000),
            }, commandType: CommandType.StoredProcedure);
        });

    public Task ErrorSendAsync(string kind, string message, int? runId, int? bookingId, int? paymentId, int? userId)
        => MissingScriptException.GuardAsync(Script, "sis.usp_SendLog_Error", async () =>
        {
            using var db = factory.Create();
            await db.ExecuteAsync("sis.usp_SendLog_Error", new
            {
                Kind = kind, Message = Cut(message, 2000), RunId = runId, BookingId = bookingId, PaymentId = paymentId, UserId = userId,
            }, commandType: CommandType.StoredProcedure);
        });

    public Task<IReadOnlyList<SisSendLogRow>> GetRecentSendsAsync(int take, int? runId, int? bookingId)
        => MissingScriptException.GuardAsync(Script, "sis.usp_SendLog_GetRecent", async () =>
        {
            using var db = factory.Create();
            var rows = await db.QueryAsync<SisSendLogRow>("sis.usp_SendLog_GetRecent", new { Take = take, RunId = runId, BookingId = bookingId },
                commandType: CommandType.StoredProcedure);
            return (IReadOnlyList<SisSendLogRow>)rows.ToList();
        });

    public Task<SisSendLogRow?> GetSendAsync(int sendId)
        => MissingScriptException.GuardAsync(Script, "sis.usp_SendLog_Get", async () =>
        {
            using var db = factory.Create();
            return await db.QuerySingleOrDefaultAsync<SisSendLogRow>("sis.usp_SendLog_Get", new { SendId = sendId },
                commandType: CommandType.StoredProcedure);
        });

    public Task<SisBranchMatchStore> GetBranchMapAsync()
        => MissingScriptException.GuardAsync(Script, "sis.usp_BranchMap_Get", async () =>
        {
            using var db = factory.Create();
            using var sets = await db.QueryMultipleAsync("sis.usp_BranchMap_Get", commandType: CommandType.StoredProcedure);
            var branches = (await sets.ReadAsync<SisBranchMatchRow>()).ToList();
            var noBranch = await sets.ReadSingleOrDefaultAsync<SisNoBranchRow>() ?? new SisNoBranchRow();
            return new SisBranchMatchStore(branches, noBranch);
        });

    public Task SaveBranchMapAsync(string mapJson, bool setNoBranch, SisBranchMatchItem? noBranch, int? userId)
        => MissingScriptException.GuardAsync(Script, "sis.usp_BranchMap_Save", async () =>
        {
            using var db = factory.Create();
            var chosen = noBranch is { SisBranchId: > 0 } ? noBranch : null;
            await db.ExecuteAsync("sis.usp_BranchMap_Save", new
            {
                MapJson = mapJson,
                SetNoBranch = setNoBranch,
                NoBranchSisBranchId = chosen?.SisBranchId,
                NoBranchSisBranchCode = chosen?.SisBranchCode,
                NoBranchSisBranchName = chosen?.SisBranchName,
                NoBranchIsHeadOffice = chosen?.IsHeadOffice,
                UserId = userId,
            }, commandType: CommandType.StoredProcedure);
        });

    public Task<IReadOnlyList<string>> GetNoBranchNamesAsync(int payrollRunId)
        => MissingScriptException.GuardAsync(Script, "sis.usp_PayrollNoBranch_Get", async () =>
        {
            using var db = factory.Create();
            var rows = await db.QueryAsync<(int EmployeeId, string FullName)>("sis.usp_PayrollNoBranch_Get", new { PayrollRunId = payrollRunId },
                commandType: CommandType.StoredProcedure);
            return (IReadOnlyList<string>)rows.Select(r => r.FullName).ToList();
        });

    public Task SetRowResultsAsync(int sisPostingId, string resultsJson)
        => MissingScriptException.GuardAsync(Script, "sis.usp_PostingRows_SetResults", async () =>
        {
            using var db = factory.Create();
            await db.ExecuteAsync("sis.usp_PostingRows_SetResults", new { SisPostingId = sisPostingId, ResultsJson = resultsJson },
                commandType: CommandType.StoredProcedure);
        });

    public Task<IReadOnlyList<SisPostingRowResult>> GetRowResultsAsync(int payrollRunId)
        => MissingScriptException.GuardAsync(Script, "sis.usp_PostingRows_GetResults", async () =>
        {
            using var db = factory.Create();
            var rows = await db.QueryAsync<SisPostingRowResult>("sis.usp_PostingRows_GetResults", new { PayrollRunId = payrollRunId },
                commandType: CommandType.StoredProcedure);
            return (IReadOnlyList<SisPostingRowResult>)rows.ToList();
        });

    public Task<IReadOnlyList<SisSweepDue>> GetSweepDueAsync(int take)
        => MissingScriptException.GuardAsync(Script, "sis.usp_PayrollSweep_GetDue", async () =>
        {
            using var db = factory.Create();
            var rows = await db.QueryAsync<SisSweepDue>("sis.usp_PayrollSweep_GetDue", new { Take = take }, commandType: CommandType.StoredProcedure);
            return (IReadOnlyList<SisSweepDue>)rows.ToList();
        });

    public Task<SisSummaryStore> GetSummaryAsync(int take)
        => MissingScriptException.GuardAsync(Script, "sis.usp_Summary_Get", async () =>
        {
            using var db = factory.Create();
            using var sets = await db.QueryMultipleAsync("sis.usp_Summary_Get", new { Take = take }, commandType: CommandType.StoredProcedure);
            var counts = await sets.ReadSingleOrDefaultAsync<SisSummaryCounts>() ?? new SisSummaryCounts();
            var runs = (await sets.ReadAsync<SisSummaryRun>()).ToList();
            var bookings = (await sets.ReadAsync<SisSummaryBooking>()).ToList();
            return new SisSummaryStore(counts, runs, bookings);
        });

    private static string? Cut(string? value, int max) => value is null || value.Length <= max ? value : value[..max];
}
