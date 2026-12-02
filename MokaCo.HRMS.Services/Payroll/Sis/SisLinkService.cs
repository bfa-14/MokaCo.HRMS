using System.Diagnostics;
using System.Globalization;
using System.Text.Json;
using Microsoft.Extensions.Logging;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Repository.Payroll;
using MokaCo.HRMS.Services.Booking.Payments;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Services.Payroll.Sis;

/// <summary>
/// THE SIS USER'S E-MAIL AND PASSWORD, encrypted exactly like the payment gateways' keys (script 119): AES-256-GCM with
/// a key derived from this server's own signing key, bound to "sis:link" so no other blob can be moved into its place.
/// A database copy restored on another server cannot open it (the test side never inherits the live SIS user).
/// </summary>
public static class SisCredentials
{
    private const string Purpose = "sis";
    private const string Slot = "link";
    private const string EmailField = "email";
    private const string PasswordField = "password";

    public static byte[] Protect(GatewayKeyProtector protector, string email, string password)
        => protector.Protect(Purpose, Slot, new Dictionary<string, string> { [EmailField] = email, [PasswordField] = password });

    /// <summary>Null when nothing is saved, or when it cannot be opened on this server.</summary>
    public static (string Email, string Password)? Open(GatewayKeyProtector protector, byte[]? cipher)
    {
        if (cipher is null || cipher.Length == 0) return null;
        var fields = protector.Unprotect(Purpose, Slot, cipher);
        return fields is not null && fields.TryGetValue(EmailField, out var email) && fields.TryGetValue(PasswordField, out var password)
               && !string.IsNullOrWhiteSpace(email) && !string.IsNullOrEmpty(password)
            ? (email, password)
            : null;
    }
}

/// <summary>The link as it stands right now, with the SIS user opened (never shown) and what stops it from working.</summary>
public sealed record SisLinkState(
    SisLinkRow Link,
    IReadOnlyList<SisBranchMapRow> Branches,
    string EffectiveUrl,
    string DefaultUrl,
    (string Email, string Password)? Credentials,
    bool CredentialsUnreadable,
    string? Problem,
    string? ProblemCode = null,
    SisBranchMatchStore? Matches = null)
{
    /// <summary>
    /// The map as the planner reads it: with script 133, SIS's code and head-office flag saved with each match
    /// (sis.usp_BranchMap_Get); before it, the map of payroll.usp_SisLink_Get (names only).
    /// </summary>
    public SisPlanSettings PlanSettings => new(Link.CategoryName, Link.PaymentType, Link.DateRule, NoBranch, Map);

    /// <summary>"Employees with no branch go to" (the link's default SIS branch): only for staff with no branch.</summary>
    public SisMatch? NoBranch => Matches is { NoBranch: var m }
        ? (m.DefaultSisBranchId is { } id ? new SisMatch(id, m.DefaultSisBranchCode, m.DefaultSisBranchName ?? Link.DefaultSisBranchName, m.DefaultSisIsHeadOffice) : null)
        : (Link.DefaultSisBranchId is { } d ? new SisMatch(d, null, Link.DefaultSisBranchName) : null);

    public IReadOnlyDictionary<int, SisMatch> Map => Matches is not null
        ? Matches.Branches.Where(b => b.SisBranchId is not null)
                 .ToDictionary(b => b.BranchId, b => new SisMatch(b.SisBranchId!.Value, b.SisBranchCode, b.SisBranchName, b.SisIsHeadOffice))
        : Branches.Where(b => b.SisBranchId is not null)
                  .ToDictionary(b => b.BranchId, b => new SisMatch(b.SisBranchId!.Value, null, b.SisBranchName));
}

/// <summary>Reads the link and tells what stops it from signing in to SIS (the same reading for the settings page and a posting).</summary>
public sealed class SisLinkReader(ISisLinkRepository repo, GatewayKeyProtector protector, SisServerFacts server, ILogger<SisLinkReader>? log = null,
    ISisSendsRepository? sends = null)
{
    public bool Production => server.Production;

    /// <summary>SIS runs on this computer: its name is pinned to 127.0.0.1 (the "sis" HTTP client's handler).</summary>
    public bool SameServer => server.SameServer;

    /// <summary>What stops every sign-in after SIS refused the saved password.</summary>
    public static string SignInRefusedProblem(DateTime refusedAtUtc) => string.Create(CultureInfo.InvariantCulture,
        $"SIS refused the saved SIS user's password on {refusedAtUtc:yyyy-MM-dd HH:mm} UTC. {SisClient.PasswordRefusedAdvice}");

    /// <summary>
    /// Signs in with the saved SIS user, ONCE. A refused password (401), or the SIS user locked for too many wrong ones
    /// (429 to the sign-in itself), is marked at once (payroll.usp_SisLink_SignInRefused):
    /// from then on nothing signs in with it - neither the worker after an approval, nor Retry, nor Test connection - until
    /// the SIS user or the settings are saved again, since 5 wrong passwords in a row lock the SIS account for 15 minutes.
    /// </summary>
    public async Task SignInAsync(ISisClient client, SisLinkState state, CancellationToken cancellationToken)
    {
        try
        {
            await client.SignInAsync(state.Link.CompanyRef!, state.Credentials!.Value.Email, state.Credentials.Value.Password, cancellationToken);
        }
        catch (SisException ex) when (ex.Kind is "PasswordRefused" or "LockedOut")
        {
            if (state.Link.CredentialsCipher is { Length: > 0 } cipher)
            {
                try
                {
                    await repo.MarkSignInRefusedAsync(cipher, state.Link.ModifiedAtUtc);
                }
                catch (Exception mark)
                {
                    // The refusal itself is what the person must read; it is still reported.
                    log?.LogError(mark, "Could not record that SIS refused the saved SIS user's password");
                }
            }
            throw;
        }
    }

    public async Task<SisLinkState> ReadAsync()
    {
        var store = await repo.GetLinkAsync();
        var link = store.Link;
        var (url, addressProblem) = SisAddress.Normalize(link.BaseUrl);
        var effective = url ?? server.DefaultUrl;
        var credentials = SisCredentials.Open(protector, link.CredentialsCipher);
        var unreadable = link.CredentialsCipher is { Length: > 0 } && credentials is null;

        var guard = SisAddress.Guard(server.Production, effective);
        var keyProblem = SisDatabaseKey.Normalize(link.DatabaseKey).Problem;
        var (problem, code) = addressProblem is not null ? (addressProblem, SisProblemCodes.Address)
            : guard is not null ? (guard, SisProblemCodes.LiveFromTest)
            : keyProblem is not null ? (keyProblem, SisProblemCodes.DatabaseKey)
            : link.CredentialsCipher is null or { Length: 0 } ? ("The SIS user's e-mail and password are not saved. Enter them on the SIS link page.", SisProblemCodes.NoUser)
            : unreadable ? ("The saved SIS user cannot be opened on this server (it was saved on another one). Enter the e-mail and password again.", SisProblemCodes.UserUnreadable)
            : string.IsNullOrWhiteSpace(link.CompanyRef) ? ("The SIS company is not set. Enter its id or code on the SIS link page.", SisProblemCodes.NoCompany)
            : link.SignInRefusedAtUtc is { } refused ? (SignInRefusedProblem(refused), SisProblemCodes.SignInRefused)
            : ((string?)null, (string?)null);
        return new SisLinkState(link, store.Branches, effective, server.DefaultUrl, credentials, unreadable, problem, code, await MatchesAsync());
    }

    /// <summary>The map with SIS's codes (script 133); null while the script is not applied (the older map is used).</summary>
    private async Task<SisBranchMatchStore?> MatchesAsync()
    {
        if (sends is null) return null;
        try
        {
            return await sends.GetBranchMapAsync();
        }
        catch (MissingScriptException)
        {
            return null;
        }
    }
}

/// <summary>Which problem stops the link (SisLinkState.Problem): the settings page words some of them itself ("below").</summary>
public static class SisProblemCodes
{
    public const string Address = "address";
    public const string LiveFromTest = "liveFromTest";
    public const string DatabaseKey = "databaseKey";
    public const string NoUser = "noUser";
    public const string UserUnreadable = "userUnreadable";
    public const string NoCompany = "noCompany";
    public const string SignInRefused = "signInRefused";
}

/* ---- what the settings page is answered with --------------------------------------------------------------- */

/// <summary>Settings > SIS link. NEVER THE SIS USER: only whether one is saved, by whom and when.</summary>
/// <param name="DatabaseKey">One of SIS's testing-site databases (X-SIS-Database); null = none.</param>
/// <param name="SameServer">SIS is reached on this computer (127.0.0.1) under its own name: the server's setting Sis:SameServer.</param>
/// <param name="SignInRefusedAtUtc">SIS refused the saved password then: no sign-in until the SIS user or the settings are saved again.</param>
/// <param name="ProblemCode">Which problem <paramref name="Problem"/> is (<see cref="SisProblemCodes"/>); null with none.</param>
public sealed record SisLinkView(
    bool Enabled,
    string? BaseUrl,
    string DefaultUrl,
    string EffectiveUrl,
    string? CompanyRef,
    string CategoryName,
    string PaymentType,
    string DateRule,
    int? DefaultSisBranchId,
    string? DefaultSisBranchName,
    bool CredentialsSaved,
    bool CredentialsUnreadable,
    DateTime? CredentialsAtUtc,
    string? CredentialsBy,
    DateTime? ModifiedAtUtc,
    string? ModifiedBy,
    bool Production,
    string? Problem,
    IReadOnlyList<SisBranchMapRow> Branches,
    string? DatabaseKey,
    bool SameServer,
    DateTime? SignInRefusedAtUtc,
    string? ProblemCode = null);

public sealed record SisActionResult(bool Ok, string Message);

/// <summary>One step of "Test connection": ok | warn | fail, in a sentence.</summary>
public sealed record SisTestStep(string Step, string Outcome, string Message);

public sealed record SisTestResult(bool Ok, IReadOnlyList<SisTestStep> Steps, IReadOnlyList<SisBranch> SisBranches, long Milliseconds);

public sealed record SisBranchesResult(IReadOnlyList<SisBranch> Branches, string? Company);

/// <summary>
/// SETTINGS > SIS LINK (permission SIS_LINK_ADMIN): the switch, where SIS is, which company, the SIS user (typed once,
/// stored encrypted, never shown again), the category, payment type and date rule, the branch map - and "Test
/// connection", which signs in, reads SIS's lists and has SIS check a sample expense of 1.00 USD without saving it.
/// Every piece of work that signs in to SIS signs out at its end (each sign-in is a 7-day session in SIS).
/// </summary>
public interface ISisLinkService
{
    Task<SisLinkView> GetAsync();
    Task<SisActionResult> SaveAsync(SisLinkSaveRequest request, int userId);
    Task<SisActionResult> SaveCredentialsAsync(SisCredentialsRequest request, int userId);
    Task<SisActionResult> DeleteCredentialsAsync(int userId);
    Task<SisActionResult> SaveBranchMapAsync(SisBranchMapRequest request, int userId);
    /// <param name="userId">Who pressed "Test connection" (for the send log of its sample check).</param>
    Task<SisTestResult> TestAsync(CancellationToken cancellationToken = default, int? userId = null);
    Task<SisBranchesResult> GetSisBranchesAsync(CancellationToken cancellationToken = default);
}

public sealed class SisLinkService(
    ISisLinkRepository repo, SisLinkReader reader, GatewayKeyProtector protector, ISisClientFactory clients,
    ISisSendsRepository? sends = null, ISisSendLog? sendLog = null) : ISisLinkService
{
    public const string SampleReference = "HRMS-TEST";

    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    public async Task<SisLinkView> GetAsync()
    {
        var state = await reader.ReadAsync();
        var link = state.Link;
        return new SisLinkView(
            link.Enabled, SisAddress.Normalize(link.BaseUrl).Url ?? link.BaseUrl, state.DefaultUrl, state.EffectiveUrl, link.CompanyRef,
            link.CategoryName, link.PaymentType, link.DateRule, link.DefaultSisBranchId, link.DefaultSisBranchName,
            link.CredentialsCipher is { Length: > 0 }, state.CredentialsUnreadable, link.CredentialsAtUtc, link.CredentialsBy,
            link.ModifiedAtUtc, link.ModifiedBy, reader.Production, state.Problem, state.Branches,
            SisDatabaseKey.Normalize(link.DatabaseKey).Key ?? link.DatabaseKey, reader.SameServer, link.SignInRefusedAtUtc, state.ProblemCode);
    }

    public async Task<SisActionResult> SaveAsync(SisLinkSaveRequest request, int userId)
    {
        var (url, problem) = SisAddress.Normalize(request.BaseUrl);
        if (problem is not null) throw new WorkflowException(400, problem);
        if (url is not null && SisAddress.Guard(reader.Production, url) is { } guard) throw new WorkflowException(400, guard);
        if ((request.CompanyRef ?? string.Empty).Trim().Length > 100) throw new WorkflowException(400, "The SIS company can be at most 100 characters.");
        if ((request.CategoryName ?? string.Empty).Trim().Length > 100) throw new WorkflowException(400, "The category can be at most 100 characters.");
        var (key, keyProblem) = SisDatabaseKey.Normalize(request.DatabaseKey);
        if (keyProblem is not null) throw new WorkflowException(400, keyProblem);

        request.BaseUrl = url;
        request.DatabaseKey = key;
        // Script 133: "Employees with no branch go to" (the default SIS branch) is saved with the branch matches (PUT
        // /api/sis/branches), never here: the stored choice is kept whatever the body says.
        var stored = (await repo.GetLinkAsync()).Link;
        request.DefaultSisBranchId = stored.DefaultSisBranchId;
        request.DefaultSisBranchName = stored.DefaultSisBranchName;
        await WorkflowSqlErrors.MapAsync(async () => { await repo.SaveLinkAsync(request, userId); return true; });
        return new SisActionResult(true, request.Enabled
            ? "Saved. The SIS link is on: each approved payroll run is posted to SIS."
            : "Saved. The SIS link is off: approved payroll runs are not sent to SIS.");
    }

    public async Task<SisActionResult> SaveCredentialsAsync(SisCredentialsRequest request, int userId)
    {
        var email = (request.Email ?? string.Empty).Trim();
        var password = request.Password ?? string.Empty;
        if (email.Length == 0 || !email.Contains('@') || email.Length > 200)
            throw new WorkflowException(400, "Enter the SIS user's e-mail.");
        if (password.Length == 0 || password.Length > 200)
            throw new WorkflowException(400, "Enter the SIS user's password.");

        await WorkflowSqlErrors.MapAsync(async () => { await repo.SaveCredentialsAsync(SisCredentials.Protect(protector, email, password), userId); return true; });
        return new SisActionResult(true, "The SIS user is saved (encrypted). Press \"Test connection\" to try it.");
    }

    public async Task<SisActionResult> DeleteCredentialsAsync(int userId)
    {
        await WorkflowSqlErrors.MapAsync(async () => { await repo.DeleteCredentialsAsync(userId); return true; });
        return new SisActionResult(true, "The SIS user is removed, and the SIS link is off.");
    }

    public async Task<SisActionResult> SaveBranchMapAsync(SisBranchMapRequest request, int userId)
    {
        var items = (request.Items ?? [])
            .Where(i => i.SisBranchId is > 0)
            .Select(i => new { branchId = i.BranchId, sisBranchId = i.SisBranchId, sisBranchName = Cut(i.SisBranchName?.Trim(), 200) })
            .ToList();
        if (items.GroupBy(i => i.branchId).Any(g => g.Count() > 1))
            throw new WorkflowException(400, "Each HRMS branch can be given one SIS branch only.");

        // Script 133: through the map with SIS's codes, keeping the code saved for a row whose SIS branch did not change
        // (this older request has no codes); the "no branch" choice is left as it is.
        var saved = false;
        if (sends is not null)
        {
            try
            {
                var current = (await sends.GetBranchMapAsync()).Branches.Where(b => b.SisBranchId is not null).ToDictionary(b => b.BranchId);
                var withCodes = items.Select(i => new
                {
                    i.branchId, i.sisBranchId, sisBranchName = i.sisBranchName,
                    sisBranchCode = current.TryGetValue(i.branchId, out var c) && c.SisBranchId == i.sisBranchId ? c.SisBranchCode : null,
                    isHeadOffice = current.TryGetValue(i.branchId, out var h) && h.SisBranchId == i.sisBranchId && h.SisIsHeadOffice,
                }).ToList();
                await WorkflowSqlErrors.MapAsync(async () => { await sends.SaveBranchMapAsync(JsonSerializer.Serialize(withCodes, Json), false, null, userId); return true; });
                saved = true;
            }
            catch (MissingScriptException)
            {
                // before script 133: the older map
            }
        }
        if (!saved)
            await WorkflowSqlErrors.MapAsync(async () => { await repo.SaveBranchMapAsync(JsonSerializer.Serialize(items, Json), userId); return true; });
        return new SisActionResult(true, items.Count == 1 ? "Saved: 1 HRMS branch has a SIS branch." : $"Saved: {items.Count} HRMS branches have a SIS branch.");
    }

    public async Task<SisBranchesResult> GetSisBranchesAsync(CancellationToken cancellationToken = default)
    {
        var state = await reader.ReadAsync();
        if (state.Problem is not null) throw new WorkflowException(409, state.Problem);
        var client = clients.Create(state.EffectiveUrl, state.Link.DatabaseKey);
        try
        {
            await reader.SignInAsync(client, state, cancellationToken);
            var lookups = await client.GetLookupsAsync(cancellationToken);
            return new SisBranchesResult(lookups.Branches.OrderBy(b => b.Name, StringComparer.OrdinalIgnoreCase).ToList(), client.Session?.Company?.Name);
        }
        catch (SisException ex)
        {
            throw new WorkflowException(502, ex.Message);
        }
        finally
        {
            await client.SignOutAsync(CancellationToken.None);
        }
    }

    /// <summary>
    /// Sign in, the module and the permissions, SIS's lists (branches, the category, USD), the working day, and a dry run
    /// of a 1.00 USD sample expense - no expense is saved in SIS. With the date rule "last day of the month", a second
    /// sample dated the last day of the month before SIS's working day shows whether SIS takes an earlier day from this
    /// user (back-dating); SIS checks closed days only when it really saves, never in a dry run. Works with the link off,
    /// so it can be set up first.
    /// </summary>
    public async Task<SisTestResult> TestAsync(CancellationToken cancellationToken = default, int? userId = null)
    {
        var clock = Stopwatch.StartNew();
        var steps = new List<SisTestStep>();
        IReadOnlyList<SisBranch> branches = [];
        var state = await reader.ReadAsync();
        SisTestResult Done() => new(steps.All(s => s.Outcome != "fail"), steps, branches, clock.ElapsedMilliseconds);

        if (state.Problem is not null)
        {
            steps.Add(new SisTestStep("settings", "fail", state.Problem));
            return Done();
        }

        var client = clients.Create(state.EffectiveUrl, state.Link.DatabaseKey, sendLog);
        try
        {
            branches = await TestWithAsync(client, state, steps, userId, cancellationToken);
        }
        finally
        {
            await client.SignOutAsync(CancellationToken.None);
        }
        return Done();
    }

    /// <summary>The steps of <see cref="TestAsync"/> once the link reads well; returns SIS's branches (empty when it never got there).</summary>
    private async Task<IReadOnlyList<SisBranch>> TestWithAsync(ISisClient client, SisLinkState state, List<SisTestStep> steps, int? userId,
        CancellationToken cancellationToken)
    {
        IReadOnlyList<SisBranch> branches = [];
        try
        {
            await reader.SignInAsync(client, state, cancellationToken);
            var company = client.Session?.Company;
            var where = state.EffectiveUrl
                        + (reader.SameServer ? " on this computer" : string.Empty)
                        + (state.Link.DatabaseKey is { Length: > 0 } key ? $", database {key}" : string.Empty);
            steps.Add(new SisTestStep("signIn", "ok", company?.Name is { Length: > 0 } name
                ? $"Signed in to SIS ({where}), company {name}{(company.Code is { Length: > 0 } code ? $" ({code})" : string.Empty)}."
                : $"Signed in to SIS ({where})."));
        }
        catch (SisException ex)
        {
            steps.Add(new SisTestStep("signIn", "fail", ex.Message));
            return branches;
        }

        /* what the session says the user may do (a hint only: SIS's own answers below decide) */
        var session = client.Session;
        if (session is { Modules.Count: > 0 } && !session.Modules.Contains("Expenses", StringComparer.OrdinalIgnoreCase))
        {
            steps.Add(new SisTestStep("module", "fail", "The Expenses module is off in SIS for this company. It must be switched on in SIS first."));
            return branches;
        }
        if (session is { Permissions.Count: > 0 })
        {
            var missing = new[] { "Expenses.View", "Expenses.Post" }.Where(p => !session.Permissions.Contains(p, StringComparer.OrdinalIgnoreCase)).ToList();
            if (missing.Count > 0)
            {
                steps.Add(new SisTestStep("permissions", "fail", $"The SIS user lacks {string.Join(" and ", missing)}. Give it these permissions in SIS."));
                return branches;
            }
        }

        SisLookups lookups;
        try
        {
            lookups = await client.GetLookupsAsync(cancellationToken);
            branches = lookups.Branches.OrderBy(b => b.Name, StringComparer.OrdinalIgnoreCase).ToList();
        }
        catch (SisException ex)
        {
            steps.Add(new SisTestStep("lists", "fail", ex.Message));
            return branches;
        }

        var category = lookups.Categories.FirstOrDefault(c => string.Equals(c.Name?.Trim(), state.Link.CategoryName.Trim(), StringComparison.OrdinalIgnoreCase));
        var usd = lookups.Currencies.FirstOrDefault(c => string.Equals(c.Code?.Trim(), SisLinkDefaults.Currency, StringComparison.OrdinalIgnoreCase));
        steps.Add(new SisTestStep("lists", "ok",
            branches.Count == 1 ? "SIS shows 1 branch to this user." : $"SIS shows {branches.Count} branches to this user."));
        if (category is null)
            steps.Add(new SisTestStep("category", "fail", $"SIS has no expense category \"{state.Link.CategoryName}\". Add it in SIS (Expense categories) or change the category here."));
        else if (!category.IsActive)
            steps.Add(new SisTestStep("category", "fail", $"The SIS expense category \"{category.Name}\" is inactive. Make it active in SIS."));
        else
            steps.Add(new SisTestStep("category", "ok", $"The category \"{category.Name}\" is there."));
        if (usd is null || !usd.IsActive)
            steps.Add(new SisTestStep("currency", "fail", usd is null ? "SIS has no USD currency. Add it in SIS (Currencies)." : "USD is inactive in SIS. Activate it in SIS (Currencies)."));

        /* every mapped SIS branch must be one of the user's active branches */
        var plan = state.PlanSettings;
        var wanted = plan.BranchMap.Values.Select(v => (v.SisBranchId, v.Name))
            .Concat(plan.NoBranch is { } d ? [(d.SisBranchId, d.Name)] : [])
            .DistinctBy(v => v.Item1).ToList();
        var lost = wanted.Where(w => branches.All(b => b.Id != w.Item1)).Select(w => w.Item2 ?? $"#{w.Item1}").ToList();
        if (wanted.Count == 0)
            steps.Add(new SisTestStep("branches", "warn", "No HRMS branch is matched with SIS yet. Match them on the Branches part of this page: an unmatched branch is not sent."));
        else if (lost.Count > 0)
            steps.Add(new SisTestStep("branches", "fail", $"These SIS branches are not among the SIS user's active branches: {string.Join(", ", lost)}."));
        else
            steps.Add(new SisTestStep("branches", "ok", "Every SIS branch in the map is open to the SIS user."));

        var day = await TryAsync(() => client.GetWorkingDayAsync(cancellationToken));
        var periodEnd = string.Equals(state.Link.DateRule, SisLinkDefaults.DatePeriodEnd, StringComparison.OrdinalIgnoreCase);
        var backDateChecked = false;

        /* the sample: what SIS itself says about one expense of 1.00 USD, saved nowhere; with the period-end rule, a second
           one dated the last day of the previous month (what a run approved after its month ends is dated) */
        if (category is { IsActive: true } && usd is { IsActive: true })
        {
            var sampleBranch = wanted.Select(w => branches.FirstOrDefault(b => b.Id == w.Item1)).FirstOrDefault(b => b is not null)
                               ?? branches.FirstOrDefault(b => b.Id == lookups.DefaultBranchId) ?? branches.FirstOrDefault();
            if (sampleBranch is not null)
            {
                SisImportRow Sample(int rowNumber, string? date, string description) => new()
                {
                    RowNumber = rowNumber,
                    Date = date,
                    Branch = !string.IsNullOrWhiteSpace(sampleBranch.Code) ? sampleBranch.Code : sampleBranch.Name,
                    Category = state.Link.CategoryName.Trim(),
                    Amount = "1.00",
                    Currency = SisLinkDefaults.Currency,
                    Payment = SisPostingPlanner.PaymentOf(state.Link.PaymentType),
                    Description = description,
                    Reference = SampleReference,
                };
                var today = day?.Day ?? DateOnly.FromDateTime(DateTime.UtcNow);
                var monthEnd = new DateOnly(today.Year, today.Month, 1).AddDays(-1);
                var shown = monthEnd.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
                var samples = new List<SisImportRow> { Sample(1, null, "HRMS connection test (not saved)") };
                if (periodEnd) samples.Add(Sample(2, shown, "HRMS connection test, an earlier day (not saved)"));
                try
                {
                    // logged like every POST of data to SIS (a check of a payroll expense, with no run)
                    var answer = await client.ImportAsync(samples, dryRun: true, new SisSendContext(SisSendKinds.PayrollCheck, UserId: userId), cancellationToken);
                    List<SisImportError> ErrorsOf(int row) => answer.Rows.Where(r => r.RowNumber == row).SelectMany(r => r.Errors ?? [])
                        .Where(e => !string.IsNullOrWhiteSpace(e.Message)).ToList();
                    var errors = ErrorsOf(1).Select(e => e.Message!.Trim()).Distinct().ToList();
                    var earlier = ErrorsOf(2);
                    var failedRows = answer.Failed - (earlier.Count > 0 ? 1 : 0);
                    steps.Add(errors.Count == 0 && failedRows <= 0
                        ? new SisTestStep("sample", "ok", $"SIS accepts a sample expense of 1.00 USD for {sampleBranch.Name} (checked only, not saved).")
                        : new SisTestStep("sample", "fail", $"SIS refuses a sample expense for {sampleBranch.Name}: {string.Join(" ", errors.Take(5))}"));

                    var dateErrors = earlier.Where(e => string.Equals(e.Field, "date", StringComparison.OrdinalIgnoreCase)).Select(e => e.Message!.Trim()).Distinct().ToList();
                    var otherErrors = earlier.Where(e => !string.Equals(e.Field, "date", StringComparison.OrdinalIgnoreCase)).Select(e => e.Message!.Trim()).Distinct().ToList();
                    if (periodEnd && dateErrors.Count > 0)
                    {
                        backDateChecked = true;
                        steps.Add(new SisTestStep("backDate", "warn",
                            $"SIS refuses an expense dated {shown} from this user: {string.Join(" ", dateErrors.Take(3))} A payroll run is usually approved after its month ends, and its expenses are dated the month's last day: give the SIS user back-dating (Controls.BackDate), or choose \"the day it is sent\"."));
                    }
                    else if (periodEnd && otherErrors.Count > 0)
                    {
                        // Not about the day itself, but about that day (no exchange rate on or before it, for one): the
                        // sample is not fine, so it is never said to be - SIS's own words instead.
                        backDateChecked = true;
                        steps.Add(new SisTestStep("backDate", "warn",
                            $"SIS refuses an expense dated {shown}: {string.Join(" ", otherErrors.Take(3))} A payroll run is usually dated the last day of its month: fix this in SIS before the next run is approved."));
                    }
                    else if (periodEnd && earlier.Count == 0 && answer.Rows.Any(r => r.RowNumber == 2))
                    {
                        backDateChecked = true;
                        steps.Add(new SisTestStep("backDate", "ok",
                            $"SIS takes an expense dated {shown} from this user. A day closed in SIS is checked only when a run is really sent."));
                    }
                }
                catch (SisException ex)
                {
                    steps.Add(new SisTestStep("sample", "fail", ex.Message));
                }
            }
        }

        if (!backDateChecked && periodEnd && day is { CanBackDate: false })
            steps.Add(new SisTestStep("backDate", "warn",
                "The SIS user cannot enter earlier days (Controls.BackDate). A payroll run is usually approved after its month ends, and its expenses are dated the month's last day: give the SIS user back-dating, or choose \"the day it is sent\"."));

        return branches;
    }

    private static async Task<T?> TryAsync<T>(Func<Task<T?>> call) where T : class
    {
        try { return await call(); }
        catch (SisException) { return null; }
    }

    private static string? Cut(string? value, int max) => value is null || value.Length <= max ? value : value[..max];
}
