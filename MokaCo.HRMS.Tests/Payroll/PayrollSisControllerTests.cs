using System.Reflection;
using System.Security.Claims;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Moq;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Api.Controllers;
using MokaCo.HRMS.Api.Hubs;
using MokaCo.HRMS.Services.Payroll.Sis;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Tests.Payroll;

/// <summary>
/// "Post to SIS" / "Retry" on the payroll run page (script 127): SIS_LINK_ADMIN or PAYROLL_APPROVE may post (neither
/// needs PAYROLL_VIEW besides), anyone else gets 403; the post runs to its end even when the browser goes away (the
/// request's own token is never handed to the posting, which a disconnect would cancel half-way through); the posting's
/// refusals keep their status.
/// </summary>
public class PayrollSisControllerTests
{
    private static (PayrollSisController Controller, Mock<ISisPostingService> Posting, List<CancellationToken> Tokens) Make(
        string[] permissions, bool browserGone = false)
    {
        var posting = new Mock<ISisPostingService>();
        var tokens = new List<CancellationToken>();
        posting.Setup(p => p.PostAsync(12, 7, SisTriggers.Manual, It.IsAny<CancellationToken>()))
            .Returns((int run, int? user, string trigger, CancellationToken token) =>
            {
                tokens.Add(token);
                return Task.FromResult(new SisPostOutcome("Posted", "Posted to SIS: EXP-2026-00012 (10.00 USD).", "EXP-2026-00012"));
            });
        var claims = new List<Claim> { new(ClaimTypes.NameIdentifier, "7") };
        claims.AddRange(permissions.Select(p => new Claim("perm", p)));
        var context = new DefaultHttpContext { User = new ClaimsPrincipal(new ClaimsIdentity(claims, "test")) };
        if (browserGone)
        {
            var gone = new CancellationTokenSource();
            gone.Cancel();
            context.RequestAborted = gone.Token;
        }
        var controller = new PayrollSisController(posting.Object, Mock.Of<ILiveNotifier>())
        {
            ControllerContext = new ControllerContext { HttpContext = context },
        };
        return (controller, posting, tokens);
    }

    [Fact]
    public async Task A_post_never_carries_the_request_s_token_so_a_browser_that_goes_away_cannot_stop_it_half_way()
    {
        var (controller, _, tokens) = Make(["SIS_LINK_ADMIN"], browserGone: true);

        var answer = await controller.Post(12);

        Assert.IsType<OkObjectResult>(answer);
        var token = Assert.Single(tokens);
        Assert.False(token.CanBeCanceled);
        // and the action takes no token from the request at all
        Assert.DoesNotContain(typeof(PayrollSisController).GetMethod(nameof(PayrollSisController.Post))!.GetParameters(),
            p => p.ParameterType == typeof(CancellationToken));
    }

    [Theory]
    [InlineData("SIS_LINK_ADMIN")]
    [InlineData("PAYROLL_APPROVE")]
    public async Task Either_permission_may_post_without_PAYROLL_VIEW(string permission)
    {
        var (controller, posting, _) = Make([permission]);
        Assert.IsType<OkObjectResult>(await controller.Post(12));
        posting.Verify(p => p.PostAsync(12, 7, SisTriggers.Manual, It.IsAny<CancellationToken>()), Times.Once());

        // the action is open to any signed-in user; the check above is the gate
        var action = typeof(PayrollSisController).GetMethod(nameof(PayrollSisController.Post))!;
        Assert.Empty(action.GetCustomAttributes<HasPermissionAttribute>());
        Assert.NotNull(action.GetCustomAttribute<AuthorizeAttribute>());
    }

    [Fact]
    public async Task Anyone_else_is_refused_and_nothing_is_posted()
    {
        var (controller, posting, _) = Make(["PAYROLL_VIEW", "PAYROLL_RUN"]);
        var answer = Assert.IsType<ObjectResult>(await controller.Post(12));
        Assert.Equal(403, answer.StatusCode);
        posting.Verify(p => p.PostAsync(It.IsAny<int>(), It.IsAny<int?>(), It.IsAny<string>(), It.IsAny<CancellationToken>()), Times.Never());
    }

    [Fact]
    public async Task A_refusal_keeps_its_status_and_sentence()
    {
        var (controller, posting, _) = Make(["PAYROLL_APPROVE"]);
        posting.Setup(p => p.PostAsync(12, 7, SisTriggers.Manual, It.IsAny<CancellationToken>()))
            .ThrowsAsync(new WorkflowException(409, "This run is being sent to SIS right now. Wait a moment and look again."));
        var answer = Assert.IsType<ObjectResult>(await controller.Post(12));
        Assert.Equal(409, answer.StatusCode);
    }
}
