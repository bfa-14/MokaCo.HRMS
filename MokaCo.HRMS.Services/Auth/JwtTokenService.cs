using System.IdentityModel.Tokens.Jwt;
using System.Security.Claims;
using System.Security.Cryptography;
using System.Text;
using Microsoft.IdentityModel.Tokens;
using MokaCo.HRMS.Model.Security;

namespace MokaCo.HRMS.Services.Auth;

/// <summary>
/// Issues JWT access tokens (with permission claims) and opaque refresh tokens.
/// The refresh token is a random string; only its SHA-256 hash is stored in the DB.
/// </summary>
public class JwtTokenService : IJwtTokenService
{
    /// <summary>
    /// The account's session stamp when the token was issued (QA3 SEC-5). Absent while the account has
    /// none. A token whose stamp is no longer the account's is refused (SessionGuard): that is how a
    /// password change or a disable ends the access tokens already handed out.
    /// </summary>
    public const string SessionStampClaim = "sstamp";

    private readonly JwtOptions _opt;
    public JwtTokenService(JwtOptions opt) => _opt = opt;

    public (string token, DateTime expiresAt) CreateAccessToken(User user, IEnumerable<string> permissions)
    {
        var expires = DateTime.UtcNow.AddMinutes(_opt.AccessTokenMinutes);

        var claims = new List<Claim>
        {
            new(JwtRegisteredClaimNames.Sub, user.UserId.ToString()),
            new(JwtRegisteredClaimNames.UniqueName, user.Username),
            new(JwtRegisteredClaimNames.Jti, Guid.NewGuid().ToString())
        };
        if (user.SessionStamp is Guid stamp)
            claims.Add(new Claim(SessionStampClaim, stamp.ToString("N")));
        // the Owner and Admin (script 126): every permission, including a code added after this token was issued
        if (user.FullAccess)
            claims.Add(new Claim(FullAccessRoles.ClaimType, "true"));
        // one "perm" claim per permission -> checked by the authorization policy
        foreach (var p in permissions)
            claims.Add(new Claim("perm", p));

        var key = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(_opt.SecretKey));
        var creds = new SigningCredentials(key, SecurityAlgorithms.HmacSha256);

        var jwt = new JwtSecurityToken(
            issuer: _opt.Issuer,
            audience: _opt.Audience,
            claims: claims,
            expires: expires,
            signingCredentials: creds);

        return (new JwtSecurityTokenHandler().WriteToken(jwt), expires);
    }

    public (string raw, string hash) CreateRefreshToken()
    {
        var raw = Convert.ToBase64String(RandomNumberGenerator.GetBytes(48));
        return (raw, HashRefreshToken(raw));
    }

    public string HashRefreshToken(string raw)
    {
        var bytes = SHA256.HashData(Encoding.UTF8.GetBytes(raw));
        return Convert.ToBase64String(bytes);
    }
}
