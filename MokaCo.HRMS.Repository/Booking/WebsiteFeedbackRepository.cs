using System.Data;
using Dapper;
using MokaCo.HRMS.Model.Booking;
using MokaCo.HRMS.Repository.Common;

namespace MokaCo.HRMS.Repository.Booking;

/// <summary>
/// Table feedback from the website (script 132), through booking.usp_WebsiteFeedback_* only. A refusal (the day limit,
/// stars out of range) travels as SqlException 50000 with its sentence; a database without the script throws
/// <see cref="MissingScriptException"/>.
/// </summary>
public interface IWebsiteFeedbackRepository
{
    /// <summary>Stores one feedback and queues its mail to every address of FeedbackEmailTo, in one transaction.</summary>
    Task<WebsiteFeedbackAdded> AddAsync(int stars, string? text, string source, string ipHash, string subject, string body);

    /// <summary>A period of Beirut days, both included: the rows (newest first, at most <paramref name="maxRows"/>), the summary, every source.</summary>
    Task<WebsiteFeedbackList> GetListAsync(DateTime fromDate, DateTime toDate, string? source, int? stars, int maxRows);
}

public sealed class WebsiteFeedbackRepository : IWebsiteFeedbackRepository
{
    private readonly IDbConnectionFactory _factory;
    public WebsiteFeedbackRepository(IDbConnectionFactory factory) => _factory = factory;

    private static Task<T> Guard<T>(string procedure, Func<Task<T>> call)
        => MissingScriptException.GuardAsync(Scripts.WebsiteFeedback132, procedure, call);

    public Task<WebsiteFeedbackAdded> AddAsync(int stars, string? text, string source, string ipHash, string subject, string body)
        => Guard("booking.usp_WebsiteFeedback_Add", async () =>
        {
            using var db = _factory.Create();
            return await db.QuerySingleAsync<WebsiteFeedbackAdded>(
                "booking.usp_WebsiteFeedback_Add", AddParameters(stars, text, source, ipHash, subject, body), commandType: CommandType.StoredProcedure);
        });

    public Task<WebsiteFeedbackList> GetListAsync(DateTime fromDate, DateTime toDate, string? source, int? stars, int maxRows)
        => Guard("booking.usp_WebsiteFeedback_GetList", async () =>
        {
            using var db = _factory.Create();
            using var grid = await db.QueryMultipleAsync(
                "booking.usp_WebsiteFeedback_GetList",
                new { FromDate = fromDate.Date, ToDate = toDate.Date, Source = source, Stars = stars, MaxRows = maxRows },
                commandType: CommandType.StoredProcedure);
            return await ReadListAsync(grid);
        });

    /// <summary>The procedure's parameters, typed as its own (the address key is CHAR(64)). Public for the database tests.</summary>
    public static DynamicParameters AddParameters(int stars, string? text, string source, string ipHash, string subject, string body)
    {
        var p = new DynamicParameters();
        p.Add("Stars", stars);
        p.Add("Text", text, DbType.String, size: 1000);
        p.Add("Source", source, DbType.String, size: 40);
        p.Add("IpHash", ipHash, DbType.AnsiStringFixedLength, size: 64);
        p.Add("Subject", subject, DbType.String, size: 200);
        p.Add("Body", body, DbType.String, size: -1);
        return p;
    }

    /// <summary>The list's three result sets, in order; every instant marked UTC so it leaves with its Z. Public for the database tests.</summary>
    public static async Task<WebsiteFeedbackList> ReadListAsync(SqlMapper.GridReader grid)
    {
        var items = (await grid.ReadAsync<WebsiteFeedbackRow>()).ToList();
        foreach (var item in items)
            item.CreatedUtc = DateTime.SpecifyKind(item.CreatedUtc, DateTimeKind.Utc);
        var summary = await grid.ReadSingleAsync<WebsiteFeedbackSummary>();
        var sources = (await grid.ReadAsync<string>()).ToList();
        return new WebsiteFeedbackList(items, summary, sources);
    }
}
