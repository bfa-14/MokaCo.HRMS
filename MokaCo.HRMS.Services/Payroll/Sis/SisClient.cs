using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Text;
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
    /// <summary>Unreachable | Timeout | SignIn | PasswordRefused | LockedOut | Locked | Forbidden | ModuleOff | NotFound | Refused | Server | NotSis | Session
    /// | BadAnswer (script 133: a 200 without the shape the call answers, e.g. an import answer with no "saved": a LOST answer, never a success)
    /// | LogFailed (script 133: the HRMS could not write the send log's row, so nothing was sent).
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

/// <summary>GET /api/branches (SIS's Branches.View): every branch of the company, the user's own or not.</summary>
public sealed class SisBranchFull
{
    public int Id { get; set; }
    public string? Code { get; set; }
    public string? Name { get; set; }
    public bool IsActive { get; set; } = true;
    public bool IsHeadOffice { get; set; }
}

/* ---- script 133: SIS v33's booking routes --------------------------------------------------------------------- */

/// <summary>
/// SIS v33's booking routes (script 133; until v33 SIS answers 404 to them). A 404 there is worded here, once: the module
/// switched off (SIS's own words, kind ModuleOff), the import missing ("SIS does not have bookings yet", kind NotFound), or
/// a booking SIS does not know (/pay, /cancel; kind NotFound).
/// </summary>
public static class SisBookingRoutes
{
    public const string Import = "api/invoicing/bookings/import";
    public const string Pay = "api/invoicing/bookings/pay";
    public const string Cancel = "api/invoicing/bookings/cancel";

    /// <summary>What SIS answers (404) to the bookings import before its version 33.</summary>
    public const string NotYet = "SIS does not have bookings yet (it answered \"not found\" to the bookings import).";

    /// <summary>What a 403 to a booking route adds (the rights are to confirm with SIS v33).</summary>
    public const string RightsAdvice = "Give it the rights SIS's bookings need (sales invoices, customer payments and customers; to confirm with SIS v33).";

    public static bool Is(string? path)
        => path is not null && path.TrimStart('/').StartsWith("api/invoicing/bookings/", StringComparison.OrdinalIgnoreCase);

    public static bool IsImport(string? path)
        => path is not null && path.TrimStart('/').StartsWith(Import, StringComparison.OrdinalIgnoreCase);

    /// <param name="detail">SIS's own "detail" (null when it gave none).</param>
    /// <param name="what">"booking MC-1A2B3C4D", "the payment of booking MC-1A2B3C4D".</param>
    public static SisException NotFound(string path, string? detail, string what)
    {
        if ((detail ?? string.Empty).Contains(SisLinkDefaults.ModuleOffWords, StringComparison.OrdinalIgnoreCase))
            return new SisException($"This part of SIS is switched off for the company (SIS says: \"{detail}\"). It must be switched on in SIS first.", "ModuleOff", 404);
        if (IsImport(path))
            return new SisException(NotYet, "NotFound", 404);
        return new SisException(
            $"SIS does not know {what} (it answered \"not found\"{(string.IsNullOrWhiteSpace(detail) ? string.Empty : $": {detail}")}). Check the booking in SIS.",
            "NotFound", 404);
    }
}

/* ---- script 133: every POST of data to SIS is logged (sis.SEND_LOG) ------------------------------------------- */

/// <summary>What a send to SIS is about (sis.SEND_LOG.Kind).</summary>
public static class SisSendKinds
{
    public const string PayrollCheck = "PayrollCheck";
    public const string Payroll = "Payroll";
    public const string BookingCheck = "BookingCheck";
    public const string Booking = "Booking";
    public const string BookingPay = "BookingPay";
    public const string BookingCancel = "BookingCancel";
}

/// <summary>How a send to SIS ended (sis.SEND_LOG.Outcome).</summary>
public static class SisSendOutcomes
{
    /// <summary>SIS saved it ("saved": true).</summary>
    public const string Saved = "Saved";
    /// <summary>SIS answered and saved nothing, with no reason (a clean check, or "saved": false without errors).</summary>
    public const string NotSaved = "NotSaved";
    /// <summary>SIS said no: a row error, or a 4xx refusal.</summary>
    public const string Refused = "Refused";
    /// <summary>404: SIS lacks the route, or the module is off.</summary>
    public const string NotAvailable = "NotAvailable";
    /// <summary>No usable answer: a timeout, unreachable, a server error, a 200 without the expected shape.</summary>
    public const string Lost = "Lost";
    /// <summary>The HRMS failed (a worker error; nothing reached SIS).</summary>
    public const string Error = "Error";

    /// <summary>The outcome of a send that ended on a <see cref="SisException"/>.</summary>
    public static string Of(SisException ex) => ex.Kind switch
    {
        "Timeout" or "Unreachable" or "Server" or "NotSis" or "BadAnswer" => Lost,
        "NotFound" or "ModuleOff" => NotAvailable,
        "Forbidden" or "Refused" or "Locked" or "Session" or "SignIn" or "PasswordRefused" or "LockedOut" => Refused,
        _ => Error,
    };
}

/// <summary>What a send is about, for its row in sis.SEND_LOG.</summary>
/// <param name="UserId">Who pressed; null = automatic (a worker).</param>
public sealed record SisSendContext(string Kind, int? RunId = null, int? PostingId = null, int? BookingId = null, int? PaymentId = null,
    int? UserId = null);

/// <summary>How SIS's 200 answer to a send reads: the outcome, SIS's "saved", the sentence, and the error to raise (null = none).</summary>
public sealed record SisSendVerdict(string Outcome, bool? Saved, string Message, SisException? Failure = null);

/// <summary>
/// THE SEND LOG (sis.SEND_LOG, script 133): one row per POST of data to SIS, written by <see cref="SisClient"/> BEFORE it
/// calls SIS and finished after. A row never finished is a send that stopped before SIS answered.
/// </summary>
public interface ISisSendLog
{
    /// <summary>The new row's id; null when the log does not exist here (script 133 not applied). Throws when the row could
    /// not be written for any other reason: the send must then not happen (a send to SIS is never silent).</summary>
    Task<int?> StartAsync(SisSendContext context, bool dryRun, string host, string path, string requestJson);
    /// <summary>Never throws (the send happened; a failure here is logged by the implementation).</summary>
    Task FinishAsync(int sendId, string outcome, int? httpStatus, bool? saved, string? responseJson, string message);
    /// <summary>A worker failure: a finished Error row with the sentence. Never throws.</summary>
    Task ErrorAsync(SisSendContext context, string message);
}

/// <summary>SIS's import answer read STRICTLY (script 133). Pure.</summary>
public static class SisImportAnswer
{
    /// <summary>
    /// The verdict of a 200 to POST /api/expenses/import: it must be an object with a boolean "saved" and a "rows" array,
    /// or it is a LOST answer (BadAnswer: SIS may have saved anyway; never a success). Saved only with "saved": true on a
    /// real import; a row with action "error" (or errors) is Refused; anything else NotSaved.
    /// </summary>
    public static SisSendVerdict Verdict(string host, bool dryRun, IReadOnlyCollection<int> rowNumbers, string text)
    {
        var lost = new SisException($"SIS ({host}) answered without saying whether it saved the rows (its answer has no \"saved\").", "BadAnswer", 200);
        JsonDocument doc;
        try
        {
            doc = JsonDocument.Parse(text);
        }
        catch (JsonException)
        {
            // not JSON at all (a web page at the address): not SIS - a lost answer too
            var notSis = new SisException($"The answer from {host} is not SIS. Check the SIS address.", "NotSis", 200);
            return new SisSendVerdict(SisSendOutcomes.Lost, null, notSis.Message, notSis);
        }
        using (doc)
        {
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object
                || !root.TryGetProperty("saved", out var savedElement) || savedElement.ValueKind is not (JsonValueKind.True or JsonValueKind.False)
                || !root.TryGetProperty("rows", out var rowsElement) || rowsElement.ValueKind != JsonValueKind.Array)
                return new SisSendVerdict(SisSendOutcomes.Lost, null, lost.Message, lost);

            var saved = savedElement.GetBoolean();
            var answerDryRun = root.TryGetProperty("dryRun", out var d) && d.ValueKind == JsonValueKind.True;
            var errors = new List<string>();
            var returned = new HashSet<int>();
            var codes = new List<string>();
            foreach (var row in rowsElement.EnumerateArray())
            {
                if (row.ValueKind != JsonValueKind.Object) continue;
                var number = row.TryGetProperty("rowNumber", out var n) && n.ValueKind == JsonValueKind.Number && n.TryGetInt32(out var rn) ? rn : 0;
                returned.Add(number);
                var action = row.TryGetProperty("action", out var a) && a.ValueKind == JsonValueKind.String ? a.GetString() : null;
                if (row.TryGetProperty("code", out var c) && c.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(c.GetString()))
                    codes.Add(c.GetString()!.Trim());
                var rowErrors = new List<string>();
                if (row.TryGetProperty("errors", out var e) && e.ValueKind == JsonValueKind.Array)
                    foreach (var error in e.EnumerateArray())
                        if (error.ValueKind == JsonValueKind.Object && error.TryGetProperty("message", out var m) && m.ValueKind == JsonValueKind.String
                            && !string.IsNullOrWhiteSpace(m.GetString()))
                            rowErrors.Add(error.TryGetProperty("field", out var f) && f.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(f.GetString())
                                ? $"{f.GetString()!.Trim()}: {m.GetString()!.Trim()}" : m.GetString()!.Trim());
                if (rowErrors.Count == 0 && string.Equals(action, "error", StringComparison.OrdinalIgnoreCase)) rowErrors.Add("refused, with no reason given");
                errors.AddRange(rowErrors.Select(x => $"Row {number} - {x}{(x.EndsWith('.') ? string.Empty : ".")}"));
            }
            var missing = rowNumbers.Where(r => !returned.Contains(r)).ToList();

            if (saved && dryRun)
                return new SisSendVerdict(SisSendOutcomes.Saved, true, "SIS says it SAVED the rows of a check (dry run): look in SIS before sending anything again.");
            if (saved)
                return new SisSendVerdict(SisSendOutcomes.Saved, true, codes.Count > 0
                    ? Cut($"SIS saved {Rows(rowNumbers.Count)}: {string.Join(", ", codes)}.")
                    : $"SIS saved {Rows(rowNumbers.Count)} (it gave no numbers).");
            if (errors.Count > 0)
                return new SisSendVerdict(SisSendOutcomes.Refused, false, Cut($"SIS refused: {string.Join(" ", errors.Distinct().Take(12))} Nothing was saved."));
            if (dryRun && !answerDryRun)
                return new SisSendVerdict(SisSendOutcomes.NotSaved, false, "SIS's answer to a check does not say it was a check (no \"dryRun\": true).");
            if (missing.Count > 0)
                return new SisSendVerdict(SisSendOutcomes.NotSaved, false, $"SIS's answer left out row(s) {string.Join(", ", missing)}. Nothing was saved.");
            return new SisSendVerdict(SisSendOutcomes.NotSaved, false, dryRun
                ? $"SIS checked {Rows(rowNumbers.Count)} and found nothing wrong (a check: nothing was saved)."
                : "SIS did not save the rows and gave no reason.");
        }
    }

    private static string Rows(int n) => n == 1 ? "1 row" : $"{n} rows";

    private static string Cut(string text) => text.Length <= 2000 ? text : text[..1999] + "…";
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
    /// <summary>
    /// POST /api/expenses/import, logged in sis.SEND_LOG under <paramref name="context"/> (no row without one). The answer
    /// is read STRICTLY: a 200 without the import's shape (no boolean "saved", no "rows") throws a SisException of kind
    /// BadAnswer - a lost answer, never a success.
    /// </summary>
    Task<SisImportResult> ImportAsync(IReadOnlyList<SisImportRow> rows, bool dryRun, SisSendContext? context = null, CancellationToken cancellationToken = default);
    /// <summary>The POSTED expenses whose reference starts with <paramref name="referencePrefix"/>.</summary>
    Task<IReadOnlyList<SisExpenseRow>> FindPostedAsync(string referencePrefix, CancellationToken cancellationToken = default);
    /// <summary>GET /api/branches (needs SIS's Branches.View; a 403 is a SisException of kind Forbidden): every branch of the company.</summary>
    Task<IReadOnlyList<SisBranchFull>> GetBranchesAsync(bool includeInactive, CancellationToken cancellationToken = default);
    /// <summary>
    /// THE ONE WAY TO POST DATA TO SIS (script 133): the body is serialized once, logged in sis.SEND_LOG BEFORE the call
    /// (no row without a context), sent, and the row finished after it with SIS's status, "saved", answer and the sentence.
    /// A refusal (4xx, 5xx) or a transport failure throws a SisException after the row is finished; a 200 is read by
    /// <paramref name="classify"/>, whose Failure (if any) is thrown after the row is finished. Returns SIS's 200 body.
    /// </summary>
    /// <param name="path">Relative to the SIS address: "api/expenses/import".</param>
    /// <param name="what">Words for a refusal: "the expenses".</param>
    Task<string> PostLoggedAsync(string path, object body, bool dryRun, SisSendContext? context, Func<int, string, SisSendVerdict> classify,
        string what, CancellationToken cancellationToken = default);
    /// <summary>The sis.SEND_LOG row of the last logged POST of this client; null when none was written.</summary>
    int? LastSendId { get; }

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
    /// <param name="sendLog">Where every POST of data to SIS is logged (sis.SEND_LOG); null = not logged.</param>
    ISisClient Create(string baseUrl, string? databaseKey = null, ISisSendLog? sendLog = null);
}

public sealed class SisClientFactory(IHttpClientFactory http, SisServerFacts server) : ISisClientFactory
{
    public ISisClient Create(string baseUrl, string? databaseKey = null, ISisSendLog? sendLog = null)
        => new SisClient(http.CreateClient(SisLinkDefaults.HttpClientName), baseUrl, databaseKey, server.SameServer, sendLog);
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
    private readonly ISisSendLog? _sendLog;
    private string? _token;
    private string? _refresh;                      // the session's refresh token: one refresh after a 401
    private readonly List<string> _sessions = [];   // the refresh token of every session: what SignOutAsync ends

    /// <param name="sameServer">The "sis" HTTP client pins SIS's name to 127.0.0.1 (<see cref="SisLinkDefaults.CreateHandler"/>):
    /// a connection that fails is then said to have failed on this computer, where the person must look (nginx on 127.0.0.1).</param>
    /// <param name="sendLog">Where every POST of data to SIS is logged (sis.SEND_LOG, script 133); null = not logged.</param>
    public SisClient(HttpClient http, string baseUrl, string? databaseKey = null, bool sameServer = false, ISisSendLog? sendLog = null)
    {
        _http = http;
        _base = new Uri(baseUrl.TrimEnd('/') + "/", UriKind.Absolute);
        _database = SisDatabaseKey.Normalize(databaseKey).Key;
        _sameServer = sameServer;
        _sendLog = sendLog;
    }

    public SisSession? Session { get; private set; }

    public int? LastSendId { get; private set; }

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

    public async Task<SisImportResult> ImportAsync(IReadOnlyList<SisImportRow> rows, bool dryRun, SisSendContext? context = null,
        CancellationToken cancellationToken = default)
    {
        var numbers = rows.Select(r => r.RowNumber).ToList();
        var text = await PostLoggedAsync("api/expenses/import", new { dryRun, rows }, dryRun, context,
            (_, body) => SisImportAnswer.Verdict(Host, dryRun, numbers, body), "the expenses", cancellationToken);
        return Deserialize<SisImportResult>(text);
    }

    public Task<IReadOnlyList<SisBranchFull>> GetBranchesAsync(bool includeInactive, CancellationToken cancellationToken = default)
        => GetListAsync<SisBranchFull>(includeInactive ? "api/branches?includeInactive=true" : "api/branches", BranchesWhat, cancellationToken);

    private const string BranchesWhat = "the list of SIS branches";

    private async Task<IReadOnlyList<T>> GetListAsync<T>(string path, string what, CancellationToken cancellationToken)
        => await GetAsync<List<T>>(path, what, cancellationToken);

    public async Task<string> PostLoggedAsync(string path, object body, bool dryRun, SisSendContext? context, Func<int, string, SisSendVerdict> classify,
        string what, CancellationToken cancellationToken = default)
    {
        if (_token is null) throw new InvalidOperationException("Sign in to SIS first.");
        var json = JsonSerializer.Serialize(body, Json);
        var logPath = "/" + path.TrimStart('/');
        var queryAt = logPath.IndexOf('?');
        if (queryAt >= 0) logPath = logPath[..queryAt];

        // 1. the row BEFORE the call: a send that cannot be logged is not made (a send to SIS is never silent)
        int? sendId = null;
        if (_sendLog is not null && context is not null)
        {
            try
            {
                sendId = await _sendLog.StartAsync(context, dryRun, Host, logPath, json);
            }
            catch (Exception)
            {
                throw new SisException("The HRMS could not record this send in its log, so nothing was sent to SIS. Try again in a moment.", "LogFailed");
            }
        }
        LastSendId = sendId;

        // 2. the call
        RawAnswer raw;
        try
        {
            raw = await SendAuthorizedAsync(() => new HttpRequestMessage(HttpMethod.Post, new Uri(_base, path))
            {
                Content = new StringContent(json, Encoding.UTF8, "application/json"),
            }, cancellationToken);
        }
        catch (SisException ex)
        {
            await FinishLogAsync(sendId, SisSendOutcomes.Of(ex), ex.StatusCode, null, null, ex.Message);
            throw;
        }
        catch (OperationCanceledException)
        {
            await FinishLogAsync(sendId, SisSendOutcomes.Lost, null, null, null, "The send was stopped before SIS answered: SIS may have received it.");
            throw;
        }

        // 3. the row AFTER it: SIS's status, "saved", its answer and the sentence
        if (raw.Status is < 200 or >= 300)
        {
            var problem = Problem(raw, what, signingIn: false, path: path);
            await FinishLogAsync(sendId, SisSendOutcomes.Of(problem), raw.Status, null, raw.Text, problem.Message);
            throw problem;
        }
        SisSendVerdict verdict;
        try
        {
            verdict = classify(raw.Status, raw.Text);
        }
        catch (Exception ex) when (ex is JsonException or InvalidOperationException or FormatException)
        {
            var notSis = NotSis();
            verdict = new SisSendVerdict(SisSendOutcomes.Lost, null, notSis.Message, notSis);
        }
        await FinishLogAsync(sendId, verdict.Outcome, raw.Status, verdict.Saved, raw.Text, verdict.Message);
        if (verdict.Failure is not null) throw verdict.Failure;
        return raw.Text;
    }

    private async Task FinishLogAsync(int? sendId, string outcome, int? status, bool? saved, string? response, string message)
    {
        if (sendId is not { } id || _sendLog is null) return;
        await _sendLog.FinishAsync(id, outcome, status, saved, response, message);   // never throws
    }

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
        var raw = await SendAuthorizedAsync(build, cancellationToken);
        if (raw.Status is < 200 or >= 300)
            throw Problem(raw, what, signingIn: false);
        return Deserialize<T>(raw.Text);
    }

    /// <summary>What SIS answered, read whole (the body is kept for the send log and read once).</summary>
    private sealed record RawAnswer(int Status, string Text, Uri? Location);

    /// <summary>
    /// A call with the access token. A 401 renews the session once with its refresh token and asks again (never a new
    /// sign-in); a second 401 ends it. Transport failures are SisExceptions (Timeout, Unreachable).
    /// </summary>
    private async Task<RawAnswer> SendAuthorizedAsync(Func<HttpRequestMessage> build, CancellationToken cancellationToken)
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
            return await ReadRawAsync(response, cancellationToken);
        }
    }

    private static async Task<RawAnswer> ReadRawAsync(HttpResponseMessage response, CancellationToken cancellationToken)
    {
        string text;
        try
        {
            text = await response.Content.ReadAsStringAsync(cancellationToken);
        }
        catch (HttpRequestException)
        {
            text = string.Empty;
        }
        return new RawAnswer((int)response.StatusCode, text, response.Headers.Location);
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
        => Deserialize<T>((await ReadRawAsync(response, cancellationToken)).Text);

    /// <summary>SIS's JSON as <typeparamref name="T"/>; anything that is not (a web page at the address, null) is "not SIS".</summary>
    private T Deserialize<T>(string text)
    {
        try
        {
            var value = string.IsNullOrWhiteSpace(text) ? default : JsonSerializer.Deserialize<T>(text, Json);
            return value ?? throw NotSis();
        }
        catch (JsonException)
        {
            throw NotSis();
        }
        catch (NotSupportedException)
        {
            throw NotSis();
        }
    }

    private SisException NotSis() => new($"The answer from {Host} is not SIS. Check the SIS address.", "NotSis");

    /// <summary>A refusal, in the words SIS gave (its "detail", then the field messages), and what to do about it.</summary>
    /// <param name="passwordSent">The request carried the password (the sign-in itself): only its 401 is a refused password.</param>
    private async Task<SisException> ProblemAsync(HttpResponseMessage response, string what, bool signingIn, CancellationToken cancellationToken,
        bool passwordSent = false)
        => Problem(await ReadRawAsync(response, cancellationToken), what, signingIn, passwordSent);

    /// <param name="path">The route a POST went to: SIS v33's booking routes word a 404 and a 403 of their own (script 133).</param>
    private SisException Problem(RawAnswer raw, string what, bool signingIn, bool passwordSent = false, string? path = null)
    {
        var status = raw.Status;
        var (detail, fields) = ReadProblem(raw.Text);
        var said = detail ?? (fields.Count > 0 ? fields[0] : null);
        var more = fields.Where(f => !string.Equals(f, said, StringComparison.Ordinal)).Take(4).ToList();
        var sentence = said is null ? null : string.Join(" ", new[] { said }.Concat(more));
        var booking = SisBookingRoutes.Is(path);
        if (booking && status == 404)
            return SisBookingRoutes.NotFound(path!, detail, what);
        if (booking && status == 403)
            return new SisException($"The SIS user may not do this ({what}): {sentence ?? "no permission."} {SisBookingRoutes.RightsAdvice}", "Forbidden", status);

        if (status is >= 300 and < 400)
        {
            // Never followed (CreateHandler): a redirect would send the request, password included, wherever it points.
            var to = raw.Location is { IsAbsoluteUri: true } location ? location.Host : null;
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
            403 => new SisException($"The SIS user may not do this ({what}): {sentence ?? "no permission."} {(what == BranchesWhat ? "Give it Branches.View in SIS." : "Give it the Expenses permissions in SIS.")}", "Forbidden", status),
            404 => new SisException($"SIS answered \"not found\" for {what}. Check the SIS address{(signingIn ? " and the company" : string.Empty)}.", "NotFound", status),
            >= 500 => new SisException($"SIS is not working right now (error {status}). Try again later.", "Server", status),
            _ => new SisException($"SIS refused {what}: {sentence ?? $"error {status}."}", "Refused", status),
        };
    }

    private static (string? Detail, List<string> Fields) ReadProblem(string? text)
    {
        var fields = new List<string>();
        try
        {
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
        catch (Exception ex) when (ex is JsonException or InvalidOperationException)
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
