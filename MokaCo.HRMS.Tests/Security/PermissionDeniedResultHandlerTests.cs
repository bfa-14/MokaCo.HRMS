using System.Reflection;
using System.Security.Claims;
using System.Text.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Authorization.Policy;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Options;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Api.Controllers;
using MokaCo.HRMS.Model.Security;

namespace MokaCo.HRMS.Tests.Security;

/// <summary>
/// A signed-in caller refused by [HasPermission] reads WHICH permission is missing, in the project's { error } shape - it
/// used to be a 403 with an empty body (the second review of script 128). Pinned on one of 128's endpoints: a General
/// Manager (PAYROLL_VIEW, RUN and APPROVE, without PAYROLL_LINE_EDIT) editing a payslip line.
/// </summary>
public class PermissionDeniedResultHandlerTests
{
    private static async Task<AuthorizationPolicy> PolicyOfAsync(string action)
    {
        var name = typeof(PayrollController).GetMethod(action)!.GetCustomAttribute<HasPermissionAttribute>()!.Policy!;
        var provider = new PermissionPolicyProvider(Options.Create(new AuthorizationOptions()));
        return (await provider.GetPolicyAsync(name))!;
    }

    private static ClaimsPrincipal SignedIn(params string[] permissions)
    {
        var claims = new List<Claim> { new(ClaimTypes.NameIdentifier, "5") };
        claims.AddRange(permissions.Select(p => new Claim("perm", p)));
        return new ClaimsPrincipal(new ClaimsIdentity(claims, "Test"));
    }

    private static DefaultHttpContext Context(ClaimsPrincipal user)
    {
        var context = new DefaultHttpContext { User = user };
        context.Response.Body = new MemoryStream();
        return context;
    }

    private static async Task<string?> ErrorOfAsync(HttpContext context)
    {
        context.Response.Body.Position = 0;
        using var json = await JsonDocument.ParseAsync(context.Response.Body);
        return json.RootElement.GetProperty("error").GetString();
    }

    [Fact]
    public async Task A_refused_line_edit_names_PAYROLL_LINE_EDIT_in_a_sentence()
    {
        var policy = await PolicyOfAsync(nameof(PayrollController.EditLine));
        var context = Context(SignedIn("PAYROLL_VIEW", "PAYROLL_RUN", "PAYROLL_APPROVE"));
        var nextCalled = false;

        await new PermissionDeniedResultHandler().HandleAsync(_ => { nextCalled = true; return Task.CompletedTask; },
            context, policy, PolicyAuthorizationResult.Forbid());

        Assert.False(nextCalled);
        Assert.Equal(StatusCodes.Status403Forbidden, context.Response.StatusCode);
        Assert.Equal(
            "You do not have the permission this needs (PAYROLL_LINE_EDIT). Ask the Owner or an Admin to give it to your role on Security > Role permissions.",
            await ErrorOfAsync(context));
    }

    [Fact]
    public async Task An_allowed_call_goes_on_untouched()
    {
        var policy = await PolicyOfAsync(nameof(PayrollController.EditLine));
        var context = Context(SignedIn("PAYROLL_LINE_EDIT"));
        var nextCalled = false;

        await new PermissionDeniedResultHandler().HandleAsync(_ => { nextCalled = true; return Task.CompletedTask; },
            context, policy, PolicyAuthorizationResult.Success());

        Assert.True(nextCalled);
        Assert.Equal(0, context.Response.Body.Length);
    }

    [Fact]
    public void Only_the_codes_the_caller_lacks_are_named()
    {
        // two attributes combined (a class-level floor and the action's own code): the one held is not named
        var policy = new AuthorizationPolicyBuilder().RequireAuthenticatedUser()
            .RequireClaim("perm", "PAYROLL_VIEW").RequireClaim("perm", "PAYROLL_BASIS_SET").Build();

        Assert.Equal(["PAYROLL_BASIS_SET"], PermissionDeniedResultHandler.MissingPermissions(policy, SignedIn("PAYROLL_VIEW")));
        // the fallback policy (signed in, nothing more) names no permission: the framework's own answer stands
        Assert.Empty(PermissionDeniedResultHandler.MissingPermissions(new AuthorizationPolicyBuilder().RequireAuthenticatedUser().Build(), SignedIn()));
    }

    [Fact]
    public async Task The_requirement_HasPermission_builds_since_script_126_is_read()
    {
        // 126 swapped RequireClaim("perm", code) for its own PermissionRequirement: read both, or the 403 is empty again
        var policy = await PolicyOfAsync(nameof(PayrollController.SetRunBasis));
        Assert.Contains(policy.Requirements, r => r is PermissionRequirement { Code: "PAYROLL_BASIS_SET" });
        Assert.Equal(["PAYROLL_BASIS_SET"], PermissionDeniedResultHandler.MissingPermissions(policy, SignedIn("PAYROLL_VIEW")));
        Assert.Empty(PermissionDeniedResultHandler.MissingPermissions(policy, SignedIn("PAYROLL_BASIS_SET")));
    }

    [Fact]
    public async Task The_Owner_and_the_Admin_are_never_told_a_code_is_missing()
    {
        // the full-access claim passes every code (script 126), one added after the token was issued too
        var policy = await PolicyOfAsync(nameof(PayrollController.EditLine));
        var fullAccess = new ClaimsPrincipal(new ClaimsIdentity(
            [new Claim(ClaimTypes.NameIdentifier, "1"), new Claim(FullAccessRoles.ClaimType, "true")], "Test"));
        Assert.Empty(PermissionDeniedResultHandler.MissingPermissions(policy, fullAccess));
    }
}
