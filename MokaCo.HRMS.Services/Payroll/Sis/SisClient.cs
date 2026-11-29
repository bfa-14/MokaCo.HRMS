using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace MokaCo.HRMS.Services.Payroll.Sis;

/// <summary>The fixed facts of the SIS link (script 127).</summary>
public static class SisLinkDefaults
{
    /// <summary>The live SIS. The default address of the production HRMS.</summary>
    public const string LiveUrl = "https://sis.mokanco.com.lb";

    /// <summary>The testing copy of SIS. The default address of every HRMS that is not production.</summary>
    public const string TestUrl = "https://test.82-146-175-34.sslip.io";

    /// <summary>The live SIS's host: a system that is not production never sends anything there.</summary>
    public const string LiveHost = "sis.mokanco.com.lb";

    public const string HttpClientName = "sis";

    /// <summary>How long one call to SIS may take. A posting makes at most seven.</summary>
    public static readonly TimeSpan Timeout = TimeSpan.FromSeconds(45);

    /// <summary>How long the sign-out at the end of a piece of work may take (it is a courtesy: a failure is ignored).</summary>
    public static readonly TimeSpan SignOutTimeout = TimeSpan.FromSeconds(10);

    /// <summary>The header that names one of the extra databases of SIS's testing site (SIS v16). Production and the
    /// testing site's Main database need none.</summary>
    public const string DatabaseHeader = "X-SIS-Database";

    /// <summary>The configuration key of the same-server pin (bool). Unset: on everywhere but Development.</summary>
    public const string SameServerSetting = "Sis:SameServer";

    /// <summary>
    /// The handler of the "sis" HTTP client: it follows NO redirect. A redirect would send the request again - the sign-in
    /// with the SIS user's password included - to whatever address it names; it is reported as "check the SIS address"
    /// instead.
    ///
    /// <paramref name="sameServer"/> (the VM: SIS runs on the same machine as this API): the SIS name is PINNED to this
    /// computer - every connection goes to 127.0.0.1 on the address's port (443 for https), like
    /// "curl --resolve sis.mokanco.com.lb:443:127.0.0.1". Only where the socket connects changes: TLS still names the
    /// real host (SNI) and checks the certificate against it, and the Host header is the real host, so the request takes
    /// the normal path nginx -> Caddy -> SIS's gateway (never Caddy's local port or a container). No proxy then (it is
    /// this computer). Off (a developer's PC reaching a remote SIS): the name is looked up as usual and the server's proxy
    /// settings (HTTPS_PROXY) apply, as for every other client.
    /// </summary>
    public static HttpMessageHandler CreateHandler(bool sameServer = false)
    {
        var handler = new SocketsHttpHandler { AllowAutoRedirect = false };
        if (sameServer)
        {
            handler.UseProxy = false;
            handler.ConnectCallback = ConnectToThisComputerAsync;
        }
        return handler;
    }

    /// <summary>The same-server pin: a socket to 127.0.0.1 on the request's port, whatever its host name.</summary>
    public static async ValueTask<Stream> ConnectToThisComputerAsync(SocketsHttpConnectionContext context, CancellationToken cancellationToken)
    {
        var socket = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
        try
        {
            await socket.ConnectAsync(new IPEndPoint(IPAddress.Loopback, context.DnsEndPoint.Port), cancellationToken);
            return new NetworkStream(socket, ownsSocket: true);
        }
        catch
        {
            socket.Dispose();
            throw;
        }
    }

    public const string Category = "Salaries";
    public const string PaymentBank = "Bank";
    public const string PaymentCash = "Cash";
    public const string DatePeriodEnd = "PeriodEnd";
    public const string DateSendDay = "SendDay";
    public const string Currency = "USD";

    /// <summary>The words SIS answers with (404) while a company's Expenses module is off.</summary>
    public const string ModuleOffWords = "not switched on";
}

/// <summary>Where this HRMS runs: production posts to the live SIS by default, every other system to the test SIS.</summary>
/// <param name="SameServer">SIS runs on this computer: its name is pinned to 127.0.0.1 (<see cref="SisLinkDefaults.CreateHandler"/>).</param>
public sealed record SisServerFacts(bool Production, bool SameServer = false)
{
    public string DefaultUrl => Production ? SisLinkDefaults.LiveUrl : SisLinkDefaults.TestUrl;
}

/// <summary>The key of one of the extra databases of SIS's testing site (the X-SIS-Database header). Pure.</summary>
public static class SisDatabaseKey
{
    /// <summary>The key as SIS reads it (trimmed, lower case); null when blank. A problem in words when SIS could never
    /// know it (SIS's keys: a letter or digit, then letters, digits or hyphens, 20 at most).</summary>
    public static (string? Key, string? Problem) Normalize(string? value)
    {
        var key = (value ?? string.Empty).Trim().ToLowerInvariant();
        if (key.Length == 0) return (null, null);
        if (key.Length > 20 || !char.IsAsciiLetterOrDigit(key[0]) || key.Any(c => !(char.IsAsciiLetterOrDigit(c) || c == '-')))
            return (null, "The SIS database key is a short name of letters, digits and hyphens (20 at most), as SIS's testing site gives it. Leave it blank for production and the testing site's main database.");
        return (key, null);
    }
}

/// <summary>The SIS address: checked, tidied, and guarded. Pure, so every branch is tested.</summary>
public static class SisAddress
{
    /// <summary>"https://host[/path]" without its trailing slash; null when blank. A problem in words when it is not an address.</summary>
    public static (string? Url, string? Problem) Normalize(string? value)
    {
        var text = (value ?? string.Empty).Trim().TrimEnd('/');
        if (text.Length == 0) return (null, null);
        if (text.Length > 200) return (null, "The SIS address can be at most 200 characters.");
        if (!Uri.TryCreate(text, UriKind.Absolute, out var uri) || (uri.Scheme != Uri.UriSchemeHttps && uri.Scheme != Uri.UriSchemeHttp)
            || string.IsNullOrEmpty(uri.Host) || !string.IsNullOrEmpty(uri.Query) || !string.IsNullOrEmpty(uri.Fragment))
            return (null, "The SIS address must look like https://sis.mokanco.com.lb.");
        if (uri.Scheme == Uri.UriSchemeHttp && !uri.IsLoopback)
            return (null, "The SIS address must start with https:// (http is only for this computer).");
        return (text, null);
    }

    /// <summary>
    /// THE TEST-SYSTEM GUARD, like the mail guard: a system that is not production (the test side runs on a COPY of the
    /// live data) never signs in to the live SIS, so a test approval can never land in the real expenses. The host is
    /// compared without case and without a final dot ("sis.mokanco.com.lb." is the same server), and an IP address other
    /// than this computer's own is refused too: it could be the live SIS under another name.
    /// </summary>
    public static string? Guard(bool production, string url)
    {
        if (production || !Uri.TryCreate(url, UriKind.Absolute, out var uri)) return null;
        var host = uri.IdnHost.TrimEnd('.');
        if (string.Equals(host, SisLinkDefaults.LiveHost, StringComparison.OrdinalIgnoreCase))
            return $"This is a test system: it never sends anything to the live SIS ({SisLinkDefaults.LiveHost}). Use the test SIS ({SisLinkDefaults.TestUrl}) or leave the address blank.";
        if (uri.HostNameType is UriHostNameType.IPv4 or UriHostNameType.IPv6 && !uri.IsLoopback)
            return $"This is a test system: give the test SIS by its name ({SisLinkDefaults.TestUrl}), not by an IP address, which could be the live SIS.";
        return null;
    }
}

/// <summary>What went wrong with SIS, in a sentence written for the person who reads it. Never carries a secret.</summary>
public sealed class SisException(string message, string kind, int? statusCode = null) : Exception(message)
{
    /// <summary>Unreachable | Timeout | SignIn | PasswordRefused | LockedOut | Locked | Forbidden | ModuleOff | NotFound | Refused | Server | NotSis | Session.
    /// PasswordRefused (401 to the sign-in: a wrong e-mail or password) and LockedOut (429 to the sign-in: the SIS user is
    /// locked after too many wrong passwords) are never tried again: 5 wrong passwords in a row lock the SIS account for 15
    /// minutes. Locked: SIS's limit of requests from one address, which passes by itself.</summary>
    public string Kind { get; } = kind;
    public int? StatusCode { get; } = statusCode;
}

/* ---- what SIS answers (docs/API_CONTRACT.md of SIS) -------------------------------------------------------- */

public sealed class SisCompany
{
    public int Id { get; set; }
    public string? Code { get; set; }
    public string? Name { get; set; }
}

public sealed class SisSession
{
    public SisCompany? Company { get; set; }
    public List<string> Permissions { get; set; } = [];
    public List<string> Modules { get; set; } = [];
}

public sealed class SisBranch
{
    public int Id { get; set; }
    public string? Code { get; set; }
    public string? Name { get; set; }
    public bool IsHeadOffice { get; set; }
}

public sealed class SisCategory
{
    public int Id { get; set; }
    public string? Name { get; set; }
    public bool IsActive { get; set; } = true;
}

public sealed class SisCurrency
{
    public int Id { get; set; }
    public string? Code { get; set; }
    public bool IsActive { get; set; } = true;
    public bool IsBase { get; set; }
}

/// <summary>GET /api/expenses/lookups: the SIS user's active branches, the categories and the currencies.</summary>
public sealed class SisLookups
{
    public string? BaseCurrencyCode { get; set; }
    public int? DefaultBranchId { get; set; }
    public List<SisBranch> Branches { get; set; } = [];
    public List<SisCategory> Categories { get; set; } = [];
    public List<SisCurrency> Currencies { get; set; } = [];
}

/// <summary>GET /api/controls/working-day: the day SIS takes documents for, and whether the user may date earlier.</summary>
public sealed class SisWorkingDay
{
    public string? Date { get; set; }
    public string? BranchName { get; set; }
    public bool IsClosed { get; set; }
    public bool CanBackDate { get; set; }

    public DateOnly? Day => DateOnly.TryParseExact(Date, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var d) ? d : null;
}

/// <summary>One row of POST /api/expenses/import: every cell as text, the way the import page sends them.</summary>
public sealed class SisImportRow
{
    public int RowNumber { get; set; }
    public string? Date { get; set; }
    public string? Branch { get; set; }
    public string? Category { get; set; }
    public string? Amount { get; set; }
    public string? Currency { get; set; }
    public string? Payment { get; set; }
    public string? Description { get; set; }
    public string? Reference { get; set; }
}

public sealed class SisImportError
{
    public string? Field { get; set; }
    public string? Message { get; set; }
}

public sealed class SisImportRowResult
{
    public int RowNumber { get; set; }
    public string? Action { get; set; }
    public int? Id { get; set; }
    public string? Code { get; set; }
    public List<SisImportError>? Errors { get; set; }
    public string? Message { get; set; }
}

/// <summary>The shared import answer of SIS: all or nothing; Saved only when every row was posted.</summary>
public sealed class SisImportResult
{
    public bool DryRun { get; set; }
    public bool Saved { get; set; }
    public List<SisImportRowResult> Rows { get; set; } = [];
    public int Added { get; set; }
    public int Failed { get; set; }
    public List<string> Notes { get; set; } = [];
}

/// <summary>One expense of GET /api/expenses.</summary>
public sealed class SisExpenseRow
{
    public int Id { get; set; }
    public string? Number { get; set; }
    public string? Status { get; set; }
    public int? BranchId { get; set; }
    public string? BranchName { get; set; }
    public string? ExpenseDate { get; set; }
    public decimal Amount { get; set; }
    public decimal AmountBase { get; set; }
    public string? CurrencyCode { get; set; }
    public string? Reference { get; set; }
}

/// <summary>
/// THE SIS API, as one SIS user, for one piece of work (a posting, a connection test). It signs in ONCE (the password is
/// sent once and not kept) and keeps the 15-minute access token in memory only; an answer of 401 (the token expired)
/// is refreshed once with the session's refresh token (POST /api/auth/refresh) and the call asked again - never a new
/// sign-in: a refused password is never tried twice (5 wrong passwords in a row lock the SIS account for 15 minutes).
/// With a database key every request carries X-SIS-Database, the sign-in included. Nothing it sends or reads is logged
/// here, and no error it raises carries the password.
/// </summary>
public interface ISisClient
{
    /// <summary>The session of the last sign-in (company, permissions, modules); null before one.</summary>
    SisSession? Session { get; }

    /// <param name="companyRef">The SIS company: its id, or its code (or name), looked up on SIS's public company list.</param>
    Task SignInAsync(string companyRef, string email, string password, CancellationToken cancellationToken = default);
    Task<SisLookups> GetLookupsAsync(CancellationToken cancellationToken = default);
    /// <summary>Null when SIS does not say (an older SIS, or a user without a default branch).</summary>
    Task<SisWorkingDay?> GetWorkingDayAsync(CancellationToken cancellationToken = default);
    Task<SisImportResult> ImportAsync(IReadOnlyList<SisImportRow> rows, bool dryRun, CancellationToken cancellationToken = default);
    /// <summary>The POSTED expenses whose reference starts with <paramref name="referencePrefix"/>.</summary>
    Task<IReadOnlyList<SisExpenseRow>> FindPostedAsync(string referencePrefix, CancellationToken cancellationToken = default);

    /// <summary>
    /// Ends the SIS sessions this client opened (SIS keeps a 7-day session for every sign-in). Called when the piece of
    /// work is over, whatever happened; never throws, and does nothing before a sign-in.
    /// </summary>
    Task SignOutAsync(CancellationToken cancellationToken = default);
}

/// <summary>Makes a client for one SIS address (a fresh one per piece of work: the address can change between two).</summary>
public interface ISisClientFactory
{
    /// <param name="databaseKey">One of the extra databases of SIS's testing site (X-SIS-Database); null = none.</param>
    ISisClient Create(string baseUrl, string? databaseKey = null);
}

public sealed class SisClientFactory(IHttpClientFactory http, SisServerFacts server) : ISisClientFactory
{
    public ISisClient Create(string baseUrl, string? databaseKey = null)
        => new SisClient(http.CreateClient(SisLinkDefaults.HttpClientName), baseUrl, databaseKey, server.SameServer);
}

public sealed class SisClient : ISisClient
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web)
    {
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };

    private readonly HttpClient _http;
    private readonly Uri _base;
    private readonly string? _database;
    private readonly bool _sameServer;
    private string? _token;
    private string? _refresh;                      // the session's refresh token: one refresh after a 401
    private readonly List<string> _sessions = [];   // the refresh token of every session: what SignOutAsync ends

    /// <param name="sameServer">The "sis" HTTP client pins SIS's name to 127.0.0.1 (<see cref="SisLinkDefaults.CreateHandler"/>):
    /// a connection that fails is then said to have failed on this computer, where the person must look (nginx on 127.0.0.1).</param>
    public SisClient(HttpClient http, string baseUrl, string? databaseKey = null, bool sameServer = false)
    {
        _http = http;
        _base = new Uri(baseUrl.TrimEnd('/') + "/", UriKind.Absolute);
        _database = SisDatabaseKey.Normalize(databaseKey).Key;
        _sameServer = sameServer;
    }

    public SisSession? Session { get; private set; }

    private string Host => _base.Host;

    public async Task SignInAsync(string companyRef, string email, string password, CancellationToken cancellationToken = default)
    {
        if (_token is not null) throw new InvalidOperationException("This SIS client is signed in already: one sign-in per piece of work.");
        var companyId = await ResolveCompanyAsync(companyRef, cancellationToken);
        using var request = new HttpRequestMessage(HttpMethod.Post, new Uri(_base, "api/auth/login"))
        {
            Content = JsonContent.Create(new { companyId, email, password }, options: Json),
        };
        using var response = await SendAsync(request, cancellationToken);
        if (!response.IsSuccessStatusCode)
            throw await ProblemAsync(response, "the sign-in", signingIn: true, cancellationToken, passwordSent: true);
        Keep(await ReadAsync<LoginAnswer>(response, cancellationToken), session: true);
    }

    /// <summary>The access token of a sign-in or a refresh, and its session (SIS returns the same refresh token).</summary>
    private void Keep(LoginAnswer answer, bool session)
    {
        if (string.IsNullOrWhiteSpace(answer.AccessToken))
            throw NotSis();
        _token = answer.AccessToken;
        if (!string.IsNullOrWhiteSpace(answer.RefreshToken))
        {
            _refresh = answer.RefreshToken;
            if (!_sessions.Contains(answer.RefreshToken)) _sessions.Add(answer.RefreshToken);
        }
        if (session || answer.Session is not null) Session = answer.Session ?? Session ?? new SisSession();
    }

    /// <summary>
    /// A new access token for the session (POST /api/auth/refresh), after a 401. Never a new sign-in. SIS answers 401 when
    /// the session has ended (signed out, the password reset by an administrator - which ends every session of the
    /// account -, the user or the company switched off): said so, and nothing more is sent.
    /// </summary>
    private async Task RefreshAsync(CancellationToken cancellationToken)
    {
        if (_refresh is null)
            throw new SisException("SIS ended the session, and it gave no way to renew it. Nothing more was sent; try again.", "Session", 401);
        using var request = new HttpRequestMessage(HttpMethod.Post, new Uri(_base, "api/auth/refresh"))
        {
            Content = JsonContent.Create(new { refreshToken = _refresh }, options: Json),
        };
        using var response = await SendAsync(request, cancellationToken);
        if (response.StatusCode == HttpStatusCode.Unauthorized)
            throw new SisException(
                "SIS ended the session and did not renew it (the SIS user's password may have been reset, or the user or company switched off in SIS). Nothing more was sent; try again.",
                "Session", 401);
        if (!response.IsSuccessStatusCode)
            throw await ProblemAsync(response, "the renewal of the session", signingIn: false, cancellationToken);
        Keep(await ReadAsync<LoginAnswer>(response, cancellationToken), session: false);
    }

    public async Task SignOutAsync(CancellationToken cancellationToken = default)
    {
        var sessions = _sessions.ToList();
        _sessions.Clear();
        _token = null;
        _refresh = null;
        foreach (var refreshToken in sessions)
        {
            try
            {
                using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
                limit.CancelAfter(SisLinkDefaults.SignOutTimeout);
                using var request = new HttpRequestMessage(HttpMethod.Post, new Uri(_base, "api/auth/logout"))
                {
                    Content = JsonContent.Create(new { refreshToken }, options: Json),
                };
                Prepare(request);
                using var response = await _http.SendAsync(request, limit.Token);
            }
            catch (Exception ex) when (ex is HttpRequestException or OperationCanceledException)
            {
                // A courtesy: SIS ends an unused session by itself after 7 days.
            }
        }
    }

    private async Task<int> ResolveCompanyAsync(string companyRef, CancellationToken cancellationToken)
    {
        var text = (companyRef ?? string.Empty).Trim();
        if (int.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture, out var id) && id > 0)
            return id;
        if (text.Length == 0)
            throw new SisException("Enter the SIS company (its id or its code) on the SIS link page.", "SignIn");

        using var request = new HttpRequestMessage(HttpMethod.Get, new Uri(_base, "api/auth/companies"));
        using var response = await SendAsync(request, cancellationToken);
        if (!response.IsSuccessStatusCode)
            throw await ProblemAsync(response, "the list of companies", signingIn: true, cancellationToken);
        var companies = await ReadAsync<List<SisCompany>>(response, cancellationToken);
        var match = companies.FirstOrDefault(c => string.Equals(c.Code?.Trim(), text, StringComparison.OrdinalIgnoreCase))
                    ?? companies.FirstOrDefault(c => string.Equals(c.Name?.Trim(), text, StringComparison.OrdinalIgnoreCase));
        return match?.Id ?? throw new SisException(
            $"SIS has no company \"{Short(text)}\". Enter its id or its code as SIS shows it.", "SignIn");
    }

    public Task<SisLookups> GetLookupsAsync(CancellationToken cancellationToken = default)
        => GetAsync<SisLookups>("api/expenses/lookups", "the expense lists", cancellationToken);

    public async Task<SisWorkingDay?> GetWorkingDayAsync(CancellationToken cancellationToken = default)
    {
        try
        {
            return await GetAsync<SisWorkingDay>("api/controls/working-day", "the working day", cancellationToken);
        }
        catch (SisException ex) when (ex.Kind is "NotFound" or "Refused")
        {
            return null;    // a user without a default branch, or an older SIS: the day is then left to SIS
        }
    }

    public Task<SisImportResult> ImportAsync(IReadOnlyList<SisImportRow> rows, bool dryRun, CancellationToken cancellationToken = default)
        => AuthorizedAsync<SisImportResult>(
            () => new HttpRequestMessage(HttpMethod.Post, new Uri(_base, "api/expenses/import"))
            {
                Content = JsonContent.Create(new { dryRun, rows }, options: Json),
            },
            "the expenses", cancellationToken);

    public async Task<IReadOnlyList<SisExpenseRow>> FindPostedAsync(string referencePrefix, CancellationToken cancellationToken = default)
    {
        var path = $"api/expenses?search={Uri.EscapeDataString(referencePrefix)}&status=posted&pageSize=100";
        var page = await GetAsync<ExpensePage>(path, "the search for this run's expenses", cancellationToken);
        return page.Items
            .Where(e => (e.Reference ?? string.Empty).StartsWith(referencePrefix, StringComparison.OrdinalIgnoreCase)
                        && string.Equals(e.Status, "Posted", StringComparison.OrdinalIgnoreCase))
            .ToList();
    }

    /* ---- the plumbing ------------------------------------------------------------------------------------ */

    private Task<T> GetAsync<T>(string path, string what, CancellationToken cancellationToken)
        => AuthorizedAsync<T>(() => new HttpRequestMessage(HttpMethod.Get, new Uri(_base, path)), what, cancellationToken);

    private async Task<T> AuthorizedAsync<T>(Func<HttpRequestMessage> build, string what, CancellationToken cancellationToken)
    {
        if (_token is null) throw new InvalidOperationException("Sign in to SIS first.");
        for (var attempt = 0; ; attempt++)
        {
            using var request = build();
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", _token);
            using var response = await SendAsync(request, cancellationToken);
            if (response.StatusCode == HttpStatusCode.Unauthorized && attempt == 0)
            {
                // The 15-minute token ran out: renew it once with the session's refresh token, and ask again.
                await RefreshAsync(cancellationToken);
                continue;
            }
            if (response.StatusCode == HttpStatusCode.Unauthorized)
                throw new SisException("SIS ended the session and did not accept a new one. Try again in a moment.", "Session", 401);
            if (!response.IsSuccessStatusCode)
                throw await ProblemAsync(response, what, signingIn: false, cancellationToken);
            return await ReadAsync<T>(response, cancellationToken);
        }
    }

    /// <summary>What every request carries: JSON, and the database key of SIS's testing site when there is one.</summary>
    private void Prepare(HttpRequestMessage request)
    {
        request.Headers.Accept.ParseAdd("application/json");
        if (_database is not null) request.Headers.TryAddWithoutValidation(SisLinkDefaults.DatabaseHeader, _database);
    }

    private async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        Prepare(request);
        try
        {
            return await _http.SendAsync(request, cancellationToken);
        }
        catch (TaskCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            throw new SisException($"SIS ({Host}) did not answer in time. Try again later.", "Timeout");
        }
        catch (HttpRequestException ex)
        {
            throw Unreachable(ex);
        }
    }

    /// <summary>Where the connection went: with the same-server pin, this computer (127.0.0.1) under SIS's name.</summary>
    private string Where => _sameServer ? $" on this computer (127.0.0.1:{_base.Port})" : string.Empty;

    /// <summary>
    /// A connection that failed, said plainly: a certificate refused (TLS) names the reason and the place to look - the
    /// certificate served for SIS's name, on this computer with the same-server pin -, never .NET's "see inner exception";
    /// anything else adds the inner reason when the outer one only points at it.
    /// </summary>
    private SisException Unreachable(HttpRequestException ex)
    {
        for (Exception? e = ex; e is not null; e = e.InnerException)
        {
            if (e is not AuthenticationException tls) continue;
            var why = new List<string>();
            if (tls.Message.Contains("RemoteCertificateNameMismatch", StringComparison.Ordinal)) why.Add($"it is made out to another name than {Host}");
            if (tls.Message.Contains("RemoteCertificateChainErrors", StringComparison.Ordinal)) why.Add("it is not signed by an authority this computer trusts (self-signed, or expired)");
            if (tls.Message.Contains("RemoteCertificateNotAvailable", StringComparison.Ordinal)) why.Add("the server sent none");
            var reason = why.Count > 0 ? string.Join("; ", why) : Short(tls.Message);
            return new SisException(
                $"SIS's certificate is not valid for {Host} ({reason}). Nothing was sent. Check the SIS address, or the certificate nginx serves for {Host}{Where}.",
                "Unreachable");
        }
        var text = Short(ex.Message);
        if (ex.InnerException is { Message: { Length: > 0 } inner } && !text.Contains(inner, StringComparison.Ordinal)
            && ex.Message.Contains("inner exception", StringComparison.OrdinalIgnoreCase))
            text = $"{text.Replace(", see inner exception", string.Empty, StringComparison.OrdinalIgnoreCase).TrimEnd('.')}: {Short(inner)}";
        return new SisException(
            $"SIS could not be reached at {Host}{Where}: {text}{(_sameServer ? $" Check that nginx answers for {Host} on 127.0.0.1." : string.Empty)}",
            "Unreachable");
    }

    private async Task<T> ReadAsync<T>(HttpResponseMessage response, CancellationToken cancellationToken)
    {
        try
        {
            var value = await response.Content.ReadFromJsonAsync<T>(Json, cancellationToken);
            return value ?? throw NotSis();
        }
        catch (JsonException)
        {
            throw NotSis();
        }
        catch (NotSupportedException)
        {
            throw NotSis();     // not JSON at all (a web page at the address)
        }
    }

    private SisException NotSis() => new($"The answer from {Host} is not SIS. Check the SIS address.", "NotSis");

    /// <summary>A refusal, in the words SIS gave (its "detail", then the field messages), and what to do about it.</summary>
    /// <param name="passwordSent">The request carried the password (the sign-in itself): only its 401 is a refused password.</param>
    private async Task<SisException> ProblemAsync(HttpResponseMessage response, string what, bool signingIn, CancellationToken cancellationToken,
        bool passwordSent = false)
    {
        var status = (int)response.StatusCode;
        var (detail, fields) = await ReadProblemAsync(response, cancellationToken);
        var said = detail ?? (fields.Count > 0 ? fields[0] : null);
        var more = fields.Where(f => !string.Equals(f, said, StringComparison.Ordinal)).Take(4).ToList();
        var sentence = said is null ? null : string.Join(" ", new[] { said }.Concat(more));

        if (status is >= 300 and < 400)
        {
            // Never followed (CreateHandler): a redirect would send the request, password included, wherever it points.
            var to = response.Headers.Location is { IsAbsoluteUri: true } location ? location.Host : null;
            return new SisException(
                $"SIS at {Host} sends the request on to {(to is null ? "another address" : to)}; nothing was sent there. Check the SIS address on the SIS link page: enter the address SIS opens on.",
                "NotSis", status);
        }
        if (status == 404 && (detail ?? string.Empty).Contains(SisLinkDefaults.ModuleOffWords, StringComparison.OrdinalIgnoreCase))
            return new SisException($"The Expenses module is off in SIS for this company (SIS says: \"{detail}\"). It must be switched on in SIS first.", "ModuleOff", status);
        if (status == 404 && (detail ?? string.Empty).Contains("database was not found", StringComparison.OrdinalIgnoreCase))
            return new SisException($"SIS has no database with this key (SIS says: \"{detail}\"). Check the SIS database key on the SIS link page, or leave it blank.", "NotFound", status);
        return status switch
        {
            401 when passwordSent => new SisException(
                $"SIS refused the sign-in: {sentence ?? "wrong e-mail or password."} {PasswordRefusedAdvice}", "PasswordRefused", status),
            401 when signingIn => new SisException($"SIS refused {what}: {sentence ?? "not signed in."} Check the SIS address.", "SignIn", status),
            403 when signingIn => new SisException($"SIS refused the sign-in: {sentence ?? "no access to this company."}", "SignIn", status),
            // 429 to the request that carried the password: SIS locked the SIS user after too many wrong passwords (its 5th
            // wrong one is answered so, not with 401) - the saved one may be wrong, so it is not tried again either. SIS's
            // limit of requests from one address ("Too many requests") passes by itself.
            429 when passwordSent && !(detail ?? string.Empty).StartsWith(RateLimitWords, StringComparison.OrdinalIgnoreCase) => new SisException(
                $"SIS has locked the SIS user for now: {sentence ?? "too many failed sign-in attempts."} The saved password may be wrong. {PasswordRefusedAdvice}",
                "LockedOut", status),
            429 => new SisException($"SIS refused for now: {sentence ?? "too many attempts. Wait a few minutes and try again."}", "Locked", status),
            403 => new SisException($"The SIS user may not do this ({what}): {sentence ?? "no permission."} Give it the Expenses permissions in SIS.", "Forbidden", status),
            404 => new SisException($"SIS answered \"not found\" for {what}. Check the SIS address{(signingIn ? " and the company" : string.Empty)}.", "NotFound", status),
            >= 500 => new SisException($"SIS is not working right now (error {status}). Try again later.", "Server", status),
            _ => new SisException($"SIS refused {what}: {sentence ?? $"error {status}."}", "Refused", status),
        };
    }

    private static async Task<(string? Detail, List<string> Fields)> ReadProblemAsync(HttpResponseMessage response, CancellationToken cancellationToken)
    {
        var fields = new List<string>();
        try
        {
            var text = await response.Content.ReadAsStringAsync(cancellationToken);
            if (string.IsNullOrWhiteSpace(text) || !text.TrimStart().StartsWith('{')) return (null, fields);
            using var doc = JsonDocument.Parse(text);
            var root = doc.RootElement;
            string? detail = null;
            if (root.TryGetProperty("detail", out var d) && d.ValueKind == JsonValueKind.String) detail = d.GetString();
            if (string.IsNullOrWhiteSpace(detail) && root.TryGetProperty("title", out var t) && t.ValueKind == JsonValueKind.String) detail = t.GetString();
            if (root.TryGetProperty("errors", out var errors) && errors.ValueKind == JsonValueKind.Object)
                foreach (var field in errors.EnumerateObject())
                    if (field.Value.ValueKind == JsonValueKind.Array)
                        foreach (var message in field.Value.EnumerateArray())
                            if (message.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(message.GetString()))
                                fields.Add(message.GetString()!.Trim());
            return (string.IsNullOrWhiteSpace(detail) ? null : Short(detail.Trim()), fields.Distinct().Select(Short).ToList());
        }
        catch (Exception ex) when (ex is JsonException or HttpRequestException or InvalidOperationException)
        {
            return (null, fields);
        }
    }

    private static string Short(string text) => text.Length <= 300 ? text : text[..300] + "…";

    /// <summary>The start of SIS's answer when too many requests come from one address (its per-address limit, not a lockout).</summary>
    public const string RateLimitWords = "Too many requests";

    /// <summary>What follows a refused password, wherever it is said.</summary>
    public const string PasswordRefusedAdvice =
        "Nothing will sign in to SIS with this SIS user again until it is saved again on the SIS link page: check its e-mail and password in SIS first (5 wrong passwords in a row lock the SIS account for 15 minutes).";

    private sealed class LoginAnswer
    {
        public string? AccessToken { get; set; }
        public string? RefreshToken { get; set; }
        public SisSession? Session { get; set; }
    }

    private sealed class ExpensePage
    {
        public List<SisExpenseRow> Items { get; set; } = [];
    }
}
