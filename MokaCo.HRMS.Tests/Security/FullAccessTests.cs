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
    [InlineData("system admin", true)]
    [InlineData("\uFF21\uFF24\uFF2D\uFF29\uFF2E", false)]        // full-width ADMIN: the database's collation calls it ADMIN
    [InlineData("adm\u0131n\u0131strator", false)]                 // dotless i: upper-cases to I
    [InlineData("System\u3000Admin", false)]                        // an ideographic space: REPLACE(' ') removed it in the old rule
    [InlineData("Owner\u00A0", false)]                              // a no-break space
    [InlineData("Ówner", false)]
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

    /// <summary>
    /// The pages of scripts 124 and 125 for the Owner with no ticked row: the Roster page and its rebuild, the employee's
    /// page and its "No salary, attendance or roster", and the branches with their manager. Every [HasPermission] of
    /// those controllers passes a full-access token that carries no "perm" claim at all.
    /// </summary>
    [Theory]
    [InlineData(typeof(RosterRebuildController))]
    [InlineData(typeof(RosterController))]
    [InlineData(typeof(EmployeesController))]
    [InlineData(typeof(BranchesController))]
    public async Task Every_permission_of_the_roster_employee_and_branch_pages_passes_a_full_access_token(Type controller)
    {
        var auth = Authorization();
        var policies = controller.GetMethods()
            .SelectMany(m => m.GetCustomAttributes(typeof(HasPermissionAttribute), inherit: true).Cast<HasPermissionAttribute>())
            .Concat(controller.GetCustomAttributes(typeof(HasPermissionAttribute), inherit: true).Cast<HasPermissionAttribute>())
            .Select(a => a.Policy!)
            .Distinct()
            .ToList();

        Assert.NotEmpty(policies);
        foreach (var policy in policies)
        {
            Assert.True((await auth.AuthorizeAsync(Principal(fullAccess: true), null, policy)).Succeeded, $"{controller.Name}: {policy}");
            Assert.False((await auth.AuthorizeAsync(Principal(fullAccess: false), null, policy)).Succeeded, $"{controller.Name}: {policy} without the code");
        }
        if (controller == typeof(BranchesController))
            Assert.Contains(HasPermissionAttribute.Prefix + "WORKFLOW_CONFIGURE", policies);    // GET /api/branches/with-manager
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

    [Theory]
    [InlineData(2, "Administrator")]     // Owner -> another full-access name: payroll approval admits the role named Owner
    [InlineData(1, "Owner")]             // ...and then Admin -> Owner would make the Admin's role the approver's
    [InlineData(1, "System Admin")]
    [InlineData(2, "Ow ner")]            // still full access, but payroll approval compares the exact name 'Owner'
    [InlineData(1, "Ad min")]
    public async Task A_full_access_role_is_not_renamed_to_the_other_ones_name(int roleId, string name)
    {
        var r = new Roles();

        var bad = Assert.IsType<BadRequestObjectResult>(await r.Controller.Update(roleId, new RoleRequest { Name = name }));

        Assert.Contains(FullAccessRoles.KeepName, bad.Value!.ToString());
        r.Repo.Verify(x => x.UpdateAsync(It.IsAny<int>(), It.IsAny<string>(), It.IsAny<int>()), Times.Never());
    }

    [Theory]
    [InlineData(2, "OWNER", "OWNER")]
    [InlineData(1, " admin ", "admin")]  // saved without the spaces at either end: SQL compares a leading space
    public async Task A_full_access_role_may_change_only_the_case_of_its_name(int roleId, string name, string saved)
    {
        var r = new Roles();

        Assert.IsType<NoContentResult>(await r.Controller.Update(roleId, new RoleRequest { Name = name }));

        r.Repo.Verify(x => x.UpdateAsync(roleId, saved, 5), Times.Once());
    }

    [Theory]
    [InlineData("Owner", "owner", true)]
    [InlineData("System Admin", "SystemAdmin", false)]
    [InlineData("Owner", "Ow ner", false)]
    [InlineData("Owner", " OWNER ", true)]
    [InlineData("Owner", "Administrator", false)]
    [InlineData("Admin", "Owner", false)]
    [InlineData("Admin", "Administrator", false)]
    [InlineData("HR", "HR", false)]
    [InlineData("Owner", null, false)]
    public void The_same_full_access_name_is_read_as_the_rule_reads_it(string current, string? wanted, bool same)
        => Assert.Equal(same, FullAccessRoles.SameName(current, wanted));

    /* ---- only the Owner gives or takes the Owner role; losing full access ends the sessions ---- */

    private static (UserService Service, Mock<IUserRepository> Users, Mock<ISessionGuard> Sessions) UserAdmin(string? refusal = null)
    {
        var users = new Mock<IUserRepository>();
        users.Setup(u => u.CheckOwnerRoleChangeAsync(It.IsAny<int?>(), It.IsAny<IEnumerable<int>>(), It.IsAny<int>())).ReturnsAsync(refusal);
        var hasher = new Mock<IPasswordHasher>();
        hasher.Setup(h => h.Hash(It.IsAny<string>())).Returns("h");
        var sessions = new Mock<ISessionGuard>();
        return (new UserService(users.Object, hasher.Object, sessions.Object), users, sessions);
    }

    [Fact]
    public async Task Somebody_who_is_not_the_owner_is_refused_the_owner_role_and_nothing_is_written()
    {
        var (service, users, _) = UserAdmin(FullAccessRoles.OwnerRoleOnly);

        var set = await Assert.ThrowsAsync<WorkflowException>(() => service.SetRolesAsync(9, [2, 3], actedBy: 1));
        var create = await Assert.ThrowsAsync<WorkflowException>(() =>
            service.CreateAsync(new CreateUserRequest { Username = "new.owner", Password = "x", RoleIds = [2] }, createdBy: 1));

        Assert.Equal((403, FullAccessRoles.OwnerRoleOnly), (set.StatusCode, set.Message));
        Assert.Equal(403, create.StatusCode);
        users.Verify(u => u.CheckOwnerRoleChangeAsync(9, It.Is<IEnumerable<int>>(r => r.SequenceEqual(new[] { 2, 3 })), 1), Times.Once());
        users.Verify(u => u.CheckOwnerRoleChangeAsync(null, It.Is<IEnumerable<int>>(r => r.SequenceEqual(new[] { 2 })), 1), Times.Once());
        users.Verify(u => u.SetRolesAsync(It.IsAny<int>(), It.IsAny<IEnumerable<int>>(), It.IsAny<int?>()), Times.Never());
        users.Verify(u => u.CreateAsync(It.IsAny<string>(), It.IsAny<string>(), It.IsAny<bool>(), It.IsAny<int?>()), Times.Never());
        users.Verify(u => u.AssignRoleAsync(It.IsAny<int>(), It.IsAny<int>(), It.IsAny<int?>()), Times.Never());
    }

    [Fact]
    public async Task Roles_are_saved_when_the_owner_role_check_says_yes_or_script_126_is_missing()
    {
        var (service, users, _) = UserAdmin(refusal: null);
        users.Setup(u => u.SetRolesAsync(9, It.IsAny<IEnumerable<int>>(), 1)).ReturnsAsync([new UserRoleItem { RoleId = 3, Name = "HR" }]);
        Assert.Single(await service.SetRolesAsync(9, [3], actedBy: 1));

        var (missing, missingUsers, _) = UserAdmin();
        missingUsers.Setup(u => u.CheckOwnerRoleChangeAsync(It.IsAny<int?>(), It.IsAny<IEnumerable<int>>(), It.IsAny<int>()))
                    .ThrowsAsync(new MissingScriptException(Scripts.OwnerAdminFullAccess126, "security.usp_User_AssertOwnerRoleChange", 2812));
        missingUsers.Setup(u => u.SetRolesAsync(9, It.IsAny<IEnumerable<int>>(), 1)).ReturnsAsync([new UserRoleItem { RoleId = 2, Name = "Owner" }]);
        Assert.Single(await missing.SetRolesAsync(9, [2], actedBy: 1));
    }

    [Theory]
    [InlineData(true, new[] { "Admin" }, new[] { "HR" })]
    [InlineData(true, new[] { "Owner", "HR" }, new string[0])]
    [InlineData(false, new[] { "Owner" }, new[] { "Admin" })]           // still full access
    [InlineData(false, new[] { "HR" }, new[] { "Employee" })]           // never had it: the token's codes run out as before
    [InlineData(false, new[] { "HR" }, new[] { "Admin" })]
    public async Task Taking_the_owner_or_admin_role_away_ends_the_accounts_sessions(bool ends, string[] before, string[] after)
    {
        var (service, users, sessions) = UserAdmin();
        users.Setup(u => u.GetRoleNamesAsync(9)).ReturnsAsync(before);
        users.Setup(u => u.SetRolesAsync(9, It.IsAny<IEnumerable<int>>(), 1))
             .ReturnsAsync(after.Select((n, i) => new UserRoleItem { RoleId = i + 1, Name = n }).ToList());

        await service.SetRolesAsync(9, [1], actedBy: 1);

        users.Verify(u => u.EndSessionsAsync(9), ends ? Times.Once() : Times.Never());
        sessions.Verify(s => s.Forget(9), ends ? Times.Once() : Times.Never());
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
    public async Task Names_that_only_look_like_the_owner_or_admin_are_not_full_access_in_the_database_either()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        // Inserted with no ordinary spelling beside them: the role names are unique in the database's collation, which
        // calls the full-width name the same as "Administrator".
        var names = new[] { "\uFF21\uFF24\uFF2D\uFF29\uFF2E\uFF29\uFF33\uFF34\uFF32\uFF21\uFF34\uFF2F\uFF32", "adm\u0131n\u0131strator", "System\u3000Admin" };
        foreach (var name in names)
            await db.ExecuteAsync("INSERT INTO security.[ROLE] (Name) VALUES (@Name);", new { Name = name }, tx);

        var full = (await db.QueryAsync<string>(
            "SELECT f.Name FROM security.fn_FullAccessRoles() f", transaction: tx)).ToList();

        Assert.All(names, n => Assert.DoesNotContain(n, full, StringComparer.Ordinal));
        Assert.All(names, n => Assert.False(FullAccessRoles.IsFullAccess(n)));
    }

    [DbFact]
    public async Task The_owner_role_refusals_of_the_database_are_the_apis_sentences()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        var (admin, owner, other, ownerRole) = await db.QuerySingleAsync<(int, int, int, int)>(
            @"DECLARE @a INT, @o INT, @x INT, @r INT = (SELECT RoleId FROM security.[ROLE] WHERE Name = N'Owner');
              INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'QA126 admin', N'x', 1); SET @a = SCOPE_IDENTITY();
              INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'QA126 owner', N'x', 1); SET @o = SCOPE_IDENTITY();
              INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'QA126 other', N'x', 1); SET @x = SCOPE_IDENTITY();
              INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @a, RoleId FROM security.[ROLE] WHERE Name = N'Admin';
              INSERT INTO security.USER_ROLE (UserId, RoleId) VALUES (@o, @r);
              SELECT @a, @o, @x, @r;", transaction: tx);

        async Task<string?> Ask(int? userId, int actedBy)
        {
            try
            {
                await db.ExecuteAsync("security.usp_User_AssertOwnerRoleChange",
                    new { UserId = userId, RoleIds = ownerRole.ToString(), ActedBy = actedBy }, tx, commandType: CommandType.StoredProcedure);
                return null;
            }
            catch (SqlException ex) when (ex.Number == 50000)
            {
                return ex.Message;
            }
        }

        Assert.Equal(FullAccessRoles.NotYourselfOwner, await Ask(admin, admin));
        Assert.Equal(FullAccessRoles.OwnerRoleOnly, await Ask(other, admin));
        Assert.Equal(FullAccessRoles.OwnerRoleOnly, await Ask(null, admin));
        Assert.Null(await Ask(other, owner));
    }

    [DbFact]
    public async Task Check_scripts_shows_126_missing_while_a_later_script_has_put_an_old_check_back()
    {
        var script = File.ReadAllText(Path.Combine(RepoRoot(), "deploy", "check-scripts.sql"));
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();

        async Task<string> Missing()
        {
            var lines = new List<string>();
            void Collect(object _, SqlInfoMessageEventArgs e) => lines.AddRange(e.Errors.Cast<SqlError>().Select(x => x.Message));
            db.InfoMessage += Collect;
            try
            {
                await using var cmd = new SqlCommand(script, db, (SqlTransaction)tx);
                await cmd.ExecuteNonQueryAsync();
            }
            finally
            {
                db.InfoMessage -= Collect;
            }
            return lines.Single(l => l.StartsWith("Missing, in apply order: ", StringComparison.Ordinal));
        }

        Assert.DoesNotContain("126_owner_admin_full_access.sql", await Missing());

        // what a later script copying the repo's text of the salary check would leave: every edit of 126 undone
        await db.ExecuteAsync(
            @"DECLARE @t NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID('hr.usp_SalaryComponent_Set')), @Old NVARCHAR(400), @New NVARCHAR(800), @h INT, @k INT;
              DECLARE u CURSOR LOCAL FAST_FORWARD FOR SELECT Old, New FROM security.fn_FullAccess_Patches() WHERE Name = N'hr.usp_SalaryComponent_Set';
              OPEN u; FETCH NEXT FROM u INTO @Old, @New;
              WHILE @@FETCH_STATUS = 0 BEGIN SET @t = REPLACE(@t, @New, @Old); FETCH NEXT FROM u INTO @Old, @New; END
              CLOSE u; DEALLOCATE u;
              SET @h = security.fn_FullAccess_HeaderAt(@t, N'hr.usp_SalaryComponent_Set'); SET @k = @h + 6;
              WHILE SUBSTRING(@t, @k, 1) IN (N' ', NCHAR(9), NCHAR(13), NCHAR(10)) SET @k += 1;
              SET @t = STUFF(@t, @h, @k - @h, N'CREATE OR ALTER ');
              EXEC (@t);", transaction: tx);
        Assert.Contains("126_owner_admin_full_access.sql", await Missing());

        await db.ExecuteAsync("security.usp_FullAccess_Align", transaction: tx, commandType: CommandType.StoredProcedure);
        Assert.DoesNotContain("126_owner_admin_full_access.sql", await Missing());
    }

    private static string RepoRoot()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null && !File.Exists(Path.Combine(dir.FullName, "MokaCo.HRMS.slnx"))) dir = dir.Parent;
        return dir?.FullName ?? throw new InvalidOperationException("MokaCo.HRMS.slnx not found above the test folder.");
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

    /// <summary>
    /// Scripts 124 and 125 come before 126 and checked their permission by joining ROLE_PERMISSION and naming 'Owner' and
    /// 'Admin' exactly: 126 edits both checks in place, so a full-access role under any of its spellings passes with no
    /// ticked row, and nothing about them is left as an OWNER CHECK.
    /// </summary>
    [DbFact]
    public async Task The_checks_of_scripts_124_and_125_follow_the_full_access_rule()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        var (sys, plain) = await db.QuerySingleAsync<(int, int)>(
            @"DECLARE @r INT, @s INT, @p INT;
              INSERT INTO security.[ROLE] (Name) VALUES (N'System Admin'); SET @r = SCOPE_IDENTITY();
              INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'QA126 system admin', N'x', 1); SET @s = SCOPE_IDENTITY();
              INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'QA126 plain', N'x', 1); SET @p = SCOPE_IDENTITY();
              INSERT INTO security.USER_ROLE (UserId, RoleId) VALUES (@s, @r);
              SELECT @s, @p;", transaction: tx);

        var pending = (await db.QueryAsync<string>(
            "SELECT Name FROM security.fn_FullAccess_Pending()", transaction: tx)).ToList();
        var mayRebuild = await db.ExecuteScalarAsync<bool>("SELECT attendance.fn_RosterRebuild_May(@U)", new { U = sys }, tx);
        var plainMay = await db.ExecuteScalarAsync<bool>("SELECT attendance.fn_RosterRebuild_May(@U)", new { U = plain }, tx);

        Assert.DoesNotContain("attendance.fn_RosterRebuild_May", pending);
        Assert.DoesNotContain("hr.usp_Employee_SetExempt", pending);
        Assert.True(mayRebuild);
        Assert.False(plainMay);

        // Past the permission check, the next refusal is the unknown employee (the procedure's own order). Last: it sets
        // XACT_ABORT ON, so the refusal leaves the transaction unable to write.
        var ex = await Assert.ThrowsAsync<SqlException>(() => db.ExecuteAsync("hr.usp_Employee_SetExempt",
            new { EmployeeId = -1, IsExempt = true, CallerUserId = sys }, tx, commandType: CommandType.StoredProcedure));
        Assert.StartsWith("Employee not found", ex.Message);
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

    /* ---- scripts beside and after 126 (trap 38), the pending list, the closing line ---- */

    /// <summary>
    /// A numbered script other than 126 that installs one of the checks 126 edits from its own copy (124 and 125 do; a
    /// later one may) runs security.usp_FullAccess_Align after it: applied again on a database that has 126 (a repair or a
    /// newer copy), it would otherwise put the old check back, check-scripts would show 126 missing, and the update
    /// scripts would stop with "still missing after applying them" with the database already changed.
    /// </summary>
    [Fact]
    public void A_script_that_installs_one_of_126s_checks_aligns_them_again_after_it()
    {
        var docs = Path.Combine(RepoRoot(), "docs");
        var text126 = Code(File.ReadAllText(Directory.GetFiles(docs, "126_*.sql").Single()), keepStrings: true);
        var start = text126.IndexOf("FUNCTION security.fn_FullAccess_Patches", StringComparison.Ordinal);
        var end = text126.IndexOf("CREATE OR ALTER FUNCTION security.fn_FullAccess_HeaderAt", StringComparison.Ordinal);
        var names = System.Text.RegularExpressions.Regex.Matches(text126[start..end], @"\(\s*\d+\s*,\s*N'([a-z]+\.\w+)'")
            .Select(m => m.Groups[1].Value).Distinct().ToList();
        Assert.Contains("hr.usp_Employee_SetExempt", names);
        Assert.Contains("attendance.fn_RosterRebuild_May", names);

        var checkedScripts = new List<string>();
        foreach (var file in Directory.GetFiles(docs, "*.sql"))
        {
            var fileName = Path.GetFileName(file);
            var m = System.Text.RegularExpressions.Regex.Match(fileName, @"^(\d+)_");
            if (!m.Success || int.Parse(m.Groups[1].Value) < 124 || fileName.StartsWith("126_", StringComparison.Ordinal)) continue;
            var code = Code(File.ReadAllText(file), keepStrings: false);
            var last = -1;
            foreach (var name in names)
            {
                var (schema, obj) = (name.Split('.')[0], name.Split('.')[1]);
                foreach (System.Text.RegularExpressions.Match c in System.Text.RegularExpressions.Regex.Matches(code,
                             $@"CREATE\s+(OR\s+ALTER\s+)?(PROC|PROCEDURE|FUNCTION)\s+\[?{schema}\]?\.\[?{obj}\]?(?![A-Za-z0-9_])",
                             System.Text.RegularExpressions.RegexOptions.IgnoreCase))
                    last = Math.Max(last, c.Index);
            }
            if (last < 0) continue;
            checkedScripts.Add(fileName);
            var align = code.LastIndexOf("EXEC security.usp_FullAccess_Align", StringComparison.OrdinalIgnoreCase);
            Assert.True(align > last, $"{fileName} installs one of script 126's checks but does not run EXEC security.usp_FullAccess_Align after it (MOKACO_HANDOFF.md trap 38).");
        }
        Assert.Contains(checkedScripts, f => f.StartsWith("124_", StringComparison.Ordinal));
        Assert.Contains(checkedScripts, f => f.StartsWith("125_", StringComparison.Ordinal));
    }

    /// <summary>A T-SQL text without its comments (-- and nested /* */), and without its strings unless kept.</summary>
    private static string Code(string sql, bool keepStrings)
    {
        var sb = new System.Text.StringBuilder(sql.Length);
        int i = 0, depth = 0;
        while (i < sql.Length)
        {
            char c = sql[i], n = i + 1 < sql.Length ? sql[i + 1] : '\0';
            if (depth > 0)
            {
                if (c == '/' && n == '*') { depth++; i += 2; continue; }
                if (c == '*' && n == '/') { depth--; i += 2; sb.Append(' '); continue; }
                i++; continue;
            }
            if (c == '-' && n == '-') { while (i < sql.Length && sql[i] != '\n') i++; continue; }
            if (c == '/' && n == '*') { depth = 1; i += 2; continue; }
            if (c == '\'')
            {
                var j = i + 1;
                while (j < sql.Length && !(sql[j] == '\'' && (j + 1 >= sql.Length || sql[j + 1] != '\''))) j += sql[j] == '\'' ? 2 : 1;
                sb.Append(keepStrings ? sql[i..Math.Min(j + 1, sql.Length)] : "''");
                i = j + 1; continue;
            }
            sb.Append(c); i++;
        }
        return sb.ToString();
    }

    /// <summary>
    /// "Reads ROLE_PERMISSION" is what SQL Server's own dependency list says, so a reference written in another case of
    /// the letters (security.role_permission, which the database's collation accepts) is an OWNER CHECK too; the same
    /// words in a comment are not.
    /// </summary>
    [DbFact]
    public async Task A_procedure_that_reads_role_permission_in_lower_case_is_pending_and_a_comment_is_not()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        await db.ExecuteAsync(
            "EXEC (N'CREATE PROCEDURE dbo.usp_QA126_Lower @U INT AS SELECT COUNT(*) FROM security.USER_ROLE ur JOIN security.role_permission rp ON rp.RoleId = ur.RoleId WHERE ur.UserId = @U;');" +
            "EXEC (N'CREATE PROCEDURE dbo.usp_QA126_Comment AS /* the security.role_permission page */ SELECT 1;');", transaction: tx);

        var pending = (await db.QueryAsync<(string Name, string Kind, bool Fixable, string Reason)>(
            "SELECT Name, Kind, Fixable, Reason FROM security.fn_FullAccess_Pending()", transaction: tx)).ToList();

        var lower = Assert.Single(pending, p => p.Name == "dbo.usp_QA126_Lower");
        Assert.Equal("other", lower.Kind);
        Assert.False(lower.Fixable);
        Assert.StartsWith("reads security.ROLE_PERMISSION directly", lower.Reason);
        Assert.DoesNotContain(pending, p => p.Name == "dbo.usp_QA126_Comment");
    }

    /// <summary>A replacement of 126's list never holds a line comment: the live text may go on after the old fragment on
    /// the same line, and "--" would swallow it (the refusal after it gone, the procedure still compiling).</summary>
    [DbFact]
    public async Task No_replacement_of_126_carries_a_line_comment()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        var withComment = (await db.QueryAsync<int>(
            "SELECT Seq FROM security.fn_FullAccess_Patches() WHERE CHARINDEX(N'--', New) > 0")).ToList();
        Assert.Empty(withComment);
    }

    /// <summary>
    /// 126's closing lines: with no active user in the Owner role, an OWNER CHECK (the update scripts show only those
    /// lines). While nobody holds it, whoever manages users may name the Owner; held only by disabled accounts, nobody can
    /// approve payroll.
    /// </summary>
    [DbFact]
    public async Task The_closing_lines_of_126_warn_when_the_owner_role_has_no_active_user()
    {
        var script = File.ReadAllText(Directory.GetFiles(Path.Combine(RepoRoot(), "docs"), "126_*.sql").Single());
        var batches = System.Text.RegularExpressions.Regex.Split(script, @"^\s*GO\s*$", System.Text.RegularExpressions.RegexOptions.Multiline)
            .Where(b => b.Trim().Length > 0).ToList();
        var closing = batches[^1];
        Assert.Contains("OWNER CHECK", closing);

        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();

        async Task<List<string>> Run()
        {
            var lines = new List<string>();
            void Collect(object _, SqlInfoMessageEventArgs e) => lines.AddRange(e.Errors.Cast<SqlError>().Select(x => x.Message));
            db.InfoMessage += Collect;
            try
            {
                await using var cmd = new SqlCommand(closing, db, (SqlTransaction)tx);
                await cmd.ExecuteNonQueryAsync();
            }
            finally
            {
                db.InfoMessage -= Collect;
            }
            return lines;
        }

        // the stand-in: an active Owner - no warning about the Owner role
        await db.ExecuteAsync(
            @"IF NOT EXISTS (SELECT 1 FROM security.USER_ROLE ur JOIN security.[ROLE] r ON r.RoleId = ur.RoleId JOIN security.[USER] u ON u.UserId = ur.UserId
                             WHERE r.Name = N'Owner' AND u.IsActive = 1)
              BEGIN
                  INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'QA126 active owner', N'x', 1);
                  INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT SCOPE_IDENTITY(), RoleId FROM security.[ROLE] WHERE Name = N'Owner';
              END", transaction: tx);
        Assert.DoesNotContain(await Run(), l => l.Contains("the Owner role", StringComparison.Ordinal) && l.Contains("OWNER CHECK", StringComparison.Ordinal));

        // held only by disabled accounts
        await db.ExecuteAsync(
            @"UPDATE u SET IsActive = 0 FROM security.[USER] u
              WHERE u.UserId IN (SELECT ur.UserId FROM security.USER_ROLE ur JOIN security.[ROLE] r ON r.RoleId = ur.RoleId WHERE r.Name = N'Owner')", transaction: tx);
        Assert.Contains(await Run(), l => l.StartsWith("126 OWNER CHECK: the Owner role is held only by disabled accounts", StringComparison.Ordinal));

        // held by nobody
        await db.ExecuteAsync(
            "DELETE ur FROM security.USER_ROLE ur JOIN security.[ROLE] r ON r.RoleId = ur.RoleId WHERE r.Name = N'Owner'", transaction: tx);
        Assert.Contains(await Run(), l => l.StartsWith("126 OWNER CHECK: nobody holds the Owner role - whoever manages users can name the Owner", StringComparison.Ordinal));
    }
}
