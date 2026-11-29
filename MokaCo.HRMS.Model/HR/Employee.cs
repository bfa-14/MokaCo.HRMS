namespace MokaCo.HRMS.Model.HR;

/// <summary>Maps to hr.EMPLOYEE. The central person record (soft-deleted, never hard deleted).</summary>
public class Employee
{
    public int EmployeeId { get; set; }
    public int? UserId { get; set; }
    public int BranchId { get; set; }
    public int DepartmentId { get; set; }
    public int PositionId { get; set; }
    public string FullName { get; set; } = string.Empty;
    public string? NationalId { get; set; }
    public string? NssfNumber { get; set; }
    public DateTime HireDate { get; set; }
    public DateTime? TerminationDate { get; set; }

    /// <summary>
    /// How the person is reached. Both optional, and stored NULL rather than empty — the procedures
    /// NULLIF a blank on the way in, so "" and "not given" cannot both exist as separate states.
    ///
    /// EMAIL IS ALSO AN ADDRESS THE SYSTEM WRITES TO: core.usp_Email_QueueClosedRequests skips
    /// anyone whose is NULL, so a person with no email simply gets no closing notification rather
    /// than a queued mail that can never be delivered.
    ///
    /// PhoneNumber is stored and shown only. Nothing sends to it — SMS needs a gateway that does
    /// not exist yet, and a column is the cheap half of that.
    /// </summary>
    public string? Email { get; set; }
    public string? PhoneNumber { get; set; }

    /// <summary>
    /// 'en' or 'ar' — WHICH LANGUAGE THIS PERSON IS WRITTEN TO IN, not which one they browse in.
    ///
    /// A property of the EMPLOYEE, not of the session: the notification is composed by a background
    /// worker at a moment when nobody is signed in, so there is no UI language to borrow. It is
    /// copied onto the outbox row at queue time and frozen there.
    ///
    /// NOT NULL in the database, defaulted 'en', and the procedures fold anything that is not 'ar'
    /// down to 'en' — two values, never a third.
    /// </summary>
    public string PreferredLanguage { get; set; } = "en";
    /// <summary>1 = staff (default), 2 = management, 3 = executive — picks which published chain their requests follow.</summary>
    public int ApprovalTier { get; set; } = 1;
    /// <summary>Who this person reports to (a LineManager step climbs this). Null for the top of a reporting line.</summary>
    public int? ReportsToEmployeeId { get; set; }

    /// <summary>
    /// "No salary, attendance or roster" (script 124): the person keeps the record (approvals, the branch manager post, the
    /// org chart, their own requests) but gets no payslip, no attendance day and no roster row. Meant for the owner.
    /// Changed only through PUT api/employees/{id}/exempt (EMP_EXEMPT_SET), never by the edit form. False on a
    /// database without script 124 (the column is not there, so nobody is exempt).
    /// </summary>
    public bool IsExempt { get; set; }
    public bool IsDeleted { get; set; }
    public DateTime CreatedAt { get; set; }
    public int? CreatedBy { get; set; }
    public DateTime? ModifiedAt { get; set; }
    public int? ModifiedBy { get; set; }
}
