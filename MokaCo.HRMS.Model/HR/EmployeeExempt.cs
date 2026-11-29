namespace MokaCo.HRMS.Model.HR;

/// <summary>Body of PUT /api/employees/{id}/exempt: "No salary, attendance or roster" on or off, with an optional note for the log.</summary>
public class EmployeeExemptRequest
{
    public bool IsExempt { get; set; }

    /// <summary>Why (kept in the log). Optional; at most 400 characters.</summary>
    public string? Note { get; set; }
}

/// <summary>
/// What hr.usp_Employee_SetExempt did (script 124). Changed = false: the employee already had that value, nothing was
/// done or logged. Turning the setting ON removes what is not paid yet; the counts say how much.
/// </summary>
public class EmployeeExemptResult
{
    public int EmployeeId { get; set; }
    public bool IsExempt { get; set; }
    public bool Changed { get; set; }
    public int RosterDaysRemoved { get; set; }
    public int AttendanceDaysRemoved { get; set; }
    /// <summary>Correction requests removed with their days (pending or closed) plus the person's open "wrong day" reports closed.</summary>
    public int RequestsClosed { get; set; }
    public int PayslipsRemoved { get; set; }
    /// <summary>Draft or Review runs that lost the person's payslip: a primary one reads "out of date" until regenerated.</summary>
    public int RunsOutOfDate { get; set; }
    /// <summary>Punches not processed yet, marked processed (they stay stored and never make a day).</summary>
    public int PunchesSetAside { get; set; }
}

/// <summary>One change of the setting (hr.usp_Employee_GetExemptHistory), newest first. The log is append-only.</summary>
public class EmployeeExemptChange
{
    public int ExemptLogId { get; set; }
    public int EmployeeId { get; set; }
    /// <summary>The value set: true = turned on, false = turned off.</summary>
    public bool IsExempt { get; set; }
    public DateTime ChangedAtUtc { get; set; }
    public int? ChangedByUserId { get; set; }
    /// <summary>The changer's employee name, else their username; null when the change was made outside the application.</summary>
    public string? ChangedByName { get; set; }
    public string? Note { get; set; }
    public int RosterDaysRemoved { get; set; }
    public int AttendanceDaysRemoved { get; set; }
    public int RequestsClosed { get; set; }
    public int PayslipsRemoved { get; set; }
}
