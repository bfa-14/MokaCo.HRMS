using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Model.Security;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Repository.Security;
using MokaCo.HRMS.Services.Core;
using System.Security.Claims;

namespace MokaCo.HRMS.Api.Controllers;

[ApiController]
[Route("api/roles")]
public class RolesController : ControllerBase
{
    private readonly IRoleRepository _roles;
    private readonly IPermissionRepository _permissions;
    private readonly ILiveNotifier _live;

    public RolesController(
        IRoleRepository roles, IPermissionRepository permissions, ILiveNotifier live)
    { _roles = roles; _permissions = permissions; _live = live; }

    /// <summary>
    /// Roles are how the chains decide who may sign a step, whether a rejection ends the request,
    /// and whether a password is demanded — so a role edit reaches every request in flight.
    /// </summary>
    private Task NotifyRolesAsync() => _live.NotifyAsync("workflow", "dashboard");

    [HttpGet]
    [HasPermission("ROLE_MANAGE")]
    public async Task<IActionResult> GetRoles() => Ok(await _roles.GetAllAsync());

    /// <summary>
    /// Every role as a pick-list — id and name only. For the chain builder, which names a role approver from it:
    /// WORKFLOW_CONFIGURE, as its other reads (OrgController), not ROLE_MANAGE, which its holder need not have.
    /// </summary>
    [HttpGet("names")]
    [HasPermission("WORKFLOW_CONFIGURE")]
    public async Task<IActionResult> GetNames() => Ok(PickLists.Roles(await _roles.GetAllAsync()));

    [HttpGet("permissions")]
    [HasPermission("ROLE_MANAGE")]
    public async Task<IActionResult> GetPermissions() => Ok(await _permissions.GetAllAsync());

    /// <summary>Roles the chain builder may offer as an approver or deputy. Gated with WORKFLOW_CONFIGURE — it feeds the chain builder's deputy picker, not role administration.</summary>
    [HttpGet("approvers")]
    [HasPermission("WORKFLOW_CONFIGURE")]
    public async Task<IActionResult> GetApprovers() => Ok(await _roles.GetApproversAsync());

    /// <summary>
    /// The permission ids a role grants. The Owner and Admin roles (script 126) grant EVERY permission, ticked rows or
    /// not, so the page shows every box ticked for them - a code added later included.
    /// </summary>
    [HttpGet("{id:int}/permissions")]
    [HasPermission("ROLE_MANAGE")]
    public async Task<IActionResult> GetRolePermissions(int id)
    {
        var role = await _roles.GetByIdAsync(id);
        if (role?.FullAccess == true)
            return Ok((await _permissions.GetAllAsync()).Select(p => p.PermissionId).Order().ToList());
        return Ok(await _roles.GetPermissionIdsAsync(id));
    }

    private int CurrentUserId =>
    int.Parse(User.FindFirstValue(ClaimTypes.NameIdentifier) ?? User.FindFirstValue("sub")!);

    /// <summary>
    /// Replaces what a role grants. REFUSED for the Owner and Admin roles (409, <see cref="FullAccessRoles.CannotChange"/>):
    /// they always hold every permission (script 126), so there is nothing to tick or untick - the procedure refuses
    /// them too. While script 126 is not applied the replace from before it runs, after the same check here.
    /// </summary>
    [HttpPut("{id:int}/permissions")]
    [HasPermission("ROLE_MANAGE")]
    public async Task<IActionResult> SetRolePermissions(int id, [FromBody] int[] permissionIds)
    {
        var role = await _roles.GetByIdAsync(id);
        if (role is null)
            return NotFound(new { error = "Role not found." });
        if (role.FullAccess)
            return Conflict(new { error = FullAccessRoles.CannotChange });

        var ids = permissionIds ?? Array.Empty<int>();
        try
        {
            await _roles.SavePermissionsAsync(id, ids, CurrentUserId);
        }
        catch (MissingScriptException missing)
        {
            HttpContext.RequestServices?.GetService<MissingScriptWarning>()
                ?.FellBack(missing, "role permissions are saved with the replace from before it");
            await _roles.SetPermissionsAsync(id, ids, CurrentUserId);
        }
        catch (SqlException ex) when (ex.Number == 50000)
        {
            // A RAISERROR from the procedure (the two full-access roles, a permission that no longer exists).
            return Conflict(new { error = ex.Message });
        }
        await NotifyRolesAsync();
        return NoContent();
    }

    /// <summary>
    /// A new role. A name of the Owner or Admin role ("admin", "System Admin", ...) is refused: it would hold every
    /// permission (script 126) without anybody ticking a box.
    /// </summary>
    [HttpPost]
    [HasPermission("ROLE_MANAGE")]
    public async Task<IActionResult> Create([FromBody] RoleRequest request)
    {
        var name = request.Name ?? string.Empty;
        if (string.IsNullOrWhiteSpace(name))
            return BadRequest(new { error = "Role name is required." });
        if (FullAccessRoles.IsFullAccess(name.Trim()))
            return BadRequest(new { error = FullAccessRoles.ReservedName });

        var id = await _roles.CreateAsync(name, CurrentUserId);
        await NotifyRolesAsync();
        return CreatedAtAction(nameof(GetRoles), new { id }, new { roleId = id });
    }

    /// <summary>
    /// Renames a role (system roles are never renamed: the repository's guard). The Owner and Admin roles keep their
    /// names, and no role may take one of theirs (script 126): either would move every permission with a rename. "Keep"
    /// means the same name but for the case of its letters (FullAccessRoles.SameName; saved without spaces at either end),
    /// so neither can take the other's name: "Owner" -> "Administrator", then "Admin" -> "Owner" would make the Admin's
    /// role the one payroll approval admits; and "Ow ner", still full access, would be a role payroll approval (which
    /// compares the exact name 'Owner') admits nobody through.
    /// </summary>
    [HttpPut("{id:int}")]
    [HasPermission("ROLE_MANAGE")]
    public async Task<IActionResult> Update(int id, [FromBody] RoleRequest request)
    {
        var name = request.Name ?? string.Empty;
        if (string.IsNullOrWhiteSpace(name))
            return BadRequest(new { error = "Role name is required." });
        var role = await _roles.GetByIdAsync(id);
        if (role?.FullAccess == true && !FullAccessRoles.SameName(role.Name, name))
            return BadRequest(new { error = FullAccessRoles.KeepName });
        if (role?.FullAccess != true && FullAccessRoles.IsFullAccess(name.Trim()))
            return BadRequest(new { error = FullAccessRoles.ReservedName });

        await _roles.UpdateAsync(id, role?.FullAccess == true ? name.Trim() : name, CurrentUserId);
        await NotifyRolesAsync();
        return NoContent();
    }

    /// <summary>
    /// Every approver role with its rejection behaviour — whether a "no" from that role stops a
    /// request or travels on as advice. Feeds the Settings section that lets an administrator decide
    /// which roles have a final say.
    /// </summary>
    [HttpGet("rejection-behaviour")]
    [HasPermission("ROLE_MANAGE")]
    public async Task<IActionResult> GetRejectionBehaviour()
        => Ok(await _roles.GetRejectionBehaviourAsync());

    /// <summary>
    /// Sets whether a rejection by this role ends the request. The FINAL step still ends the request
    /// regardless — this only governs whether an EARLIER rejection is a verdict or a recommendation.
    /// </summary>
    [HttpPut("{id:int}/rejection-behaviour")]
    [HasPermission("ROLE_MANAGE")]
    public async Task<IActionResult> SetRejectionBehaviour(int id, [FromBody] RejectionBehaviourRequest request)
    {
        var updated = await _roles.SetRejectionBehaviourAsync(id, request.RejectionEndsRequest);
        if (updated is null) return NotFound();

        await NotifyRolesAsync();
        return Ok(updated);
    }

    /// <summary>Every role with its approver-usage and signature flags — the other two "workflow behaviour" settings.</summary>
    [HttpGet("signature-requirements")]
    [HasPermission("ROLE_MANAGE")]
    public async Task<IActionResult> GetSignatureRequirements()
        => Ok(await _roles.GetSignatureRequirementsAsync());

    /// <summary>
    /// Sets whether a role may be chosen as an approver in chains. The procedure REFUSES to switch it
    /// off while a PUBLISHED chain still uses the role, and that refusal is the whole value — it tells
    /// the admin to publish a new version without the role first — so it is surfaced verbatim as a 409,
    /// never swallowed into a generic error.
    /// </summary>
    [HttpPut("{id:int}/approver-usage")]
    [HasPermission("ROLE_MANAGE")]
    public async Task<IActionResult> SetApproverUsage(int id, [FromBody] ApproverUsageRequest request)
    {
        try
        {
            var updated = await _roles.SetApproverUsageAsync(id, request.UsableAsApprover);
            if (updated is null) return NotFound();

            await NotifyRolesAsync();
            return Ok(updated);
        }
        catch (SqlException ex) when (ex.Number == 50000)
        {
            // A RAISERROR from the procedure (severity 16) — its message is written for the admin.
            return Conflict(new { error = ex.Message });
        }
    }

    /// <summary>Sets whether decisions by this role must be password-signed. Confirms identity; never changes who may approve.</summary>
    [HttpPut("{id:int}/signature-requirement")]
    [HasPermission("ROLE_MANAGE")]
    public async Task<IActionResult> SetSignatureRequirement(int id, [FromBody] SignatureRequirementRequest request)
    {
        var updated = await _roles.SetSignatureRequirementAsync(id, request.RequiresSignaturePassword);
        if (updated is null) return NotFound();

        await NotifyRolesAsync();
        return Ok(updated);
    }
}
