namespace MokaCo.HRMS.Model.Attendance;

/* Script 125: rebuild a past month's roster from attendance (docs/125_roster_rebuild_from_attendance.sql).
   The preview is attendance.usp_RosterRebuild_Preview's five result sets, the commit its one row, the finish the
   run's row. Dates are dates (no time); punches are the terminal's wall clock, like everywhere in attendance. */

/// <summary>POST api/roster/rebuild/preview — a month ('yyyy-MM') and one branch, or null for every branch the caller sees.</summary>
public class RosterRebuildPreviewRequest
{
    public string Month { get; set; } = string.Empty;
    public int? BranchId { get; set; }
}

/// <summary>A one-punch day the person confirmed or changed: a shift, or a rest day (ShiftId null).</summary>
public class RosterRebuildChoice
{
    public int EmployeeId { get; set; }
    public DateTime WorkDate { get; set; }
    public int? ShiftId { get; set; }
    public bool IsRestDay { get; set; }
}

/// <summary>POST api/roster/rebuild/commit — the preview's month, branch and fingerprint, the choices, the excuse option.</summary>
public class RosterRebuildCommitRequest
{
    public string Month { get; set; } = string.Empty;
    public int? BranchId { get; set; }

    /// <summary>The preview's PlanHash: the commit is refused when the plan moved since.</summary>
    public string PlanHash { get; set; } = string.Empty;

    public List<RosterRebuildChoice> Choices { get; set; } = [];

    /// <summary>
    /// "Excuse all late arrivals, early departures and half-day absences of this month" (default on). Missing punches are
    /// never excused.
    /// </summary>
    public bool ExcuseLateEarly { get; set; } = true;
}

/// <summary>Result set 1: the month, the days covered, the counts and the fingerprint.</summary>
public class RosterRebuildSummary
{
    public DateTime MonthDate { get; set; }
    public DateTime FromDate { get; set; }
    public DateTime ToDate { get; set; }
    public int Employees { get; set; }
    public int Days { get; set; }
    public int ChangedDays { get; set; }
    public int ToConfirm { get; set; }
    public int LeftAloneDays { get; set; }
    public string PlanHash { get; set; } = string.Empty;

    /// <summary>The status of a payroll run of the month that is not cancelled, if any (it must be generated again).</summary>
    public string? PayrollRunStatus { get; set; }
}

/// <summary>Result set 2: per branch, where its month stands and what the rebuild changes.</summary>
public class RosterRebuildBranch
{
    public int BranchId { get; set; }
    public string BranchName { get; set; } = string.Empty;
    public string MonthStatus { get; set; } = "Draft";

    /// <summary>A roster request still open on the month: the commit is refused until it is withdrawn.</summary>
    public int? OpenRequestId { get; set; }
    public int Employees { get; set; }
    public int ChangedDays { get; set; }
    public int ToConfirm { get; set; }
}

/// <summary>Result set 3: per employee (and branch, after a transfer), the days before and after, and the effect.</summary>
public class RosterRebuildEmployee
{
    public int EmployeeId { get; set; }
    public string FullName { get; set; } = string.Empty;
    public int BranchId { get; set; }
    public int Days { get; set; }
    public int WorkingBefore { get; set; }
    public int RestBefore { get; set; }
    public int WorkingAfter { get; set; }
    public int RestAfter { get; set; }
    public int ChangedDays { get; set; }
    public int ToConfirm { get; set; }

    /// <summary>Days counted absent now that become rest days.</summary>
    public int AbsencesCleared { get; set; }

    /// <summary>Rest days that were worked and become working days.</summary>
    public int RestDaysWorked { get; set; }

    /// <summary>Days with no roster row that get one.</summary>
    public int DaysAdded { get; set; }
}

/// <summary>Result set 4: one employee-day — the row now, the punches, the row proposed and why.</summary>
public class RosterRebuildDay
{
    public int EmployeeId { get; set; }
    public int BranchId { get; set; }
    public DateTime WorkDate { get; set; }
    public bool CurExists { get; set; }
    public int? CurShiftId { get; set; }
    public bool? CurIsRestDay { get; set; }

    /// <summary>The attendance record's status now (Present, Absent, Leave, ...), null without a record.</summary>
    public string? RecStatus { get; set; }
    public int PunchCount { get; set; }
    public DateTime? FirstPunch { get; set; }
    public DateTime? LastPunch { get; set; }
    public int? SuggestedShiftId { get; set; }
    public bool NewExists { get; set; }
    public int? NewShiftId { get; set; }
    public bool? NewIsRestDay { get; set; }

    /// <summary>
    /// Paid, Manual, Pinned, Dismissed, Decided, Holiday, NoShift (left alone); Leave, HalfDayLeave; Worked, OtherShift,
    /// WorkedRestDay, WorkedNoRow, WorkedHoliday (2 or more punches); OnePunch (to confirm); NoPunches, Rest.
    /// </summary>
    public string Reason { get; set; } = string.Empty;
    public bool Changed { get; set; }
    public bool NeedsConfirm { get; set; }
    public bool LeftAlone { get; set; }
}

/// <summary>Result set 5: a shift the days of a branch may take (the one-punch picker), with its hours on the 1st.</summary>
public class RosterRebuildShift
{
    public int BranchId { get; set; }
    public int ShiftId { get; set; }
    public string Name { get; set; } = string.Empty;
    public TimeSpan StartTime { get; set; }
    public TimeSpan EndTime { get; set; }
    public bool CrossesMidnight { get; set; }

    /// <summary>Where the list came from: Staffing, Roster, Worked or Active.</summary>
    public string Source { get; set; } = string.Empty;
}

/// <summary>The whole preview.</summary>
public class RosterRebuildPreview
{
    public RosterRebuildSummary Summary { get; set; } = new();
    public List<RosterRebuildBranch> Branches { get; set; } = [];
    public List<RosterRebuildEmployee> Employees { get; set; } = [];
    public List<RosterRebuildDay> Days { get; set; } = [];
    public List<RosterRebuildShift> Shifts { get; set; } = [];
}

/// <summary>attendance.usp_RosterRebuild_Commit's row.</summary>
public class RosterRebuildCommitted
{
    public int RebuildId { get; set; }
    public DateTime MonthDate { get; set; }
    public DateTime FromDate { get; set; }
    public DateTime ToDate { get; set; }
    public int DaysChanged { get; set; }
    public int DaysChosen { get; set; }
    public int BranchesApproved { get; set; }
    public int Branches { get; set; }
    public bool ExcuseLateEarly { get; set; }
}

/// <summary>
/// attendance.usp_RosterRebuild_Finish's row (the run as it stands once finished). The finish lets
/// attendance.usp_Anomaly_DecideAll's result sets through first (trap 14), so this is its LAST result set.
/// </summary>
public class RosterRebuildFinished
{
    public int RebuildId { get; set; }
    public DateTime MonthDate { get; set; }
    public DateTime FromDate { get; set; }
    public DateTime ToDate { get; set; }
    public int DaysChanged { get; set; }
    public int DaysChosen { get; set; }
    public int BranchesApproved { get; set; }
    public int Branches { get; set; }
    public bool ExcuseLateEarly { get; set; }
    public int DaysRederived { get; set; }
    public int AnomaliesExcused { get; set; }
    public int LateEarlyLeft { get; set; }
    public int MissingPunchesLeft { get; set; }

    /// <summary>Days whose punches the attendance places differently from the plan (0 expected; null = not checked).</summary>
    public int? DaysToCheck { get; set; }
}

/// <summary>attendance.usp_RosterRebuild_FinishPending's row (the nightly net).</summary>
public class RosterRebuildPendingResult
{
    public int RunsFinished { get; set; }
    public int RunsFailed { get; set; }
    public string? FirstError { get; set; }
}

/// <summary>What the page shows after the commit.</summary>
public class RosterRebuildResult
{
    public int RebuildId { get; set; }
    public DateTime MonthDate { get; set; }
    public int DaysChanged { get; set; }
    public int DaysChosen { get; set; }
    public int BranchesApproved { get; set; }
    public int Branches { get; set; }
    public bool ExcuseLateEarly { get; set; }

    /// <summary>
    /// False when the month was saved and approved but the step after it (working the days out again, then excusing)
    /// did not complete: the page offers "Try again" (POST api/roster/rebuild/{id}/finish) and the nightly net finishes it.
    /// </summary>
    public bool Finished { get; set; }
    public int DaysRederived { get; set; }
    public int AnomaliesExcused { get; set; }
    public int LateEarlyLeft { get; set; }
    public int MissingPunchesLeft { get; set; }

    /// <summary>Days whose punches the attendance places differently from the plan (0 expected; null = not checked).</summary>
    public int? DaysToCheck { get; set; }

    /// <summary>The run's month and the days it covered (from the 1st to yesterday in a month still running).</summary>
    public DateTime FromDate { get; set; }
    public DateTime ToDate { get; set; }
}
