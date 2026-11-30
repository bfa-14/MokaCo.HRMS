using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Payroll;
using MokaCo.HRMS.Services.Payroll;
using MokaCo.HRMS.Services.Workflow;
using Moq;

namespace MokaCo.HRMS.Tests.Payroll;

/// <summary>
/// Script 128, no database: a change is saved, then the run is regenerated through the service's own GenerateAsync
/// (which routes a supplemental to its generator) when the caller may prepare payroll; a regenerate that refuses leaves
/// the change saved and says why; the answer names the person's payslip as it is now.
/// </summary>
public class PayrollChangeServiceTests
{
    private static (PayrollService Service, Mock<IPayrollRepository> Repo) Build(string runType = "Primary", bool generated = true)
    {
        var repo = new Mock<IPayrollRepository>(MockBehavior.Strict);
        repo.Setup(r => r.GetRunAsync(5)).ReturnsAsync(new PayrollRunDetail
        {
            Header = new PayrollRunHeader { PayrollRunId = 5, RunType = runType, GeneratedAt = generated ? new DateTime(2099, 5, 1, 10, 0, 0) : null },
        });
        repo.Setup(r => r.FindPayslipAsync(5, 42)).ReturnsAsync(new PayslipFound { PayslipId = 900, GeneratedAt = new DateTime(2099, 5, 1, 10, 0, 1) });
        return (new PayrollService(repo.Object), repo);
    }

    private static readonly PayslipLineEditRequest Edit = new()
    {
        SourceType = "Salary", SourceId = 3, ComponentTypeId = 9, CurrencyCode = "USD", SeenAmount = 2000, Amount = 2200, Reason = "raise",
    };

    [Fact]
    public async Task Saved_and_regenerated_names_the_new_payslip()
    {
        var (svc, repo) = Build();
        repo.Setup(r => r.SaveLineEditAsync(5, 42, Edit, 7)).ReturnsAsync(new PayrollChangeSaved { PayrollRunId = 5, EmployeeId = 42, LineEditId = 11 });
        repo.Setup(r => r.GenerateAsync(5, 7)).ReturnsAsync(new PayrollRunGenerateResult { PayrollRunId = 5, PayslipCount = 3 });

        var result = await svc.EditLineAsync(5, 42, Edit, 7, mayRegenerate: true);

        Assert.True(result.Regenerated);
        Assert.Null(result.RegenerateError);
        Assert.Equal((900, 11, 42), (result.PayslipId!.Value, result.LineEditId!.Value, result.EmployeeId!.Value));
    }

    [Fact]
    public async Task A_regenerate_that_refuses_leaves_the_change_saved_and_says_why()
    {
        var (svc, repo) = Build();
        repo.Setup(r => r.SaveLineEditAsync(5, 42, Edit, 7)).ReturnsAsync(new PayrollChangeSaved { PayrollRunId = 5, EmployeeId = 42, LineEditId = 11 });
        repo.Setup(r => r.GenerateAsync(5, 7)).ThrowsAsync(new WorkflowException(400, "Attendance for 2099-05 is not ready for payroll up to 2099-05-31."));

        var result = await svc.EditLineAsync(5, 42, Edit, 7, mayRegenerate: true);

        Assert.False(result.Regenerated);
        Assert.Equal("Attendance for 2099-05 is not ready for payroll up to 2099-05-31.", result.RegenerateError);
        Assert.Equal(900, result.PayslipId);
    }

    [Fact]
    public async Task Without_PAYROLL_RUN_the_change_is_saved_and_not_regenerated()
    {
        var (svc, repo) = Build();
        repo.Setup(r => r.SaveLineEditAsync(5, 42, Edit, 7)).ReturnsAsync(new PayrollChangeSaved { PayrollRunId = 5, EmployeeId = 42, LineEditId = 11 });

        var result = await svc.EditLineAsync(5, 42, Edit, 7, mayRegenerate: false);

        Assert.False(result.Regenerated);
        Assert.Equal(PayrollService.NotRegenerated, result.RegenerateError);
        repo.Verify(r => r.GenerateAsync(It.IsAny<int>(), It.IsAny<int>()), Times.Never);
    }

    /// <summary>
    /// Script 130: a basis set on the run page before the first Generate does not generate the run - the first Generate
    /// stays HR's act, once everyone is set - and nothing reads as "could not be regenerated".
    /// </summary>
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_basis_set_before_the_first_Generate_does_not_generate_the_run(bool mayRegenerate)
    {
        var (svc, repo) = Build(generated: false);
        repo.Setup(r => r.SetEmployeeBasisAsync(5, 42, "Attendance", "came every day", 7))
            .ReturnsAsync(new PayrollChangeSaved { PayrollRunId = 5, EmployeeId = 42 });

        var result = await svc.SetEmployeeBasisAsync(5, 42, new PayrollEmployeeBasisRequest { PayBasis = "attendance", Reason = "came every day" }, 7,
            mayRegenerate);

        Assert.True(result.NotGeneratedYet);
        Assert.False(result.Regenerated);
        Assert.Null(result.RegenerateError);
        Assert.Null(result.PayslipId);
        repo.Verify(r => r.GenerateAsync(It.IsAny<int>(), It.IsAny<int>()), Times.Never);
        repo.Verify(r => r.FindPayslipAsync(It.IsAny<int>(), It.IsAny<int>()), Times.Never);
    }

    [Fact]
    public async Task A_supplemental_run_is_regenerated_by_its_own_generator()
    {
        var (svc, repo) = Build("Supplemental");
        var add = new PayslipLineAddRequest { ComponentTypeId = 30, Amount = 25, CurrencyCode = "USD", Reason = "phone" };
        repo.Setup(r => r.AddLineAsync(5, 42, add, 7)).ReturnsAsync(new PayrollChangeSaved { PayrollRunId = 5, EmployeeId = 42, LineEditId = 12 });
        repo.Setup(r => r.GenerateSupplementalAsync(5, 7)).ReturnsAsync(new PayrollRunGenerateResult { PayrollRunId = 5, PayslipCount = 1 });

        var result = await svc.AddLineAsync(5, 42, add, 7, mayRegenerate: true);

        Assert.True(result.Regenerated);
        repo.Verify(r => r.GenerateSupplementalAsync(5, 7), Times.Once);
        repo.Verify(r => r.GenerateAsync(It.IsAny<int>(), It.IsAny<int>()), Times.Never);
    }

    [Fact]
    public async Task An_edit_without_an_amount_is_a_400_before_anything_is_saved()
    {
        var (svc, _) = Build();
        var ex = await Assert.ThrowsAsync<WorkflowException>(() =>
            svc.EditLineAsync(5, 42, new PayslipLineEditRequest { SourceType = "Salary", Reason = "r" }, 7, mayRegenerate: true));
        Assert.Equal((400, PayrollService.AmountMissing), (ex.StatusCode, ex.Message));
    }

    [Theory]
    [InlineData("full", "Full")]
    [InlineData(" FULL ", "Full")]
    [InlineData("attendance", "Attendance")]
    public async Task The_run_basis_is_normalised(string given, string expected)
    {
        var (svc, repo) = Build();
        repo.Setup(r => r.SetRunBasisAsync(5, expected, "why", 7)).ReturnsAsync(new PayrollChangeSaved { PayrollRunId = 5 });

        var result = await svc.SetRunBasisAsync(5, new PayrollBasisRequest { PayBasis = given, Reason = "why" }, 7, mayRegenerate: false);

        repo.Verify(r => r.SetRunBasisAsync(5, expected, "why", 7), Times.Once);
        Assert.Equal(new DateTime(2099, 5, 1, 10, 0, 0), result.GeneratedAt);
    }

    [Fact]
    public async Task An_unknown_run_basis_is_a_400()
    {
        var (svc, _) = Build();
        var ex = await Assert.ThrowsAsync<WorkflowException>(() =>
            svc.SetRunBasisAsync(5, new PayrollBasisRequest { PayBasis = "other", Reason = "why" }, 7, mayRegenerate: true));
        Assert.Equal((400, PayrollService.PayBasisWords), (ex.StatusCode, ex.Message));
    }

    [Theory]
    [InlineData("")]
    [InlineData(null)]
    public async Task A_run_basis_not_given_says_so(string? given)
    {
        var (svc, _) = Build();
        var ex = await Assert.ThrowsAsync<WorkflowException>(() =>
            svc.SetRunBasisAsync(5, new PayrollBasisRequest { PayBasis = given, Reason = "why" }, 7, mayRegenerate: true));
        Assert.Equal((400, PayrollService.PayBasisMissing), (ex.StatusCode, ex.Message));
    }

    [Fact]
    public async Task Both_basis_endpoints_read_either_field_name()
    {
        var (svc, repo) = Build();
        repo.Setup(r => r.SetRunBasisAsync(5, "Full", "why", 7)).ReturnsAsync(new PayrollChangeSaved { PayrollRunId = 5 });
        repo.Setup(r => r.SetEmployeeBasisAsync(5, 42, "Full", "mine", 7)).ReturnsAsync(new PayrollChangeSaved { PayrollRunId = 5, EmployeeId = 42 });

        await svc.SetRunBasisAsync(5, new PayrollBasisRequest { Basis = "full", Reason = "why" }, 7, mayRegenerate: false);
        await svc.SetEmployeeBasisAsync(5, 42, new PayrollEmployeeBasisRequest { PayBasis = "Full", Reason = "mine" }, 7, mayRegenerate: false);

        repo.Verify(r => r.SetRunBasisAsync(5, "Full", "why", 7), Times.Once);
        repo.Verify(r => r.SetEmployeeBasisAsync(5, 42, "Full", "mine", 7), Times.Once);
    }

    [Fact]
    public async Task A_person_put_back_on_the_run_basis_sends_null()
    {
        var (svc, repo) = Build();
        repo.Setup(r => r.SetEmployeeBasisAsync(5, 42, null, "back", 7)).ReturnsAsync(new PayrollChangeSaved { PayrollRunId = 5, EmployeeId = 42 });

        var result = await svc.SetEmployeeBasisAsync(5, 42, new PayrollEmployeeBasisRequest { Basis = " ", Reason = "back" }, 7, mayRegenerate: false);

        Assert.Equal(900, result.PayslipId);
    }

    [Fact]
    public async Task Full_salary_with_a_supplemental_is_a_400()
    {
        var (svc, _) = Build();
        var ex = await Assert.ThrowsAsync<WorkflowException>(() => svc.CreateRunAsync(
            new PayrollRunCreateRequest { PeriodYearMonth = "2099-05", RunType = "Supplemental", PayBasis = "Full", BasisReason = "x" }, 7));
        Assert.Equal((400, PayrollService.SupplementalHasNoBasis), (ex.StatusCode, ex.Message));
    }

    [Fact]
    public async Task Full_salary_is_created_by_the_wrapper_and_attendance_by_create()
    {
        var (svc, repo) = Build();
        repo.Setup(r => r.CreateRunWithBasisAsync("2099-05", 7, null, "system down"))
            .ReturnsAsync(new PayrollRunCreated { PayrollRunId = 5, PeriodYearMonth = "2099-05", Status = "Draft", PrimaryCurrency = "USD" });
        repo.Setup(r => r.CreateRunAsync("2099-06", 7, null, "Primary"))
            .ReturnsAsync(new PayrollRunCreated { PayrollRunId = 6, PeriodYearMonth = "2099-06", Status = "Draft", PrimaryCurrency = "USD" });

        Assert.Equal(5, (await svc.CreateRunAsync(new PayrollRunCreateRequest { PeriodYearMonth = "2099-05", PayBasis = "full", BasisReason = "system down" }, 7))!.PayrollRunId);
        Assert.Equal(6, (await svc.CreateRunAsync(new PayrollRunCreateRequest { PeriodYearMonth = "2099-06" }, 7))!.PayrollRunId);
    }

    [Fact]
    public async Task A_full_salary_run_left_on_attendance_is_a_400_with_its_sentence()
    {
        var (svc, repo) = Build();
        repo.Setup(r => r.CreateRunWithBasisAsync("2099-05", 7, null, "x")).ThrowsAsync(new PayBasisNotSetException(5));

        var ex = await Assert.ThrowsAsync<WorkflowException>(() =>
            svc.CreateRunAsync(new PayrollRunCreateRequest { PeriodYearMonth = "2099-05", PayBasis = "Full", BasisReason = "x" }, 7));
        Assert.Equal((400, "The run was created by attendance; set it to full salary on its page."), (ex.StatusCode, ex.Message));
    }

    [Fact]
    public async Task The_approval_carries_the_generation_shown()
    {
        var (svc, repo) = Build();
        var shown = new DateTime(2099, 5, 1, 10, 0, 0).AddTicks(1234567);
        repo.Setup(r => r.ApproveAsync(5, 7, false, shown)).ReturnsAsync(new PayrollRunStatusResult { PayrollRunId = 5, Status = "Approved" });

        await svc.ApproveAsync(5, 7, false, shown);

        repo.Verify(r => r.ApproveAsync(5, 7, false, shown), Times.Once);
    }

    /// <summary>
    /// A body that leaves out the component type reaches the procedure as "none" (it then says which line is missing), not as
    /// 0 - which read "This line is no longer on the payslip" (the second review of 128). The API binds JSON the web way.
    /// </summary>
    [Fact]
    public void A_body_without_a_component_type_binds_it_as_missing_not_as_0()
    {
        var web = new System.Text.Json.JsonSerializerOptions(System.Text.Json.JsonSerializerDefaults.Web);
        var edit = System.Text.Json.JsonSerializer.Deserialize<PayslipLineEditRequest>(
            """{"sourceType":"Salary","sourceId":3,"currencyCode":"USD","seenAmount":2000,"amount":2100,"reason":"raise"}""", web)!;
        var add = System.Text.Json.JsonSerializer.Deserialize<PayslipLineAddRequest>("""{"amount":25,"currencyCode":"USD","reason":"phone"}""", web)!;

        Assert.Null((object?)edit.ComponentTypeId);
        Assert.Null((object?)add.ComponentTypeId);
    }

    /// <summary>The runs list marks the months paid on full salary, and only those (the second review of 128).</summary>
    [Fact]
    public void The_runs_list_marks_the_months_paid_on_full_salary()
    {
        var runs = new List<PayrollRunListItem> { new() { PayrollRunId = 1 }, new() { PayrollRunId = 2, PayBasis = "Full" }, new() { PayrollRunId = 3 } };

        PayrollRepository.MarkFullSalary(runs, [3]);

        Assert.Equal([null, null, "Full"], runs.Select(r => r.PayBasis));
    }
}
