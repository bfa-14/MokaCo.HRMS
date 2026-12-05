using System.Globalization;
using System.Text.Json;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Payroll;
using MokaCo.HRMS.Services.HR;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Services.Payroll.Sis;

/* ---- what Settings > SIS link > Branches is answered with (script 133) -------------------------------------------- */

/// <summary>A SIS branch as an HRMS branch is (or would be) matched with it.</summary>
/// <param name="FoundInSis">SIS listed it now; null when SIS was not read.</param>
/// <param name="SisIsActive">Whether it is active in SIS; null when unknown.</param>
public sealed record SisBranchMatchView(int SisBranchId, string? SisBranchCode, string? SisBranchName, bool IsHeadOffice, bool? FoundInSis, bool? SisIsActive);

/// <summary>An automatic match for an HRMS branch not matched yet: SIS's name or code equals the HRMS name (case and spaces ignored).</summary>
/// <param name="By">name | code.</param>
public sealed record SisBranchProposal(int SisBranchId, string? SisBranchCode, string? SisBranchName, bool IsHeadOffice, string By);

public sealed record SisHrmsBranchView(int BranchId, string Name, bool IsActive, SisBranchMatchView? Match, SisBranchProposal? Proposed, int EmployeeCount);

public sealed record SisBranchListItem(int Id, string? Code, string? Name, bool IsActive, bool IsHeadOffice, IReadOnlyList<int> MatchedBranchIds);

public sealed record SisMissingBranch(int Id, string? Code, string? Name);

/// <param name="SisSource">branches (GET /api/branches) | lookups (the SIS user lacks Branches.View) | null (SIS was not read).</param>
public sealed record SisBranchesView(
    IReadOnlyList<SisHrmsBranchView> HrmsBranches,
    IReadOnlyList<SisBranchListItem> SisBranches,
    string? SisSource,
    string? SisProblem,
    string? SisNote,
    string? Company,
    SisBranchMatchView? NoBranch,
    int EmployeesWithoutBranch,
    IReadOnlyList<SisMissingBranch> MissingInHrms);

public sealed record SisBroughtBranch(int BranchId, string Name, int SisBranchId, string? SisBranchCode);

public sealed record SisBringResult(bool Ok, string Message, IReadOnlyList<SisBroughtBranch> Created);

/// <summary>The automatic matching of HRMS branches with SIS branches. Pure, so every rule is tested.</summary>
public static class SisBranchMatching
{
    /// <summary>The text compared: without any space, upper case (invariant). Null when blank.</summary>
    public static string? Key(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        var key = new string(text.Where(c => !char.IsWhiteSpace(c)).ToArray()).ToUpperInvariant();
        return key.Length == 0 ? null : key;
    }

    /// <summary>
    /// The SIS branch an HRMS branch would be matched with: an ACTIVE SIS branch whose name (first) or code equals the HRMS
    /// branch's name, case and spaces ignored, when exactly one SIS branch does; null otherwise (none, or more than one).
    /// </summary>
    public static SisBranchProposal? Propose(string hrmsName, IReadOnlyList<SisBranchFull> sis)
    {
        var key = Key(hrmsName);
        if (key is null) return null;
        var active = sis.Where(b => b.IsActive).ToList();
        var byName = active.Where(b => Key(b.Name) == key).ToList();
        var byCode = active.Where(b => Key(b.Code) == key).ToList();
        var all = byName.Concat(byCode).DistinctBy(b => b.Id).ToList();
        if (all.Count != 1) return null;
        var hit = all[0];
        return new SisBranchProposal(hit.Id, hit.Code, hit.Name, hit.IsHeadOffice, byName.Any(b => b.Id == hit.Id) ? "name" : "code");
    }

    /// <summary>
    /// The SIS branches "Bring the branches from SIS" would create in HRMS: active, not the head office, matched with no HRMS
    /// branch, and whose name or code is no HRMS branch's name (case and spaces ignored).
    /// </summary>
    public static IReadOnlyList<SisBranchFull> Missing(IReadOnlyList<SisBranchFull> sis, IReadOnlyList<SisBranchMatchRow> hrms)
    {
        var matched = hrms.Where(h => h.SisBranchId is not null).Select(h => h.SisBranchId!.Value).ToHashSet();
        var names = hrms.Select(h => Key(h.BranchName)).OfType<string>().ToHashSet();
        return sis.Where(b => b.IsActive && !b.IsHeadOffice && !matched.Contains(b.Id)
                              && !(Key(b.Name) is { } n && names.Contains(n)) && !(Key(b.Code) is { } c && names.Contains(c)))
                  .OrderBy(b => b.Name, StringComparer.OrdinalIgnoreCase).ThenBy(b => b.Id).ToList();
    }
}

/// <summary>
/// SETTINGS > SIS LINK > BRANCHES (script 133, permission SIS_LINK_ADMIN): HRMS branches beside SIS's (GET /api/branches,
/// SIS's Branches.View; without it the SIS user's own branches from /api/expenses/lookups, said so), the saved matches,
/// automatic proposals, "Employees with no branch go to", and "Bring the branches from SIS".
/// </summary>
public interface ISisBranchesService
{
    Task<SisBranchesView> GetAsync(CancellationToken cancellationToken = default);
    Task<SisActionResult> SaveAsync(SisBranchesSaveRequest request, int userId);
    Task<SisBringResult> BringAsync(int userId, CancellationToken cancellationToken = default);
}

public sealed class SisBranchesService(ISisSendsRepository sends, SisLinkReader reader, ISisClientFactory clients, IBranchService branches)
    : ISisBranchesService
{
    public const string LookupsNote =
        "The SIS user needs Branches.View to see every SIS branch: only the branches it may post to are shown.";

    /// <summary>The longest name hr.usp_Branch_Create takes (NVARCHAR(100); a longer one would be cut without a word, trap 53).</summary>
    public const int MaxHrmsBranchName = 100;

    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    /// <param name="LinkProblem">The link itself stops every sign-in (Problem is the link's sentence); false: SIS refused.</param>
    private sealed record SisRead(IReadOnlyList<SisBranchFull> Branches, string? Source, string? Problem, string? Note, string? Company,
        bool LinkProblem = false);

    public async Task<SisBranchesView> GetAsync(CancellationToken cancellationToken = default)
    {
        var store = await sends.GetBranchMapAsync();
        var read = await ReadSisAsync(cancellationToken);
        return Shape(store, read);
    }

    private static SisBranchesView Shape(SisBranchMatchStore store, SisRead read)
    {
        var known = read.Source is not null;
        var byId = read.Branches.ToDictionary(b => b.Id);
        SisBranchMatchView View(int id, string? code, string? name, bool headOffice)
        {
            var hit = byId.GetValueOrDefault(id);
            return new SisBranchMatchView(id, hit?.Code ?? code, hit?.Name ?? name, hit?.IsHeadOffice ?? headOffice,
                known ? hit is not null : null, hit?.IsActive);
        }

        var hrms = store.Branches.Select(b => new SisHrmsBranchView(
            b.BranchId, b.BranchName, b.BranchIsActive,
            b.SisBranchId is { } id ? View(id, b.SisBranchCode, b.SisBranchName, b.SisIsHeadOffice) : null,
            b.SisBranchId is null && known ? SisBranchMatching.Propose(b.BranchName, read.Branches) : null,
            b.EmployeeCount)).ToList();
        var list = read.Branches
            .OrderByDescending(b => b.IsHeadOffice).ThenBy(b => b.Name, StringComparer.OrdinalIgnoreCase).ThenBy(b => b.Id)
            .Select(b => new SisBranchListItem(b.Id, b.Code, b.Name, b.IsActive, b.IsHeadOffice,
                store.Branches.Where(h => h.SisBranchId == b.Id).Select(h => h.BranchId).ToList()))
            .ToList();
        var nb = store.NoBranch;
        var noBranch = nb.DefaultSisBranchId is { } nid ? View(nid, nb.DefaultSisBranchCode, nb.DefaultSisBranchName, nb.DefaultSisIsHeadOffice) : null;
        var missing = known
            ? SisBranchMatching.Missing(read.Branches, store.Branches).Select(b => new SisMissingBranch(b.Id, b.Code, b.Name)).ToList()
            : [];
        return new SisBranchesView(hrms, list, read.Source, read.Problem, read.Note, read.Company, noBranch, nb.EmployeesWithoutBranch, missing);
    }

    /// <summary>SIS's branches: GET /api/branches; on its 403 the SIS user's own (lookups), said so; on any other failure none, with why.</summary>
    private async Task<SisRead> ReadSisAsync(CancellationToken cancellationToken)
    {
        var state = await reader.ReadAsync();
        if (state.Problem is not null) return new SisRead([], null, state.Problem, null, null, LinkProblem: true);

        var client = clients.Create(state.EffectiveUrl, state.Link.DatabaseKey);
        try
        {
            await reader.SignInAsync(client, state, cancellationToken);
            var company = client.Session?.Company?.Name;
            try
            {
                return new SisRead(await client.GetBranchesAsync(includeInactive: true, cancellationToken), "branches", null, null, company);
            }
            catch (SisException ex) when (ex.Kind == "Forbidden")
            {
                var lookups = await client.GetLookupsAsync(cancellationToken);
                var own = lookups.Branches.Select(b => new SisBranchFull { Id = b.Id, Code = b.Code, Name = b.Name, IsActive = true, IsHeadOffice = b.IsHeadOffice })
                    .ToList();
                return new SisRead(own, "lookups", null, LookupsNote, company);
            }
        }
        catch (SisException ex)
        {
            return new SisRead([], null, ex.Message, null, null);
        }
        finally
        {
            await client.SignOutAsync(CancellationToken.None);
        }
    }

    public async Task<SisActionResult> SaveAsync(SisBranchesSaveRequest request, int userId)
    {
        var items = (request.Items ?? []).Where(i => i.SisBranchId is not null).ToList();
        if (items.GroupBy(i => i.BranchId).Any(g => g.Count() > 1))
            throw new WorkflowException(400, "Each HRMS branch can be matched with one SIS branch only.");
        var all = items.Concat(request.NoBranch is { SisBranchId: not null } nb ? [nb] : []).ToList();
        if (all.Any(i => i.SisBranchId <= 0))
            throw new WorkflowException(400, "A SIS branch in the list is not a SIS branch. Read the SIS branches again.");
        if (all.Any(i => (i.SisBranchCode ?? string.Empty).Trim().Length > 50))
            throw new WorkflowException(400, "A SIS branch code can be at most 50 characters.");
        if (all.Any(i => (i.SisBranchName ?? string.Empty).Trim().Length > 200))
            throw new WorkflowException(400, "A SIS branch name can be at most 200 characters.");

        var json = JsonSerializer.Serialize(items.Select(i => new
        {
            branchId = i.BranchId,
            sisBranchId = i.SisBranchId,
            sisBranchCode = Blank(i.SisBranchCode),
            sisBranchName = Blank(i.SisBranchName),
            isHeadOffice = i.IsHeadOffice,
        }), Json);
        var noBranch = request.NoBranch is { SisBranchId: > 0 } chosen
            ? new SisBranchMatchItem { SisBranchId = chosen.SisBranchId, SisBranchCode = Blank(chosen.SisBranchCode), SisBranchName = Blank(chosen.SisBranchName), IsHeadOffice = chosen.IsHeadOffice }
            : null;
        await WorkflowSqlErrors.MapAsync(async () => { await sends.SaveBranchMapAsync(json, true, noBranch, userId); return true; });

        var count = items.Count switch
        {
            0 => "Saved: no HRMS branch is matched with SIS.",
            1 => "Saved: 1 HRMS branch is matched with SIS.",
            var n => $"Saved: {n} HRMS branches are matched with SIS.",
        };
        var where = noBranch is null
            ? " Employees with no branch: not chosen."
            : $" Employees with no branch go to {(noBranch.IsHeadOffice ? "Head office" : noBranch.SisBranchName ?? noBranch.SisBranchCode ?? $"SIS branch {noBranch.SisBranchId}")}.";
        return new SisActionResult(true, count + where);
    }

    public async Task<SisBringResult> BringAsync(int userId, CancellationToken cancellationToken = default)
    {
        var read = await ReadSisAsync(cancellationToken);
        if (read.Source is null)
            throw new WorkflowException(read.LinkProblem ? 409 : 502, read.Problem ?? "SIS's branches could not be read.");

        // read the HRMS side again right before creating: a branch made a moment ago is not made twice
        var store = await sends.GetBranchMapAsync();
        var missing = SisBranchMatching.Missing(read.Branches, store.Branches);
        if (missing.Count == 0)
            return new SisBringResult(true, "Nothing to bring: every active SIS branch already has an HRMS branch.", []);

        var created = new List<SisBroughtBranch>();
        var tooLong = new List<string>();
        foreach (var sis in missing)
        {
            var name = (sis.Name ?? sis.Code ?? string.Empty).Trim();
            if (name.Length == 0) continue;
            if (name.Length > MaxHrmsBranchName)
            {
                tooLong.Add(name);
                continue;
            }
            var id = await branches.CreateAsync(name);
            created.Add(new SisBroughtBranch(id, name, sis.Id, sis.Code));
        }

        if (created.Count > 0)
        {
            // the matches saved until now, and the new ones; "Employees with no branch go to" is left as it is
            var map = store.Branches.Where(b => b.SisBranchId is not null)
                .Select(b => new { branchId = b.BranchId, sisBranchId = b.SisBranchId, sisBranchCode = b.SisBranchCode, sisBranchName = b.SisBranchName, isHeadOffice = b.SisIsHeadOffice })
                .Concat(created.Select(c => new
                {
                    branchId = c.BranchId, sisBranchId = (int?)c.SisBranchId, sisBranchCode = c.SisBranchCode, sisBranchName = (string?)c.Name, isHeadOffice = false,
                }))
                .ToList();
            await WorkflowSqlErrors.MapAsync(async () => { await sends.SaveBranchMapAsync(JsonSerializer.Serialize(map, Json), false, null, userId); return true; });
        }

        var parts = new List<string>();
        if (created.Count > 0)
            parts.Add(created.Count == 1
                ? $"Created 1 HRMS branch from SIS and matched it: {created[0].Name}."
                : $"Created {created.Count} HRMS branches from SIS and matched them: {string.Join(", ", created.Select(c => c.Name))}.");
        foreach (var name in tooLong)
            parts.Add($"SIS's branch \"{Short(name)}\" has a name longer than {MaxHrmsBranchName.ToString(CultureInfo.InvariantCulture)} characters: add it in HRMS by hand.");
        if (created.Count == 0 && tooLong.Count > 0)
            throw new WorkflowException(409, string.Join(" ", parts));
        return new SisBringResult(true, string.Join(" ", parts), created);
    }

    private static string? Blank(string? text) => string.IsNullOrWhiteSpace(text) ? null : text.Trim();

    private static string Short(string text) => text.Length <= 60 ? text : text[..60] + "…";
}

/// <summary>Settings > SIS link: the last sends (sis.SEND_LOG) and what is not posted to SIS (script 133).</summary>
public sealed record SisSummaryRunView(int RunId, string What, string? RunType, string? PeriodYearMonth, DateTime? ApprovedAtUtc, string State, string Message, string Path);

public sealed record SisSummaryBookingView(int BookingId, string? BookingRef, string? State, string? Message, string Path);

public sealed record SisSummaryPart<T>(int Count, IReadOnlyList<T> Items);

public sealed record SisSummaryView(SisSummaryPart<SisSummaryRunView> PayrollRuns, SisSummaryPart<SisSummaryBookingView> Bookings, DateTime? Since);

public interface ISisSendsService
{
    Task<IReadOnlyList<SisSendView>> GetRecentAsync(int take, int? runId, int? bookingId);
    Task<SisSendView?> GetAsync(int sendId);
    Task<SisSummaryView> GetSummaryAsync();
}

public sealed class SisSendsService(ISisSendsRepository sends) : ISisSendsService
{
    public async Task<IReadOnlyList<SisSendView>> GetRecentAsync(int take, int? runId, int? bookingId)
    {
        var now = DateTime.UtcNow;
        return (await sends.GetRecentSendsAsync(Math.Clamp(take, 1, 100), runId, bookingId)).Select(r => SisSendViews.From(r, now)).ToList();
    }

    public async Task<SisSendView?> GetAsync(int sendId)
        => await sends.GetSendAsync(sendId) is { } row ? SisSendViews.From(row, DateTime.UtcNow, withBodies: true) : null;

    public async Task<SisSummaryView> GetSummaryAsync()
    {
        var store = await sends.GetSummaryAsync(50);
        var now = DateTime.UtcNow;
        var runs = store.Runs.Select(r =>
        {
            var state = r.LastStatus switch
            {
                "Failed" => SisPostingStates.Failed,
                "Skipped" => SisPostingStates.Skipped,
                "Pending" when r.LastStartedAtUtc is { } at && now - DateTime.SpecifyKind(at, DateTimeKind.Utc) < SisPostingService.StaleAfter => SisPostingStates.Sending,
                "Pending" => SisPostingStates.Failed,
                _ => SisPostingStates.NotSent,
            };
            var message = r.LastStatus switch
            {
                null => "Not sent to SIS yet.",
                "Pending" when state == SisPostingStates.Failed => SisPostingService.StoppedHalfWayMessage,
                _ => r.LastMessage ?? "Not sent to SIS yet.",
            };
            return new SisSummaryRunView(r.PayrollRunId, SisSendViews.RunWords(r.PeriodYearMonth ?? string.Empty, r.RunType), r.RunType, r.PeriodYearMonth,
                r.ApprovedAtUtc is { } a ? DateTime.SpecifyKind(a, DateTimeKind.Utc) : null, state, message,
                $"/payroll/runs/{r.PayrollRunId.ToString(CultureInfo.InvariantCulture)}");
        }).ToList();
        var bookings = store.Bookings.Select(b => new SisSummaryBookingView(b.BookingId, b.BookingRef, b.State, b.LastMessage,
            $"/bookings/list?booking={b.BookingId.ToString(CultureInfo.InvariantCulture)}")).ToList();
        return new SisSummaryView(new SisSummaryPart<SisSummaryRunView>(store.Counts.PayrollCount, runs),
            new SisSummaryPart<SisSummaryBookingView>(store.Counts.BookingCount, bookings),
            store.Counts.LinkSinceUtc is { } since ? DateTime.SpecifyKind(since, DateTimeKind.Utc) : null);
    }
}
