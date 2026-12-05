using System.Reflection;
using System.Security.Claims;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Moq;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Api.Controllers;
using MokaCo.HRMS.Api.Hubs;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Services.Payroll;
using MokaCo.HRMS.Services.Payroll.Sis;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Tests.Payroll;

/// <summary>
/// "Post to SIS" / "Retry" on the payroll run page (script 127): SIS_LINK_ADMIN or PAYROLL_APPROVE may post (neither
/// needs PAYROLL_VIEW besides), anyone else gets 403; the post runs to its end even when the browser goes away (the
/// request's own token is never handed to the posting, which a disconnect would cancel half-way through); the posting's
/// refusals keep their status. And the approval itself, since 127 met 128: it passes the generation the Owner was shown
/// and queues the run for SIS once, only when it succeeded.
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

    /* ---- the approval (127 + 128): 128 sends the generation the Owner was shown; 127 queues the run for SIS ---- */

    private static (PayrollController Controller, Mock<IPayrollService> Payroll, Mock<ISisPostingQueue> Queue) MakeApprove()
    {
        var payroll = new Mock<IPayrollService>();
        var queue = new Mock<ISisPostingQueue>();
        var context = new DefaultHttpContext
        {
            User = new ClaimsPrincipal(new ClaimsIdentity(
                [new Claim(ClaimTypes.NameIdentifier, "7"), new Claim("perm", "PAYROLL_APPROVE")], "test")),
        };
        var controller = new PayrollController(payroll.Object, Mock.Of<ILiveNotifier>(), queue.Object)
        {
            ControllerContext = new ControllerContext { HttpContext = context },
        };
        return (controller, payroll, queue);
    }

    [Fact]
    public async Task An_approval_passes_the_generation_shown_and_queues_the_run_for_SIS_once()
    {
        var shown = new DateTime(2026, 11, 29, 10, 15, 30, 123, DateTimeKind.Unspecified).AddTicks(4567);
        var (controller, payroll, queue) = MakeApprove();
        payroll.Setup(p => p.ApproveAsync(12, 7, false, shown))
            .ReturnsAsync(new PayrollRunStatusResult { PayrollRunId = 12, Status = "Approved", LockedAt = DateTime.UtcNow });

        Assert.IsType<OkObjectResult>(await controller.Approve(12, new PayrollRunApproveRequest { ExpectedGeneratedAt = shown }));

        payroll.Verify(p => p.ApproveAsync(12, 7, false, shown), Times.Once());
        queue.Verify(q => q.Enqueue(12, 7), Times.Once());
        queue.Verify(q => q.Enqueue(It.IsAny<int>(), It.IsAny<int?>()), Times.Once());
    }

    [Fact]
    public async Task A_refused_or_missing_approval_queues_nothing_for_SIS()
    {
        var (controller, payroll, queue) = MakeApprove();
        // 128's refusal of a run regenerated after the Owner's list of changes was read
        payroll.Setup(p => p.ApproveAsync(12, 7, false, It.IsAny<DateTime?>()))
            .ThrowsAsync(new WorkflowException(409, "This run was generated again after you opened it. Read its changes again before approving."));
        payroll.Setup(p => p.ApproveAsync(13, 7, false, It.IsAny<DateTime?>()))
            .ReturnsAsync((PayrollRunStatusResult?)null);

        var refused = Assert.IsType<ObjectResult>(await controller.Approve(12, new PayrollRunApproveRequest { ExpectedGeneratedAt = DateTime.UtcNow }));
        Assert.Equal(409, refused.StatusCode);
        Assert.IsType<NotFoundResult>(await controller.Approve(13, null));

        queue.Verify(q => q.Enqueue(It.IsAny<int>(), It.IsAny<int?>()), Times.Never());
    }

    [Fact]
    public async Task Check_with_SIS_takes_the_same_two_permissions_and_never_the_request_s_token()
    {
        var (denied, deniedPosting, _) = Make(["PAYROLL_VIEW"]);
        var refused = Assert.IsType<ObjectResult>(await denied.Check(12));
        Assert.Equal(403, refused.StatusCode);
        deniedPosting.Verify(p => p.CheckAsync(It.IsAny<int>(), It.IsAny<int?>(), It.IsAny<CancellationToken>()), Times.Never());

        foreach (var permission in new[] { "SIS_LINK_ADMIN", "PAYROLL_APPROVE" })
        {
            var (controller, posting, _) = Make([permission], browserGone: true);
            var tokens = new List<CancellationToken>();
            posting.Setup(p => p.CheckAsync(12, 7, It.IsAny<CancellationToken>()))
                .Returns((int run, int? user, CancellationToken token) =>
                {
                    tokens.Add(token);
                    return Task.FromResult<SisCheckResult?>(new SisCheckResult("ok", "SIS checked 1 row and would take it (nothing was saved).",
                        DateTime.UtcNow, "2026-11-30", 10m, 41, [], [], []));
                });
            Assert.IsType<OkObjectResult>(await controller.Check(12));
            Assert.False(Assert.Single(tokens).CanBeCanceled);
            Assert.IsType<NotFoundObjectResult>(await controller.Check(99));
        }
        var action = typeof(PayrollSisController).GetMethod(nameof(PayrollSisController.Check))!;
        Assert.Empty(action.GetCustomAttributes<HasPermissionAttribute>());
        Assert.DoesNotContain(action.GetParameters(), p => p.ParameterType == typeof(CancellationToken));
    }
}
