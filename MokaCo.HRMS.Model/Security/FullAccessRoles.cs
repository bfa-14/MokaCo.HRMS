namespace MokaCo.HRMS.Model.Security;

/// <summary>
/// THE OWNER'S DECISION (script 126): the Owner and Admin roles ALWAYS hold every permission - every code there is,
/// and every code added later - without a ticked row on the Roles &amp; permissions page.
///
/// The database keeps the same list in security.fn_FullAccessRoles(); the two must name the same roles, which a
/// database test checks (FullAccessTests). Spaces and the case of the letters are ignored on both sides, so "Owner",
/// "admin", "Administrator" and "System Admin" all count - and nothing else is: a name with any character other than
/// the plain letters A-Z and spaces (a full-width or accented letter, a dotless i, another kind of space) is another
/// role. The database's own collation would otherwise call "ＡＤＭＩＮ" the same as "ADMIN" while this list did not.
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

    /// <summary>security.usp_User_AssertOwnerRoleChange: somebody who is not the Owner adds or removes the Owner role
    /// while there is an Owner. The owner's rule: the last approval on the salaries is the Owner's, and the Admin, who
    /// manages users for good, must not be able to make himself (or an account he made) the Owner.</summary>
    public const string OwnerRoleOnly = "Only the Owner can give or take the Owner role.";

    /// <summary>security.usp_User_AssertOwnerRoleChange: nobody gives himself the Owner role.</summary>
    public const string NotYourselfOwner = "You cannot give yourself the Owner role.";

    // Spaces removed, plain letters A-Z only, compared without case: the same as security.fn_FullAccessRoles()
    // (REPLACE in a binary collation, NOT LIKE '%[^A-Za-z]%', UPPER).
    private static readonly HashSet<string> Names = new(StringComparer.OrdinalIgnoreCase)
    {
        "Owner", "Admin", "Administrator", "SystemAdmin",
    };

    /// <summary>Whether a role of this name always holds every permission.</summary>
    public static bool IsFullAccess(string? roleName)
    {
        if (roleName is null) return false;
        var key = roleName.Replace(" ", string.Empty);
        return key.Length > 0 && key.All(char.IsAsciiLetter) && Names.Contains(key);
    }

    /// <summary>
    /// Whether a new name is the same full-access name as the current one: only the case of the letters (and spaces at
    /// either end, which are not saved) may change. "Owner" -> "OWNER" is; "Owner" -> "Administrator" is not, although
    /// both hold every permission, and neither is "Owner" -> "Ow ner": the database still reads both as the Owner role,
    /// but payroll approval (and other rules) compare the exact name 'Owner', so the role would approve nothing.
    /// </summary>
    public static bool SameName(string? current, string? wanted)
        => IsFullAccess(current) && IsFullAccess(wanted?.Trim())
           && string.Equals(current!.Trim(), wanted!.Trim(), StringComparison.OrdinalIgnoreCase);

    /// <summary>Whether any of these roles always holds every permission.</summary>
    public static bool AnyFullAccess(IEnumerable<string>? roleNames)
        => roleNames is not null && roleNames.Any(IsFullAccess);
}
