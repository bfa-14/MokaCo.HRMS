using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using MokaCo.HRMS.Services.Payroll.Sis;

namespace MokaCo.HRMS.Tests.Payroll;

/// <summary>
/// THE SIS API CLIENT (script 127) against recorded answers, no network (and a stand-in server on this computer for the
/// same-server pin): the sign-in, ONCE (a company code looked up on the public company list), the token on every call, a
/// dry run then the real import with every cell as text, one refresh of the session after a 401 and never a second
/// sign-in, the testing site's database key on every request, and every refusal said in SIS's own words with what to
/// do: a wrong password (never tried again), a locked account, the Expenses module off (404), a missing permission, a
/// page that is not SIS. The password never appears in an error. Nothing here reaches a real SIS.
/// </summary>
public class SisClientTests
{
    private const string Base = "https://test.sis.example";
    private const string Password = "not-a-real-password";

    /// <summary>Answers each request with the next recorded response and keeps what was sent.</summary>
    private sealed class Recorded(params (HttpStatusCode Status, string Body)[] answers) : HttpMessageHandler
    {
        private readonly Queue<(HttpStatusCode Status, string Body)> _answers = new(answers);
        public List<(HttpMethod Method, string Url, string Body, string? Auth)> Sent { get; } = [];
        public List<string?> Databases { get; } = [];

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Sent.Add((request.Method, request.RequestUri!.ToString(),
                request.Content is null ? string.Empty : await request.Content.ReadAsStringAsync(cancellationToken),
                request.Headers.Authorization?.ToString()));
            Databases.Add(request.Headers.TryGetValues(SisLinkDefaults.DatabaseHeader, out var keys) ? string.Join(",", keys) : null);
            if (_answers.Count == 0) throw new HttpRequestException("Connection refused (no recorded answer left)");
            var (status, body) = _answers.Dequeue();
            return new HttpResponseMessage(status) { Content = new StringContent(body, Encoding.UTF8, body.StartsWith('<') ? "text/html" : "application/json") };
        }
    }

    private static SisClient Client(Recorded handler, string? databaseKey = null) => new(new HttpClient(handler), Base + "/", databaseKey);

    private static (HttpStatusCode, string) Ok(string body) => (HttpStatusCode.OK, body);

    private static string Login(string token = "token-1") =>
        $$$"""
        {"accessToken":"{{{token}}}","expiresAt":"2026-12-02T10:15:00Z","refreshToken":"r","refreshExpiresAt":"2026-12-09T10:00:00Z",
         "session":{"user":{"id":5,"fullName":"HRMS","email":"hrms@example.com"},"company":{"id":2,"code":"MOKA","name":"Moka & Co"},
         "permissions":["Expenses.View","Expenses.Post"],"modules":["Expenses"]}}
        """;

    private static string Problem(int status, string detail, string? errors = null) =>
        $$"""{"type":"x","title":"Problem","status":{{status}},"detail":"{{detail}}"{{(errors is null ? "" : ",\"errors\":" + errors)}}}""";

    private const string Companies = """[{"id":1,"code":"DEMO","name":"Demo"},{"id":2,"code":"MOKA","name":"Moka & Co"}]""";

    private static readonly SisImportRow Row = new()
    {
        RowNumber = 1, Date = "2026-11-30", Branch = "HAM", Category = "Salaries", Amount = "1234.50", Currency = "USD", Payment = "Bank",
        Description = "Payroll November 2026 - Hamra", Reference = "HRMS-RUN-12-202611-3",
    };

    [Fact]
    public async Task Sign_in_looks_up_a_company_code_then_sends_the_id_and_keeps_the_session()
    {
        var handler = new Recorded(Ok(Companies), Ok(Login()));
        var client = Client(handler);

        await client.SignInAsync("moka", "hrms@example.com", Password);

        Assert.Equal(2, handler.Sent.Count);
        Assert.Equal((HttpMethod.Get, Base + "/api/auth/companies", (string?)null), (handler.Sent[0].Method, handler.Sent[0].Url, handler.Sent[0].Auth));
        Assert.Equal(Base + "/api/auth/login", handler.Sent[1].Url);
        using var body = JsonDocument.Parse(handler.Sent[1].Body);
        Assert.Equal(2, body.RootElement.GetProperty("companyId").GetInt32());
        Assert.Equal("hrms@example.com", body.RootElement.GetProperty("email").GetString());
        Assert.Equal(Password, body.RootElement.GetProperty("password").GetString());
        Assert.Equal("Moka & Co", client.Session?.Company?.Name);
        Assert.Contains("Expenses.Post", client.Session!.Permissions);

        // an id needs no lookup
        var direct = new Recorded(Ok(Login()));
        await Client(direct).SignInAsync(" 2 ", "hrms@example.com", Password);
        Assert.Equal(Base + "/api/auth/login", Assert.Single(direct.Sent).Url);

        // an unknown code says so
        var unknown = await Assert.ThrowsAsync<SisException>(() => Client(new Recorded(Ok(Companies))).SignInAsync("NOPE", "a@b.c", Password));
        Assert.Equal("SIS has no company \"NOPE\". Enter its id or its code as SIS shows it.", unknown.Message);
    }

    [Fact]
    public async Task A_dry_run_then_the_real_import_carry_the_token_and_every_cell_as_text()
    {
        var check = """{"dryRun":true,"saved":false,"rows":[{"rowNumber":1,"action":"add","id":null,"code":null,"errors":null}],"added":1,"failed":0,"notes":[]}""";
        var saved = """{"dryRun":false,"saved":true,"rows":[{"rowNumber":1,"action":"add","id":41,"code":"EXP-2026-00012","errors":null}],"added":1,"failed":0,"notes":["1 expense(s) were posted"]}""";
        var handler = new Recorded(Ok(Login()), Ok(check), Ok(saved));
        var client = Client(handler);
        await client.SignInAsync("2", "hrms@example.com", Password);

        var dry = await client.ImportAsync([Row], dryRun: true);
        var real = await client.ImportAsync([Row], dryRun: false);

        Assert.False(dry.Saved);
        Assert.True(real.Saved);
        Assert.Equal(("EXP-2026-00012", (int?)41), (real.Rows[0].Code, real.Rows[0].Id));
        foreach (var call in handler.Sent.Skip(1))
        {
            Assert.Equal(Base + "/api/expenses/import", call.Url);
            Assert.Equal("Bearer token-1", call.Auth);
        }
        using var body = JsonDocument.Parse(handler.Sent[1].Body);
        Assert.True(body.RootElement.GetProperty("dryRun").GetBoolean());
        var row = body.RootElement.GetProperty("rows")[0];
        Assert.Equal(("1234.50", "Bank", "USD", "HAM", "2026-11-30", "HRMS-RUN-12-202611-3"),
            (row.GetProperty("amount").GetString(), row.GetProperty("payment").GetString(), row.GetProperty("currency").GetString(),
             row.GetProperty("branch").GetString(), row.GetProperty("date").GetString(), row.GetProperty("reference").GetString()));
        Assert.Equal(1, row.GetProperty("rowNumber").GetInt32());
        Assert.False(JsonDocument.Parse(handler.Sent[2].Body).RootElement.GetProperty("dryRun").GetBoolean());
    }

    [Fact]
    public async Task A_401_renews_the_session_once_with_its_refresh_token_and_never_signs_in_again()
    {
        var lookups = """
            {"baseCurrencyCode":"USD","defaultBranchId":3,"branches":[{"id":3,"code":"HAM","name":"Hamra","isHeadOffice":false}],
             "categories":[{"id":1,"name":"Salaries","isActive":true}],"currencies":[{"id":1,"code":"USD","isActive":true,"isBase":true}]}
            """;
        var handler = new Recorded(Ok(Login("token-1")), (HttpStatusCode.Unauthorized, Problem(401, "Your session has ended.")), Ok(Login("token-2")), Ok(lookups));
        var client = Client(handler);
        await client.SignInAsync("2", "hrms@example.com", Password);

        var answer = await client.GetLookupsAsync();

        Assert.Equal("Hamra", Assert.Single(answer.Branches).Name);
        Assert.Equal(4, handler.Sent.Count);
        Assert.Equal("Bearer token-1", handler.Sent[1].Auth);
        Assert.Equal(Base + "/api/auth/refresh", handler.Sent[2].Url);                       // the session renewed, not a sign-in
        Assert.Equal("r", JsonDocument.Parse(handler.Sent[2].Body).RootElement.GetProperty("refreshToken").GetString());
        Assert.DoesNotContain(Password, handler.Sent[2].Body);
        Assert.Equal("Bearer token-2", handler.Sent[3].Auth);
        Assert.Single(handler.Sent, x => x.Url == Base + "/api/auth/login");               // the password went once

        // a second 401 straight after the renewal is not chased again
        var twice = new Recorded(Ok(Login()), (HttpStatusCode.Unauthorized, "{}"), Ok(Login()), (HttpStatusCode.Unauthorized, "{}"));
        var again = Client(twice);
        await again.SignInAsync("2", "a@b.c", Password);
        var ended = await Assert.ThrowsAsync<SisException>(() => again.GetLookupsAsync());
        Assert.Equal("Session", ended.Kind);
        Assert.Equal(4, twice.Sent.Count);

        // SIS ended the session (a password reset by an administrator ends every session): the renewal's 401 stops it, with
        // no sign-in attempt behind it
        var reset = new Recorded(Ok(Login()), (HttpStatusCode.Unauthorized, "{}"), (HttpStatusCode.Unauthorized, Problem(401, "Your session has ended. Please sign in again.")));
        var stopped = Client(reset);
        await stopped.SignInAsync("2", "a@b.c", Password);
        var gone = await Assert.ThrowsAsync<SisException>(() => stopped.GetLookupsAsync());
        Assert.Equal(("Session", 3), (gone.Kind, reset.Sent.Count));
        Assert.StartsWith("SIS ended the session and did not renew it", gone.Message);
        Assert.Single(reset.Sent, x => x.Url == Base + "/api/auth/login");

        // one sign-in per piece of work
        await Assert.ThrowsAsync<InvalidOperationException>(() => stopped.SignInAsync("2", "a@b.c", Password));
    }

    [Fact]
    public async Task The_Expenses_module_off_is_a_404_said_plainly()
    {
        var handler = new Recorded(Ok(Login()), (HttpStatusCode.NotFound, Problem(404, "This feature is not switched on for your company.")));
        var client = Client(handler);
        await client.SignInAsync("2", "a@b.c", Password);

        var ex = await Assert.ThrowsAsync<SisException>(() => client.GetLookupsAsync());

        Assert.Equal("ModuleOff", ex.Kind);
        Assert.Equal("The Expenses module is off in SIS for this company (SIS says: \"This feature is not switched on for your company.\"). It must be switched on in SIS first.", ex.Message);

        // a 404 without SIS's words is a wrong address
        var lost = new Recorded(Ok(Login()), (HttpStatusCode.NotFound, ""));
        var other = Client(lost);
        await other.SignInAsync("2", "a@b.c", Password);
        var notFound = await Assert.ThrowsAsync<SisException>(() => other.ImportAsync([Row], true));
        Assert.Equal("SIS answered \"not found\" for the expenses. Check the SIS address.", notFound.Message);
    }

    [Fact]
    public async Task Sign_in_refusals_say_what_SIS_said_and_never_the_password()
    {
        var wrong = await Assert.ThrowsAsync<SisException>(() =>
            Client(new Recorded((HttpStatusCode.Unauthorized, Problem(401, "Invalid email or password.")))).SignInAsync("2", "a@b.c", Password));
        Assert.Equal(("PasswordRefused", (int?)401), (wrong.Kind, wrong.StatusCode));
        Assert.Equal("SIS refused the sign-in: Invalid email or password. Nothing will sign in to SIS with this SIS user again until it is saved again on "
                     + "the SIS link page: check its e-mail and password in SIS first (5 wrong passwords in a row lock the SIS account for 15 minutes).", wrong.Message);
        Assert.DoesNotContain(Password, wrong.Message);

        // 429 to the sign-in itself: the SIS user is locked after too many wrong passwords (SIS answers the 5th so): the saved
        // password may be wrong and is never tried again; SIS's limit of requests from one address passes by itself
        var locked = await Assert.ThrowsAsync<SisException>(() =>
            Client(new Recorded(((HttpStatusCode)429, Problem(429, "Too many failed sign-in attempts. Try again in 12 minute(s).")))).SignInAsync("2", "a@b.c", Password));
        Assert.Equal(("LockedOut", (int?)429), (locked.Kind, locked.StatusCode));
        Assert.Equal("SIS has locked the SIS user for now: Too many failed sign-in attempts. Try again in 12 minute(s). The saved password may be wrong. "
                     + SisClient.PasswordRefusedAdvice, locked.Message);
        var busy = await Assert.ThrowsAsync<SisException>(() =>
            Client(new Recorded(((HttpStatusCode)429, Problem(429, "Too many requests. Wait a minute and try again.")))).SignInAsync("2", "a@b.c", Password));
        Assert.Equal(("Locked", "SIS refused for now: Too many requests. Wait a minute and try again."), (busy.Kind, busy.Message));

        var noAccess = await Assert.ThrowsAsync<SisException>(() =>
            Client(new Recorded((HttpStatusCode.Forbidden, Problem(403, "You do not have access to this company.")))).SignInAsync("2", "a@b.c", Password));
        Assert.Equal("SIS refused the sign-in: You do not have access to this company.", noAccess.Message);
        Assert.Equal("SignIn", noAccess.Kind);                                 // not a password: nothing is blocked for it

        // only the request that carried the password can refuse it: a 401 on the public company list is something else
        var list = await Assert.ThrowsAsync<SisException>(() =>
            Client(new Recorded((HttpStatusCode.Unauthorized, Problem(401, "Unauthorized")))).SignInAsync("MOKA", "a@b.c", Password));
        Assert.Equal("SignIn", list.Kind);
    }

    [Fact]
    public async Task Other_refusals_carry_the_detail_and_the_field_messages()
    {
        var handler = new Recorded(Ok(Login()),
            (HttpStatusCode.Forbidden, Problem(403, "You do not have permission to do this (requires Expenses.Post).")),
            (HttpStatusCode.BadRequest, Problem(400, "The file has no expenses to import.", """{"rows":["The file has no expenses to import."],"rows[0].amount":["The amount must be more than 0."]}""")),
            (HttpStatusCode.ServiceUnavailable, ""),
            Ok("<html><body>Welcome to nginx</body></html>"));
        var client = Client(handler);
        await client.SignInAsync("2", "a@b.c", Password);

        var forbidden = await Assert.ThrowsAsync<SisException>(() => client.ImportAsync([Row], true));
        Assert.Equal("The SIS user may not do this (the expenses): You do not have permission to do this (requires Expenses.Post). Give it the Expenses permissions in SIS.", forbidden.Message);

        var refused = await Assert.ThrowsAsync<SisException>(() => client.ImportAsync([Row], true));
        Assert.Equal("SIS refused the expenses: The file has no expenses to import. The amount must be more than 0.", refused.Message);

        var down = await Assert.ThrowsAsync<SisException>(() => client.ImportAsync([Row], true));
        Assert.Equal(("Server", "SIS is not working right now (error 503). Try again later."), (down.Kind, down.Message));

        var page = await Assert.ThrowsAsync<SisException>(() => client.ImportAsync([Row], true));
        Assert.Equal(("NotSis", "The answer from test.sis.example is not SIS. Check the SIS address."), (page.Kind, page.Message));

        var unreachable = await Assert.ThrowsAsync<SisException>(() => client.ImportAsync([Row], true));
        Assert.Equal("Unreachable", unreachable.Kind);
        Assert.StartsWith("SIS could not be reached at test.sis.example:", unreachable.Message);
    }

    [Fact]
    public async Task The_search_for_a_run_keeps_only_its_posted_expenses()
    {
        var page = """
            {"items":[
            {"id":41,"number":"EXP-2026-00012","status":"Posted","branchId":3,"branchName":"Hamra","amount":4444.84,"amountBase":4444.84,"currencyCode":"USD","reference":"HRMS-RUN-12-202611-3"},
            {"id":42,"number":null,"status":"Draft","branchName":"Hamra","amount":1,"reference":"HRMS-RUN-12-202611-3"},
            {"id":43,"number":"EXP-2026-00013","status":"Posted","branchName":"Hamra","amount":5,"reference":"see HRMS-RUN-12-202611-3 too"}],
            "totalCount":3,"page":1,"pageSize":100,"postedTotal":4449.84}
            """;
        var handler = new Recorded(Ok(Login()), Ok(page));
        var client = Client(handler);
        await client.SignInAsync("2", "a@b.c", Password);

        var found = await client.FindPostedAsync("HRMS-RUN-12-202611-");

        var one = Assert.Single(found);
        Assert.Equal(("EXP-2026-00012", 4444.84m, "Hamra"), (one.Number, one.Amount, one.BranchName));
        Assert.Equal(Base + "/api/expenses?search=HRMS-RUN-12-202611-&status=posted&pageSize=100", handler.Sent[1].Url);
    }

    [Fact]
    public async Task A_redirect_is_never_followed_and_says_to_check_the_address()
    {
        // the "sis" client's handler follows no redirect: a 307/308 would send the sign-in, password included, elsewhere
        var handler = Assert.IsType<SocketsHttpHandler>(SisLinkDefaults.CreateHandler());
        Assert.False(handler.AllowAutoRedirect);
        Assert.True(handler.UseProxy);                                        // the server's proxy settings still apply
        Assert.Null(handler.ConnectCallback);
        var pinned = Assert.IsType<SocketsHttpHandler>(SisLinkDefaults.CreateHandler(sameServer: true));
        Assert.False(pinned.AllowAutoRedirect);
        Assert.False(pinned.UseProxy);                                        // this computer: no proxy in between
        Assert.NotNull(pinned.ConnectCallback);

        var moved = new Recorded((HttpStatusCode.PermanentRedirect, ""));
        var refusal = await Assert.ThrowsAsync<SisException>(() => Client(moved).SignInAsync("2", "a@b.c", Password));
        Assert.Equal("NotSis", refusal.Kind);
        Assert.Equal("SIS at test.sis.example sends the request on to another address; nothing was sent there. Check the SIS address on the SIS link page: enter the address SIS opens on.",
            refusal.Message);
        Assert.Single(moved.Sent);
    }

    [Fact]
    public async Task Signing_out_ends_every_session_the_client_opened_and_never_fails()
    {
        var handler = new Recorded(Ok(Login("token-1").Replace("\"refreshToken\":\"r\"", "\"refreshToken\":\"refresh-1\"")),
            (HttpStatusCode.Unauthorized, "{}"),
            Ok(Login("token-2").Replace("\"refreshToken\":\"r\"", "\"refreshToken\":\"refresh-2\"")),   // a renewal that names another session
            Ok("""{"branches":[],"categories":[],"currencies":[]}"""),
            (HttpStatusCode.NoContent, ""));        // the first sign-out; the second finds no answer left (a refused connection)
        var client = Client(handler);
        await client.SignInAsync("2", "a@b.c", Password);
        await client.GetLookupsAsync();             // a 401: renewed

        await client.SignOutAsync();

        var outs = handler.Sent.Where(s => s.Url == Base + "/api/auth/logout").ToList();
        Assert.Equal(2, outs.Count);
        Assert.Equal("refresh-1", JsonDocument.Parse(outs[0].Body).RootElement.GetProperty("refreshToken").GetString());
        Assert.Equal("refresh-2", JsonDocument.Parse(outs[1].Body).RootElement.GetProperty("refreshToken").GetString());
        Assert.All(outs, o => Assert.Null(o.Auth));
        Assert.DoesNotContain(outs, o => o.Body.Contains(Password));

        // SIS's usual renewal returns the same refresh token: one session, one sign-out
        var same = new Recorded(Ok(Login()), (HttpStatusCode.Unauthorized, "{}"), Ok(Login("token-2")),
            Ok("""{"branches":[],"categories":[],"currencies":[]}"""), (HttpStatusCode.NoContent, ""));
        var once = Client(same);
        await once.SignInAsync("2", "a@b.c", Password);
        await once.GetLookupsAsync();
        await once.SignOutAsync();
        Assert.Single(same.Sent, x => x.Url == Base + "/api/auth/logout");

        // after it, the client holds nothing: no token for a call, and a second sign-out sends nothing
        await Assert.ThrowsAsync<InvalidOperationException>(() => client.GetLookupsAsync());
        var before = handler.Sent.Count;
        await client.SignOutAsync();
        Assert.Equal(before, handler.Sent.Count);

        // before a sign-in there is nothing to end
        var idle = new Recorded();
        await Client(idle).SignOutAsync();
        Assert.Empty(idle.Sent);
    }

    [Fact]
    public async Task The_testing_site_s_database_key_goes_with_every_request_the_sign_in_included()
    {
        var handler = new Recorded(Ok(Companies), Ok(Login()), (HttpStatusCode.Unauthorized, "{}"), Ok(Login("token-2")),
            Ok("""{"branches":[],"categories":[],"currencies":[]}"""), (HttpStatusCode.NoContent, ""));
        var client = Client(handler, databaseKey: " Gamma ");

        await client.SignInAsync("MOKA", "a@b.c", Password);
        await client.GetLookupsAsync();
        await client.SignOutAsync();

        Assert.Equal(["/api/auth/companies", "/api/auth/login", "/api/expenses/lookups", "/api/auth/refresh", "/api/expenses/lookups", "/api/auth/logout"],
            handler.Sent.Select(x => x.Url[Base.Length..]));
        Assert.All(handler.Databases, d => Assert.Equal("gamma", d));
        Assert.Equal(6, handler.Databases.Count);

        // none for production and the main database
        var plain = new Recorded(Ok(Login()));
        await Client(plain).SignInAsync("2", "a@b.c", Password);
        Assert.Null(Assert.Single(plain.Databases));

        // a key SIS does not know: its 404 is said as such
        var unknown = await Assert.ThrowsAsync<SisException>(() => Client(new Recorded(
            (HttpStatusCode.NotFound, Problem(404, "This database was not found. Please check the address you were given."))), "nope").SignInAsync("2", "a@b.c", Password));
        Assert.StartsWith("SIS has no database with this key", unknown.Message);
    }

    [Theory]
    [InlineData("gamma", "gamma", null)]
    [InlineData(" Gamma-2 ", "gamma-2", null)]
    [InlineData("", null, null)]
    [InlineData(null, null, null)]
    [InlineData("-gamma", null, "problem")]
    [InlineData("gamma db", null, "problem")]
    [InlineData("gamma_db", null, "problem")]
    [InlineData("abcdefghijklmnopqrstu", null, "problem")]
    public void A_database_key_is_read_as_SIS_reads_it(string? typed, string? key, string? problem)
    {
        var (k, p) = SisDatabaseKey.Normalize(typed);
        Assert.Equal(key, k);
        Assert.Equal(problem is not null, p is not null);
    }

    /* ---- the same-server pin, against a stand-in server on this computer (no real SIS) ---- */

    [Fact]
    public async Task The_same_server_pin_connects_to_this_computer_and_keeps_the_real_name_in_the_Host_header()
    {
        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var port = ((IPEndPoint)listener.LocalEndpoint).Port;
        var served = Task.Run(async () =>
        {
            using var tcp = await listener.AcceptTcpClientAsync();
            await using var stream = tcp.GetStream();
            var buffer = new byte[4096];
            var text = new StringBuilder();
            while (!text.ToString().Contains("\r\n\r\n", StringComparison.Ordinal))
            {
                var n = await stream.ReadAsync(buffer);
                if (n == 0) break;
                text.Append(Encoding.ASCII.GetString(buffer, 0, n));
            }
            await stream.WriteAsync(Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n[]"));
            return text.ToString();
        });

        // a name that resolves nowhere (.invalid, RFC 2606): only the pin reaches the stand-in
        using var http = new HttpClient(SisLinkDefaults.CreateHandler(sameServer: true)) { Timeout = TimeSpan.FromSeconds(20) };
        using var response = await http.GetAsync($"http://sis.invalid:{port}/api/auth/companies");
        var request = await served;

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.StartsWith("GET /api/auth/companies HTTP/1.1", request);
        Assert.Contains($"Host: sis.invalid:{port}", request);
    }

    [Fact]
    public async Task The_same_server_pin_keeps_the_real_name_for_TLS_and_checks_the_certificate_against_it()
    {
        using var key = RSA.Create(2048);
        var wanted = new CertificateRequest("CN=sis.invalid", key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        var names = new SubjectAlternativeNameBuilder();
        names.AddDnsName("sis.invalid");
        wanted.CertificateExtensions.Add(names.Build());
        using var made = wanted.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(1));
        using var certificate = X509CertificateLoader.LoadPkcs12(made.Export(X509ContentType.Pfx), null);

        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var port = ((IPEndPoint)listener.LocalEndpoint).Port;
        var served = Task.Run(async () =>
        {
            using var tcp = await listener.AcceptTcpClientAsync();
            await using var tls = new SslStream(tcp.GetStream());
            string? asked = null;
            try
            {
                await tls.AuthenticateAsServerAsync(new SslServerAuthenticationOptions
                {
                    ServerCertificateSelectionCallback = (_, name) => { asked = name; return certificate; },
                });
            }
            catch (Exception ex) when (ex is AuthenticationException or IOException)
            {
                // the client refuses a certificate nobody vouches for: expected
            }
            return asked;
        });

        var handler = Assert.IsType<SocketsHttpHandler>(SisLinkDefaults.CreateHandler(sameServer: true));
        SslPolicyErrors? seen = null;
        handler.SslOptions.RemoteCertificateValidationCallback = (_, _, _, errors) => { seen = errors; return false; };
        using var http = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(20) };

        await Assert.ThrowsAsync<HttpRequestException>(() => http.GetAsync($"https://sis.invalid:{port}/api/auth/companies"));

        Assert.Equal("sis.invalid", await served);                                     // SNI: the real name, not 127.0.0.1
        Assert.NotNull(seen);
        Assert.False(seen!.Value.HasFlag(SslPolicyErrors.RemoteCertificateNameMismatch));  // checked against the real name
        Assert.True(seen.Value.HasFlag(SslPolicyErrors.RemoteCertificateChainErrors));     // and still checked: self-signed is refused
    }

    /// <summary>A certificate SIS's name does not match, through the same-server pin: said plainly, with where to look.</summary>
    [Fact]
    public async Task A_certificate_refused_through_the_pin_says_why_and_that_it_is_on_this_computer()
    {
        using var key = RSA.Create(2048);
        var other = new CertificateRequest("CN=other.invalid", key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        var names = new SubjectAlternativeNameBuilder();
        names.AddDnsName("other.invalid");
        other.CertificateExtensions.Add(names.Build());
        using var made = other.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(1));
        using var certificate = X509CertificateLoader.LoadPkcs12(made.Export(X509ContentType.Pfx), null);

        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var port = ((IPEndPoint)listener.LocalEndpoint).Port;
        var served = Task.Run(async () =>
        {
            using var tcp = await listener.AcceptTcpClientAsync();
            await using var tls = new SslStream(tcp.GetStream());
            try
            {
                await tls.AuthenticateAsServerAsync(new SslServerAuthenticationOptions { ServerCertificate = certificate });
            }
            catch (Exception ex) when (ex is AuthenticationException or IOException)
            {
                // the client refuses it: expected
            }
        });

        using var http = new HttpClient(SisLinkDefaults.CreateHandler(sameServer: true)) { Timeout = TimeSpan.FromSeconds(20) };
        var client = new SisClient(http, $"https://sis.invalid:{port}", sameServer: true);
        var refused = await Assert.ThrowsAsync<SisException>(() => client.SignInAsync("2", "a@b.c", Password));
        await served;

        Assert.Equal("Unreachable", refused.Kind);
        Assert.StartsWith("SIS's certificate is not valid for sis.invalid (it is made out to another name than sis.invalid", refused.Message);
        Assert.EndsWith($"Check the SIS address, or the certificate nginx serves for sis.invalid on this computer (127.0.0.1:{port}).", refused.Message);
        Assert.DoesNotContain("inner exception", refused.Message);
        Assert.DoesNotContain(Password, refused.Message);
    }

    /// <summary>Nothing listening where the pin connects: the message names this computer, not only SIS's public name.</summary>
    [Fact]
    public async Task A_refused_connection_through_the_pin_names_this_computer()
    {
        var probe = new TcpListener(IPAddress.Loopback, 0);
        probe.Start();
        var port = ((IPEndPoint)probe.LocalEndpoint).Port;
        probe.Stop();                                                      // nothing listens there now

        using var http = new HttpClient(SisLinkDefaults.CreateHandler(sameServer: true)) { Timeout = TimeSpan.FromSeconds(20) };
        var pinned = await Assert.ThrowsAsync<SisException>(() => new SisClient(http, $"https://sis.invalid:{port}", sameServer: true)
            .SignInAsync("2", "a@b.c", Password));

        Assert.Equal("Unreachable", pinned.Kind);
        Assert.StartsWith($"SIS could not be reached at sis.invalid on this computer (127.0.0.1:{port}): ", pinned.Message);
        Assert.EndsWith("Check that nginx answers for sis.invalid on 127.0.0.1.", pinned.Message);
    }

    /// <summary>Without the pin, a TLS failure is still said plainly (never .NET's "see inner exception"), and names no computer.</summary>
    [Fact]
    public async Task A_certificate_refused_without_the_pin_is_said_plainly()
    {
        var failing = new Throwing(new HttpRequestException("The SSL connection could not be established, see inner exception.",
            new AuthenticationException("The remote certificate is invalid according to the validation procedure: RemoteCertificateChainErrors")));
        var refused = await Assert.ThrowsAsync<SisException>(() => new SisClient(new HttpClient(failing), Base).SignInAsync("2", "a@b.c", Password));

        Assert.Equal("SIS's certificate is not valid for test.sis.example (it is not signed by an authority this computer trusts (self-signed, or expired)). "
                     + "Nothing was sent. Check the SIS address, or the certificate nginx serves for test.sis.example.", refused.Message);

        var other = new Throwing(new HttpRequestException("An error occurred while sending the request, see inner exception.",
            new IOException("The response ended prematurely.")));
        var cut = await Assert.ThrowsAsync<SisException>(() => new SisClient(new HttpClient(other), Base).SignInAsync("2", "a@b.c", Password));
        Assert.Equal("SIS could not be reached at test.sis.example: An error occurred while sending the request: The response ended prematurely.", cut.Message);
    }

    private sealed class Throwing(Exception error) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) => throw error;
    }

    [Fact]
    public async Task The_working_day_is_read_and_its_absence_is_no_failure()
    {
        var handler = new Recorded(Ok(Login()),
            Ok("""{"date":"2026-12-02","branchId":3,"branchName":"Hamra","isClosed":false,"unclosedPastDays":[],"canBackDate":true,"timeZone":"Asia/Beirut","dayStartsAt":"04:00"}"""),
            (HttpStatusCode.NotFound, Problem(404, "Branch not found.")));
        var client = Client(handler);
        await client.SignInAsync("2", "a@b.c", Password);

        var day = await client.GetWorkingDayAsync();
        Assert.Equal((new DateOnly(2026, 12, 2), true), (day!.Day, day.CanBackDate));
        Assert.Null(await client.GetWorkingDayAsync());
    }
}
