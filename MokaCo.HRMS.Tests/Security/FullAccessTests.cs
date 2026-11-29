using System.Data;
using System.IdentityModel.Tokens.Jwt;
using System.Security.Claims;
using Dapper;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;
using Microsoft.Extensions.DependencyInjection;
using Moq;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Api.Controllers;
using MokaCo.HRMS.Api.Hubs;
using MokaCo.HRMS.Model.Security;
using MokaCo.HRMS.Model.Workflow;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Repository.Security;
using MokaCo.HRMS.Repository.Workflow;
using MokaCo.HRMS.Services.Auth;
using MokaCo.HRMS.Services.Security;
using MokaCo.HRMS.Services.Workflow;
using MokaCo.HRMS.Tests.Attendance;

namespace MokaCo.HRMS.Tests.Security;

/// <summary>
/// Script 126, the owner's decision: the Owner and Admin roles ALWAYS hold every permission - every code there is and
/// every code added later - with no ticked row. The sign-in token of such a user carries the full-access claim, every
/// [HasPermission] policy and every HasPermission check passes it, the Roles &amp; permissions page shows the two ticked
/// and the API refuses to change what they grant. The database half (docs/126_owner_admin_full_access.sql) is held to
/// the same list of role names by the database tests at the end (skipped when no database is reachable).
/// </summary>
[Collection(DatabaseCollection.Name)]
public class FullAccessTests
{
    /* ---- the list of roles ---- */

    [Theory]
    [InlineData("Owner", true)]
    [InlineData("Admin", true)]
    [InlineData("owner", true)]
    [InlineData("ADMIN", true)]
    [InlineData("Administrator", true)]
    [InlineData("System Admin", true)]
    [InlineData("SystemAdmin", true)]
    [InlineData(" Owner ", true)]
    [InlineData("HR", false)]
    [InlineData("General Manager", false)]
    [InlineData("GeneralManager", false)]
    [InlineData("OperationsManager", false)]
    [InlineData("Manager", false)]
    [InlineData("Employee", false)]
    [InlineData("Owners", false)]
    [InlineData("Admin assistant", false)]
    [InlineData("", false)]
    [InlineData(null, false)]
    public void The_owner_and_admin_under_their_spellings_and_nobody_else(string? role, bool full)
        => Assert.Equal(full, FullAccessRoles.IsFullAccess(role));

    [Fact]
    public void Any_one_full_access_role_among_several_is_enough()
    {
        Assert.True(FullAccessRoles.AnyFullAccess(["HR", "Owner"]));
        Assert.False(FullAccessRoles.AnyFullAccess(["HR", "Manager"]));
        Assert.False(FullAccessRoles.AnyFullAccess([]));
        Assert.False(FullAccessRoles.AnyFullAccess(null));
        Assert.True(new Role { Name = "Admin" }.FullAccess);
        Assert.False(new Role { Name = "HR" }.FullAccess);
    }

    /* ---- the authorization handler ---- */

    private static IAuthorizationService Authorization()
    {
        var services = new ServiceCollection();
        services.AddLogging();
        services.AddOptions();
        services.AddAuthorization();
        services.AddSingleton<IAuthorizationPolicyProvider, PermissionPolicyProvider>();
        return services.BuildServiceProvider().GetRequiredService<IAuthorizationService>();
    }

    private static ClaimsPrincipal Principal(bool fullAccess, params string[] permissions)
    {
        var claims = new List<Claim> { new(ClaimTypes.NameIdentifier, "7") };
        claims.AddRange(permissions.Select(p => new Claim("perm", p)));
        if (fullAccess) claims.Add(new Claim(FullAccessRoles.ClaimType, "true"));
        return new ClaimsPrincipal(new ClaimsIdentity(claims, "Test"));
    }

    [Theory]
    [InlineData("USER_MANAGE")]
    [InlineData("PAYROLL_APPROVE")]
    [InlineData("SYSTEM_RESET")]
    [InlineData("A_CODE_ADDED_NEXT_YEAR")]
    public async Task A_full_access_token_passes_every_permission_policy_with_no_perm_claim_at_all(string code)
    {
        var result = await Authorization().AuthorizeAsync(Principal(fullAccess: true), null, HasPermissionAttribute.Prefix + code);

        Assert.True(result.Succeeded, $"the Owner / Admin token must pass {code}");
    }

    [Fact]
    public async Task Anybody_else_still_needs_the_code_itself()
    {
        var auth = Authorization();
        var policy = HasPermissionAttribute.Prefix + "PAYROLL_RUN";

        Assert.False((await auth.AuthorizeAsync(Principal(fullAccess: false, "PAYROLL_VIEW"), null, policy)).Succeeded);
        Assert.True((await auth.AuthorizeAsync(Principal(fullAccess: false, "PAYROLL_RUN"), null, policy)).Succeeded);
    }

    [Fact]
    public async Task The_full_access_claim_counts_only_when_signed_in_and_only_with_its_own_value()
    {
        var auth = Authorization();
        var policy = HasPermissionAttribute.Prefix + "USER_MANAGE";
        var anonymous = new ClaimsPrincipal(new ClaimsIdentity([new Claim(FullAccessRoles.ClaimType, "true")]));   // no authentication type
        var wrongValue = new ClaimsPrincipal(new ClaimsIdentity([new Claim(FullAccessRoles.ClaimType, "false")], "Test"));

        Assert.False((await auth.AuthorizeAsync(anonymous, null, policy)).Succeeded);
        Assert.False((await auth.AuthorizeAsync(wrongValue, null, policy)).Succeeded);
        Assert.False(wrongValue.HasPermission("USER_MANAGE"));
    }

    [Fact]
    public void The_checks_in_the_controllers_pass_it_too()
    {
        var owner = Principal(fullAccess: true);

        Assert.True(owner.HasFullAccess());
        Assert.True(owner.HasPermission("REQUEST_VIEW_ALL"));
        Assert.True(owner.HasPermission("PAYROLL_VIEW"));
        Assert.True(owner.MayReadReference("EMP_VIEW"));
        Assert.False(Principal(fullAccess: false, "EMP_VIEW").HasPermission("REQUEST_VIEW_ALL"));
    }

    /* ---- the token ---- */

    [Fact]
    public void The_token_of_a_full_access_user_carries_the_claim_and_no_one_elses_does()
    {
        var jwt = new JwtTokenService(new JwtOptions { Issuer = "i", Audience = "a", SecretKey = new string('k', 48) });

        var full = new JwtSecurityTokenHandler().ReadJwtToken(jwt.CreateAccessToken(new User { UserId = 1, Username = "owner", FullAccess = true }, []).token);
        var plain = new JwtSecurityTokenHandler().ReadJwtToken(jwt.CreateAccessToken(new User { UserId = 2, Username = "hr" }, ["EMP_VIEW"]).token);

        Assert.Equal("true", full.Claims.Single(c => c.Type == FullAccessRoles.ClaimType).Value);
        Assert.DoesNotContain(plain.Claims, c => c.Type == FullAccessRoles.ClaimType);
    }

    private sealed class Auth
    {
        public readonly Mock<IUserRepository> Users = new();
        public readonly Mock<IRefreshTokenRepository> Tokens = new();
        public readonly Mock<IPasswordHasher> Hasher = new();
        public readonly Mock<IJwtTokenService> Jwt = new();
        public readonly AuthService Service;
        public bool? SignedWithFullAccess;

        public Auth(params string[] roles)
        {
            var user = new User { UserId = 7, Username = "sara", PasswordHash = "h", IsActive = true };
            Users.Setup(u => u.GetForLoginAsync("sara")).ReturnsAsync(user);
            Users.Setup(u => u.GetByIdAsync(7)).ReturnsAsync(user);
            Users.Setup(u => u.GetRoleNamesAsync(7)).ReturnsAsync(roles);
            Users.Setup(u => u.GetPermissionsAsync(7)).ReturnsAsync([new PermissionDto { Code = "EMP_VIEW" }]);
            Hasher.Setup(h => h.Verify("pw", "h")).Returns(true);
            Jwt.Setup(j => j.CreateRefreshToken()).Returns(("raw", "hash"));
            Jwt.Setup(j => j.CreateAccessToken(It.IsAny<User>(), It.IsAny<IEnumerable<string>>()))
               .Callback((User u, IEnumerable<string> _) => SignedWithFullAccess = u.FullAccess)
               .Returns(("access", DateTime.UtcNow.AddMinutes(15)));
            Tokens.Setup(t => t.IssueAsync(7, "h", "hash", It.IsAny<DateTime>(), It.IsAny<string?>()))
                  .ReturnsAsync(new IssuedRefreshToken { RefreshTokenId = 1, UserId = 7 });
            Service = new AuthService(Users.Object, Tokens.Object, Hasher.Object, Jwt.Object, new JwtOptions());
        }
    }

    [Theory]
    [InlineData(true, "Owner")]
    [InlineData(true, "HR", "Admin")]
    [InlineData(false, "HR")]
    [InlineData(false)]
    public async Task Sign_in_reads_the_roles_and_marks_the_token_and_the_current_user(bool full, params string[] roles)
    {
        var a = new Auth(roles);

        var signedIn = await a.Service.LoginAsync(new LoginRequest { Username = "sara", Password = "pw" }, "10.0.0.1");
        var me = await a.Service.GetCurrentUserAsync(7);

        Assert.True(signedIn.Success);
        Assert.Equal(full, a.SignedWithFullAccess);
        Assert.Equal(full, me!.FullAccess);
        Assert.Equal(["EMP_VIEW"], me.Permissions);
    }

    /* ---- the Roles & permissions page's API ---- */

    private sealed class Roles
    {
        public readonly Mock<IRoleRepository> Repo = new();
        public readonly Mock<IPermissionRepository> Permissions = new();
        public readonly RolesController Controller;

        public Roles()
        {
            Repo.Setup(r => r.GetByIdAsync(1)).ReturnsAsync(new Role { RoleId = 1, Name = "Admin", IsSystem = true });
            Repo.Setup(r => r.GetByIdAsync(2)).ReturnsAsync(new Role { RoleId = 2, Name = "Owner", IsSystem = true });
            Repo.Setup(r => r.GetByIdAsync(3)).ReturnsAsync(new Role { RoleId = 3, Name = "HR", IsSystem = true });
            Repo.Setup(r => r.GetByIdAsync(8)).ReturnsAsync(new Role { RoleId = 8, Name = "Barista lead" });
            Repo.Setup(r => r.GetPermissionIdsAsync(It.IsAny<int>())).ReturnsAsync([14]);
            Permissions.Setup(p => p.GetAllAsync()).ReturnsAsync(
                [new Permission { PermissionId = 2, Code = "ROLE_MANAGE" }, new Permission { PermissionId = 1, Code = "USER_MANAGE" },
                 new Permission { PermissionId = 40, Code = "A_CODE_ADDED_LATER" }]);
            Controller = new RolesController(Repo.Object, Permissions.Object, Mock.Of<ILiveNotifier>())
            {
                ControllerContext = TestPrincipal.For(5),
            };
        }
    }

    [Theory]
    [InlineData(1)]
    [InlineData(2)]
    public async Task The_owner_and_admin_roles_read_as_every_permission_ticked(int roleId)
    {
        var r = new Roles();

        var ok = Assert.IsType<OkObjectResult>(await r.Controller.GetRolePermissions(roleId));

        Assert.Equal([1, 2, 40], Assert.IsAssignableFrom<IEnumerable<int>>(ok.Value));
        r.Repo.Verify(x => x.GetPermissionIdsAsync(It.IsAny<int>()), Times.Never());
    }

    [Fact]
    public async Task Another_role_reads_its_ticked_rows()
    {
        var r = new Roles();

        var ok = Assert.IsType<OkObjectResult>(await r.Controller.GetRolePermissions(3));

        Assert.Equal([14], Assert.IsAssignableFrom<IEnumerable<int>>(ok.Value));
    }

    [Theory]
    [InlineData(1)]
    [InlineData(2)]
    public async Task Changing_what_the_owner_or_admin_grants_is_refused_with_the_reason_and_nothing_is_saved(int roleId)
    {
        var r = new Roles();

        var conflict = Assert.IsType<ConflictObjectResult>(await r.Controller.SetRolePermissions(roleId, [1]));

        Assert.Contains(FullAccessRoles.CannotChange, conflict.Value!.ToString());
        r.Repo.Verify(x => x.SavePermissionsAsync(It.IsAny<int>(), It.IsAny<IEnumerable<int>>(), It.IsAny<int?>()), Times.Never());
        r.Repo.Verify(x => x.SetPermissionsAsync(It.IsAny<int>(), It.IsAny<IEnumerable<int>>(), It.IsAny<int?>()), Times.Never());
    }

    [Fact]
    public async Task Another_role_is_saved_through_the_procedure_and_by_the_old_replace_while_script_126_is_missing()
    {
        var r = new Roles();
        Assert.IsType<NoContentResult>(await r.Controller.SetRolePermissions(3, [1, 2]));
        r.Repo.Verify(x => x.SavePermissionsAsync(3, new[] { 1, 2 }, 5), Times.Once());

        var missing = new Roles();
        missing.Repo.Setup(x => x.SavePermissionsAsync(3, It.IsAny<IEnumerable<int>>(), 5))
               .ThrowsAsync(new MissingScriptException(Scripts.OwnerAdminFullAccess126, "security.usp_Role_SavePermissions", 2812));
        Assert.IsType<NoContentResult>(await missing.Controller.SetRolePermissions(3, [1, 2]));
        missing.Repo.Verify(x => x.SetPermissionsAsync(3, new[] { 1, 2 }, 5), Times.Once());
    }

    [Fact]
    public async Task An_unknown_role_is_not_found()
        => Assert.IsType<NotFoundObjectResult>(await new Roles().Controller.SetRolePermissions(99, [1]));

    [Theory]
    [InlineData("admin")]
    [InlineData("System Admin")]
    [InlineData(" Owner ")]
    public async Task No_new_role_may_take_a_full_access_name(string name)
    {
        var r = new Roles();

        var bad = Assert.IsType<BadRequestObjectResult>(await r.Controller.Create(new RoleRequest { Name = name }));

        Assert.Contains(FullAccessRoles.ReservedName, bad.Value!.ToString());
        r.Repo.Verify(x => x.CreateAsync(It.IsAny<string>(), It.IsAny<int?>()), Times.Never());
    }

    [Fact]
    public async Task The_two_keep_their_names_and_no_role_takes_theirs()
    {
        var r = new Roles();

        var keep = Assert.IsType<BadRequestObjectResult>(await r.Controller.Update(2, new RoleRequest { Name = "Partner" }));
        var take = Assert.IsType<BadRequestObjectResult>(await r.Controller.Update(8, new RoleRequest { Name = "Administrator" }));
        Assert.IsType<NoContentResult>(await r.Controller.Update(8, new RoleRequest { Name = "Shift lead" }));

        Assert.Contains(FullAccessRoles.KeepName, keep.Value!.ToString());
        Assert.Contains(FullAccessRoles.ReservedName, take.Value!.ToString());
        r.Repo.Verify(x => x.UpdateAsync(8, "Shift lead", 5), Times.Once());
        r.Repo.Verify(x => x.UpdateAsync(It.IsAny<int>(), It.IsIn("Partner", "Administrator"), It.IsAny<int>()), Times.Never());
    }

    /* ---- a rule that named "HR or Admin" ---- */

    [Theory]
    [InlineData("Owner", true)]
    [InlineData("Admin", true)]
    [InlineData("HR", true)]
    [InlineData("Manager", false)]
    public async Task Cancelling_somebody_elses_request_admits_hr_the_owner_and_the_admin(string role, bool allowed)
    {
        var repo = new Mock<IRequestRepository>();
        repo.Setup(x => x.GetByIdAsync(42)).ReturnsAsync(new RequestDetail
        {
            Header = new RequestHeader { RequestInstanceId = 42, RaisedByUserId = 11, EmployeeId = 12, RequestTypeCode = "LEAVE" },
        });
        repo.Setup(x => x.CancelAsync(42, 7, "no longer needed")).ReturnsAsync(new RequestClosedResult { RequestInstanceId = 42, Status = "Cancelled" });
        var users = new Mock<IUserRepository>();
        users.Setup(x => x.GetRoleNamesAsync(7)).ReturnsAsync([role]);
        var service = new RequestService(repo.Object, users.Object, Mock.Of<IPasswordHasher>());
        var caller = new RequestCaller(7, EmployeeId: 99, HasViewAll: true);

        if (allowed)
            Assert.Equal("Cancelled", (await service.CancelAsync(42, caller, "no longer needed"))!.Status);
        else
            Assert.Equal(403, (await Assert.ThrowsAsync<WorkflowException>(() => service.CancelAsync(42, caller, "no longer needed"))).StatusCode);
    }

    /* ---- against the database (script 126 applied) ---- */

    private sealed class Factory(string cs) : IDbConnectionFactory
    {
        public IDbConnection Create() => new SqlConnection(cs);
    }

    [DbFact]
    public async Task The_database_names_the_same_full_access_roles_as_the_api()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        foreach (var name in new[] { "QA126 Owner", "Administrator", "System Admin", "Admins", "General Manager QA126", "Owner Admin QA126" })
            await db.ExecuteAsync(
                "IF NOT EXISTS (SELECT 1 FROM security.[ROLE] WHERE Name = @Name) INSERT INTO security.[ROLE] (Name) VALUES (@Name);",
                new { Name = name }, tx);

        var rows = (await db.QueryAsync<(string Name, bool Full)>(
            @"SELECT r.Name, CAST(CASE WHEN f.RoleId IS NULL THEN 0 ELSE 1 END AS BIT)
              FROM security.[ROLE] r LEFT JOIN security.fn_FullAccessRoles() f ON f.RoleId = r.RoleId", transaction: tx)).ToList();

        Assert.Contains(rows, r => r.Name == "Owner" && r.Full);
        Assert.Contains(rows, r => r.Name == "Admin" && r.Full);
        Assert.All(rows, r => Assert.True(FullAccessRoles.IsFullAccess(r.Name) == r.Full,
            $"role '{r.Name}': the database says {(r.Full ? "full access" : "not")}, the API {(FullAccessRoles.IsFullAccess(r.Name) ? "full access" : "not")}"));
    }

    [DbFact]
    public async Task An_owner_with_no_ticked_row_gets_every_code_in_the_token_and_passes_every_check()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        var userId = await db.ExecuteScalarAsync<int>(
            @"INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'QA126 owner', N'x', 1);
              DECLARE @u INT = SCOPE_IDENTITY();
              INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @u, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
              DELETE rp FROM security.ROLE_PERMISSION rp JOIN security.[ROLE] r ON r.RoleId = rp.RoleId WHERE r.Name = N'Owner';
              INSERT INTO security.PERMISSION (Code, Name, Module) VALUES ('QA126_LATER', N'QA126 a code added later', N'QA126');
              SELECT @u;", transaction: tx);

        var codes = (await db.QueryAsync<PermissionDto>("security.usp_User_GetPermissions", new { UserId = userId }, tx,
            commandType: CommandType.StoredProcedure)).Select(p => p.Code).ToHashSet();
        var all = (await db.QueryAsync<string>("SELECT Code FROM security.PERMISSION", transaction: tx)).ToHashSet();
        var unheld = await db.ExecuteScalarAsync<int>(
            "SELECT COUNT(*) FROM security.PERMISSION p WHERE security.fn_UserHasPermission(@UserId, p.Code) = 0", new { UserId = userId }, tx);
        var seesAll = await db.ExecuteScalarAsync<bool>("SELECT SeesAll FROM hr.fn_CallerScope(@UserId)", new { UserId = userId }, tx);

        Assert.Subset(codes, all);
        Assert.Superset(codes, all);
        Assert.Contains("QA126_LATER", codes);
        Assert.Equal(0, unheld);
        Assert.True(seesAll);
    }

    [DbFact]
    public async Task The_procedure_refuses_to_change_what_the_owner_or_admin_grants()
    {
        var repo = new RoleRepository(new Factory(DbFactAttribute.ConnectionString));
        var owner = await repo.GetAllAsync();

        foreach (var role in owner.Where(r => r.FullAccess))
        {
            var ex = await Assert.ThrowsAsync<SqlException>(() => repo.SavePermissionsAsync(role.RoleId, [], null));
            Assert.Equal(50000, ex.Number);
            Assert.Equal(FullAccessRoles.CannotChange, ex.Message);
        }
    }
}
