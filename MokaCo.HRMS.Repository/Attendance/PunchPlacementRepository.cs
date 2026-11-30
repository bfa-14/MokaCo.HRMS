using System.Data;
using Dapper;
using MokaCo.HRMS.Model.Attendance;
using MokaCo.HRMS.Repository.Common;

namespace MokaCo.HRMS.Repository.Attendance;

/// <summary>
/// Dapper access for script 131's procedures. The procedures decide everything (which day, which role, who may, the paid
/// and manual days, the dry run inside a transaction that is rolled back); this class reads their result sets into the
/// shapes of the HTTP contract and adds no rule of its own. Each read also exists as a static method on an open
/// connection and transaction, so a database test can run it inside its own transaction.
/// </summary>
public class PunchPlacementRepository : IPunchPlacementRepository
{
    private readonly IDbConnectionFactory _factory;
    public PunchPlacementRepository(IDbConnectionFactory factory) => _factory = factory;

    /// <summary>
    /// A write waits up to 15 seconds for the processor's lock, then works out the days around it (more with "the following
    /// days"); the month's run reads every person of the period.
    /// </summary>
    public const int WriteTimeoutSeconds = 120;
    public const int RangeTimeoutSeconds = 300;

    private static Task<T> Guard<T>(string procedure, Func<Task<T>> call)
        => MissingScriptException.GuardAsync(Scripts.PunchPlacement131, procedure, call);

    public async Task<DayPunches> GetDayAsync(int employeeId, DateTime workDate, int? callerUserId)
    {
        using var db = _factory.Create();
        return await GetDayOnAsync(db, null, employeeId, workDate, callerUserId);
    }

    public async Task<PunchPlacementResult> PlaceAsync(PunchPlacementRequest request, int callerUserId)
    {
        using var db = _factory.Create();
        return await PlaceOnAsync(db, null, request, callerUserId);
    }

    public async Task<PunchPlacementResult> TakeBackAsync(int employeeId, long rawLogId, bool dryRun, int callerUserId)
    {
        using var db = _factory.Create();
        return await TakeBackOnAsync(db, null, employeeId, rawLogId, dryRun, callerUserId);
    }

    public async Task<PunchPlacementResult> GiveBackDayAsync(long attendanceId, string? note, bool dryRun, int callerUserId)
    {
        using var db = _factory.Create();
        return await GiveBackDayOnAsync(db, null, attendanceId, note, dryRun, callerUserId);
    }

    public Task<IReadOnlyList<PunchPlacementLogEntry>> GetLogAsync(int employeeId, DateTime from, DateTime to, int? callerUserId)
        => Guard("attendance.usp_PunchPlacement_GetLog", async () =>
        {
            using var db = _factory.Create();
            var rows = await db.QueryAsync<PunchPlacementLogEntry>(
                "attendance.usp_PunchPlacement_GetLog",
                new { CallerUserId = callerUserId, EmployeeId = employeeId, From = from.Date, To = to.Date },
                commandType: CommandType.StoredProcedure);
            return (IReadOnlyList<PunchPlacementLogEntry>)rows.ToList();
        });

    public async Task<IReadOnlyList<PunchCheck>> GetChecksAsync(DateTime from, DateTime to, int? branchId, int? callerUserId)
    {
        using var db = _factory.Create();
        return await GetChecksOnAsync(db, null, from, to, branchId, callerUserId);
    }

    public Task<AnomalyDecisionResult?> DecideCheckAsync(long anomalyId, string decision, string? note, int callerUserId)
        => Guard("attendance.usp_PunchCheck_Decide", async () =>
        {
            using var db = _factory.Create();
            await SessionCaller.SetAsync(db, callerUserId);
            return await db.QuerySingleOrDefaultAsync<AnomalyDecisionResult>(
                "attendance.usp_PunchCheck_Decide",
                new { CallerUserId = callerUserId, AnomalyId = anomalyId, Decision = decision, Note = note },
                commandType: CommandType.StoredProcedure,
                commandTimeout: WriteTimeoutSeconds);
        });

    public Task<PunchAutoDryRun> AutoRangeAsync(DateTime from, DateTime to, int? employeeId, int? branchId, int? deviceId, bool dryRun, int? callerUserId)
        => Guard("attendance.usp_PunchPlacement_AutoRange", async () =>
        {
            using var db = _factory.Create();
            await SessionCaller.SetAsync(db, callerUserId);
            using var grid = await db.QueryMultipleAsync(
                "attendance.usp_PunchPlacement_AutoRange",
                new
                {
                    From = from.Date,
                    To = to.Date,
                    EmployeeId = employeeId,
                    BranchId = branchId,
                    DeviceId = deviceId,
                    DryRun = dryRun,
                    CallerUserId = callerUserId,
                },
                commandType: CommandType.StoredProcedure,
                commandTimeout: RangeTimeoutSeconds);
            var summary = await grid.ReadSingleAsync<AutoRangeSummaryRow>();
            var moves = (await grid.ReadAsync<AutoMoveRow>()).Select(ToMove).ToList();
            var days = (await grid.ReadAsync<DayChangeRow>()).Select(ToChange).ToList();
            return new PunchAutoDryRun
            {
                From = summary.From,
                To = summary.To,
                BranchId = summary.BranchId,
                AutoFrom = summary.AutoFrom,
                People = summary.People,
                Moves = moves,
                Days = days,
            };
        });

    public Task<IReadOnlyList<DevicePunchKeys>> GetDeviceKeysAsync()
        => Guard("attendance.usp_DevicePunchKeys_Get", async () =>
        {
            using var db = _factory.Create();
            var rows = await db.QueryAsync<DevicePunchKeys>(
                "attendance.usp_DevicePunchKeys_Get", new { DeviceId = (int?)null }, commandType: CommandType.StoredProcedure);
            return (IReadOnlyList<DevicePunchKeys>)rows.ToList();
        });

    public Task<DevicePunchKeys?> SetDeviceKeysAsync(int deviceId, string keyUse, int callerUserId)
        => Guard("attendance.usp_DevicePunchKeys_Set", async () =>
        {
            using var db = _factory.Create();
            await SessionCaller.SetAsync(db, callerUserId);
            return await db.QuerySingleOrDefaultAsync<DevicePunchKeys>(
                "attendance.usp_DevicePunchKeys_Set",
                new { CallerUserId = callerUserId, DeviceId = deviceId, KeyUse = keyUse },
                commandType: CommandType.StoredProcedure);
        });

    public Task<IReadOnlyList<DevicePunchKeys>> MeasureDeviceKeysAsync(bool quiet)
        => Guard("attendance.usp_DevicePunchKeys_Measure", async () =>
        {
            using var db = _factory.Create();
            var rows = await db.QueryAsync<DevicePunchKeys>(
                "attendance.usp_DevicePunchKeys_Measure",
                new { DeviceId = (int?)null, Quiet = quiet },
                commandType: CommandType.StoredProcedure,
                commandTimeout: RangeTimeoutSeconds);
            return (IReadOnlyList<DevicePunchKeys>)rows.ToList();
        });

    public Task<int> SweepAsync()
        => Guard("attendance.usp_PunchPlacement_Sweep", async () =>
        {
            using var db = _factory.Create();
            return await db.QuerySingleOrDefaultAsync<int?>(
                "attendance.usp_PunchPlacement_Sweep", new { Quiet = false },
                commandType: CommandType.StoredProcedure, commandTimeout: RangeTimeoutSeconds) ?? 0;
        });

    /// <summary>The switch-off works out again every day it covers, for everybody: longer than a month's run.</summary>
    public const int SwitchTimeoutSeconds = 1800;

    public Task<PunchAutoRemoval> RemoveAutoAsync(DateTime? from, DateTime? to)
        => Guard("attendance.usp_PunchPlacement_RemoveAuto", async () =>
        {
            using var db = _factory.Create();
            return await db.QuerySingleOrDefaultAsync<PunchAutoRemoval>(
                "attendance.usp_PunchPlacement_RemoveAuto", new { From = from?.Date, To = to?.Date, Quiet = false },
                commandType: CommandType.StoredProcedure, commandTimeout: SwitchTimeoutSeconds) ?? new PunchAutoRemoval();
        });

    /* ---- the same reads on a connection the caller holds (and its transaction, if any) ---- */

    public static Task<DayPunches> GetDayOnAsync(IDbConnection db, IDbTransaction? tx, int employeeId, DateTime workDate, int? callerUserId)
        => Guard("attendance.usp_PunchPlacement_GetDay", async () =>
        {
            using var grid = await db.QueryMultipleAsync(
                "attendance.usp_PunchPlacement_GetDay",
                new { EmployeeId = employeeId, WorkDate = workDate.Date, CallerUserId = callerUserId },
                tx, commandType: CommandType.StoredProcedure);
            var header = await grid.ReadSingleAsync<DayHeaderRow>();
            var days = (await grid.ReadAsync<DayRow>()).Select(ToDay).ToList();
            var punches = (await grid.ReadAsync<PunchRow>()).Select(ToPunch).ToList();
            var check = (await grid.ReadAsync<CheckRow>()).Select(ToCheck).FirstOrDefault();
            return new DayPunches
            {
                EmployeeId = header.EmployeeId,
                FullName = header.FullName,
                WorkDate = header.WorkDate,
                AutoFrom = header.AutoFrom,
                Days = days,
                Punches = punches,
                Check = check,
            };
        });

    public static Task<PunchPlacementResult> PlaceOnAsync(IDbConnection db, IDbTransaction? tx, PunchPlacementRequest request, int callerUserId)
        => Guard("attendance.usp_PunchPlacement_Place", async () =>
        {
            await SessionCaller.SetAsync(db, callerUserId, tx);
            using var grid = await db.QueryMultipleAsync(
                "attendance.usp_PunchPlacement_Place",
                new
                {
                    CallerUserId = callerUserId,
                    request.EmployeeId,
                    request.RawLogId,
                    WorkDate = request.WorkDate.Date,
                    request.Role,
                    request.Note,
                    request.ApplyToFollowing,
                    request.GiveBackManualDay,
                    request.DryRun,
                },
                tx, commandType: CommandType.StoredProcedure, commandTimeout: WriteTimeoutSeconds);
            return await ReadResultAsync(grid);
        });

    public static Task<PunchPlacementResult> TakeBackOnAsync(IDbConnection db, IDbTransaction? tx, int employeeId, long rawLogId, bool dryRun, int callerUserId)
        => Guard("attendance.usp_PunchPlacement_TakeBack", async () =>
        {
            await SessionCaller.SetAsync(db, callerUserId, tx);
            using var grid = await db.QueryMultipleAsync(
                "attendance.usp_PunchPlacement_TakeBack",
                new { CallerUserId = callerUserId, EmployeeId = employeeId, RawLogId = rawLogId, DryRun = dryRun },
                tx, commandType: CommandType.StoredProcedure, commandTimeout: WriteTimeoutSeconds);
            return await ReadResultAsync(grid);
        });

    public static Task<PunchPlacementResult> GiveBackDayOnAsync(IDbConnection db, IDbTransaction? tx, long attendanceId, string? note, bool dryRun, int callerUserId)
        => Guard("attendance.usp_Attendance_GiveBackDay", async () =>
        {
            await SessionCaller.SetAsync(db, callerUserId, tx);
            using var grid = await db.QueryMultipleAsync(
                "attendance.usp_Attendance_GiveBackDay",
                new { CallerUserId = callerUserId, AttendanceId = attendanceId, Note = note, DryRun = dryRun },
                tx, commandType: CommandType.StoredProcedure, commandTimeout: WriteTimeoutSeconds);
            return await ReadResultAsync(grid);
        });

    public static Task<IReadOnlyList<PunchCheck>> GetChecksOnAsync(IDbConnection db, IDbTransaction? tx, DateTime from, DateTime to, int? branchId, int? callerUserId)
        => Guard("attendance.usp_PunchCheck_GetList", async () =>
        {
            var rows = await db.QueryAsync<CheckRow>(
                "attendance.usp_PunchCheck_GetList",
                new { CallerUserId = callerUserId, From = from.Date, To = to.Date, BranchId = branchId },
                tx, commandType: CommandType.StoredProcedure);
            return (IReadOnlyList<PunchCheck>)rows.Select(ToCheck).ToList();
        });

    /// <summary>The five result sets every placement, take-back and give-back answers: summary, placed, following, days, notes.</summary>
    private static async Task<PunchPlacementResult> ReadResultAsync(SqlMapper.GridReader grid)
    {
        var summary = await grid.ReadSingleAsync<ResultSummaryRow>();
        var placed = (await grid.ReadAsync<PlacedRow>())
            .Select(p => new PunchPlaced { RawLogId = p.RawLogId, PunchTimeUtc = p.PunchTimeUtc, WorkDate = p.WorkDate, Role = p.Role })
            .ToList();
        var following = (await grid.ReadAsync<PunchFollowingDay>()).ToList();
        var days = (await grid.ReadAsync<DayChangeRow>()).Select(ToChange).ToList();
        var notes = (await grid.ReadAsync<string?>()).Where(n => !string.IsNullOrWhiteSpace(n)).Select(n => n!).ToList();
        return new PunchPlacementResult { DryRun = summary.DryRun, Placed = placed, Following = following, Days = days, Notes = notes };
    }

    /* ---- from the procedures' columns to the contract's shapes (public: pinned by tests without a database) ---- */

    /// <summary>A comma list as the procedures write it ('LongDay,DayBefore', '' when empty) as a list.</summary>
    public static List<string> SplitList(string? list)
        => string.IsNullOrWhiteSpace(list)
            ? []
            : list.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToList();

    /// <summary>One side of a day change; null when the day has no record on that side.</summary>
    public static PunchDayFigures? Figures(DateTime workDate, long? attendanceId, string? status, DateTime? firstIn, DateTime? lastOut,
        int? worked, int? overtime, int? held, string? anomalies, string? checkReasons, bool? isManual, bool? isPaid)
        => attendanceId is null
            ? null
            : new PunchDayFigures
            {
                WorkDate = workDate,
                AttendanceId = attendanceId,
                Status = status,
                FirstInUtc = firstIn,
                LastOutUtc = lastOut,
                WorkedMinutes = worked ?? 0,
                OvertimeMinutes = overtime ?? 0,
                HeldMinutes = held ?? 0,
                Anomalies = SplitList(anomalies),
                CheckReasons = SplitList(checkReasons),
                IsManual = isManual ?? false,
                IsPaid = isPaid ?? false,
            };

    public static PunchDayChange ToChange(DayChangeRow r) => new()
    {
        EmployeeId = r.EmployeeId,
        FullName = r.FullName ?? string.Empty,
        WorkDate = r.WorkDate,
        Before = Figures(r.WorkDate, r.BeforeAttendanceId, r.BeforeStatus, r.BeforeFirstInUtc, r.BeforeLastOutUtc, r.BeforeWorkedMinutes,
            r.BeforeOvertimeMinutes, r.BeforeHeldMinutes, r.BeforeAnomalies, r.BeforeCheckReasons, r.BeforeIsManual, r.BeforeIsPaid),
        After = Figures(r.WorkDate, r.AfterAttendanceId, r.AfterStatus, r.AfterFirstInUtc, r.AfterLastOutUtc, r.AfterWorkedMinutes,
            r.AfterOvertimeMinutes, r.AfterHeldMinutes, r.AfterAnomalies, r.AfterCheckReasons, r.AfterIsManual, r.AfterIsPaid),
    };

    public static DayPunchesDay ToDay(DayRow r) => new()
    {
        WorkDate = r.WorkDate,
        AttendanceId = r.AttendanceId,
        Status = r.Status,
        FirstInUtc = r.FirstInUtc,
        LastOutUtc = r.LastOutUtc,
        IsManual = r.IsManual ?? false,
        ManualAtUtc = r.ManualAtUtc,
        ManualBy = r.ManualBy,
        HrNote = r.HrNote,
        IsPaid = r.IsPaid ?? false,
        PendingCorrection = r.PendingCorrection ?? false,
    };

    public static DayPunch ToPunch(PunchRow r) => new()
    {
        RawLogId = r.RawLogId,
        PunchTimeUtc = r.PunchTimeUtc,
        PunchType = r.PunchType,
        Source = r.Source ?? string.Empty,
        DeviceId = r.DeviceId,
        DeviceName = r.DeviceName,
        SerialNumber = r.SerialNumber,
        CountsOn = r.CountsOn ?? r.PunchTimeUtc.Date,
        ReadAs = r.ReadAs,
        NotCounted = r.NotCounted,
        ForcedBy = r.ForcedBy,
        Placement = r.PlacementSource is null
            ? null
            : new PunchPlacementInfo
            {
                Source = r.PlacementSource,
                WorkDate = r.PlacementWorkDate ?? r.CountsOn ?? r.PunchTimeUtc.Date,
                Role = r.PlacementRole,
                // Only the rule's rows carry a code; HR's reason is the note typed.
                ReasonCode = r.PlacementSource == "Auto" ? r.ReasonCode : null,
                Reason = r.Reason,
                ByUserId = r.ByUserId,
                ByName = r.ByName,
                AtUtc = r.AtUtc ?? default,
            },
    };

    public static PunchCheck ToCheck(CheckRow r) => new()
    {
        AnomalyId = r.AnomalyId,
        AttendanceId = r.AttendanceId,
        EmployeeId = r.EmployeeId,
        FullName = r.FullName ?? string.Empty,
        WorkDate = r.WorkDate,
        BranchId = r.BranchId,
        BranchName = r.BranchName,
        Reasons = SplitList(r.Reasons),
        HeldMinutes = r.HeldMinutes ?? 0,
        Decision = r.Decision,
        DecidedBy = r.DecidedBy,
        DecidedAt = r.DecidedAt,
        Note = r.Note,
        PairInUtc = r.PairInUtc,
        PairOutUtc = r.PairOutUtc,
        PairMinutes = r.PairMinutes,
        ShiftMinutes = r.ShiftMinutes,
        ShiftName = r.ShiftName,
        ShiftStartUtc = r.ShiftStartUtc,
        ShiftEndUtc = r.ShiftEndUtc,
        SuggestRawLogId = r.SuggestRawLogId,
        SuggestPunchUtc = r.SuggestPunchUtc,
        SuggestWorkDate = r.SuggestWorkDate,
        DayBeforeWhy = r.DayBeforeWhy,
        DayBeforeInUtc = r.DayBeforeInUtc,
    };

    public static PunchAutoMove ToMove(AutoMoveRow r) => new()
    {
        EmployeeId = r.EmployeeId,
        FullName = r.FullName ?? string.Empty,
        BranchName = r.BranchName,
        RawLogId = r.RawLogId ?? 0,
        PunchTimeUtc = r.PunchTimeUtc,
        // Where it counted before the run; a punch of the window always has one (its own date when nothing else is known).
        FromWorkDate = r.FromWorkDate ?? r.PunchTimeUtc.Date,
        ToWorkDate = r.ToWorkDate,
        Role = r.Role,
        ReasonCode = r.ReasonCode,
        Reason = r.Reason,
    };

    /* ---- the procedures' rows, column for column ---- */

    public sealed class ResultSummaryRow
    {
        public bool DryRun { get; set; }
        public Guid? RunId { get; set; }
        public int FollowingApplied { get; set; }
    }

    public sealed class PlacedRow
    {
        public long RawLogId { get; set; }
        public DateTime PunchTimeUtc { get; set; }
        public DateTime WorkDate { get; set; }
        public string? Role { get; set; }
        public bool? IsFollowing { get; set; }
    }

    public sealed class DayChangeRow
    {
        public int EmployeeId { get; set; }
        public string? FullName { get; set; }
        public DateTime WorkDate { get; set; }
        public long? BeforeAttendanceId { get; set; }
        public string? BeforeStatus { get; set; }
        public DateTime? BeforeFirstInUtc { get; set; }
        public DateTime? BeforeLastOutUtc { get; set; }
        public int? BeforeWorkedMinutes { get; set; }
        public int? BeforeOvertimeMinutes { get; set; }
        public int? BeforeHeldMinutes { get; set; }
        public string? BeforeAnomalies { get; set; }
        public string? BeforeCheckReasons { get; set; }
        public bool? BeforeIsManual { get; set; }
        public bool? BeforeIsPaid { get; set; }
        public long? AfterAttendanceId { get; set; }
        public string? AfterStatus { get; set; }
        public DateTime? AfterFirstInUtc { get; set; }
        public DateTime? AfterLastOutUtc { get; set; }
        public int? AfterWorkedMinutes { get; set; }
        public int? AfterOvertimeMinutes { get; set; }
        public int? AfterHeldMinutes { get; set; }
        public string? AfterAnomalies { get; set; }
        public string? AfterCheckReasons { get; set; }
        public bool? AfterIsManual { get; set; }
        public bool? AfterIsPaid { get; set; }
    }

    public sealed class DayHeaderRow
    {
        public int EmployeeId { get; set; }
        public string FullName { get; set; } = string.Empty;
        public DateTime WorkDate { get; set; }
        public DateTime? AutoFrom { get; set; }
    }

    public sealed class DayRow
    {
        public DateTime WorkDate { get; set; }
        public long? AttendanceId { get; set; }
        public string? Status { get; set; }
        public DateTime? FirstInUtc { get; set; }
        public DateTime? LastOutUtc { get; set; }
        public bool? IsManual { get; set; }
        public DateTime? ManualAtUtc { get; set; }
        public string? ManualBy { get; set; }
        public string? HrNote { get; set; }
        public bool? IsPaid { get; set; }
        public bool? PendingCorrection { get; set; }
    }

    public sealed class PunchRow
    {
        public long RawLogId { get; set; }
        public DateTime PunchTimeUtc { get; set; }
        public short PunchType { get; set; }
        public string? Source { get; set; }
        public int? DeviceId { get; set; }
        public string? DeviceName { get; set; }
        public string? SerialNumber { get; set; }
        public DateTime? CountsOn { get; set; }
        public string? ReadAs { get; set; }
        public string? NotCounted { get; set; }
        public string? ForcedBy { get; set; }
        public string? PlacementSource { get; set; }
        public DateTime? PlacementWorkDate { get; set; }
        public string? PlacementRole { get; set; }
        public string? ReasonCode { get; set; }
        public string? Reason { get; set; }
        public int? ByUserId { get; set; }
        public string? ByName { get; set; }
        public DateTime? AtUtc { get; set; }
    }

    public sealed class CheckRow
    {
        public long AnomalyId { get; set; }
        public long AttendanceId { get; set; }
        public int EmployeeId { get; set; }
        public string? FullName { get; set; }
        public DateTime WorkDate { get; set; }
        public int? BranchId { get; set; }
        public string? BranchName { get; set; }
        public string? Reasons { get; set; }
        public int? HeldMinutes { get; set; }
        public string? Decision { get; set; }
        public string? DecidedBy { get; set; }
        public DateTime? DecidedAt { get; set; }
        public string? Note { get; set; }
        public DateTime? PairInUtc { get; set; }
        public DateTime? PairOutUtc { get; set; }
        public int? PairMinutes { get; set; }
        public int? ShiftMinutes { get; set; }
        public string? ShiftName { get; set; }
        public DateTime? ShiftStartUtc { get; set; }
        public DateTime? ShiftEndUtc { get; set; }
        public long? SuggestRawLogId { get; set; }
        public DateTime? SuggestPunchUtc { get; set; }
        public DateTime? SuggestWorkDate { get; set; }
        public string? DayBeforeWhy { get; set; }
        public DateTime? DayBeforeInUtc { get; set; }
    }

    public sealed class AutoRangeSummaryRow
    {
        public DateTime From { get; set; }
        public DateTime To { get; set; }
        public int? BranchId { get; set; }
        public DateTime? AutoFrom { get; set; }
        public DateTime? AssumedFrom { get; set; }
        public int People { get; set; }
        public int Moves { get; set; }
        public int DaysChanged { get; set; }
        public bool DryRun { get; set; }
    }

    public sealed class AutoMoveRow
    {
        public int EmployeeId { get; set; }
        public string? FullName { get; set; }
        public string? BranchName { get; set; }
        public long? RawLogId { get; set; }
        public DateTime PunchTimeUtc { get; set; }
        public DateTime? FromWorkDate { get; set; }
        public DateTime ToWorkDate { get; set; }
        public string? Role { get; set; }
        public string? ReasonCode { get; set; }
        public string? Reason { get; set; }
    }
}
