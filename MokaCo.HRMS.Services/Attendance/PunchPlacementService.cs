using System.Globalization;
using System.Text.RegularExpressions;
using Microsoft.Extensions.Logging;
using MokaCo.HRMS.Model.Attendance;
using MokaCo.HRMS.Repository.Attendance;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Repository.Core;
using MokaCo.HRMS.Services.Core;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Services.Attendance;

public interface IPunchPlacementService
{
    Task<DayPunches> GetDayAsync(int employeeId, DateTime workDate, int callerUserId);
    Task<PunchPlacementResult> PlaceAsync(PunchPlacementRequest request, int callerUserId);
    Task<PunchPlacementResult> TakeBackAsync(PunchTakeBackRequest request, int callerUserId);
    Task<PunchPlacementResult> GiveBackDayAsync(long attendanceId, GiveBackDayRequest request, int callerUserId);
    Task<IReadOnlyList<PunchPlacementLogEntry>> GetLogAsync(int employeeId, DateTime from, DateTime to, int callerUserId);
    Task<IReadOnlyList<PunchCheck>> GetChecksAsync(DateTime from, DateTime to, int? branchId, int callerUserId);
    Task<AnomalyDecisionResult> DecideCheckAsync(long anomalyId, PunchCheckDecisionRequest request, int callerUserId);
    Task<PunchAutoDryRun> DryRunAsync(PunchAutoDryRunRequest request, int callerUserId);

    Task<IReadOnlyList<DevicePunchKeys>> GetDeviceKeysAsync();
    Task<DevicePunchKeys> SetDeviceKeysAsync(int deviceId, DevicePunchKeysRequest request, int callerUserId);
    Task<IReadOnlyList<DevicePunchKeys>> MeasureDeviceKeysAsync();

    /// <summary>
    /// The automatic rule again after something it reads changed (a roster rebuilt or derived again, a terminal's key use):
    /// attendance.usp_PunchPlacement_AutoRange for the period and the people, as the system. Never throws: the caller's own
    /// action is done; a failure is logged and the nightly re-process catches up the recent days. False when it did not run.
    /// </summary>
    Task<bool> AfterChangeAsync(DateTime from, DateTime to, int? employeeId, int? branchId, int? deviceId, string what);

    /// <summary>
    /// PunchAutoFrom was changed (Settings): the days already built follow it. Emptied or moved later, the rule's placements
    /// before the new date go and those days are worked out again (attendance.usp_PunchPlacement_RemoveAuto, its checks
    /// with them); filled or moved, the rule runs from the new date - at the earliest the first of last month, the months
    /// before are normally paid - to today (usp_PunchPlacement_AutoRange). Paid days and days entered by hand stay as they
    /// are. Never throws: the setting is saved; a failure is logged (Daily attendance > Re-process does the same for a
    /// period). False when nothing ran.
    /// </summary>
    Task<bool> AfterAutoFromChangeAsync(DateTime? before, DateTime? after);

    /* the nightly job's steps (each throws on failure: the job logs and goes on) */
    Task MeasureKeysQuietlyAsync();
    Task<int> SweepAsync();
}

/// <summary>
/// Script 131, punches on the right day (docs/131_punch_placement.sql). THE DATABASE DECIDES: which day a punch counts on,
/// read as what, who may change it (the caller's branches, checked in SQL), the paid and manual days, and the before and
/// after of a dry run. This layer checks the shape of a request, turns the procedures' refusals into statuses with their
/// sentence intact, and keeps the answers to the HTTP contract the web is built against.
/// </summary>
public class PunchPlacementService : IPunchPlacementService
{
    private readonly IPunchPlacementRepository _repo;
    private readonly ISettingRepository _settings;
    private readonly MissingScriptWarning? _warning;
    private readonly ILogger<PunchPlacementService>? _logger;

    public PunchPlacementService(IPunchPlacementRepository repo, ISettingRepository settings,
        MissingScriptWarning? warning = null, ILogger<PunchPlacementService>? logger = null)
    {
        _repo = repo;
        _settings = settings;
        _warning = warning;
        _logger = logger;
    }

    /// <summary>The longest period the placement log and the month's dry run read at once.</summary>
    public const int MaxDays = 62;

    public const string PeriodOrder = "Choose the first and the last day of the period (the last on or after the first).";
    public const string FromAfterTo = "'from' must be on or before 'to'.";
    public static readonly string TooLong = $"Choose at most {MaxDays} days at a time.";
    public const string BadDecision = "Decision must be Worked or ShiftOnly.";
    /// <summary>A punch check's note is kept in NVARCHAR(300): a longer one is refused rather than cut without a word.</summary>
    public const int CheckNoteMax = 300;
    public const string CheckNoteTooLong = "The note can be at most 300 characters.";
    public const string BadKeyUse = "Key use must be Auto, Trust or Ignore.";
    public const string NotManual = "This day was not entered by hand: the machine already reads its punches.";
    public const string NotAvailable =
        "Placing punches on their day is not available yet: the database update for it has not been applied.";

    public Task<DayPunches> GetDayAsync(int employeeId, DateTime workDate, int callerUserId)
        => Run(() => _repo.GetDayAsync(employeeId, workDate.Date, callerUserId));

    public Task<PunchPlacementResult> PlaceAsync(PunchPlacementRequest request, int callerUserId)
    {
        request.Role = string.IsNullOrWhiteSpace(request.Role) ? null : request.Role.Trim().ToUpperInvariant();
        request.Note = string.IsNullOrWhiteSpace(request.Note) ? null : request.Note.Trim();
        return Answer(request.DryRun, () => _repo.PlaceAsync(request, callerUserId));
    }

    public Task<PunchPlacementResult> TakeBackAsync(PunchTakeBackRequest request, int callerUserId)
        => Answer(request.DryRun, () => _repo.TakeBackAsync(request.EmployeeId, request.RawLogId, request.DryRun, callerUserId));

    public Task<PunchPlacementResult> GiveBackDayAsync(long attendanceId, GiveBackDayRequest request, int callerUserId)
    {
        var note = string.IsNullOrWhiteSpace(request.Note) ? null : request.Note.Trim();
        return Answer(request.DryRun, () => _repo.GiveBackDayAsync(attendanceId, note, request.DryRun, callerUserId));
    }

    public Task<IReadOnlyList<PunchPlacementLogEntry>> GetLogAsync(int employeeId, DateTime from, DateTime to, int callerUserId)
    {
        if (PeriodProblem(from, to) is { } problem)
            throw new WorkflowException(400, problem);
        return Run(() => _repo.GetLogAsync(employeeId, from.Date, to.Date, callerUserId));
    }

    public Task<IReadOnlyList<PunchCheck>> GetChecksAsync(DateTime from, DateTime to, int? branchId, int callerUserId)
    {
        // No upper limit, like the day list and the anomalies: Daily attendance reads it for whatever range is on screen.
        if (from.Date > to.Date)
            throw new WorkflowException(400, FromAfterTo);
        return Run(() => _repo.GetChecksAsync(from.Date, to.Date, branchId, callerUserId));
    }

    public async Task<AnomalyDecisionResult> DecideCheckAsync(long anomalyId, PunchCheckDecisionRequest request, int callerUserId)
    {
        var decision = request.Decision?.Trim();
        if (decision is not ("Worked" or "ShiftOnly"))
            throw new WorkflowException(400, BadDecision);
        var note = string.IsNullOrWhiteSpace(request.Note) ? null : request.Note.Trim();
        if (note is { Length: > CheckNoteMax })
            throw new WorkflowException(400, CheckNoteTooLong);
        return await Run(() => _repo.DecideCheckAsync(anomalyId, decision, note, callerUserId))
               ?? throw new WorkflowException(404, "Punch check not found.");
    }

    public Task<PunchAutoDryRun> DryRunAsync(PunchAutoDryRunRequest request, int callerUserId)
    {
        if (PeriodProblem(request.From, request.To) is { } problem)
            throw new WorkflowException(400, problem);
        return Run(() => _repo.AutoRangeAsync(request.From.Date, request.To.Date, null, request.BranchId, null, true, callerUserId));
    }

    public Task<IReadOnlyList<DevicePunchKeys>> GetDeviceKeysAsync() => Run(_repo.GetDeviceKeysAsync);

    public async Task<DevicePunchKeys> SetDeviceKeysAsync(int deviceId, DevicePunchKeysRequest request, int callerUserId)
    {
        var keyUse = KeyUseOf(request.KeyUse) ?? throw new WorkflowException(400, BadKeyUse);
        var row = await Run(() => _repo.SetDeviceKeysAsync(deviceId, keyUse, callerUserId))
                  ?? throw new WorkflowException(404, "Device not found.");

        // The keys of this terminal decide how its people's punches are read from PunchAutoFrom on: the rule again for them,
        // over this month and the last (the rule leaves paid days alone). Its own failure does not fail the change.
        var today = Booking.BeirutTime.Now.Date;
        await AfterChangeAsync(new DateTime(today.Year, today.Month, 1).AddMonths(-1), today, null, null, deviceId,
            $"the key use of terminal {deviceId}");
        return row;
    }

    public Task<IReadOnlyList<DevicePunchKeys>> MeasureDeviceKeysAsync() => Run(() => _repo.MeasureDeviceKeysAsync(false));

    public async Task<bool> AfterChangeAsync(DateTime from, DateTime to, int? employeeId, int? branchId, int? deviceId, string what)
    {
        try
        {
            // Nothing to do while the automatic rule is off: the placements HR made are honoured by the day rule the caller
            // has just run, and the rule never reaches before its date.
            var autoFrom = await AutoFromAsync();
            if (autoFrom is null || to.Date < autoFrom.Value)
                return false;
            var start = from.Date < autoFrom.Value ? autoFrom.Value : from.Date;
            if (to.Date < start)
                return false;
            await _repo.AutoRangeAsync(start, to.Date, employeeId, branchId, deviceId, false, null);
            return true;
        }
        catch (MissingScriptException missing)
        {
            _warning?.FellBack(missing, "the automatic placement of punches is not run again");
            return false;
        }
        catch (Exception ex)
        {
            _logger?.LogWarning(ex,
                "Punches on the right day: the automatic rule could not run again after {What} ({From:yyyy-MM-dd} to {To:yyyy-MM-dd}); "
                + "the change itself is saved, and the nightly re-process catches up the last days (Daily attendance > Re-process does any other).",
                what, from, to);
            return false;
        }
    }

    public async Task<bool> AfterAutoFromChangeAsync(DateTime? before, DateTime? after)
    {
        if (before == after)
            return false;
        try
        {
            var removed = await _repo.RemoveAutoAsync(null, after?.AddDays(-1));
            if (removed.RemovedRows > 0 || removed.KeptRows > 0)
                _logger?.LogInformation(
                    "Punches on the right day: PunchAutoFrom is now {After}; {Removed} automatic placement(s) before it removed, {Kept} kept on paid or manual days.",
                    after?.ToString("yyyy-MM-dd") ?? "empty", removed.RemovedRows, removed.KeptRows);
            if (after is { } from)
            {
                var today = Booking.BeirutTime.Now.Date;
                var start = AutoRunStart(from, today);
                if (start <= today)
                    await _repo.AutoRangeAsync(start, today, null, null, null, false, null);
            }
            return true;
        }
        catch (MissingScriptException missing)
        {
            _warning?.FellBack(missing, "the days already built do not follow the change of PunchAutoFrom");
            return false;
        }
        catch (Exception ex)
        {
            _logger?.LogWarning(ex,
                "Punches on the right day: the days already built could not follow PunchAutoFrom ({Before} -> {After}); the setting is saved. "
                + "Daily attendance > Re-process the months concerned does the same.",
                before?.ToString("yyyy-MM-dd") ?? "empty", after?.ToString("yyyy-MM-dd") ?? "empty");
            return false;
        }
    }

    /// <summary>Where the rule runs from once PunchAutoFrom is set: that date, or the first of last month when it is earlier.</summary>
    public static DateTime AutoRunStart(DateTime autoFrom, DateTime today)
    {
        var lastMonth = new DateTime(today.Year, today.Month, 1).AddMonths(-1);
        return autoFrom.Date < lastMonth ? lastMonth : autoFrom.Date;
    }

    /// <summary>A PunchAutoFrom value as a date; null when it is empty (the automatic rule is off) or not a date.</summary>
    public static DateTime? AutoFromOf(string? value)
        => DateTime.TryParseExact(value?.Trim(), "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var day) ? day : null;

    public async Task MeasureKeysQuietlyAsync() => await _repo.MeasureDeviceKeysAsync(true);

    public Task<int> SweepAsync() => _repo.SweepAsync();

    /* ---- helpers ---- */

    /// <summary>The PunchAutoFrom setting as a date; null while it is empty (the automatic rule is off) or unreadable.</summary>
    private async Task<DateTime?> AutoFromAsync()
    {
        var setting = await _settings.GetAsync("PunchAutoFrom");
        return AutoFromOf(setting?.SettingValue);
    }

    /// <summary>The period's problem in a sentence (the end before the start, longer than <see cref="MaxDays"/>), or null.</summary>
    public static string? PeriodProblem(DateTime from, DateTime to)
    {
        if (to.Date < from.Date) return PeriodOrder;
        if ((to.Date - from.Date).TotalDays + 1 > MaxDays) return TooLong;
        return null;
    }

    /// <summary>Auto, Trust or Ignore, whatever their case; null for anything else.</summary>
    public static string? KeyUseOf(string? keyUse)
        => keyUse?.Trim().ToLowerInvariant() switch
        {
            "auto" => "Auto",
            "trust" => "Trust",
            "ignore" => "Ignore",
            _ => null,
        };

    private static readonly Regex FollowingNote = new(@"^(\d+) following days? (?:was|were|would be) placed the same way\.$", RegexOptions.Compiled);

    /// <summary>
    /// The notes as the HTTP contract words them. The procedure says "1 following day was placed" and, on a dry run, "would
    /// be placed"; the contract has one sentence, "N following days were placed the same way.", for a real call only (the
    /// web words it in the reader's language, singular included, and its dialog already lists the following days).
    /// </summary>
    public static List<string> ContractNotes(IEnumerable<string> notes, bool dryRun)
    {
        var list = new List<string>();
        foreach (var note in notes)
        {
            var m = FollowingNote.Match(note);
            if (!m.Success)
                list.Add(note);
            else if (!dryRun)
                list.Add($"{m.Groups[1].Value} following days were placed the same way.");
        }
        return list;
    }

    private async Task<PunchPlacementResult> Answer(bool dryRun, Func<Task<PunchPlacementResult>> call)
    {
        var result = await Run(call);
        result.Notes = ContractNotes(result.Notes, dryRun);
        return result;
    }

    /// <summary>
    /// The status of a refusal of script 131's procedures, from its wording (the general rules first): an unknown employee,
    /// day, check or terminal is a 404; the paid period of a check's day (payroll.usp_AssertPeriodOpen's "This period is
    /// paid — ...") a 409, as every other paid day of the script.
    /// </summary>
    public static int RefusalStatus(string message)
    {
        var general = WorkflowSqlErrors.MapMessage(message).StatusCode;
        if (general != 400)
            return general;
        if (message is "Employee not found." or "Attendance record not found." or "Punch check not found." or "Device not found.")
            return 404;
        if (message.Contains("is paid", StringComparison.OrdinalIgnoreCase))
            return 409;
        return 400;
    }

    private async Task<T> Run<T>(Func<Task<T>> call)
    {
        try
        {
            return await WorkflowSqlErrors.MapAsync(call);
        }
        catch (WorkflowException ex) when (ex.StatusCode == 400 && RefusalStatus(ex.Message) != 400)
        {
            throw new WorkflowException(RefusalStatus(ex.Message), ex.Message);
        }
        catch (MissingScriptException missing)
        {
            // A 404 leaves the web's screens as they were (no Punches section, no checks, no keys column); the operator
            // reads the file to apply in the server's log.
            _warning?.FellBack(missing, "the punches are read as before and cannot be placed");
            throw new WorkflowException(404, NotAvailable);
        }
    }
}
