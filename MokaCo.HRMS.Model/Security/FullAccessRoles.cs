namespace MokaCo.HRMS.Model.Security;

/// <summary>
/// THE OWNER'S DECISION (script 126): the Owner and Admin roles ALWAYS hold every permission - every code there is,
/// and every code added later - without a ticked row on the Roles &amp; permissions page.
///
/// The database keeps the same list in security.fn_FullAccessRoles(); the two must name the same roles, which a
/// database test checks (FullAccessTests). Case and spaces are ignored on both sides, so "Owner", "admin",
/// "Administrator" and "System Admin" all count.
///
/// How the API applies it: the sign-in token of a user holding such a role carries the <see cref="ClaimType"/> claim,
/// and the permission check (ClaimsExtensions.HasPermission, used by every [HasPermission] policy) passes it for any
/// code. A few rules are kept for their own people whatever the permissions say: approving and locking a payroll run
/// stays the Owner's alone, a reopen still needs the General Manager and the Owner, and nobody signs their own request.
/// </summary>
public static class FullAccessRoles
{
    /// <summary>The claim a full-access user's token carries (value "true"). Not one of the "perm" claims on purpose:
    /// it also covers a code the token was issued before.</summary>
    public const string ClaimType = "full_access";

    /// <summary>The note the Roles &amp; permissions page shows beside the two roles.</summary>
    public const string Note = "Owner and Admin always have every permission.";

    /// <summary>The refusal when somebody tries to change what the Owner or Admin role grants.</summary>
    public const string CannotChange = "Owner and Admin always have every permission. Their permissions cannot be changed.";

    /// <summary>The refusal when a role is named, or renamed, like one of the two (it would gain every permission).</summary>
    public const string ReservedName = "This name belongs to the Owner and Admin roles, which always have every permission. Choose another name.";

    /// <summary>The refusal when somebody renames the Owner or Admin role (it would lose every permission).</summary>
    public const string KeepName = "The Owner and Admin roles keep their names.";

    // Spaces removed, compared without case: the same as UPPER(REPLACE(Name, ' ', '')) in security.fn_FullAccessRoles().
    private static readonly HashSet<string> Names = new(StringComparer.OrdinalIgnoreCase)
    {
        "Owner", "Admin", "Administrator", "SystemAdmin",
    };

    /// <summary>Whether a role of this name always holds every permission.</summary>
    public static bool IsFullAccess(string? roleName)
        => roleName is not null && Names.Contains(roleName.Replace(" ", string.Empty));

    /// <summary>Whether any of these roles always holds every permission.</summary>
    public static bool AnyFullAccess(IEnumerable<string>? roleNames)
        => roleNames is not null && roleNames.Any(IsFullAccess);
}
