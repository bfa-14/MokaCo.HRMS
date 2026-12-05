using Microsoft.AspNetCore.Mvc;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Services.Payroll.Sis;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Api.Controllers;

/// <summary>
/// SETTINGS > SIS LINK (script 127). EVERY ACTION NEEDS SIS_LINK_ADMIN (Owner and Admin).
///
///   GET    /api/sis-link                the link: on/off, address, company, category, payment, date rule, branch map
///   PUT    /api/sis-link                save everything but the SIS user
///   PUT    /api/sis-link/credentials    { email, password }: the SIS user, stored encrypted, never shown again
///   DELETE /api/sis-link/credentials    remove the SIS user (the link turns off)
///   PUT    /api/sis-link/branches       { items: [{ branchId, sisBranchId, sisBranchName }] }: the branch map
///   GET    /api/sis-link/sis-branches   SIS's branches, as the SIS user sees them (for the map)
///   POST   /api/sis-link/test           sign in, read SIS's lists, have SIS check a 1.00 USD sample (no expense saved), sign out
///
/// THE SIS PASSWORD NEVER LEAVES THIS API: it is encrypted before it is stored, and nothing answers it back, not even in
/// part. A refusal the admin could have avoided is 400 { error }, in a sentence written for them.
/// </summary>
[ApiController]
[Route("api/sis-link")]
public class SisLinkController(ISisLinkService sis) : ControllerBase
{
    public const string Permission = "SIS_LINK_ADMIN";

    [HttpGet]
    [HasPermission(Permission)]
    public async Task<IActionResult> Get() => Ok(await sis.GetAsync());

    [HttpPut]
    [HasPermission(Permission)]
    public Task<IActionResult> Save([FromBody] SisLinkSaveRequest request) => Act(() => sis.SaveAsync(request, User.UserId()));

    [HttpPut("credentials")]
    [HasPermission(Permission)]
    public Task<IActionResult> SaveCredentials([FromBody] SisCredentialsRequest request) => Act(() => sis.SaveCredentialsAsync(request, User.UserId()));

    [HttpDelete("credentials")]
    [HasPermission(Permission)]
    public Task<IActionResult> DeleteCredentials() => Act(() => sis.DeleteCredentialsAsync(User.UserId()));

    [HttpPut("branches")]
    [HasPermission(Permission)]
    public Task<IActionResult> SaveBranches([FromBody] SisBranchMapRequest request) => Act(() => sis.SaveBranchMapAsync(request, User.UserId()));

    [HttpGet("sis-branches")]
    [HasPermission(Permission)]
    public async Task<IActionResult> SisBranches(CancellationToken cancellationToken)
    {
        try
        {
            return Ok(await sis.GetSisBranchesAsync(cancellationToken));
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }

    /// <summary>Always 200: the steps say what worked and what did not.</summary>
    [HttpPost("test")]
    [HasPermission(Permission)]
    public async Task<IActionResult> Test(CancellationToken cancellationToken) => Ok(await sis.TestAsync(cancellationToken, User.UserId()));

    private async Task<IActionResult> Act(Func<Task<SisActionResult>> act)
    {
        try
        {
            return Ok(await act());
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }
}
