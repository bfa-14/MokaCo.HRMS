namespace MokaCo.HRMS.Model.Security;

/// <summary>Maps to security.[USER]. A login account (may link to an employee).</summary>
public class User
{
    public int UserId { get; set; }
    public string Username { get; set; } = string.Empty;
    public string PasswordHash { get; set; } = string.Empty;
    public bool IsActive { get; set; }
    public int FailedLoginAttempts { get; set; }
    public DateTime? LockoutEnd { get; set; }
    public string? PasswordResetToken { get; set; }
    public DateTime? PasswordResetExpiry { get; set; }
    public DateTime? LastLoginAt { get; set; }
    public DateTime? PasswordChangedAt { get; set; }

    /// <summary>
    /// Renewed whenever the account's sessions are ended (a password change, a disable: QA3 SEC-5,
    /// script 105). Every access token carries the stamp it was issued under, and one whose stamp is no
    /// longer this is refused. Null until the first end — the same as a token issued without one.
    /// </summary>
    public Guid? SessionStamp { get; set; }
    public DateTime? CreatedAt { get; set; }
    public int? CreatedBy { get; set; }
    public DateTime? ModifiedAt { get; set; }
    public int? ModifiedBy { get; set; }

    /// <summary>
    /// Not a column: set by the sign-in from the account's roles just before the token is written. True when the
    /// account holds the Owner or Admin role (script 126): the token then carries <see cref="FullAccessRoles.ClaimType"/>.
    /// </summary>
    public bool FullAccess { get; set; }
}
