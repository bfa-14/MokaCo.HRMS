using Microsoft.AspNetCore.Authorization;
using Microsoft.Extensions.Options;

namespace MokaCo.HRMS.Api.Auth;

/// <summary>
/// Creates an authorization policy on the fly for any "perm:CODE" name: an authenticated user who holds the code
/// (<see cref="PermissionRequirement"/>). Lets you write [HasPermission("X")] without registering every permission
/// by hand.
/// </summary>
public class PermissionPolicyProvider : IAuthorizationPolicyProvider
{
    private readonly DefaultAuthorizationPolicyProvider _fallback;
    public PermissionPolicyProvider(IOptions<AuthorizationOptions> options)
        => _fallback = new DefaultAuthorizationPolicyProvider(options);

    public Task<AuthorizationPolicy> GetDefaultPolicyAsync() => _fallback.GetDefaultPolicyAsync();
    public Task<AuthorizationPolicy?> GetFallbackPolicyAsync() => _fallback.GetFallbackPolicyAsync();

    public Task<AuthorizationPolicy?> GetPolicyAsync(string policyName)
    {
        if (policyName.StartsWith(HasPermissionAttribute.Prefix, StringComparison.OrdinalIgnoreCase))
        {
            var code = policyName.Substring(HasPermissionAttribute.Prefix.Length);
            var policy = new AuthorizationPolicyBuilder()
                .RequireAuthenticatedUser()
                .AddRequirements(new PermissionRequirement(code))
                .Build();
            return Task.FromResult<AuthorizationPolicy?>(policy);
        }
        return _fallback.GetPolicyAsync(policyName);
    }
}

/// <summary>
/// THE PERMISSION CHECK OF EVERY [HasPermission] POLICY: the caller's token carries a "perm" claim for the code, or
/// the full-access claim of the Owner and Admin roles (script 126), which passes every code - one added after the
/// token was issued too. The requirement is its own handler, so the authorization service runs it with nothing to
/// register (as RequireAssertion would), and the rule is <see cref="ClaimsExtensions.HasPermission"/>: the same one
/// the controllers ask directly.
/// </summary>
public sealed class PermissionRequirement : AuthorizationHandler<PermissionRequirement>, IAuthorizationRequirement
{
    public PermissionRequirement(string code) => Code = code;

    /// <summary>The permission code the endpoint needs.</summary>
    public string Code { get; }

    protected override Task HandleRequirementAsync(AuthorizationHandlerContext context, PermissionRequirement requirement)
    {
        if (context.User.HasPermission(requirement.Code))
            context.Succeed(requirement);
        return Task.CompletedTask;
    }

    public override string ToString() => $"PermissionRequirement: holds {Code} (the Owner and Admin hold every code)";
}
