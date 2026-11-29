using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Authorization.Infrastructure;
using Microsoft.AspNetCore.Authorization.Policy;

namespace MokaCo.HRMS.Api.Auth;

/// <summary>
/// A SIGNED-IN CALLER REFUSED BY [HasPermission] GETS A SENTENCE, not an empty 403: the project's { error } shape, naming
/// the permission codes the caller lacks and who can give them. The web shows its own translated sentence for every 403
/// (getErrorMessage), so pages are unchanged; a caller of the API itself - a script, a test, the next developer - reads
/// why. Everything else (a success, a challenge for a missing or expired token, a refusal by a policy that names no
/// permission) is the framework's default answer.
/// </summary>
public sealed class PermissionDeniedResultHandler : IAuthorizationMiddlewareResultHandler
{
    private readonly AuthorizationMiddlewareResultHandler _default = new();

    public async Task HandleAsync(RequestDelegate next, HttpContext context, AuthorizationPolicy policy, PolicyAuthorizationResult authorizeResult)
    {
        if (authorizeResult.Forbidden && context.User.Identity?.IsAuthenticated == true && !context.Response.HasStarted)
        {
            var missing = MissingPermissions(policy, context.User);
            if (missing.Count > 0)
            {
                context.Response.StatusCode = StatusCodes.Status403Forbidden;
                await context.Response.WriteAsJsonAsync(new { error = Message(missing) }, context.RequestAborted);
                return;
            }
        }
        await _default.HandleAsync(next, context, policy, authorizeResult);
    }

    /// <summary>
    /// The permission codes the policy asks for that the caller does not hold. [HasPermission] builds a
    /// <see cref="PermissionRequirement"/> since script 126 (the Owner and Admin's full-access claim passes it, so they are
    /// never told a code is missing); a policy built with RequireClaim("perm", ...) - the form before 126, or one written
    /// by hand - is read too, and is met by ANY of its values.
    /// </summary>
    public static IReadOnlyList<string> MissingPermissions(AuthorizationPolicy policy, System.Security.Claims.ClaimsPrincipal user)
    {
        var missing = new List<string>();
        foreach (var requirement in policy.Requirements)
        {
            switch (requirement)
            {
                case PermissionRequirement p when !user.HasPermission(p.Code):
                    missing.Add(p.Code);
                    break;
                // a requirement is met by ANY of its values: it is unmet when the caller holds none of them
                case ClaimsAuthorizationRequirement c when c.ClaimType == "perm" && c.AllowedValues is not null
                                                           && !c.AllowedValues.Any(user.HasPermission):
                    missing.AddRange(c.AllowedValues);
                    break;
            }
        }
        return missing.Distinct(StringComparer.Ordinal).ToList();
    }

    public static string Message(IReadOnlyList<string> codes)
        => $"You do not have the permission this needs ({string.Join(", ", codes)}). Ask the Owner or an Admin to give it to your role on Security > Role permissions.";
}
