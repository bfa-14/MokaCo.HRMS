using MokaCo.HRMS.Model.Attendance;

namespace MokaCo.HRMS.Repository.Attendance;

/// <summary>
/// Script 131, punches on the right day (docs/131_punch_placement.sql). Every call is guarded: before the script is applied
/// it throws <see cref="Common.MissingScriptException"/>. Refusals arrive as SqlException 50000 with the sentence to show.
/// </summary>
public interface IPunchPlacementRepository
{
    /// <summary>The drawer's Punches section: the three days around the day, every punch from the day before to noon of the next, the day's check.</summary>
    Task<DayPunches> GetDayAsync(int employeeId, DateTime workDate, int? callerUserId);

    /// <summary>Places one punch (and the following days when asked); a dry run writes nothing.</summary>
    Task<PunchPlacementResult> PlaceAsync(PunchPlacementRequest request, int callerUserId);

    /// <summary>Removes a punch's placement (HR's or the rule's).</summary>
    Task<PunchPlacementResult> TakeBackAsync(int employeeId, long rawLogId, bool dryRun, int callerUserId);

    /// <summary>A day entered by hand goes back to the machine (its manual figures are kept aside).</summary>
    Task<PunchPlacementResult> GiveBackDayAsync(long attendanceId, string? note, bool dryRun, int callerUserId);

    Task<IReadOnlyList<PunchPlacementLogEntry>> GetLogAsync(int employeeId, DateTime from, DateTime to, int? callerUserId);

    /// <summary>Every "Check the punches" of the period the caller may see, decided or not.</summary>
    Task<IReadOnlyList<PunchCheck>> GetChecksAsync(DateTime from, DateTime to, int? branchId, int? callerUserId);

    /// <summary>Worked (stored Excused) or ShiftOnly (stored Deducted); the day re-derived. Null when the procedure returned no row.</summary>
    Task<AnomalyDecisionResult?> DecideCheckAsync(long anomalyId, string decision, string? note, int callerUserId);

    /// <summary>
    /// The automatic rule over a period (attendance.usp_PunchPlacement_AutoRange): the month's dry run, or the run after a
    /// roster rebuild, a month's re-derive or a terminal key change. Null caller = the system (every branch).
    /// </summary>
    Task<PunchAutoDryRun> AutoRangeAsync(DateTime from, DateTime to, int? employeeId, int? branchId, int? deviceId, bool dryRun, int? callerUserId);

    Task<IReadOnlyList<DevicePunchKeys>> GetDeviceKeysAsync();

    /// <summary>The device's row after the change; refuses an unknown device and a key use other than Auto, Trust or Ignore.</summary>
    Task<DevicePunchKeys?> SetDeviceKeysAsync(int deviceId, string keyUse, int callerUserId);

    /// <summary>Measures every terminal's keys over the last 60 days; the rows of every device (none when <paramref name="quiet"/>).</summary>
    Task<IReadOnlyList<DevicePunchKeys>> MeasureDeviceKeysAsync(bool quiet);

    /// <summary>Removes the placements whose raw punch no longer exists; how many.</summary>
    Task<int> SweepAsync();

    /// <summary>
    /// The automatic rule's placements of the punches dated <paramref name="from"/> .. <paramref name="to"/> + 1 removed and
    /// those days worked out again (attendance.usp_PunchPlacement_RemoveAuto; null = from the first / to the last one): what
    /// emptying PunchAutoFrom, or moving it later, leaves behind. A placement on a paid day or a day entered by hand stays.
    /// </summary>
    Task<PunchAutoRemoval> RemoveAutoAsync(DateTime? from, DateTime? to);
}
