namespace MokaCo.HRMS.Model.Attendance;

/* Script 131, punches on the right day: which day a punch counts on, and read as what. The shapes below are the HTTP
   contract the web is built against (camelCase on the wire). Times are the terminal's wall clock, as every ...Utc column
   of attendance; a work date is a DateTime at midnight. The raw punches are never edited: a placement is a row of its own
   (attendance.PUNCH_PLACEMENT). */

/// <summary>One day as the records hold it, before or after a change.</summary>
public class PunchDayFigures
{
    public DateTime WorkDate { get; set; }
    public long? AttendanceId { get; set; }

    /// <summary>Present | Absent | RestDay | Leave | Holiday.</summary>
    public string? Status { get; set; }
    public DateTime? FirstInUtc { get; set; }
    public DateTime? LastOutUtc { get; set; }
    public int WorkedMinutes { get; set; }

    /// <summary>As stored: 0 while a punch check holds it.</summary>
    public int OvertimeMinutes { get; set; }

    /// <summary>The overtime an open or Deducted punch check holds, else 0.</summary>
    public int HeldMinutes { get; set; }

    /// <summary>The types of the day's undecided anomalies, sorted by name.</summary>
    public List<string> Anomalies { get; set; } = [];

    /// <summary>The day's punch check reasons (LongDay, OffShift, DayBefore) when it has one, decided or not.</summary>
    public List<string> CheckReasons { get; set; } = [];
    public bool IsManual { get; set; }
    public bool IsPaid { get; set; }
}

/// <summary>One day a change touches: before (null = no record yet) and after (null = the record is removed).</summary>
public class PunchDayChange
{
    public int EmployeeId { get; set; }
    public string FullName { get; set; } = string.Empty;
    public DateTime WorkDate { get; set; }
    public PunchDayFigures? Before { get; set; }
    public PunchDayFigures? After { get; set; }
}

/// <summary>A placement a call wrote (or would write, on a dry run).</summary>
public class PunchPlaced
{
    public long RawLogId { get; set; }
    public DateTime PunchTimeUtc { get; set; }
    public DateTime WorkDate { get; set; }

    /// <summary>IN | OUT | SKIP, or null: kept on its own day with no role forced.</summary>
    public string? Role { get; set; }
}

/// <summary>A next day's punch that matches the same pattern ("do the same for the following days").</summary>
public class PunchFollowingDay
{
    public long RawLogId { get; set; }
    public DateTime PunchTimeUtc { get; set; }

    /// <summary>The day it would count on.</summary>
    public DateTime WorkDate { get; set; }
}

/// <summary>The answer of a placement, a take-back and a give-back, real or dry run.</summary>
public class PunchPlacementResult
{
    public bool DryRun { get; set; }
    public List<PunchPlaced> Placed { get; set; } = [];
    public List<PunchFollowingDay> Following { get; set; } = [];
    public List<PunchDayChange> Days { get; set; } = [];
    public List<string> Notes { get; set; } = [];
}

/// <summary>A "Check the punches" anomaly with what its words need.</summary>
public class PunchCheck
{
    public long AnomalyId { get; set; }
    public long AttendanceId { get; set; }
    public int EmployeeId { get; set; }
    public string FullName { get; set; } = string.Empty;
    public DateTime WorkDate { get; set; }
    public int? BranchId { get; set; }
    public string? BranchName { get; set; }

    /// <summary>LongDay | OffShift | DayBefore, in that order.</summary>
    public List<string> Reasons { get; set; } = [];
    public int HeldMinutes { get; set; }

    /// <summary>null | Excused | Deducted | Corrected.</summary>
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

    /// <summary>null | OpenIn | NoPunch | NoShiftNear.</summary>
    public string? DayBeforeWhy { get; set; }
    public DateTime? DayBeforeInUtc { get; set; }
}

/// <summary>A punch's placement row: who placed it, where, read as what, and why.</summary>
public class PunchPlacementInfo
{
    /// <summary>HR | Auto.</summary>
    public string Source { get; set; } = string.Empty;
    public DateTime WorkDate { get; set; }
    public string? Role { get; set; }

    /// <summary>The automatic rule (T1, T2, A, B, R); null for HR's rows.</summary>
    public string? ReasonCode { get; set; }

    /// <summary>Auto: the rule's reason as stored. HR: the note typed, or null.</summary>
    public string? Reason { get; set; }
    public int? ByUserId { get; set; }
    public string? ByName { get; set; }
    public DateTime AtUtc { get; set; }
}

/// <summary>One raw punch in the day drawer's Punches section.</summary>
public class DayPunch
{
    public long RawLogId { get; set; }
    public DateTime PunchTimeUtc { get; set; }

    /// <summary>The terminal key: 0 check-in, 1 check-out, 2 break-out, 3 break-in, 4 overtime-in, 5 overtime-out.</summary>
    public int PunchType { get; set; }

    /// <summary>Pull | Device | Excel | Manual.</summary>
    public string Source { get; set; } = string.Empty;
    public int? DeviceId { get; set; }
    public string? DeviceName { get; set; }
    public string? SerialNumber { get; set; }

    /// <summary>The work date the punch counts on (a placement first, else the attribution rule).</summary>
    public DateTime CountsOn { get; set; }

    /// <summary>IN | OUT, or null when it is not counted.</summary>
    public string? ReadAs { get; set; }

    /// <summary>null | Repeat | SetAside.</summary>
    public string? NotCounted { get; set; }

    /// <summary>null | Placement | Key | LonePunch: why ReadAs is not the plain alternation.</summary>
    public string? ForcedBy { get; set; }
    public PunchPlacementInfo? Placement { get; set; }
}

/// <summary>One of the three days around the drawer's day.</summary>
public class DayPunchesDay
{
    public DateTime WorkDate { get; set; }
    public long? AttendanceId { get; set; }
    public string? Status { get; set; }
    public DateTime? FirstInUtc { get; set; }
    public DateTime? LastOutUtc { get; set; }
    public bool IsManual { get; set; }
    public DateTime? ManualAtUtc { get; set; }
    public string? ManualBy { get; set; }
    public string? HrNote { get; set; }
    public bool IsPaid { get; set; }

    /// <summary>A correction request of the day is waiting (giving the day back is refused then).</summary>
    public bool PendingCorrection { get; set; }
}

/// <summary>GET api/attendance/day-punches/{employeeId}/{date}.</summary>
public class DayPunches
{
    public int EmployeeId { get; set; }
    public string FullName { get; set; } = string.Empty;
    public DateTime WorkDate { get; set; }

    /// <summary>The PunchAutoFrom setting; null = the automatic rule is off.</summary>
    public DateTime? AutoFrom { get; set; }

    /// <summary>Exactly three: the day before, the day, the day after.</summary>
    public List<DayPunchesDay> Days { get; set; } = [];
    public List<DayPunch> Punches { get; set; } = [];
    public PunchCheck? Check { get; set; }
}

/// <summary>One row of the placement log (insert-only).</summary>
public class PunchPlacementLogEntry
{
    public long LogId { get; set; }
    public int EmployeeId { get; set; }
    public DateTime PunchTimeUtc { get; set; }
    public long? RawLogId { get; set; }

    /// <summary>Placed | Removed | Replaced.</summary>
    public string Action { get; set; } = string.Empty;
    public DateTime? OldWorkDate { get; set; }
    public DateTime? NewWorkDate { get; set; }
    public string? OldRole { get; set; }
    public string? NewRole { get; set; }
    public string Source { get; set; } = string.Empty;
    public string? Reason { get; set; }
    public int? ByUserId { get; set; }
    public string? ByName { get; set; }
    public DateTime AtUtc { get; set; }
}

/// <summary>A punch the automatic rule would place (the month's dry run).</summary>
public class PunchAutoMove
{
    public int EmployeeId { get; set; }
    public string FullName { get; set; } = string.Empty;
    public string? BranchName { get; set; }
    public long RawLogId { get; set; }
    public DateTime PunchTimeUtc { get; set; }

    /// <summary>Where it counts today.</summary>
    public DateTime FromWorkDate { get; set; }

    /// <summary>Where it would count.</summary>
    public DateTime ToWorkDate { get; set; }
    public string? Role { get; set; }

    /// <summary>The rule's code; null for a placement the run takes away (the punch back on the day it counts on without it).</summary>
    public string? ReasonCode { get; set; }
    public string? Reason { get; set; }
}

/// <summary>What attendance.usp_PunchPlacement_RemoveAuto did (PunchAutoFrom emptied or moved later).</summary>
public class PunchAutoRemoval
{
    public int RemovedRows { get; set; }
    public int DaysRederived { get; set; }

    /// <summary>Placements left on a paid day or a day entered by hand.</summary>
    public int KeptRows { get; set; }
}

/// <summary>POST api/attendance/punch-placements/dry-run: what the automatic rule would do over a period.</summary>
public class PunchAutoDryRun
{
    public DateTime From { get; set; }
    public DateTime To { get; set; }
    public int? BranchId { get; set; }

    /// <summary>The PunchAutoFrom setting as it is now.</summary>
    public DateTime? AutoFrom { get; set; }

    /// <summary>People whose days were read.</summary>
    public int People { get; set; }
    public List<PunchAutoMove> Moves { get; set; } = [];
    public List<PunchDayChange> Days { get; set; } = [];
}

/// <summary>How a terminal's keys are used, and what the measure found.</summary>
public class DevicePunchKeys
{
    public int DeviceId { get; set; }

    /// <summary>Auto (measured) | Trust (always follow the check-out key) | Ignore.</summary>
    public string KeyUse { get; set; } = "Auto";

    /// <summary>null: never measured.</summary>
    public int? CleanDays { get; set; }
    public decimal? OutOnLastPct { get; set; }
    public decimal? OutOnFirstPct { get; set; }

    /// <summary>The measure's verdict; null: never measured.</summary>
    public bool? Trusted { get; set; }

    /// <summary>The check-out key is followed now (Trust, or Auto and trusted).</summary>
    public bool Followed { get; set; }
    public DateTime? MeasuredUtc { get; set; }
    public string? SetBy { get; set; }
    public DateTime? SetUtc { get; set; }
}

/* ---- requests ---- */

/// <summary>POST api/attendance/punch-placements.</summary>
public class PunchPlacementRequest
{
    public int EmployeeId { get; set; }
    public long RawLogId { get; set; }

    /// <summary>The punch's own date or the day before.</summary>
    public DateTime WorkDate { get; set; }

    /// <summary>IN | OUT | SKIP, or null: keep it on WorkDate with no role forced.</summary>
    public string? Role { get; set; }
    public string? Note { get; set; }
    public bool ApplyToFollowing { get; set; }

    /// <summary>The target day was entered by hand: give it back to the machine first, in the same call.</summary>
    public bool GiveBackManualDay { get; set; }
    public bool DryRun { get; set; }
}

/// <summary>POST api/attendance/punch-placements/take-back.</summary>
public class PunchTakeBackRequest
{
    public int EmployeeId { get; set; }
    public long RawLogId { get; set; }
    public bool DryRun { get; set; }
}

/// <summary>POST api/attendance/{attendanceId}/give-back.</summary>
public class GiveBackDayRequest
{
    public string? Note { get; set; }
    public bool DryRun { get; set; }
}

/// <summary>POST api/attendance/anomalies/{id}/punch-check: Worked (stored Excused) or ShiftOnly (stored Deducted).</summary>
public class PunchCheckDecisionRequest
{
    public string? Decision { get; set; }
    public string? Note { get; set; }
}

/// <summary>POST api/attendance/punch-placements/dry-run.</summary>
public class PunchAutoDryRunRequest
{
    public DateTime From { get; set; }
    public DateTime To { get; set; }

    /// <summary>null: every branch the caller sees.</summary>
    public int? BranchId { get; set; }
}

/// <summary>POST api/devices/{id}/punch-keys.</summary>
public class DevicePunchKeysRequest
{
    public string? KeyUse { get; set; }
}
