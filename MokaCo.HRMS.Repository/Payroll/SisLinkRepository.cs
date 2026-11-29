using System.Data;
using Dapper;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Common;

namespace MokaCo.HRMS.Repository.Payroll;

/// <summary>
/// Script 127, through its procedures only: the SIS link's settings and (encrypted) SIS user, the branch map, what a run
/// costs per branch, and the posting log. Nothing here can read the SIS password: the cipher is opened by the API alone.
/// </summary>
public interface ISisLinkRepository
{
    Task<SisLinkStore> GetLinkAsync();
    Task SaveLinkAsync(SisLinkSaveRequest settings, int? userId);
    Task SaveCredentialsAsync(byte[] cipher, int? userId);
    Task DeleteCredentialsAsync(int? userId);
    /// <summary>SIS refused the saved password (401 to the sign-in): no sign-in with it until the SIS user or the settings
    /// are saved again. Only while the link is still as it was read (the same cipher and settings); true when marked.</summary>
    Task<bool> MarkSignInRefusedAsync(byte[] cipher, DateTime? modifiedAtUtc);
    /// <param name="mapJson">[{ branchId, sisBranchId, sisBranchName }]</param>
    Task SaveBranchMapAsync(string mapJson, int? userId);

    Task<SisRunCosts> GetCostsAsync(int payrollRunId);

    Task<SisPostingStarted> StartAsync(int payrollRunId, string trigger, int? userId, string? baseUrl, string? companyRef);
    /// <param name="rowsJson">The rows of the attempt, as payroll.usp_SisPosting_Finish reads them; null = leave them.</param>
    /// <param name="retryAfterSeconds">A Failed attempt whose answer from SIS was lost: no new attempt for this long (SIS may still be saving it).</param>
    Task FinishAsync(int sisPostingId, string status, string? message, DateTime? expenseDate, decimal? totalUsd, string? expenseNumbers, string? rowsJson,
        int? retryAfterSeconds = null);
    Task<IReadOnlyList<SisPostingAttempt>> GetForRunAsync(int payrollRunId);
}

public class SisLinkRepository : ISisLinkRepository
{
    private const string Script = Scripts.SisPayrollPosting127;

    private readonly IDbConnectionFactory _factory;
    public SisLinkRepository(IDbConnectionFactory factory) => _factory = factory;

    public Task<SisLinkStore> GetLinkAsync()
        => MissingScriptException.GuardAsync(Script, "payroll.usp_SisLink_Get", async () =>
        {
            using var db = _factory.Create();
            using var sets = await db.QueryMultipleAsync("payroll.usp_SisLink_Get", commandType: CommandType.StoredProcedure);
            var link = await sets.ReadSingleOrDefaultAsync<SisLinkRow>() ?? new SisLinkRow();
            var branches = (await sets.ReadAsync<SisBranchMapRow>()).ToList();
            return new SisLinkStore(link, branches);
        });

    public Task SaveLinkAsync(SisLinkSaveRequest settings, int? userId)
        => MissingScriptException.GuardAsync(Script, "payroll.usp_SisLink_Save", async () =>
        {
            using var db = _factory.Create();
            await db.ExecuteAsync("payroll.usp_SisLink_Save", new
            {
                settings.Enabled,
                settings.BaseUrl,
                settings.CompanyRef,
                settings.CategoryName,
                settings.PaymentType,
                settings.DateRule,
                settings.DefaultSisBranchId,
                settings.DefaultSisBranchName,
                UserId = userId,
                settings.DatabaseKey,
            }, commandType: CommandType.StoredProcedure);
        });

    public Task SaveCredentialsAsync(byte[] cipher, int? userId)
        => MissingScriptException.GuardAsync(Script, "payroll.usp_SisLink_SaveCredentials", async () =>
        {
            using var db = _factory.Create();
            var args = new DynamicParameters(new { UserId = userId });
            args.Add("CredentialsCipher", cipher, DbType.Binary, size: 4000);
            await db.ExecuteAsync("payroll.usp_SisLink_SaveCredentials", args, commandType: CommandType.StoredProcedure);
        });

    public Task DeleteCredentialsAsync(int? userId)
        => MissingScriptException.GuardAsync(Script, "payroll.usp_SisLink_DeleteCredentials", async () =>
        {
            using var db = _factory.Create();
            await db.ExecuteAsync("payroll.usp_SisLink_DeleteCredentials", new { UserId = userId }, commandType: CommandType.StoredProcedure);
        });

    public Task<bool> MarkSignInRefusedAsync(byte[] cipher, DateTime? modifiedAtUtc)
        => MissingScriptException.GuardAsync(Script, "payroll.usp_SisLink_SignInRefused", async () =>
        {
            using var db = _factory.Create();
            var args = new DynamicParameters();
            args.Add("CredentialsCipher", cipher, DbType.Binary, size: 4000);
            args.Add("ModifiedAtUtc", modifiedAtUtc, DbType.DateTime2);       // DATETIME2 to the tick: the same moment it was read
            args.Add("Marked", dbType: DbType.Boolean, direction: ParameterDirection.Output);
            await db.ExecuteAsync("payroll.usp_SisLink_SignInRefused", args, commandType: CommandType.StoredProcedure);
            return args.Get<bool?>("Marked") == true;
        });

    public Task SaveBranchMapAsync(string mapJson, int? userId)
        => MissingScriptException.GuardAsync(Script, "payroll.usp_SisLink_SaveBranchMap", async () =>
        {
            using var db = _factory.Create();
            await db.ExecuteAsync("payroll.usp_SisLink_SaveBranchMap", new { MapJson = mapJson, UserId = userId },
                commandType: CommandType.StoredProcedure);
        });

    public Task<SisRunCosts> GetCostsAsync(int payrollRunId)
        => MissingScriptException.GuardAsync(Script, "payroll.usp_SisPosting_Costs", async () =>
        {
            using var db = _factory.Create();
            using var sets = await db.QueryMultipleAsync("payroll.usp_SisPosting_Costs", new { PayrollRunId = payrollRunId },
                commandType: CommandType.StoredProcedure);
            var header = await sets.ReadSingleOrDefaultAsync<SisRunHeader>();
            var branches = (await sets.ReadAsync<SisBranchCost>()).ToList();
            return new SisRunCosts(header, branches);
        });

    public Task<SisPostingStarted> StartAsync(int payrollRunId, string trigger, int? userId, string? baseUrl, string? companyRef)
        => MissingScriptException.GuardAsync(Script, "payroll.usp_SisPosting_Start", async () =>
        {
            using var db = _factory.Create();
            return await db.QuerySingleAsync<SisPostingStarted>("payroll.usp_SisPosting_Start", new
            {
                PayrollRunId = payrollRunId,
                Trigger = trigger,
                UserId = userId,
                BaseUrl = Cut(baseUrl, 200),
                CompanyRef = Cut(companyRef, 100),
            }, commandType: CommandType.StoredProcedure);
        });

    public Task FinishAsync(int sisPostingId, string status, string? message, DateTime? expenseDate, decimal? totalUsd, string? expenseNumbers, string? rowsJson,
        int? retryAfterSeconds = null)
        => MissingScriptException.GuardAsync(Script, "payroll.usp_SisPosting_Finish", async () =>
        {
            using var db = _factory.Create();
            await db.ExecuteAsync("payroll.usp_SisPosting_Finish", new
            {
                SisPostingId = sisPostingId,
                Status = status,
                Message = Cut(message, 2000),
                ExpenseDate = expenseDate?.Date,
                TotalUsd = totalUsd,
                ExpenseNumbers = Cut(expenseNumbers, 1000),
                RowsJson = rowsJson,
                RetryAfterSeconds = retryAfterSeconds,
            }, commandType: CommandType.StoredProcedure);
        });

    public Task<IReadOnlyList<SisPostingAttempt>> GetForRunAsync(int payrollRunId)
        => MissingScriptException.GuardAsync(Script, "payroll.usp_SisPosting_GetForRun", async () =>
        {
            using var db = _factory.Create();
            using var sets = await db.QueryMultipleAsync("payroll.usp_SisPosting_GetForRun", new { PayrollRunId = payrollRunId },
                commandType: CommandType.StoredProcedure);
            var attempts = (await sets.ReadAsync<SisPostingAttempt>()).ToList();
            var rows = (await sets.ReadAsync<SisPostingRowRecord>()).ToList();
            foreach (var attempt in attempts)
                attempt.Rows = rows.Where(r => r.SisPostingId == attempt.SisPostingId).OrderBy(r => r.RowNo).ToList();
            return (IReadOnlyList<SisPostingAttempt>)attempts;
        });

    private static string? Cut(string? value, int max) => value is null || value.Length <= max ? value : value[..max];
}
