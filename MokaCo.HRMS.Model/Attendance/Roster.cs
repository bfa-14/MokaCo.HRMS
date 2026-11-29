namespace MokaCo.HRMS.Model.Attendance;

/// <summary>
/// Maps to attendance.SHIFT_ASSIGNMENT — THE ROSTER. One row per employee-day, which tells the
/// processor what the person was SUPPOSED to work. Without a row here attendance cannot tell late
/// from early, or absent from a day off, so a missing roster row is a payroll problem and not a
/// cosmetic one (see <see cref="RosterGap"/>).
/// HR never types these one by one — they are GENERATED. For an overnight shift, WorkDate is the
/// day the shift STARTS.
/// </summary>
public class ShiftAssignment
{
    public int ShiftAssignmentId { get; set; }
    public int EmployeeId { get; set; }
    public string FullName { get; set; } = string.Empty;

    /// <summary>NULL on a rest day — a rest day is an assignment with no shift, not the absence of an assignment.</summary>
    public int? ShiftId { get; set; }
    public string? ShiftName { get; set; }
    public TimeSpan? StartTime { get; set; }
    public TimeSpan? EndTime { get; set; }

    public DateTime WorkDate { get; set; }

    /// <summary>1 = rostered day off. Punchless rest days become 'RestDay' records, NOT absences.</summary>
    public bool IsRestDay { get; set; }

    /// <summary>
    /// D7: the branch the employee belonged to ON this work date (hr.fn_EmployeeBranchOn). After a transfer the days
    /// before it stay in the old branch's roster and the days from it appear in the new one.
    /// </summary>
    public int? BranchId { get; set; }
}

/// <summary>
/// An employee-day with NO roster row at all — distinct from a rest day, which IS rostered.
/// The processor cannot judge these days, so payroll readiness counts them and HR is expected to
/// clear them (by generating the roster) before the month is paid.
/// </summary>
public class RosterGap
{
    public int EmployeeId { get; set; }
    public string FullName { get; set; } = string.Empty;
    public DateTime WorkDate { get; set; }

    /// <summary>QA3 (ROS-8): the employee's branch ON that day — a transferred employee's gaps belong to the branch of the day.</summary>
    public int? BranchId { get; set; }
}

/// <summary>
/// Maps to attendance.EMPLOYEE_SHIFT_PATTERN — an employee's DEFAULT WEEK. It is a template and
/// holds no dates; roster generation expands it into real dated rows. This is what stops HR from
/// hand-typing a roster every month.
/// </summary>
public class ShiftPattern
{
    public int PatternId { get; set; }
    public int EmployeeId { get; set; }

    /// <summary>ISO weekday: 1 = Monday .. 7 = Sunday. Deliberately independent of the server's @@DATEFIRST locale.</summary>
    public byte DayOfWeek { get; set; }

    public int? ShiftId { get; set; }
    public string? ShiftName { get; set; }
    public bool IsRestDay { get; set; }
    public bool IsActive { get; set; }
}

/// <summary>
/// One day of an employee's current weekly template, as the availability-change form reads it —
/// attendance.usp_EmployeePattern_Get, which always returns SEVEN ROWS whether or not the employee
/// has a pattern on file.
///
/// THAT IS THE POINT OF IT. <see cref="ShiftPattern"/> returns only the rows that exist, so an
/// employee with three configured days yields three rows and a form built on it would silently offer
/// a three-day week. This one answers for all seven and marks the invented ones with
/// <see cref="NoPatternRow"/>, so "nobody has configured this day" is visible rather than looking
/// like a considered decision.
///
/// <see cref="IsAvailable"/> is the derived answer the form actually needs: false for a rest day OR a
/// day with no shift, true otherwise — including a day with no pattern row at all, which is treated
/// as available because an unconfigured employee is not thereby unavailable.
/// </summary>
public class EmployeePatternDay
{
    /// <summary>ISO weekday: 1 = Monday .. 7 = Sunday.</summary>
    public byte DayOfWeek { get; set; }

    public bool IsAvailable { get; set; }
    public int? ShiftId { get; set; }
    public string? ShiftName { get; set; }
    public TimeSpan? StartTime { get; set; }
    public TimeSpan? EndTime { get; set; }

    /// <summary>No row exists for this day — the figures beside it are defaults, not settings.</summary>
    public bool NoPatternRow { get; set; }
}

/// <summary>
/// How many roster rows a generator actually wrote. Generators are re-runnable and, with
/// Overwrite off, they only INSERT missing days — so a small number here usually means the roster
/// was already there and manual changes were preserved, not that the generator failed.
/// </summary>
public class RosterGenerateResult
{
    public int RowsInserted { get; set; }
}

/// <summary>How many employees a bulk generation touched (one call per employee under the hood), and the rows it wrote.</summary>
public class RosterBulkResult
{
    public int EmployeesProcessed { get; set; }

    /// <summary>QA3 (ROS-13): the rows written for all of them together.</summary>
    public int RowsInserted { get; set; }

    /// <summary>
    /// Script 124: the people of the list set to "No salary, attendance or roster" - they have no roster, so nothing was
    /// written for them and they are not in <see cref="EmployeesProcessed"/>.
    /// </summary>
    public int SkippedNoRoster { get; set; }
}

/// <summary>
/// QA3 (ROS-4 / LEV-5): one employee-day of APPROVED leave, for the roster page — read from the leave requests
/// (FromDate .. the last day the approval covers), not from the ledger, which books a month's leave on one date.
/// </summary>
public class RosterLeaveDay
{
    public int EmployeeId { get; set; }

    /// <summary>The day. Arrives as a full timestamp; compare it as 'yyyy-MM-dd'.</summary>
    public DateTime Date { get; set; }

    /// <summary>1.00 a whole day, 0.50 a half day.</summary>
    public decimal DaysOnLeave { get; set; }
}

/// <summary>QA3 (REL-16): how many employee-days a "Re-derive month" derived again.</summary>
public class RosterRederiveResult
{
    public int DaysRederived { get; set; }
}

/// <summary>QA3 (ROS-2): what the nightly safety net re-derived — months approved since they were last derived.</summary>
public class RosterRederivePendingResult
{
    public int MonthsRederived { get; set; }
    public int MonthsFailed { get; set; }

    /// <summary>The first failure, branch and month first. Null when none failed.</summary>
    public string? FirstError { get; set; }
}

/// <summary>
/// What attendance.usp_Roster_Clear removed: the branch's assignment rows for the month, and whether
/// a ROSTER_MONTH header row went with them. The procedure REFUSES (RAISERROR) when a
/// Pending/OnHold/Approved roster request exists for the month or attendance was already recorded
/// on any of its days — those sentences reach the caller as a 409.
/// </summary>
public class RosterClearResult
{
    public int RowsDeleted { get; set; }
    public bool HeaderDeleted { get; set; }
}
