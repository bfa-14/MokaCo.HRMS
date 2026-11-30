using MokaCo.HRMS.Api.Hubs;
using MokaCo.HRMS.Services.Attendance;
using Quartz;

namespace MokaCo.HRMS.Api.Jobs;

/// <summary>
/// Script 131: PunchAutoFrom was changed on the Settings page (<see cref="Controllers.SettingsController.Upsert"/>), so
/// the days already built follow it - the automatic placements before a later date (or every one, switched off) taken away
/// and their days worked out again, the rule run from a new date (<see cref="IPunchPlacementService.AfterAutoFromChangeAsync"/>).
/// That is every person's days over weeks: tens of seconds, so the save answers at once and this runs in the background,
/// one change at a time (the processor's lock is taken for one person at a time, so HR and the terminals barely wait).
/// Triggered with the value before and after the change; there is no schedule. Never fatal: the service logs a failure.
/// </summary>
[DisallowConcurrentExecution]
public class PunchAutoFromChangedJob : IJob
{
    public static readonly JobKey Key = new("PunchAutoFromChangedJob");
    public const string Before = "before";
    public const string After = "after";

    private readonly IPunchPlacementService _punches;
    private readonly ILiveNotifier _live;
    private readonly ILogger<PunchAutoFromChangedJob> _logger;

    public PunchAutoFromChangedJob(IPunchPlacementService punches, ILiveNotifier live, ILogger<PunchAutoFromChangedJob> logger)
    {
        _punches = punches;
        _live = live;
        _logger = logger;
    }

    public async Task Execute(IJobExecutionContext context)
    {
        var before = PunchPlacementService.AutoFromOf(context.MergedJobDataMap.GetString(Before));
        var after = PunchPlacementService.AutoFromOf(context.MergedJobDataMap.GetString(After));
        if (await _punches.AfterAutoFromChangeAsync(before, after))
        {
            await _live.NotifyAsync("attendance", "dashboard");
            _logger.LogInformation("Punches on the right day: the days built follow PunchAutoFrom = {After}.", after?.ToString("yyyy-MM-dd") ?? "empty");
        }
    }
}
