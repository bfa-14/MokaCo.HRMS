/* ==============================================================================================================
   HRMS_SCHEMA.sql  -  the STRUCTURE ONLY of the MokaCo HRMS database, as the STAND-IN holds it.

   Generated on 2026-12-04 from a STAND-IN database rebuilt from the repository alone:
   an INFERRED base (written by reading the API's repositories, models, tests and documents)
   + every numbered script docs/NN_*.sql up to 133.

   IT IS NOT A DUMP OF PRODUCTION. Production was restored from a backup when the project started; the
   repository holds only the later patches. Production may hold columns, tables, constraints, indexes and
   procedure texts the repository never had, and may lack what this file shows for a base table.
   Scripts 132 and 133 are on the dev branch only: their objects are NOT installed in production.

   FOR READING, NOT FOR RUNNING. No data. No procedure, function, view or trigger bodies.

   How to read the provenance line above each table:
     "created by docs/NN_... : exact"   the table is created by that numbered script; its columns are the
                                        script's (and those later numbered scripts add), word for word.
     "base table: columns INFERRED ..." no numbered script creates the table. Its columns, types, lengths,
                                        defaults, keys and constraint names were inferred from the code that
                                        reads it. A column marked "added by docs/NN" is added by that numbered
                                        script when it is missing (a guarded ALTER TABLE ... ADD): its
                                        definition is the script's. The other columns are inferred.
   Notes on single lines (only where a line differs from its table):
     "named in docs/NN"                 on a base table: a constraint or index whose name a numbered script
                                        uses (creates, or refers to), so production is expected to have it.
     "INFERRED: ..."                    on a script-created table: a column, constraint or index that no
                                        numbered script has; the stand-in's base added it.
   Other constraint and index names of base tables are the stand-in's own (some are server-generated,
   e.g. PK__NAME__hex); production's names differ.
   Types are shown as the catalog stores them (DATETIME2 without a precision is DATETIME2(7)).

   Stand-in: SQL Server 16.0.4325.4 (Developer Edition (64-bit)), database collation SQL_Latin1_General_CP1_CI_AS.
   Production runs SQL Server Express on Linux (CLAUDE.md); its version and collation were not read.
   Counts in this file: 134 tables, 189 foreign keys, 82 check constraints, 19 triggers, 3 views,
   640 procedures and functions, 0 table types.
   Generator: tools/make_schema_standin.py (reads sys.* catalog views only, through the read-only helper).
   ============================================================================================================== */


-- ############################################################################################################
-- SCHEMA attendance   (32 tables)
-- ############################################################################################################

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ATTENDANCE_ANOMALY
-- provenance: created by docs/77_attendance_tolerance_anomalies.sql : exact
CREATE TABLE attendance.ATTENDANCE_ANOMALY (
    AnomalyId                    BIGINT IDENTITY(1,1) NOT NULL,
    AttendanceId                 BIGINT NOT NULL,
    EmployeeId                   INT NOT NULL,
    WorkDate                     DATE NOT NULL,
    Type                         VARCHAR(20) NOT NULL,
    Minutes                      INT NOT NULL CONSTRAINT DF_AttAnomaly_Minutes DEFAULT ((0)),
    ShiftStartUtc                DATETIME2(7) NULL,
    ShiftEndUtc                  DATETIME2(7) NULL,
    PunchInUtc                   DATETIME2(7) NULL,
    PunchOutUtc                  DATETIME2(7) NULL,
    Decision                     VARCHAR(10) NULL,
    DecidedByUserId              INT NULL,
    DecidedAt                    DATETIME2(7) NULL,
    Note                         NVARCHAR(300) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_AttAnomaly_Created DEFAULT (sysutcdatetime()),
    UpdatedAt                    DATETIME2(7) NULL,
    CONSTRAINT PK_ATTENDANCE_ANOMALY PRIMARY KEY CLUSTERED (AnomalyId),
    CONSTRAINT UQ_AttAnomaly_AttendanceType UNIQUE NONCLUSTERED (AttendanceId, Type),
    CONSTRAINT FK_AttAnomaly_DecidedBy FOREIGN KEY (DecidedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_AttAnomaly_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK_AttAnomaly_Record FOREIGN KEY (AttendanceId) REFERENCES attendance.ATTENDANCE_RECORD (AttendanceId) ON DELETE CASCADE,
    CONSTRAINT CK_AttAnomaly_Decision CHECK ([Decision] IS NULL OR ([Decision]='Corrected' OR [Decision]='Deducted' OR [Decision]='Excused')),
    CONSTRAINT CK_AttAnomaly_Type CHECK ([Type]='PunchCheck' OR [Type]='HalfDayAbsence' OR [Type]='LateArrival' OR [Type]='EarlyDeparture' OR [Type]='MissingPunch')
);
CREATE NONCLUSTERED INDEX IX_AttAnomaly_WorkDate ON attendance.ATTENDANCE_ANOMALY (WorkDate, EmployeeId) INCLUDE (Decision, Type);
CREATE NONCLUSTERED INDEX IX_AttAnomaly_Undecided ON attendance.ATTENDANCE_ANOMALY (WorkDate) WHERE ([Decision] IS NULL);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ATTENDANCE_CORRECTION
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/attendance_full_v3.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE attendance.ATTENDANCE_CORRECTION (
    CorrectionId                 INT IDENTITY(1,1) NOT NULL,
    AttendanceId                 BIGINT NOT NULL,
    RequestedBy                  INT NOT NULL,
    ApprovedBy                   INT NULL,
    OldFirstInUtc                DATETIME2(7) NULL,
    OldLastOutUtc                DATETIME2(7) NULL,
    OldExitMinutes               INT NULL,
    OldStatus                    VARCHAR(20) NULL,
    NewFirstInUtc                DATETIME2(7) NULL,
    NewLastOutUtc                DATETIME2(7) NULL,
    NewExitMinutes               INT NULL,
    NewStatus                    VARCHAR(20) NULL,
    Reason                       NVARCHAR(300) NOT NULL,
    ApprovalStatus               VARCHAR(20) NOT NULL CONSTRAINT DF__ATTENDANC__Appro__5A1A5A11 DEFAULT ('Pending'),
    RequestedUtc                 DATETIME2(7) NOT NULL CONSTRAINT DF__ATTENDANC__Reque__5B0E7E4A DEFAULT (sysutcdatetime()),
    ActedUtc                     DATETIME2(7) NULL,
    CONSTRAINT PK__ATTENDAN__8154F847E3A37206 PRIMARY KEY CLUSTERED (CorrectionId),
    CONSTRAINT FK__ATTENDANC__Appro__592635D8 FOREIGN KEY (ApprovedBy) REFERENCES security.USER (UserId),
    CONSTRAINT FK__ATTENDANC__Atten__573DED66 FOREIGN KEY (AttendanceId) REFERENCES attendance.ATTENDANCE_RECORD (AttendanceId),
    CONSTRAINT FK__ATTENDANC__Reque__5832119F FOREIGN KEY (RequestedBy) REFERENCES security.USER (UserId)
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ATTENDANCE_IMPORT_BATCH
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/attendance_full_v3.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE attendance.ATTENDANCE_IMPORT_BATCH (
    ImportBatchId                INT IDENTITY(1,1) NOT NULL,
    FileName                     NVARCHAR(255) NOT NULL,
    RawJson                      NVARCHAR(MAX) NOT NULL,
    RowCount                     INT NOT NULL CONSTRAINT DF__ATTENDANC__RowCo__2D47B39A DEFAULT ((0)),
    Status                       VARCHAR(20) NOT NULL CONSTRAINT DF__ATTENDANC__Statu__2E3BD7D3 DEFAULT ('Received'),
    ImportedByUser               INT NULL,
    ImportedUtc                  DATETIME2(7) NOT NULL CONSTRAINT DF__ATTENDANC__Impor__30242045 DEFAULT (sysutcdatetime()),
    Note                         NVARCHAR(300) NULL,
    CONSTRAINT PK__ATTENDAN__FD5DD5CEB6A52E69 PRIMARY KEY CLUSTERED (ImportBatchId),
    CONSTRAINT FK__ATTENDANC__Impor__2F2FFC0C FOREIGN KEY (ImportedByUser) REFERENCES security.USER (UserId)
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ATTENDANCE_INTERVAL
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/attendance_full_v3.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE attendance.ATTENDANCE_INTERVAL (
    IntervalId                   BIGINT IDENTITY(1,1) NOT NULL,
    AttendanceId                 BIGINT NOT NULL,
    SeqNo                        INT NOT NULL,
    InTimeUtc                    DATETIME2(7) NOT NULL,
    OutTimeUtc                   DATETIME2(7) NOT NULL,
    Minutes                      INT NOT NULL,
    GapAfterMins                 INT NOT NULL CONSTRAINT DF__ATTENDANC__GapAf__546180BB DEFAULT ((0)),
    CONSTRAINT PK__ATTENDAN__EB97C1EEDEE98060 PRIMARY KEY CLUSTERED (IntervalId),
    CONSTRAINT UQ_Interval UNIQUE NONCLUSTERED (AttendanceId, SeqNo),
    CONSTRAINT FK__ATTENDANC__Atten__536D5C82 FOREIGN KEY (AttendanceId) REFERENCES attendance.ATTENDANCE_RECORD (AttendanceId) ON DELETE CASCADE
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ATTENDANCE_RECORD
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/attendance_full_v3.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE attendance.ATTENDANCE_RECORD (
    AttendanceId                 BIGINT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    ShiftAssignmentId            INT NULL,
    WorkDate                     DATE NOT NULL,
    FirstInUtc                   DATETIME2(7) NULL,
    LastOutUtc                   DATETIME2(7) NULL,
    PunchPairs                   INT NOT NULL CONSTRAINT DF__ATTENDANC__Punch__3D7E1B63 DEFAULT ((0)),
    GrossMinutes                 INT NOT NULL CONSTRAINT DF__ATTENDANC__Gross__3E723F9C DEFAULT ((0)),
    GapMinutes                   INT NOT NULL CONSTRAINT DF__ATTENDANC__GapMi__3F6663D5 DEFAULT ((0)),
    BreakApplied                 INT NOT NULL CONSTRAINT DF__ATTENDANC__Break__405A880E DEFAULT ((0)),
    WorkedMinutes                INT NOT NULL CONSTRAINT DF__ATTENDANC__Worke__414EAC47 DEFAULT ((0)),
    StandardMinutes              INT NOT NULL CONSTRAINT DF__ATTENDANC__Stand__4242D080 DEFAULT ((0)),
    DayFraction                  DECIMAL(5,2) NULL CONSTRAINT DF__ATTENDANC__DayFr__4336F4B9 DEFAULT ((0)),
    IsFullDay                    BIT NOT NULL CONSTRAINT DF__ATTENDANC__IsFul__442B18F2 DEFAULT ((0)),
    ShortfallMinutes             INT NOT NULL CONSTRAINT DF__ATTENDANC__Short__451F3D2B DEFAULT ((0)),
    LateMinutes                  INT NOT NULL CONSTRAINT DF__ATTENDANC__LateM__46136164 DEFAULT ((0)),
    OvertimeMinutes              INT NOT NULL CONSTRAINT DF__ATTENDANC__Overt__4707859D DEFAULT ((0)),
    ExitActualMinutes            INT NOT NULL CONSTRAINT DF__ATTENDANC__ExitA__47FBA9D6 DEFAULT ((0)),
    ExitApprovedMinutes          INT NOT NULL CONSTRAINT DF__ATTENDANC__ExitA__48EFCE0F DEFAULT ((0)),
    ExitVarianceMinutes          INT NOT NULL CONSTRAINT DF__ATTENDANC__ExitV__49E3F248 DEFAULT ((0)),
    ExitLeaveMinutes             INT NOT NULL CONSTRAINT DF__ATTENDANC__ExitL__4AD81681 DEFAULT ((0)),
    ExitVarianceDisposition      VARCHAR(20) NULL,
    ExitPermissionId             INT NULL,
    Status                       VARCHAR(20) NOT NULL,
    Source                       VARCHAR(10) NOT NULL CONSTRAINT DF__ATTENDANC__Sourc__4BCC3ABA DEFAULT ('Device'),
    DeviceId                     INT NULL,
    BranchId                     INT NULL,
    HasAnomaly                   BIT NOT NULL CONSTRAINT DF__ATTENDANC__HasAn__4EA8A765 DEFAULT ((0)),
    IsManual                     BIT NOT NULL CONSTRAINT DF__ATTENDANC__IsMan__4F9CCB9E DEFAULT ((0)),
    HrNote                       NVARCHAR(300) NULL,
    ProcessedUtc                 DATETIME2(7) NULL,
    OvertimeApprovedMinutes      INT NULL,
    OvertimeRequestId            INT NULL,
    EarlyExitMinutes             INT NOT NULL CONSTRAINT DF_AttRec_EarlyExit DEFAULT ((0)),   -- added by docs/76_attendance_single_day_rule.sql
    LateDeductMinutes            INT NOT NULL CONSTRAINT DF_AttRec_LateDeduct DEFAULT ((0)),   -- added by docs/76_attendance_single_day_rule.sql
    CoveredMinutes               INT NOT NULL CONSTRAINT DF_AttRec_Covered DEFAULT ((0)),   -- added by docs/76_attendance_single_day_rule.sql
    ExitHrApprovedMinutes        INT NULL,   -- added by docs/76_attendance_single_day_rule.sql
    ExitLeaveOverrideMinutes     INT NULL,   -- added by docs/76_attendance_single_day_rule.sql
    EarlyDeductMinutes           INT NOT NULL CONSTRAINT DF_AttRec_EarlyDeduct DEFAULT ((0)),   -- added by docs/77_attendance_tolerance_anomalies.sql
    ExitUnpaidDays               DECIMAL(6,2) NULL,   -- added by docs/86_qa2_payroll.sql
    RelatedShiftId               INT NULL,   -- added by docs/117_shift_hours_by_date.sql
    CONSTRAINT PK__ATTENDAN__8B69261C7697D6D2 PRIMARY KEY CLUSTERED (AttendanceId),
    CONSTRAINT UQ_Attendance UNIQUE NONCLUSTERED (EmployeeId, WorkDate),   -- named in docs/100_qa3_attendance.sql
    CONSTRAINT FK__ATTENDANC__Branc__4DB4832C FOREIGN KEY (BranchId) REFERENCES hr.BRANCH (BranchId),
    CONSTRAINT FK__ATTENDANC__Devic__4CC05EF3 FOREIGN KEY (DeviceId) REFERENCES attendance.DEVICE (DeviceId),
    CONSTRAINT FK__ATTENDANC__Emplo__3B95D2F1 FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK__ATTENDANC__Shift__3C89F72A FOREIGN KEY (ShiftAssignmentId) REFERENCES attendance.SHIFT_ASSIGNMENT (ShiftAssignmentId),
    CONSTRAINT FK_Attendance_ExitPermission FOREIGN KEY (ExitPermissionId) REFERENCES workflow.EXIT_PERMISSION (ExitPermissionId),
    CONSTRAINT FK_Attendance_OvertimeRequest FOREIGN KEY (OvertimeRequestId) REFERENCES workflow.OVERTIME_REQUEST (OvertimeRequestId)
);
CREATE NONCLUSTERED INDEX IX_Attendance_EmpDate ON attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate);
CREATE NONCLUSTERED INDEX IX_Attendance_Date ON attendance.ATTENDANCE_RECORD (WorkDate) INCLUDE (Status, HasAnomaly);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.DAY_REPORT
-- provenance: created by docs/110_day_reports.sql : exact
CREATE TABLE attendance.DAY_REPORT (
    ReportId                     INT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    WorkDate                     DATE NOT NULL,
    ClaimedIn                    DATETIME2(7) NULL,
    ClaimedOut                   DATETIME2(7) NULL,
    Message                      NVARCHAR(400) NOT NULL,
    ReportedByUserId             INT NOT NULL,
    ReportedAtUtc                DATETIME2(7) NOT NULL CONSTRAINT DF_DAY_REPORT_At DEFAULT (sysutcdatetime()),
    Status                       VARCHAR(12) NOT NULL CONSTRAINT DF_DAY_REPORT_Status DEFAULT ('Open'),
    DecidedByUserId              INT NULL,
    DecidedAtUtc                 DATETIME2(7) NULL,
    DecisionNote                 NVARCHAR(400) NULL,
    CorrectionId                 INT NULL,
    CONSTRAINT PK_DAY_REPORT PRIMARY KEY CLUSTERED (ReportId),
    CONSTRAINT FK_DAY_REPORT_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT CK_DAY_REPORT_Status CHECK ([Status]='Withdrawn' OR [Status]='Rejected' OR [Status]='Accepted' OR [Status]='Open')
);
CREATE UNIQUE NONCLUSTERED INDEX UX_DAY_REPORT_OpenDay ON attendance.DAY_REPORT (EmployeeId, WorkDate) WHERE ([Status]='Open');
CREATE NONCLUSTERED INDEX IX_DAY_REPORT_Status ON attendance.DAY_REPORT (Status, WorkDate);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.DEVICE
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/attendance_full_v3.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE attendance.DEVICE (
    DeviceId                     INT IDENTITY(1,1) NOT NULL,
    SerialNumber                 VARCHAR(60) NOT NULL,
    BranchId                     INT NOT NULL,
    DepartmentId                 INT NULL,
    IsActive                     BIT NOT NULL CONSTRAINT DF__DEVICE__IsActive__1293BD5E DEFAULT ((1)),
    LastSyncUtc                  DATETIME2(7) NULL,
    ApiKeyHash                   VARCHAR(64) NULL,
    ApiKeyIssued                 DATETIME2(7) NULL,
    Name                         NVARCHAR(100) NULL,
    LastPushUtc                  DATETIME2(7) NULL,
    PullIp                       VARCHAR(255) NULL,
    PullPort                     INT NOT NULL CONSTRAINT DF_DEVICE_PullPort DEFAULT ((4370)),
    PullCommKey                  INT NOT NULL CONSTRAINT DF_DEVICE_PullCommKey DEFAULT ((0)),
    PullEnabled                  BIT NOT NULL CONSTRAINT DF_DEVICE_PullEnabled DEFAULT ((0)),
    LastPullUtc                  DATETIME2(7) NULL,
    LastPullError                NVARCHAR(300) NULL,
    CONSTRAINT PK__DEVICE__49E12311FF2E1D43 PRIMARY KEY CLUSTERED (DeviceId),
    CONSTRAINT UQ__DEVICE__048A0008116F480E UNIQUE NONCLUSTERED (SerialNumber),
    CONSTRAINT FK__DEVICE__BranchId__10AB74EC FOREIGN KEY (BranchId) REFERENCES hr.BRANCH (BranchId),
    CONSTRAINT FK__DEVICE__Departme__119F9925 FOREIGN KEY (DepartmentId) REFERENCES hr.DEPARTMENT (DepartmentId)
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.DEVICE_PUNCH_KEYS
-- provenance: created by docs/131_punch_placement.sql : exact
CREATE TABLE attendance.DEVICE_PUNCH_KEYS (
    DeviceId                     INT NOT NULL,
    KeyUse                       VARCHAR(6) NOT NULL CONSTRAINT DF_DevicePunchKeys_Use DEFAULT ('Auto'),
    CleanDays                    INT NULL,
    OutOnLastPct                 DECIMAL(5,2) NULL,
    OutOnFirstPct                DECIMAL(5,2) NULL,
    Trusted                      BIT NULL,
    MeasuredUtc                  DATETIME2(7) NULL,
    SetByUserId                  INT NULL,
    SetUtc                       DATETIME2(7) NULL,
    CONSTRAINT PK_DevicePunchKeys PRIMARY KEY CLUSTERED (DeviceId),
    CONSTRAINT FK_DevicePunchKeys_Device FOREIGN KEY (DeviceId) REFERENCES attendance.DEVICE (DeviceId) ON DELETE CASCADE,
    CONSTRAINT CK_DevicePunchKeys_Use CHECK ([KeyUse]='Ignore' OR [KeyUse]='Trust' OR [KeyUse]='Auto')
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.EMPLOYEE_DEVICE
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/attendance_full_v3.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE attendance.EMPLOYEE_DEVICE (
    EmployeeDeviceId             INT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    DeviceId                     INT NOT NULL,
    EnrollPin                    VARCHAR(30) NOT NULL,
    CONSTRAINT PK__EMPLOYEE__DB6A402101B0CEC0 PRIMARY KEY CLUSTERED (EmployeeDeviceId),
    CONSTRAINT UQ_EmployeeDevice UNIQUE NONCLUSTERED (DeviceId, EnrollPin),
    CONSTRAINT FK__EMPLOYEE___Devic__1758727B FOREIGN KEY (DeviceId) REFERENCES attendance.DEVICE (DeviceId),
    CONSTRAINT FK__EMPLOYEE___Emplo__16644E42 FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId)
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.EMPLOYEE_SHIFT_PATTERN
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/attendance_full_v3.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE attendance.EMPLOYEE_SHIFT_PATTERN (
    PatternId                    INT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    DayOfWeek                    TINYINT NOT NULL,
    ShiftId                      INT NULL,
    IsRestDay                    BIT NOT NULL CONSTRAINT DF__EMPLOYEE___IsRes__22CA2527 DEFAULT ((0)),
    IsActive                     BIT NOT NULL CONSTRAINT DF__EMPLOYEE___IsAct__23BE4960 DEFAULT ((1)),
    CONSTRAINT PK__EMPLOYEE__0A631B52702CAA16 PRIMARY KEY CLUSTERED (PatternId),
    CONSTRAINT UQ_EmpPattern UNIQUE NONCLUSTERED (EmployeeId, DayOfWeek),
    CONSTRAINT FK__EMPLOYEE___Emplo__20E1DCB5 FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK__EMPLOYEE___Shift__21D600EE FOREIGN KEY (ShiftId) REFERENCES attendance.SHIFT (ShiftId),
    CONSTRAINT CK_EmpPattern_Day CHECK ([DayOfWeek]>=(1) AND [DayOfWeek]<=(7))
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.MANUAL_DAY_RELEASE
-- provenance: created by docs/131_punch_placement.sql : exact
CREATE TABLE attendance.MANUAL_DAY_RELEASE (
    ReleaseId                    BIGINT IDENTITY(1,1) NOT NULL,
    AttendanceId                 BIGINT NOT NULL,
    EmployeeId                   INT NOT NULL,
    WorkDate                     DATE NOT NULL,
    FirstInUtc                   DATETIME2(7) NULL,
    LastOutUtc                   DATETIME2(7) NULL,
    WorkedMinutes                INT NULL,
    OvertimeMinutes              INT NULL,
    Status                       VARCHAR(20) NULL,
    HrNote                       NVARCHAR(300) NULL,
    ByUserId                     INT NULL,
    AtUtc                        DATETIME2(7) NOT NULL CONSTRAINT DF_ManualDayRelease_At DEFAULT (sysutcdatetime()),
    Note                         NVARCHAR(400) NULL,
    CONSTRAINT PK_ManualDayRelease PRIMARY KEY CLUSTERED (ReleaseId)
);
CREATE NONCLUSTERED INDEX IX_ManualDayRelease_Day ON attendance.MANUAL_DAY_RELEASE (EmployeeId, WorkDate);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.PUNCH_CHECK
-- provenance: created by docs/131_punch_placement.sql : exact
CREATE TABLE attendance.PUNCH_CHECK (
    AnomalyId                    BIGINT NOT NULL,
    Reasons                      VARCHAR(60) NOT NULL,
    HeldMinutes                  INT NOT NULL,
    SuggestPunchUtc              DATETIME2(7) NULL,
    SuggestWorkDate              DATE NULL,
    SpanMinutes                  INT NULL,
    SpanShiftId                  INT NULL,
    DayBeforeWhy                 VARCHAR(12) NULL,
    DayBeforeInUtc               DATETIME2(7) NULL,
    CONSTRAINT PK_PunchCheck PRIMARY KEY CLUSTERED (AnomalyId),
    CONSTRAINT FK_PunchCheck_Anomaly FOREIGN KEY (AnomalyId) REFERENCES attendance.ATTENDANCE_ANOMALY (AnomalyId) ON DELETE CASCADE
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.PUNCH_PLACEMENT
-- provenance: created by docs/131_punch_placement.sql : exact
CREATE TABLE attendance.PUNCH_PLACEMENT (
    EmployeeId                   INT NOT NULL,
    PunchTimeUtc                 DATETIME2(7) NOT NULL,
    RawLogId                     BIGINT NULL,
    WorkDate                     DATE NOT NULL,
    Role                         VARCHAR(4) NULL,
    Source                       VARCHAR(4) NOT NULL CONSTRAINT DF_PunchPlacement_Source DEFAULT ('HR'),
    Reason                       NVARCHAR(400) NULL,
    CreatedUtc                   DATETIME2(7) NOT NULL CONSTRAINT DF_PunchPlacement_Created DEFAULT (sysutcdatetime()),
    CreatedByUserId              INT NULL,
    CONSTRAINT PK_PunchPlacement PRIMARY KEY CLUSTERED (EmployeeId, PunchTimeUtc),
    CONSTRAINT CK_PunchPlacement_Day CHECK ([WorkDate]=CONVERT([date],[PunchTimeUtc]) OR [WorkDate]=dateadd(day,(-1),CONVERT([date],[PunchTimeUtc]))),
    CONSTRAINT CK_PunchPlacement_Role CHECK ([Role]='SKIP' OR [Role]='OUT' OR [Role]='IN'),
    CONSTRAINT CK_PunchPlacement_Source CHECK ([Source]='Auto' OR [Source]='HR')
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.PUNCH_PLACEMENT_LOG
-- provenance: created by docs/131_punch_placement.sql : exact
CREATE TABLE attendance.PUNCH_PLACEMENT_LOG (
    LogId                        BIGINT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    PunchTimeUtc                 DATETIME2(7) NOT NULL,
    RawLogId                     BIGINT NULL,
    Action                       VARCHAR(8) NOT NULL,
    OldWorkDate                  DATE NULL,
    NewWorkDate                  DATE NULL,
    OldRole                      VARCHAR(4) NULL,
    NewRole                      VARCHAR(4) NULL,
    Source                       VARCHAR(4) NOT NULL CONSTRAINT DF_PunchPlacementLog_Source DEFAULT ('HR'),
    Reason                       NVARCHAR(400) NULL,
    RunId                        UNIQUEIDENTIFIER NULL,
    ByUserId                     INT NULL,
    AtUtc                        DATETIME2(7) NOT NULL CONSTRAINT DF_PunchPlacementLog_At DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_PunchPlacementLog PRIMARY KEY CLUSTERED (LogId),
    CONSTRAINT CK_PunchPlacementLog_Action CHECK ([Action]='Replaced' OR [Action]='Removed' OR [Action]='Placed')
);
CREATE NONCLUSTERED INDEX IX_PunchPlacementLog_Run ON attendance.PUNCH_PLACEMENT_LOG (RunId) WHERE ([RunId] IS NOT NULL);
CREATE NONCLUSTERED INDEX IX_PunchPlacementLog_Employee ON attendance.PUNCH_PLACEMENT_LOG (EmployeeId, PunchTimeUtc);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.RAW_DEVICE_LOG
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/attendance_full_v3.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE attendance.RAW_DEVICE_LOG (
    RawLogId                     BIGINT IDENTITY(1,1) NOT NULL,
    DeviceId                     INT NOT NULL,
    ImportBatchId                INT NULL,
    EnrollPin                    VARCHAR(30) NOT NULL,
    EmployeeId                   INT NULL,
    PunchTimeUtc                 DATETIME2(7) NOT NULL,
    PunchType                    SMALLINT NOT NULL,
    Source                       VARCHAR(10) NOT NULL,
    DedupHash                    VARCHAR(64) NOT NULL,
    IsProcessed                  BIT NOT NULL CONSTRAINT DF__RAW_DEVIC__IsPro__36D11DD4 DEFAULT ((0)),
    CreatedUtc                   DATETIME2(7) NOT NULL CONSTRAINT DF__RAW_DEVIC__Creat__37C5420D DEFAULT (sysutcdatetime()),
    DismissedUtc                 DATETIME2(7) NULL,   -- added by docs/100_qa3_attendance.sql
    DismissedByUserId            INT NULL,   -- added by docs/100_qa3_attendance.sql
    DismissNote                  NVARCHAR(300) NULL,   -- added by docs/100_qa3_attendance.sql
    CONSTRAINT PK__RAW_DEVI__5B818CEF8DD011A3 PRIMARY KEY CLUSTERED (RawLogId),
    CONSTRAINT UQ__RAW_DEVI__8E24DA0CCD57BAB6 UNIQUE NONCLUSTERED (DedupHash),
    CONSTRAINT FK__RAW_DEVIC__Devic__33F4B129 FOREIGN KEY (DeviceId) REFERENCES attendance.DEVICE (DeviceId),
    CONSTRAINT FK__RAW_DEVIC__Emplo__35DCF99B FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK__RAW_DEVIC__Impor__34E8D562 FOREIGN KEY (ImportBatchId) REFERENCES attendance.ATTENDANCE_IMPORT_BATCH (ImportBatchId)
);
CREATE NONCLUSTERED INDEX IX_RawLog_Unprocessed ON attendance.RAW_DEVICE_LOG (IsProcessed, PunchTimeUtc) INCLUDE (EmployeeId);
CREATE NONCLUSTERED INDEX IX_RawLog_EmpTime ON attendance.RAW_DEVICE_LOG (EmployeeId, PunchTimeUtc);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ROSTER_AUTO_RUN
-- provenance: created by docs/96_auto_roster.sql : exact
CREATE TABLE attendance.ROSTER_AUTO_RUN (
    RunId                        INT IDENTITY(1,1) NOT NULL,
    BranchId                     INT NOT NULL,
    MonthDate                    DATE NOT NULL,
    Mode                         VARCHAR(20) NOT NULL,
    ParamsJson                   NVARCHAR(MAX) NULL,
    RowsInserted                 INT NULL,
    RowsUpdated                  INT NULL,
    RowsDeleted                  INT NULL,
    IssueCount                   INT NULL,
    CreatedBy                    INT NULL,
    CreatedAt                    DATETIME2(3) NOT NULL CONSTRAINT DF_RosterAutoRun_CreatedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_ROSTER_AUTO_RUN PRIMARY KEY CLUSTERED (RunId)
);
CREATE NONCLUSTERED INDEX IX_RosterAutoRun_Branch ON attendance.ROSTER_AUTO_RUN (BranchId, RunId);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ROSTER_CELL
-- provenance: created by docs/96_auto_roster.sql : exact
CREATE TABLE attendance.ROSTER_CELL (
    EmployeeId                   INT NOT NULL,
    WorkDate                     DATE NOT NULL,
    AutoState                    VARCHAR(10) NULL,
    AutoShiftId                  INT NULL,
    AutoRunId                    INT NULL,
    ReasonCode                   VARCHAR(40) NULL,
    ReasonArgs                   NVARCHAR(400) NULL,
    IsPinned                     BIT NOT NULL CONSTRAINT DF_RosterCell_IsPinned DEFAULT ((0)),
    PinnedBy                     INT NULL,
    PinnedAt                     DATETIME2(3) NULL,
    UpdatedAt                    DATETIME2(3) NOT NULL CONSTRAINT DF_RosterCell_UpdatedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_ROSTER_CELL PRIMARY KEY CLUSTERED (EmployeeId, WorkDate),
    CONSTRAINT FK_RosterCell_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT CK_RosterCell_AutoState CHECK ([AutoState]='none' OR [AutoState]='rest' OR [AutoState]='work')
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ROSTER_MONTH
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE attendance.ROSTER_MONTH (
    RosterMonthId                INT IDENTITY(1,1) NOT NULL,
    BranchId                     INT NOT NULL,
    MonthDate                    DATE NOT NULL,
    Status                       VARCHAR(20) NOT NULL CONSTRAINT DF_ROSTER_MONTH_Status DEFAULT ('Draft'),
    RequestInstanceId            INT NULL,
    ApprovedAt                   DATETIME2(7) NULL,
    LastChangedUtc               DATETIME2(3) NULL,   -- added by docs/72_roster_submit_guard_and_clear.sql
    RederivedAt                  DATETIME2(7) NULL,   -- added by docs/102_qa3_roster.sql
    RederivedStatus              VARCHAR(30) NULL,   -- added by docs/102_qa3_roster.sql
    CONSTRAINT PK_ROSTER_MONTH PRIMARY KEY CLUSTERED (RosterMonthId),
    CONSTRAINT UQ_ROSTER_MONTH_BranchMonth UNIQUE NONCLUSTERED (BranchId, MonthDate)
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ROSTER_REBUILD
-- provenance: created by docs/125_roster_rebuild_from_attendance.sql : exact
CREATE TABLE attendance.ROSTER_REBUILD (
    RebuildId                    INT IDENTITY(1,1) NOT NULL,
    MonthDate                    DATE NOT NULL,
    BranchId                     INT NULL,
    FromDate                     DATE NOT NULL,
    ToDate                       DATE NOT NULL,
    RequestedByUserId            INT NULL,
    CreatedAtUtc                 DATETIME2(3) NOT NULL CONSTRAINT DF_ROSTER_REBUILD_Created DEFAULT (sysutcdatetime()),
    PlanHash                     VARCHAR(64) NULL,
    DaysChanged                  INT NOT NULL CONSTRAINT DF_ROSTER_REBUILD_Changed DEFAULT ((0)),
    DaysChosen                   INT NOT NULL CONSTRAINT DF_ROSTER_REBUILD_Chosen DEFAULT ((0)),
    BranchesApproved             INT NOT NULL CONSTRAINT DF_ROSTER_REBUILD_Approved DEFAULT ((0)),
    ExcuseLateEarly              BIT NOT NULL,
    FinishedAtUtc                DATETIME2(3) NULL,
    DaysRederived                INT NULL,
    AnomaliesExcused             INT NULL,
    LateEarlyLeft                INT NULL,
    MissingPunchesLeft           INT NULL,
    FinishError                  NVARCHAR(400) NULL,
    DaysToCheck                  INT NULL,
    CONSTRAINT PK_ROSTER_REBUILD PRIMARY KEY CLUSTERED (RebuildId)
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ROSTER_REBUILD_BRANCH
-- provenance: created by docs/125_roster_rebuild_from_attendance.sql : exact
CREATE TABLE attendance.ROSTER_REBUILD_BRANCH (
    RebuildId                    INT NOT NULL,
    BranchId                     INT NOT NULL,
    StatusBefore                 VARCHAR(20) NULL,
    RequestBefore                INT NULL,
    ApprovedAtBefore             DATETIME2(7) NULL,
    Approved                     BIT NOT NULL,
    ApprovedAtUtc                DATETIME2(7) NULL,
    DaysChanged                  INT NOT NULL,
    CONSTRAINT PK_ROSTER_REBUILD_BRANCH PRIMARY KEY CLUSTERED (RebuildId, BranchId)
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ROSTER_REBUILD_CHECK
-- provenance: created by docs/125_roster_rebuild_from_attendance.sql : exact
CREATE TABLE attendance.ROSTER_REBUILD_CHECK (
    RebuildId                    INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    WorkDate                     DATE NOT NULL,
    BranchId                     INT NOT NULL,
    PlanPunches                  INT NOT NULL,
    SavedPunches                 INT NOT NULL,
    CONSTRAINT PK_ROSTER_REBUILD_CHECK PRIMARY KEY CLUSTERED (RebuildId, EmployeeId, WorkDate)
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ROSTER_REBUILD_DAY
-- provenance: created by docs/125_roster_rebuild_from_attendance.sql : exact
CREATE TABLE attendance.ROSTER_REBUILD_DAY (
    RebuildDayId                 BIGINT IDENTITY(1,1) NOT NULL,
    RebuildId                    INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    WorkDate                     DATE NOT NULL,
    BranchId                     INT NOT NULL,
    BeforeExists                 BIT NOT NULL,
    BeforeShiftId                INT NULL,
    BeforeIsRestDay              BIT NULL,
    AfterShiftId                 INT NULL,
    AfterIsRestDay               BIT NOT NULL,
    Changed                      BIT NOT NULL,
    Reason                       VARCHAR(20) NOT NULL,
    ChosenByUser                 BIT NOT NULL,
    PunchCount                   INT NOT NULL,
    FirstPunch                   DATETIME2(7) NULL,
    ChangedByUserId              INT NULL,
    ChangedAtUtc                 DATETIME2(3) NOT NULL CONSTRAINT DF_ROSTER_REBUILD_DAY_At DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_ROSTER_REBUILD_DAY PRIMARY KEY CLUSTERED (RebuildDayId)
);
CREATE NONCLUSTERED INDEX IX_ROSTER_REBUILD_DAY_Day ON attendance.ROSTER_REBUILD_DAY (EmployeeId, WorkDate, RebuildDayId);
CREATE NONCLUSTERED INDEX IX_ROSTER_REBUILD_DAY_Run ON attendance.ROSTER_REBUILD_DAY (RebuildId);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ROSTER_RHYTHM
-- provenance: created by docs/96_auto_roster.sql : exact
CREATE TABLE attendance.ROSTER_RHYTHM (
    EmployeeId                   INT NOT NULL,
    AnchorWeekStart              DATE NULL,
    AnchorWorkDays               TINYINT NULL,
    OnRotation                   BIT NOT NULL CONSTRAINT DF_RosterRhythm_OnRotation DEFAULT ((1)),
    UpdatedAt                    DATETIME2(3) NOT NULL CONSTRAINT DF_RosterRhythm_UpdatedAt DEFAULT (sysutcdatetime()),
    UpdatedBy                    INT NULL,
    CONSTRAINT PK_ROSTER_RHYTHM PRIMARY KEY CLUSTERED (EmployeeId),
    CONSTRAINT FK_RosterRhythm_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT CK_RosterRhythm_Anchor CHECK ([AnchorWeekStart] IS NULL AND [AnchorWorkDays] IS NULL OR [AnchorWeekStart] IS NOT NULL AND [AnchorWorkDays] IS NOT NULL),
    CONSTRAINT CK_RosterRhythm_Monday CHECK (datediff(day,'19000101',[AnchorWeekStart])%(7)=(0)),
    CONSTRAINT CK_RosterRhythm_WorkDays CHECK ([AnchorWorkDays]=(6) OR [AnchorWorkDays]=(5))
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ROSTER_ROTATION
-- provenance: created by docs/116_roster_rotation.sql : exact
CREATE TABLE attendance.ROSTER_ROTATION (
    BranchId                     INT NOT NULL,
    StartDate                    DATE NOT NULL,
    MorningShiftId               INT NOT NULL,
    EveningShiftId               INT NOT NULL,
    UpdatedAt                    DATETIME2(3) NOT NULL CONSTRAINT DF_ROSTER_ROTATION_UpdatedAt DEFAULT (sysutcdatetime()),
    UpdatedBy                    INT NULL,
    CONSTRAINT PK_ROSTER_ROTATION PRIMARY KEY CLUSTERED (BranchId),
    CONSTRAINT FK_ROSTER_ROTATION_Branch FOREIGN KEY (BranchId) REFERENCES hr.BRANCH (BranchId),
    CONSTRAINT FK_ROSTER_ROTATION_Evening FOREIGN KEY (EveningShiftId) REFERENCES attendance.SHIFT (ShiftId),
    CONSTRAINT FK_ROSTER_ROTATION_Morning FOREIGN KEY (MorningShiftId) REFERENCES attendance.SHIFT (ShiftId),
    CONSTRAINT CK_ROSTER_ROTATION_Monday CHECK (datediff(day,'19000101',[StartDate])%(7)=(0)),
    CONSTRAINT CK_ROSTER_ROTATION_TwoShifts CHECK ([MorningShiftId]<>[EveningShiftId])
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ROSTER_ROTATION_MEMBER
-- provenance: created by docs/116_roster_rotation.sql : exact
CREATE TABLE attendance.ROSTER_ROTATION_MEMBER (
    EmployeeId                   INT NOT NULL,
    RotationGroup                TINYINT NOT NULL,
    SingleRestDay                TINYINT NOT NULL,
    PairRestDay                  TINYINT NOT NULL,
    LeadSlot                     VARCHAR(2) NULL,
    SortOrder                    INT NOT NULL CONSTRAINT DF_ROSTER_ROTATION_MEMBER_Sort DEFAULT ((0)),
    UpdatedAt                    DATETIME2(3) NOT NULL CONSTRAINT DF_ROSTER_ROTATION_MEMBER_UpdatedAt DEFAULT (sysutcdatetime()),
    UpdatedBy                    INT NULL,
    CONSTRAINT PK_ROSTER_ROTATION_MEMBER PRIMARY KEY CLUSTERED (EmployeeId),
    CONSTRAINT FK_ROSTER_ROTATION_MEMBER_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT CK_ROSTER_ROTATION_MEMBER_Group CHECK ([RotationGroup]=(1) OR [RotationGroup]=(0)),
    CONSTRAINT CK_ROSTER_ROTATION_MEMBER_Lead CHECK ([LeadSlot]='L2' OR [LeadSlot]='L1'),
    CONSTRAINT CK_ROSTER_ROTATION_MEMBER_Pair CHECK ([PairRestDay]>=(0) AND [PairRestDay]<=(6)),
    CONSTRAINT CK_ROSTER_ROTATION_MEMBER_Single CHECK ([SingleRestDay]>=(0) AND [SingleRestDay]<=(6))
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.ROSTER_SHIFT_LEADER
-- provenance: created by docs/123_roster_leaders.sql : exact
CREATE TABLE attendance.ROSTER_SHIFT_LEADER (
    BranchId                     INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    CreatedAtUtc                 DATETIME2(0) NOT NULL CONSTRAINT DF_ROSTER_SHIFT_LEADER_Created DEFAULT (sysutcdatetime()),
    CreatedByUserId              INT NULL,
    CONSTRAINT PK_ROSTER_SHIFT_LEADER PRIMARY KEY CLUSTERED (BranchId, EmployeeId),
    CONSTRAINT FK_ROSTER_SHIFT_LEADER_Branch FOREIGN KEY (BranchId) REFERENCES hr.BRANCH (BranchId),
    CONSTRAINT FK_ROSTER_SHIFT_LEADER_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId)
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.SHIFT
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/attendance_full_v3.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE attendance.SHIFT (
    ShiftId                      INT IDENTITY(1,1) NOT NULL,
    Name                         NVARCHAR(50) NOT NULL,
    StartTime                    TIME(7) NOT NULL,
    EndTime                      TIME(7) NOT NULL,
    GraceMinutes                 INT NULL,
    CrossesMidnight              BIT NOT NULL CONSTRAINT DF__SHIFT__CrossesMi__1B29035F DEFAULT ((0)),
    BreakMinutes                 INT NOT NULL CONSTRAINT DF__SHIFT__BreakMinu__1C1D2798 DEFAULT ((0)),
    IsActive                     BIT NOT NULL CONSTRAINT DF__SHIFT__IsActive__1D114BD1 DEFAULT ((1)),
    CONSTRAINT PK__SHIFT__C0A8388128A2B4D0 PRIMARY KEY CLUSTERED (ShiftId)
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.SHIFT_ASSIGNMENT
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/attendance_full_v3.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE attendance.SHIFT_ASSIGNMENT (
    ShiftAssignmentId            INT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    ShiftId                      INT NULL,
    WorkDate                     DATE NOT NULL,
    IsRestDay                    BIT NOT NULL CONSTRAINT DF__SHIFT_ASS__IsRes__2A6B46EF DEFAULT ((0)),
    ModifiedUtc                  DATETIME2(3) NOT NULL CONSTRAINT DF_SHIFT_ASSIGNMENT_ModifiedUtc DEFAULT (sysutcdatetime()),   -- added by docs/72_roster_submit_guard_and_clear.sql
    CONSTRAINT PK__SHIFT_AS__81656695092A3B41 PRIMARY KEY CLUSTERED (ShiftAssignmentId),
    CONSTRAINT UQ_ShiftAssignment UNIQUE NONCLUSTERED (EmployeeId, WorkDate),
    CONSTRAINT FK__SHIFT_ASS__Emplo__2882FE7D FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK__SHIFT_ASS__Shift__297722B6 FOREIGN KEY (ShiftId) REFERENCES attendance.SHIFT (ShiftId)
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.SHIFT_CHANGE
-- provenance: created by docs/122_shift_change_log.sql : exact
CREATE TABLE attendance.SHIFT_CHANGE (
    ShiftChangeId                INT IDENTITY(1,1) NOT NULL,
    ShiftId                      INT NOT NULL,
    ChangedAtUtc                 DATETIME2(0) NOT NULL CONSTRAINT DF_SHIFT_CHANGE_At DEFAULT (sysutcdatetime()),
    ChangedByUserId              INT NULL,
    Action                       VARCHAR(20) NOT NULL,
    EffectiveFrom                DATE NULL,
    EffectiveTo                  DATE NULL,
    OldStartTime                 TIME(7) NULL,
    NewStartTime                 TIME(7) NULL,
    OldEndTime                   TIME(7) NULL,
    NewEndTime                   TIME(7) NULL,
    OldCrossesMidnight           BIT NULL,
    NewCrossesMidnight           BIT NULL,
    OldBreakMinutes              INT NULL,
    NewBreakMinutes              INT NULL,
    OldGraceMinutes              INT NULL,
    NewGraceMinutes              INT NULL,
    OldName                      NVARCHAR(100) NULL,
    NewName                      NVARCHAR(100) NULL,
    DaysCount                    INT NULL,
    Note                         NVARCHAR(400) NULL,
    CONSTRAINT PK_SHIFT_CHANGE PRIMARY KEY CLUSTERED (ShiftChangeId),
    CONSTRAINT CK_SHIFT_CHANGE_Action CHECK ([Action]='DaysNotRederived' OR [Action]='Activated' OR [Action]='Deactivated' OR [Action]='Renamed' OR [Action]='HoursRemoved' OR [Action]='HoursChanged' OR [Action]='Created')
);
CREATE NONCLUSTERED INDEX IX_SHIFT_CHANGE_Shift ON attendance.SHIFT_CHANGE (ShiftId, ShiftChangeId DESC);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.SHIFT_HOURS
-- provenance: created by docs/117_shift_hours_by_date.sql : exact
CREATE TABLE attendance.SHIFT_HOURS (
    ShiftHoursId                 INT IDENTITY(1,1) NOT NULL,
    ShiftId                      INT NOT NULL,
    EffectiveFrom                DATE NOT NULL,
    StartTime                    TIME(7) NOT NULL,
    EndTime                      TIME(7) NOT NULL,
    CrossesMidnight              BIT NOT NULL CONSTRAINT DF_SHIFT_HOURS_Cross DEFAULT ((0)),
    BreakMinutes                 INT NOT NULL CONSTRAINT DF_SHIFT_HOURS_Break DEFAULT ((0)),
    GraceMinutes                 INT NULL,
    Note                         NVARCHAR(200) NULL,
    CreatedByUserId              INT NULL,
    CreatedAtUtc                 DATETIME2(0) NOT NULL CONSTRAINT DF_SHIFT_HOURS_Created DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_SHIFT_HOURS PRIMARY KEY CLUSTERED (ShiftHoursId),
    CONSTRAINT UQ_SHIFT_HOURS UNIQUE NONCLUSTERED (ShiftId, EffectiveFrom),
    CONSTRAINT FK_SHIFT_HOURS_Shift FOREIGN KEY (ShiftId) REFERENCES attendance.SHIFT (ShiftId)
);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.STAFFING_REQUIREMENT
-- provenance: created by docs/96_auto_roster.sql : exact
CREATE TABLE attendance.STAFFING_REQUIREMENT (
    StaffingRequirementId        INT IDENTITY(1,1) NOT NULL,
    BranchId                     INT NOT NULL,
    DayOfWeek                    TINYINT NULL,
    ShiftId                      INT NULL,
    MinOnDuty                    INT NOT NULL,
    TargetOnDuty                 INT NULL,
    IsActive                     BIT NOT NULL CONSTRAINT DF_StaffingReq_IsActive DEFAULT ((1)),
    CONSTRAINT PK_STAFFING_REQUIREMENT PRIMARY KEY CLUSTERED (StaffingRequirementId),
    CONSTRAINT FK_StaffingReq_Branch FOREIGN KEY (BranchId) REFERENCES hr.BRANCH (BranchId),
    CONSTRAINT FK_StaffingReq_Shift FOREIGN KEY (ShiftId) REFERENCES attendance.SHIFT (ShiftId),
    CONSTRAINT CK_StaffingReq_Day CHECK ([DayOfWeek]>=(1) AND [DayOfWeek]<=(7)),
    CONSTRAINT CK_StaffingReq_Min CHECK ([MinOnDuty]>=(0)),
    CONSTRAINT CK_StaffingReq_Target CHECK ([TargetOnDuty] IS NULL OR [TargetOnDuty]>=[MinOnDuty])
);
CREATE NONCLUSTERED INDEX IX_StaffingReq_Branch ON attendance.STAFFING_REQUIREMENT (BranchId) INCLUDE (DayOfWeek, ShiftId, MinOnDuty, TargetOnDuty, IsActive);

-- ------------------------------------------------------------------------------------------------------------
-- attendance.UNROSTERED_DAY_DECISION
-- provenance: created by docs/108_unrostered_days.sql : exact
CREATE TABLE attendance.UNROSTERED_DAY_DECISION (
    DecisionId                   INT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    WorkDate                     DATE NOT NULL,
    Decision                     VARCHAR(10) NOT NULL,
    ShiftId                      INT NULL,
    ShiftAssignmentId            INT NULL,
    Note                         NVARCHAR(400) NULL,
    PunchCount                   INT NOT NULL,
    FirstPunch                   DATETIME2(7) NOT NULL,
    LastPunch                    DATETIME2(7) NOT NULL,
    DecidedByUserId              INT NULL,
    DecidedAtUtc                 DATETIME2(3) NOT NULL CONSTRAINT DF_UNROSTERED_DAY_DECISION_DecidedAt DEFAULT (sysutcdatetime()),
    ReopenedByUserId             INT NULL,
    ReopenedAtUtc                DATETIME2(3) NULL,
    IsCurrent                    BIT NOT NULL CONSTRAINT DF_UNROSTERED_DAY_DECISION_IsCurrent DEFAULT ((1)),
    CONSTRAINT PK_UNROSTERED_DAY_DECISION PRIMARY KEY CLUSTERED (DecisionId),
    CONSTRAINT FK_UNROSTERED_DAY_DECISION_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT CK_UNROSTERED_DAY_DECISION_Decision CHECK ([Decision]='Dismissed' OR [Decision]='RestDay' OR [Decision]='Shift')
);
CREATE NONCLUSTERED INDEX IX_UNROSTERED_DAY_DECISION_Day ON attendance.UNROSTERED_DAY_DECISION (EmployeeId, WorkDate, IsCurrent);

-- ------------------------------------------------------------------------------------------------------------
-- TRIGGERS of schema attendance (10): name, table, events. No bodies.
--   TRIGGER attendance.tr_ManualDayRelease_KeepForever ON attendance.MANUAL_DAY_RELEASE INSTEAD OF UPDATE, DELETE
--   TRIGGER attendance.tr_PunchPlacementLog_KeepForever ON attendance.PUNCH_PLACEMENT_LOG INSTEAD OF UPDATE, DELETE
--   TRIGGER attendance.tr_ROSTER_REBUILD_BRANCH_KeepForever ON attendance.ROSTER_REBUILD_BRANCH INSTEAD OF UPDATE, DELETE
--   TRIGGER attendance.tr_ROSTER_REBUILD_DAY_KeepForever ON attendance.ROSTER_REBUILD_DAY INSTEAD OF UPDATE, DELETE
--   TRIGGER attendance.tr_ROSTER_REBUILD_KeepForever ON attendance.ROSTER_REBUILD INSTEAD OF DELETE
--   TRIGGER attendance.tr_SHIFT_CHANGE_KeepForever ON attendance.SHIFT_CHANGE INSTEAD OF DELETE
--   TRIGGER attendance.tr_SHIFT_ChangeLog ON attendance.SHIFT AFTER UPDATE
--   TRIGGER attendance.tr_SHIFT_HOURS_ChangeLog ON attendance.SHIFT_HOURS AFTER INSERT, UPDATE, DELETE
--   TRIGGER attendance.trg_ShiftAssignment_Modified ON attendance.SHIFT_ASSIGNMENT AFTER INSERT, UPDATE, DELETE
--   TRIGGER attendance.trg_ShiftAssignment_NoExempt ON attendance.SHIFT_ASSIGNMENT AFTER INSERT, UPDATE
-- VIEWS of schema attendance (1): name. No bodies.
--   VIEW attendance.DEVICE_PUNCH_QUARANTINE
-- ROUTINES of schema attendance (160): name, kind, parameters with types. No bodies.
--   FUNCTION (table) attendance.fn_AttendanceDayRule (@ShiftStartUtc DATETIME2(7), @ShiftEndUtc DATETIME2(7), @BreakMinutes INT, @ToleranceMinutes INT, @StandardMinutes INT, @FirstInUtc DATETIME2(7), @LastOutUtc DATETIME2(7), @GapMinutes INT, @ExitApprovedMinutes INT, @Disposition VARCHAR(20), @OvertimeApprovedMinutes INT, @LateDecision VARCHAR(10), @EarlyDecision VARCHAR(10), @FullDayThreshold DECIMAL(5,2), @IsRestDay BIT, @IsOnLeave BIT, @IsHoliday BIT, @PermLateMinutes INT, @PermEarlyMinutes INT, @DstExtraMinutes INT) RETURNS TABLE
--   FUNCTION (scalar) attendance.fn_AttributedWorkDate (@EmployeeId INT, @PunchTimeUtc DATETIME2(7)) RETURNS DATE
--   FUNCTION (table) attendance.fn_DayPunchRoles (@EmployeeId INT, @WorkDate DATE) RETURNS TABLE
--   FUNCTION (scalar) attendance.fn_DayReportScope (@CallerUserId INT, @EmployeeId INT, @WorkDate DATE, @OwnDayCounts BIT) RETURNS BIT
--   FUNCTION (scalar) attendance.fn_DeviceOutKeyTrusted (@DeviceId INT) RETURNS BIT
--   FUNCTION (scalar) attendance.fn_MayDecideUnrostered (@CallerUserId INT, @WorkDate DATE) RETURNS BIT
--   FUNCTION (inline table) attendance.fn_PayrollReadiness (@PeriodYearMonth CHAR(7), @AsOfDate DATE) RETURNS TABLE
--   FUNCTION (inline table) attendance.fn_PayrollReadinessByPerson (@PayrollRunId INT, @AsOfDate DATE) RETURNS TABLE
--   FUNCTION (inline table) attendance.fn_PayrollReadinessForRun (@PayrollRunId INT, @AsOfDate DATE) RETURNS TABLE
--   FUNCTION (scalar) attendance.fn_PunchAutoFrom () RETURNS DATE
--   FUNCTION (scalar) attendance.fn_PunchCallerMay (@CallerUserId INT, @EmployeeId INT, @WorkDate DATE) RETURNS BIT
--   FUNCTION (inline table) attendance.fn_PunchCheckRows (@From DATE, @To DATE) RETURNS TABLE
--   FUNCTION (inline table) attendance.fn_PunchConst () RETURNS TABLE
--   FUNCTION (scalar) attendance.fn_PunchCutoff (@WorkDate DATE) RETURNS TIME(7)
--   FUNCTION (inline table) attendance.fn_PunchDayFigures (@EmployeeId INT, @WorkDate DATE) RETURNS TABLE
--   FUNCTION (scalar) attendance.fn_PunchLimit (@WorkDate DATE) RETURNS INT
--   FUNCTION (table) attendance.fn_RosterRebuild_AttributionGaps (@MonthDate DATE, @BranchId INT) RETURNS TABLE
--   FUNCTION (table) attendance.fn_RosterRebuild_BranchShifts (@BranchId INT, @MonthDate DATE) RETURNS TABLE
--   FUNCTION (scalar) attendance.fn_RosterRebuild_May (@CallerUserId INT) RETURNS BIT
--   FUNCTION (table) attendance.fn_RosterRebuild_Plan (@MonthDate DATE, @BranchId INT, @CallerUserId INT) RETURNS TABLE
--   FUNCTION (inline table) attendance.fn_ShiftByPunch (@WorkDate DATE, @FirstInUtc DATETIME2(7)) RETURNS TABLE
--   FUNCTION (inline table) attendance.fn_ShiftHoursOn (@ShiftId INT, @Date DATE) RETURNS TABLE
--   FUNCTION (inline table) attendance.fn_UnrosteredDays (@FromDate DATE, @ToDate DATE) RETURNS TABLE
--   PROCEDURE attendance.usp_Anomaly_ClearIfPunchChanged (@AttendanceId BIGINT, @FirstInUtc DATETIME2(7), @LastOutUtc DATETIME2(7), @ShiftStartUtc DATETIME2(7), @ShiftEndUtc DATETIME2(7), @CheckShift BIT)
--   PROCEDURE attendance.usp_Anomaly_Decide (@AnomalyId BIGINT, @Decision VARCHAR(10), @CorrectedTimeUtc DATETIME2(7), @Note NVARCHAR(300), @DecidedByUserId INT)
--   PROCEDURE attendance.usp_Anomaly_DecideAll (@PeriodYearMonth CHAR(7), @Decision VARCHAR(10), @BranchId INT, @Note NVARCHAR(300), @DecidedByUserId INT)
--   PROCEDURE attendance.usp_Attendance_ComputeDay (@EmployeeId INT, @WorkDate DATE, @Outcome VARCHAR(10) OUTPUT)
--   PROCEDURE attendance.usp_Attendance_DeleteManual (@AttendanceId BIGINT)
--   PROCEDURE attendance.usp_Attendance_GetAnomalies (@FromDate DATE, @ToDate DATE, @OnlyUndecided BIT, @BranchId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_Attendance_GetByDateRange (@FromDate DATE, @ToDate DATE, @EmployeeId INT, @BranchId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_Attendance_GetById (@AttendanceId BIGINT)
--   PROCEDURE attendance.usp_Attendance_GetExitVariances (@FromDate DATE, @ToDate DATE, @OnlyUndecided BIT, @CallerUserId INT)
--   PROCEDURE attendance.usp_Attendance_GetWorkedWithoutRoster (@FromDate DATE, @ToDate DATE, @BranchId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_Attendance_GiveBackApply (@AttendanceId BIGINT, @Note NVARCHAR(400), @ByUserId INT)
--   PROCEDURE attendance.usp_Attendance_GiveBackDay (@CallerUserId INT, @AttendanceId BIGINT, @Note NVARCHAR(400), @DryRun BIT)
--   PROCEDURE attendance.usp_Attendance_HrAdjustDay (@AttendanceId BIGINT, @WorkedMinutes INT, @DayFraction DECIMAL(5,2), @Status VARCHAR(20), @HrNote NVARCHAR(300), @ModifiedBy INT)
--   PROCEDURE attendance.usp_Attendance_ManualUpsert (@EmployeeId INT, @WorkDate DATE, @FirstInUtc DATETIME2(7), @LastOutUtc DATETIME2(7), @ExitMinutes INT, @ExitApprovedMins INT, @Status VARCHAR(20), @BranchId INT, @HrNote NVARCHAR(300), @Quiet BIT)
--   PROCEDURE attendance.usp_Attendance_MarkAbsentees (@WorkDate DATE)
--   PROCEDURE attendance.usp_Attendance_MarkLeaveDays (@PeriodYearMonth CHAR(7))
--   PROCEDURE attendance.usp_Attendance_MonthlyByBranch (@PeriodYearMonth CHAR(7), @EmployeeId INT)
--   PROCEDURE attendance.usp_Attendance_MonthlySummary (@EmployeeId INT, @PeriodYearMonth CHAR(7))
--   PROCEDURE attendance.usp_Attendance_MonthlySummary_All (@PeriodYearMonth CHAR(7))
--   PROCEDURE attendance.usp_Attendance_PayrollReadiness (@PeriodYearMonth CHAR(7), @AsOfDate DATE)
--   PROCEDURE attendance.usp_Attendance_ProcessPunches (@WorkDate DATE, @Quiet BIT, @DaysOut INT OUTPUT, @LateDaysOut INT OUTPUT)
--   PROCEDURE attendance.usp_Attendance_ProcessRawLogs (@WorkDate DATE, @Quiet BIT, @DaysOut INT OUTPUT, @LateDaysOut INT OUTPUT)
--   PROCEDURE attendance.usp_Attendance_RecomputeLeaveRange (@RequestInstanceId INT)
--   PROCEDURE attendance.usp_Attendance_RecomputeManualDay (@AttendanceId BIGINT)
--   PROCEDURE attendance.usp_Attendance_ReprocessDay (@WorkDate DATE, @EmployeeId INT, @Quiet BIT, @DaysOut INT OUTPUT)
--   PROCEDURE attendance.usp_Attendance_ReprocessDays (@From DATE, @To DATE, @EmployeeId INT, @Quiet BIT, @DaysOut INT OUTPUT, @WorkDate DATE)
--   PROCEDURE attendance.usp_Attendance_SetExitApproval (@AttendanceId BIGINT, @ExitApprovedMinutes INT, @ExitPermissionId INT, @AlsoSetActual BIT, @HrNote NVARCHAR(300), @Disposition VARCHAR(20), @ClearHrApproval BIT)
--   PROCEDURE attendance.usp_Attendance_SetExitDisposition (@AttendanceId BIGINT, @Disposition VARCHAR(20), @ExitLeaveMinutesOverride INT, @HrNote NVARCHAR(300))
--   PROCEDURE attendance.usp_Attendance_SyncAnomalies (@AttendanceId BIGINT, @EmployeeId INT, @WorkDate DATE, @LateMinutes INT, @EarlyExitMinutes INT, @HasAnomaly BIT, @ShiftStartUtc DATETIME2(7), @ShiftEndUtc DATETIME2(7), @FirstInUtc DATETIME2(7), @LastOutUtc DATETIME2(7), @AutoExcuseEarly BIT, @AutoExcuseNote NVARCHAR(300), @HalfDayAbsenceMinutes INT, @PunchCheckMinutes INT, @PunchCheckReasons VARCHAR(60), @PunchCheckOwned BIT)
--   PROCEDURE attendance.usp_Attendance_UnpaidAbsenceDays (@PeriodYearMonth CHAR(7), @EmployeeId INT, @AsOfDate DATE)
--   PROCEDURE attendance.usp_AutoRoster_Commit (@BranchId INT, @MonthDate DATE, @Mode VARCHAR(20), @ChangesJson NVARCHAR(MAX), @RhythmJson NVARCHAR(MAX), @ParamsJson NVARCHAR(MAX), @IssueCount INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_AutoRoster_GetContext (@BranchId INT, @MonthDate DATE, @LookbackWeeks INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_AutoRoster_GetLeaderCandidates (@BranchId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_AutoRoster_GetLeaders (@BranchId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_AutoRoster_GetShiftHours (@FromDate DATE, @ToDate DATE)
--   PROCEDURE attendance.usp_AutoRoster_SaveLeaders (@BranchId INT, @EmployeeIdsJson NVARCHAR(MAX), @CallerUserId INT)
--   PROCEDURE attendance.usp_Correction_Approve (@CorrectionId INT, @ApprovedBy INT)
--   PROCEDURE attendance.usp_Correction_Create (@AttendanceId BIGINT, @RequestedBy INT, @NewFirstInUtc DATETIME2(7), @NewLastOutUtc DATETIME2(7), @NewExitMinutes INT, @NewStatus VARCHAR(20), @Reason NVARCHAR(300))
--   PROCEDURE attendance.usp_Correction_GetByRecord (@AttendanceId BIGINT)
--   PROCEDURE attendance.usp_Correction_GetPending (@CallerUserId INT)
--   PROCEDURE attendance.usp_Correction_Reject (@CorrectionId INT, @ApprovedBy INT)
--   PROCEDURE attendance.usp_DayReport_Create (@EmployeeId INT, @WorkDate DATE, @ClaimedIn DATETIME2(7), @ClaimedOut DATETIME2(7), @Message NVARCHAR(400), @CallerUserId INT)
--   PROCEDURE attendance.usp_DayReport_Decide (@ReportId INT, @Accept BIT, @Note NVARCHAR(400), @CorrectionId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_DayReport_Get (@ReportId INT)
--   PROCEDURE attendance.usp_DayReport_GetList (@Scope VARCHAR(10), @Status VARCHAR(12), @FromDate DATE, @ToDate DATE, @CallerUserId INT)
--   PROCEDURE attendance.usp_DayReport_Withdraw (@ReportId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_Device_Create (@SerialNumber VARCHAR(60), @BranchId INT, @DepartmentId INT, @Name NVARCHAR(100), @PullIp VARCHAR(255), @PullPort INT, @PullCommKey INT, @PullEnabled BIT)
--   PROCEDURE attendance.usp_Device_GetAll ()
--   PROCEDURE attendance.usp_Device_GetAuth (@SerialNumber VARCHAR(60))
--   PROCEDURE attendance.usp_Device_GetBySerial (@SerialNumber VARCHAR(60))
--   PROCEDURE attendance.usp_Device_GetPullTargets ()
--   PROCEDURE attendance.usp_Device_SetApiKey (@DeviceId INT, @ApiKeyHash VARCHAR(64))
--   PROCEDURE attendance.usp_Device_TouchPull (@DeviceId INT, @Error NVARCHAR(300))
--   PROCEDURE attendance.usp_Device_TouchPush (@DeviceId INT)
--   PROCEDURE attendance.usp_Device_TouchSync (@DeviceId INT)
--   PROCEDURE attendance.usp_Device_Update (@DeviceId INT, @SerialNumber VARCHAR(60), @BranchId INT, @DepartmentId INT, @IsActive BIT, @Name NVARCHAR(100), @PullIp VARCHAR(255), @PullPort INT, @PullCommKey INT, @PullEnabled BIT)
--   PROCEDURE attendance.usp_DevicePunchKeys_Get (@DeviceId INT)
--   PROCEDURE attendance.usp_DevicePunchKeys_Measure (@DeviceId INT, @Quiet BIT)
--   PROCEDURE attendance.usp_DevicePunchKeys_Set (@CallerUserId INT, @DeviceId INT, @KeyUse VARCHAR(6))
--   PROCEDURE attendance.usp_DevicePunchQuarantine_Dismiss (@DeviceId INT, @EnrollPin VARCHAR(30), @Note NVARCHAR(300), @ActedByUserId INT)
--   PROCEDURE attendance.usp_DevicePunchQuarantine_GetAll (@BranchId INT)
--   PROCEDURE attendance.usp_DevicePunchQuarantine_MapToEmployee (@DeviceId INT, @EnrollPin VARCHAR(30), @EmployeeId INT, @ActedByUserId INT)
--   PROCEDURE attendance.usp_EmployeeDevice_GetAll ()
--   PROCEDURE attendance.usp_EmployeeDevice_Map (@EmployeeId INT, @DeviceId INT, @EnrollPin VARCHAR(30))
--   PROCEDURE attendance.usp_EmployeeDevice_Unmap (@EmployeeDeviceId INT)
--   PROCEDURE attendance.usp_EmployeePattern_Get (@EmployeeId INT)
--   PROCEDURE attendance.usp_ImportBatch_Create (@FileName NVARCHAR(255), @RawJson NVARCHAR(MAX), @ImportedByUser INT)
--   PROCEDURE attendance.usp_ImportBatch_GetAll ()
--   PROCEDURE attendance.usp_ImportBatch_GetJson (@ImportBatchId INT)
--   PROCEDURE attendance.usp_ImportBatch_SetResult (@ImportBatchId INT, @ParsedRows INT, @Status VARCHAR(20), @Note NVARCHAR(300))
--   PROCEDURE attendance.usp_PayrollReadiness_Get (@PeriodYearMonth CHAR(7), @AsOfDate DATE)
--   PROCEDURE attendance.usp_PunchCheck_Decide (@CallerUserId INT, @AnomalyId BIGINT, @Decision VARCHAR(10), @Note NVARCHAR(300))
--   PROCEDURE attendance.usp_PunchCheck_GetList (@CallerUserId INT, @From DATE, @To DATE, @BranchId INT)
--   PROCEDURE attendance.usp_PunchPlacement_Auto (@EmployeeId INT, @From DATE, @To DATE, @RunId UNIQUEIDENTIFIER)
--   PROCEDURE attendance.usp_PunchPlacement_AutoRange (@From DATE, @To DATE, @EmployeeId INT, @BranchId INT, @DeviceId INT, @DryRun BIT, @CallerUserId INT)
--   PROCEDURE attendance.usp_PunchPlacement_GetDay (@EmployeeId INT, @WorkDate DATE, @CallerUserId INT)
--   PROCEDURE attendance.usp_PunchPlacement_GetLog (@CallerUserId INT, @EmployeeId INT, @From DATE, @To DATE)
--   PROCEDURE attendance.usp_PunchPlacement_Place (@CallerUserId INT, @EmployeeId INT, @RawLogId BIGINT, @WorkDate DATE, @Role VARCHAR(4), @Note NVARCHAR(400), @ApplyToFollowing BIT, @GiveBackManualDay BIT, @DryRun BIT)
--   PROCEDURE attendance.usp_PunchPlacement_Put (@EmployeeId INT, @PunchTimeUtc DATETIME2(7), @RawLogId BIGINT, @WorkDate DATE, @Role VARCHAR(4), @Reason NVARCHAR(400), @ByUserId INT, @RunId UNIQUEIDENTIFIER)
--   PROCEDURE attendance.usp_PunchPlacement_RederiveDay (@EmployeeId INT, @WorkDate DATE)
--   PROCEDURE attendance.usp_PunchPlacement_RederiveDays (@EmployeeId INT, @From DATE, @To DATE)
--   PROCEDURE attendance.usp_PunchPlacement_RederiveRun (@RunId UNIQUEIDENTIFIER, @EmployeeId INT, @From DATE, @To DATE, @DaysOut INT OUTPUT)
--   PROCEDURE attendance.usp_PunchPlacement_RemoveAuto (@From DATE, @To DATE, @EmployeeId INT, @Quiet BIT)
--   PROCEDURE attendance.usp_PunchPlacement_Sweep (@Quiet BIT)
--   PROCEDURE attendance.usp_PunchPlacement_TakeBack (@CallerUserId INT, @EmployeeId INT, @RawLogId BIGINT, @DryRun BIT)
--   PROCEDURE attendance.usp_RawLog_GetByDate (@Date DATE, @DeviceId INT, @UnresolvedOnly BIT)
--   PROCEDURE attendance.usp_RawLog_GetByEmployeeDay (@EmployeeId INT, @WorkDate DATE)
--   PROCEDURE attendance.usp_RawLog_GetExistingHashes (@Hashes NVARCHAR(MAX))
--   PROCEDURE attendance.usp_RawLog_GetUnresolved (@FromDate DATE, @ToDate DATE)
--   PROCEDURE attendance.usp_RawLog_Insert (@DeviceId INT, @EnrollPin VARCHAR(30), @PunchTimeUtc DATETIME2(7), @PunchType SMALLINT, @Source VARCHAR(10), @DedupHash VARCHAR(64), @ImportBatchId INT)
--   PROCEDURE attendance.usp_Roster_AssertEditable (@CallerUserId INT, @AllowPastInsert BIT)
--   PROCEDURE attendance.usp_Roster_Clear (@BranchId INT, @Year INT, @Month INT, @UserId INT)
--   PROCEDURE attendance.usp_Roster_GetLeaveDays (@FromDate DATE, @ToDate DATE, @BranchId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_Roster_RederiveForRequest (@RequestInstanceId INT)
--   PROCEDURE attendance.usp_Roster_RederiveMonth (@BranchId INT, @Year INT, @Month INT, @CallerUserId INT, @DaysRederived INT OUTPUT)
--   PROCEDURE attendance.usp_Roster_RederivePending ()
--   PROCEDURE attendance.usp_RosterCell_GetRange (@BranchId INT, @FromDate DATE, @ToDate DATE, @CallerUserId INT)
--   PROCEDURE attendance.usp_RosterCell_SetPin (@EmployeeId INT, @WorkDate DATE, @IsPinned BIT, @CallerUserId INT)
--   PROCEDURE attendance.usp_RosterMonth_Get (@BranchId INT, @MonthDate DATE, @CallerUserId INT)
--   PROCEDURE attendance.usp_RosterRebuild_Check (@MonthDate DATE OUTPUT, @BranchId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_RosterRebuild_CheckAttribution (@MonthDate DATE, @BranchId INT)
--   PROCEDURE attendance.usp_RosterRebuild_Commit (@MonthDate DATE, @BranchId INT, @PlanHash VARCHAR(64), @ChoicesJson NVARCHAR(MAX), @ExcuseLateEarly BIT, @CallerUserId INT)
--   PROCEDURE attendance.usp_RosterRebuild_Finish (@RebuildId INT, @CallerUserId INT, @Quiet BIT)
--   PROCEDURE attendance.usp_RosterRebuild_FinishPending ()
--   PROCEDURE attendance.usp_RosterRebuild_GetDaysToCheck (@RebuildId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_RosterRebuild_KeepApproval (@BranchId INT, @MonthDate DATE)
--   PROCEDURE attendance.usp_RosterRebuild_Preview (@MonthDate DATE, @BranchId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_RosterRhythm_Save (@RowsJson NVARCHAR(MAX), @CallerUserId INT)
--   PROCEDURE attendance.usp_RosterRotation_Get (@BranchId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_RosterRotation_Save (@BranchId INT, @StartDate DATE, @MorningShiftId INT, @EveningShiftId INT, @MembersJson NVARCHAR(MAX), @CallerUserId INT)
--   PROCEDURE attendance.usp_Shift_Create (@Name NVARCHAR(50), @StartTime TIME(7), @EndTime TIME(7), @GraceMinutes INT, @CrossesMidnight BIT, @BreakMinutes INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_Shift_DeleteHours (@ShiftHoursId INT, @CallerUserId INT, @Quiet BIT)
--   PROCEDURE attendance.usp_Shift_GetAll ()
--   PROCEDURE attendance.usp_Shift_GetChanges (@ShiftId INT)
--   PROCEDURE attendance.usp_Shift_GetHours (@ShiftId INT)
--   PROCEDURE attendance.usp_Shift_RederiveDays (@ShiftId INT, @From DATE, @To DATE, @Days INT OUTPUT, @Failed INT OUTPUT)
--   PROCEDURE attendance.usp_Shift_SetHours (@ShiftId INT, @EffectiveFrom DATE, @EffectiveTo DATE, @StartTime TIME(7), @EndTime TIME(7), @CrossesMidnight BIT, @BreakMinutes INT, @GraceMinutes INT, @Note NVARCHAR(200), @CallerUserId INT, @Quiet BIT)
--   PROCEDURE attendance.usp_Shift_SyncCurrent (@ShiftId INT, @Quiet BIT)
--   PROCEDURE attendance.usp_Shift_TidyHours (@ShiftId INT)
--   PROCEDURE attendance.usp_Shift_Update (@ShiftId INT, @Name NVARCHAR(50), @StartTime TIME(7), @EndTime TIME(7), @GraceMinutes INT, @CrossesMidnight BIT, @BreakMinutes INT, @IsActive BIT, @EffectiveFrom DATE, @EffectiveTo DATE, @Note NVARCHAR(200), @CallerUserId INT)
--   PROCEDURE attendance.usp_ShiftAssignment_ApplyPattern (@FromDate DATE, @ToDate DATE, @EmployeeId INT, @Overwrite BIT, @BranchId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_ShiftAssignment_ApplyPatternForMonth (@YearMonth CHAR(7), @EmployeeId INT, @Overwrite BIT, @BranchId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_ShiftAssignment_CopyPeriod (@SourceYearMonth CHAR(7), @TargetYearMonth CHAR(7), @EmployeeId INT, @Overwrite BIT, @BranchId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_ShiftAssignment_Delete (@ShiftAssignmentId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_ShiftAssignment_GenerateRange (@EmployeeId INT, @FromDate DATE, @ToDate DATE, @ShiftId INT, @Weekdays CHAR(7), @Overwrite BIT, @CallerUserId INT, @BranchId INT, @Quiet BIT, @RowsInserted INT OUTPUT)
--   PROCEDURE attendance.usp_ShiftAssignment_GenerateRange_Bulk (@EmployeeIds NVARCHAR(MAX), @FromDate DATE, @ToDate DATE, @ShiftId INT, @Weekdays CHAR(7), @Overwrite BIT, @CallerUserId INT, @BranchId INT)
--   PROCEDURE attendance.usp_ShiftAssignment_GetByDateRange (@FromDate DATE, @ToDate DATE, @EmployeeId INT, @BranchId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_ShiftAssignment_GetGaps (@FromDate DATE, @ToDate DATE, @CallerUserId INT, @BranchId INT)
--   PROCEDURE attendance.usp_ShiftAssignment_Upsert (@EmployeeId INT, @WorkDate DATE, @ShiftId INT, @IsRestDay BIT, @CallerUserId INT, @Quiet BIT)
--   PROCEDURE attendance.usp_ShiftPattern_Delete (@EmployeeId INT)
--   PROCEDURE attendance.usp_ShiftPattern_GetByEmployee (@EmployeeId INT)
--   PROCEDURE attendance.usp_ShiftPattern_Upsert (@EmployeeId INT, @DayOfWeek TINYINT, @ShiftId INT, @IsRestDay BIT)
--   PROCEDURE attendance.usp_StaffingRequirement_GetByBranch (@BranchId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_StaffingRequirement_Save (@BranchId INT, @RowsJson NVARCHAR(MAX), @CallerUserId INT)
--   PROCEDURE attendance.usp_UnrosteredDay_Decide (@EmployeeId INT, @WorkDate DATE, @Decision VARCHAR(10), @ShiftId INT, @Note NVARCHAR(400), @CallerUserId INT)
--   PROCEDURE attendance.usp_UnrosteredDay_GetList (@FromDate DATE, @ToDate DATE, @BranchId INT, @EmployeeId INT, @CallerUserId INT)
--   PROCEDURE attendance.usp_UnrosteredDay_Reopen (@EmployeeId INT, @WorkDate DATE, @CallerUserId INT)


-- ############################################################################################################
-- SCHEMA booking   (19 tables)
-- ############################################################################################################

-- ------------------------------------------------------------------------------------------------------------
-- booking.BOOKING
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE booking.BOOKING (
    BookingId                    INT IDENTITY(1,1) NOT NULL,
    RoomId                       INT NOT NULL,
    BookDate                     DATE NOT NULL,
    StartTime                    TIME(0) NOT NULL,
    EndTime                      TIME(0) NOT NULL,
    Persons                      INT NOT NULL,
    GuestName                    NVARCHAR(120) NOT NULL,
    GuestPhone                   VARCHAR(30) NOT NULL,
    GuestEmail                   NVARCHAR(150) NULL,
    Note                         NVARCHAR(500) NULL,
    Hours                        AS (CONVERT([decimal](6,2),(((case when [EndTime]<=[StartTime] then (1440) else (0) end+datepart(hour,[EndTime])*(60))+datepart(minute,[EndTime]))-(datepart(hour,[StartTime])*(60)+datepart(minute,[StartTime])))/(60.0))) PERSISTED,   -- computed (DECIMAL(6,2), NULL)
    TotalAmount                  DECIMAL(10,2) NOT NULL,
    DepositDue                   DECIMAL(10,2) NOT NULL,
    CurrencyCode                 CHAR(3) NOT NULL,
    Status                       VARCHAR(12) NOT NULL,
    Source                       VARCHAR(10) NOT NULL,
    CreatedUtc                   DATETIME2(7) NOT NULL CONSTRAINT DF_BOOKING_CreatedUtc DEFAULT (sysutcdatetime()),
    CreatedByUserId              INT NULL,
    DecidedByUserId              INT NULL,
    DecidedUtc                   DATETIME2(7) NULL,
    CancelReason                 NVARCHAR(300) NULL,
    StartMin                     AS (datepart(hour,[StartTime])*(60)+datepart(minute,[StartTime])) PERSISTED,   -- computed (INT, NOT NULL)
    EndMin                       AS ((case when [EndTime]<=[StartTime] then (1440) else (0) end+datepart(hour,[EndTime])*(60))+datepart(minute,[EndTime])) PERSISTED,   -- computed (INT, NOT NULL)
    BookingRef                   VARCHAR(12) NULL,
    DepositPercent               DECIMAL(5,2) NULL,
    DiscountPercent              DECIMAL(5,2) NOT NULL CONSTRAINT DF_BOOKING_DiscountPercent DEFAULT ((0)),
    DiscountAmount               DECIMAL(10,2) NOT NULL CONSTRAINT DF_BOOKING_DiscountAmount DEFAULT ((0)),
    HoldExpiresUtc               DATETIME2(7) NULL,
    GatewayOrderId               VARCHAR(40) NULL,
    GatewaySessionId             VARCHAR(60) NULL,
    PaidConfirmedUtc             DATETIME2(7) NULL,
    CancelledBy                  VARCHAR(10) NULL,
    RefundAmount                 DECIMAL(10,2) NOT NULL CONSTRAINT DF_BOOKING_RefundAmount DEFAULT ((0)),
    RefundStatus                 VARCHAR(10) NOT NULL CONSTRAINT DF_BOOKING_RefundStatus DEFAULT ('None'),
    RefundedUtc                  DATETIME2(7) NULL,
    PaymentOpenedUtc             DATETIME2(7) NULL,   -- added by docs/88_booking_online_deposit.sql
    PaymentCheckedUtc            DATETIME2(7) NULL,   -- added by docs/88_booking_online_deposit.sql
    OnlineDeposit                BIT NOT NULL CONSTRAINT DF_BOOKING_OnlineDeposit DEFAULT ((0)),   -- added by docs/104_qa3_booking.sql
    WhishAttempt                 INT NOT NULL CONSTRAINT DF_BOOKING_WhishAttempt DEFAULT ((0)),   -- added by docs/118_booking_whish.sql
    WhishPayerPhone              VARCHAR(30) NULL,   -- added by docs/118_booking_whish.sql
    PaymentMode                  VARCHAR(4) NULL,   -- added by docs/119_payment_gateways.sql
    CONSTRAINT PK_BOOKING PRIMARY KEY CLUSTERED (BookingId),
    CONSTRAINT FK_BOOKING_CreatedByUser FOREIGN KEY (CreatedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_BOOKING_DecidedByUser FOREIGN KEY (DecidedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_BOOKING_ROOM FOREIGN KEY (RoomId) REFERENCES booking.ROOM (RoomId),
    CONSTRAINT CK_BOOKING_Times CHECK ([EndTime]>[StartTime] OR [EndTime]<='06:00:00')
);
CREATE UNIQUE NONCLUSTERED INDEX UX_BOOKING_BookingRef ON booking.BOOKING (BookingRef) WHERE ([BookingRef] IS NOT NULL);
CREATE NONCLUSTERED INDEX IX_BOOKING_Room_Date ON booking.BOOKING (RoomId, BookDate);
CREATE NONCLUSTERED INDEX IX_BOOKING_PaymentOpened ON booking.BOOKING (PaymentOpenedUtc) INCLUDE (Status, BookingRef) WHERE ([PaymentOpenedUtc] IS NOT NULL);   -- named in docs/88_booking_online_deposit.sql

-- ------------------------------------------------------------------------------------------------------------
-- booking.BOOKING_ADDON
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE booking.BOOKING_ADDON (
    BookingId                    INT NOT NULL,
    AddonId                      INT NOT NULL,
    Name                         NVARCHAR(80) NOT NULL,
    Amount                       DECIMAL(10,2) NOT NULL,
    CONSTRAINT PK_BOOKING_ADDON PRIMARY KEY CLUSTERED (BookingId, AddonId),
    CONSTRAINT FK_BOOKING_ADDON_BOOKING FOREIGN KEY (BookingId) REFERENCES booking.BOOKING (BookingId),
    CONSTRAINT FK_BOOKING_ADDON_ROOM_ADDON FOREIGN KEY (AddonId) REFERENCES booking.ROOM_ADDON (AddonId)
);

-- ------------------------------------------------------------------------------------------------------------
-- booking.BOOKING_BLOCK
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE booking.BOOKING_BLOCK (
    BlockId                      INT IDENTITY(1,1) NOT NULL,
    RoomId                       INT NOT NULL,
    BlockDate                    DATE NOT NULL,
    StartTime                    TIME(0) NOT NULL,
    EndTime                      TIME(0) NOT NULL,
    Reason                       NVARCHAR(200) NULL,
    CreatedByUserId              INT NULL,
    CreatedUtc                   DATETIME2(7) NOT NULL CONSTRAINT DF_BOOKING_BLOCK_CreatedUtc DEFAULT (sysutcdatetime()),
    StartMin                     AS (datepart(hour,[StartTime])*(60)+datepart(minute,[StartTime])) PERSISTED,   -- computed (INT, NOT NULL)
    EndMin                       AS ((case when [EndTime]<=[StartTime] then (1440) else (0) end+datepart(hour,[EndTime])*(60))+datepart(minute,[EndTime])) PERSISTED,   -- computed (INT, NOT NULL)
    CONSTRAINT PK_BOOKING_BLOCK PRIMARY KEY CLUSTERED (BlockId),
    CONSTRAINT FK_BOOKING_BLOCK_CreatedByUser FOREIGN KEY (CreatedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_BOOKING_BLOCK_ROOM FOREIGN KEY (RoomId) REFERENCES booking.ROOM (RoomId)
);
CREATE NONCLUSTERED INDEX IX_BOOKING_BLOCK_Room_Date ON booking.BOOKING_BLOCK (RoomId, BlockDate);

-- ------------------------------------------------------------------------------------------------------------
-- booking.BOOKING_PAYMENT
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE booking.BOOKING_PAYMENT (
    PaymentId                    INT IDENTITY(1,1) NOT NULL,
    BookingId                    INT NOT NULL,
    PaymentMethodId              INT NOT NULL,
    Amount                       DECIMAL(10,2) NOT NULL,
    Reference                    NVARCHAR(80) NULL,
    PaidUtc                      DATETIME2(7) NOT NULL CONSTRAINT DF_BOOKING_PAYMENT_PaidUtc DEFAULT (sysutcdatetime()),
    ReceivedByUserId             INT NULL,
    IsRefund                     BIT NOT NULL CONSTRAINT DF_BOOKING_PAYMENT_IsRefund DEFAULT ((0)),
    GatewayOrderId               VARCHAR(40) NULL,   -- added by docs/88_booking_online_deposit.sql
    GatewayTransactionId         VARCHAR(60) NULL,   -- added by docs/88_booking_online_deposit.sql
    CurrencyCode                 CHAR(3) NULL,   -- added by docs/88_booking_online_deposit.sql
    CONSTRAINT PK_BOOKING_PAYMENT PRIMARY KEY CLUSTERED (PaymentId),
    CONSTRAINT FK_BOOKING_PAYMENT_BOOKING FOREIGN KEY (BookingId) REFERENCES booking.BOOKING (BookingId),
    CONSTRAINT FK_BOOKING_PAYMENT_METHOD FOREIGN KEY (PaymentMethodId) REFERENCES booking.PAYMENT_METHOD (PaymentMethodId),
    CONSTRAINT FK_BOOKING_PAYMENT_ReceivedByUser FOREIGN KEY (ReceivedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT CK_PAY_Amount CHECK (isnull([IsRefund],(0))=(0) AND [Amount]>(0) OR isnull([IsRefund],(0))=(1) AND [Amount]<(0))   -- named in docs/74_booking_refund_check.sql
);
CREATE NONCLUSTERED INDEX IX_BOOKING_PAYMENT_Booking ON booking.BOOKING_PAYMENT (BookingId);
CREATE UNIQUE NONCLUSTERED INDEX UX_BOOKING_PAYMENT_GatewayOrder ON booking.BOOKING_PAYMENT (GatewayOrderId) WHERE ([GatewayOrderId] IS NOT NULL AND [IsRefund]=(0));   -- named in docs/88_booking_online_deposit.sql

-- ------------------------------------------------------------------------------------------------------------
-- booking.DEPOSIT_TIER
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE booking.DEPOSIT_TIER (
    DepositTierId                INT IDENTITY(1,1) NOT NULL,
    MinLeadHours                 INT NOT NULL,
    DepositPercent               DECIMAL(5,2) NOT NULL,
    CONSTRAINT PK_DEPOSIT_TIER PRIMARY KEY CLUSTERED (DepositTierId),
    CONSTRAINT UQ_DEPOSIT_TIER_MinLeadHours UNIQUE NONCLUSTERED (MinLeadHours)
);

-- ------------------------------------------------------------------------------------------------------------
-- booking.GATEWAY
-- provenance: created by docs/119_payment_gateways.sql : exact
CREATE TABLE booking.GATEWAY (
    Gateway                      VARCHAR(10) NOT NULL,
    ActiveMode                   VARCHAR(4) NULL,
    ModifiedByUserId             INT NULL,
    ModifiedAtUtc                DATETIME2(7) NOT NULL CONSTRAINT DF_GATEWAY_Modified DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_GATEWAY PRIMARY KEY CLUSTERED (Gateway),
    CONSTRAINT CK_GATEWAY_Mode CHECK ([ActiveMode] IS NULL OR ([ActiveMode]='live' OR [ActiveMode]='test')),
    CONSTRAINT CK_GATEWAY_Name CHECK ([Gateway]='whish' OR [Gateway]='card')
);

-- ------------------------------------------------------------------------------------------------------------
-- booking.GATEWAY_CONFIG
-- provenance: created by docs/119_payment_gateways.sql : exact
CREATE TABLE booking.GATEWAY_CONFIG (
    Gateway                      VARCHAR(10) NOT NULL,
    Mode                         VARCHAR(4) NOT NULL,
    KeysCipher                   VARBINARY(4000) NOT NULL,
    ModifiedByUserId             INT NULL,
    ModifiedAtUtc                DATETIME2(7) NOT NULL CONSTRAINT DF_GATEWAY_CONFIG_Modified DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_GATEWAY_CONFIG PRIMARY KEY CLUSTERED (Gateway, Mode),
    CONSTRAINT CK_GATEWAY_CONFIG_Mode CHECK ([Mode]='live' OR [Mode]='test'),
    CONSTRAINT CK_GATEWAY_CONFIG_Name CHECK ([Gateway]='whish' OR [Gateway]='card')
);

-- ------------------------------------------------------------------------------------------------------------
-- booking.GATEWAY_TEST
-- provenance: created by docs/119_payment_gateways.sql : exact
CREATE TABLE booking.GATEWAY_TEST (
    TestId                       INT IDENTITY(1,1) NOT NULL,
    TestRef                      VARCHAR(12) NOT NULL,
    Gateway                      VARCHAR(10) NOT NULL,
    Mode                         VARCHAR(4) NOT NULL,
    Amount                       DECIMAL(10,2) NOT NULL,
    CurrencyCode                 CHAR(3) NOT NULL,
    Status                       VARCHAR(12) NOT NULL CONSTRAINT DF_GATEWAY_TEST_Status DEFAULT ('Opened'),
    GatewayStatus                NVARCHAR(80) NULL,
    Detail                       NVARCHAR(400) NULL,
    PayUrl                       NVARCHAR(600) NULL,
    ReturnUrl                    NVARCHAR(300) NULL,
    PayerPhone                   VARCHAR(30) NULL,
    TransactionId                VARCHAR(60) NULL,
    CallbackAtUtc                DATETIME2(7) NULL,
    ReturnedAtUtc                DATETIME2(7) NULL,
    CheckedAtUtc                 DATETIME2(7) NULL,
    RefundedAtUtc                DATETIME2(7) NULL,
    CreatedByUserId              INT NULL,
    CreatedAtUtc                 DATETIME2(7) NOT NULL CONSTRAINT DF_GATEWAY_TEST_Created DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_GATEWAY_TEST PRIMARY KEY CLUSTERED (TestId),
    CONSTRAINT UQ_GATEWAY_TEST_Ref UNIQUE NONCLUSTERED (TestRef),
    CONSTRAINT CK_GATEWAY_TEST_Mode CHECK ([Mode]='live' OR [Mode]='test'),
    CONSTRAINT CK_GATEWAY_TEST_Name CHECK ([Gateway]='whish' OR [Gateway]='card')
);

-- ------------------------------------------------------------------------------------------------------------
-- booking.PAYMENT_EVENT
-- provenance: created by docs/119_payment_gateways.sql : exact
CREATE TABLE booking.PAYMENT_EVENT (
    PaymentEventId               BIGINT IDENTITY(1,1) NOT NULL,
    BookingRef                   VARCHAR(12) NULL,
    TestRef                      VARCHAR(12) NULL,
    Gateway                      VARCHAR(10) NOT NULL,
    Mode                         VARCHAR(4) NULL,
    GatewayOrderId               VARCHAR(40) NULL,
    EventType                    VARCHAR(20) NOT NULL,
    Source                       VARCHAR(12) NOT NULL,
    Outcome                      VARCHAR(20) NULL,
    GatewayStatus                NVARCHAR(80) NULL,
    Detail                       NVARCHAR(400) NULL,
    Amount                       DECIMAL(10,2) NULL,
    CurrencyCode                 CHAR(3) NULL,
    UserId                       INT NULL,
    Repeats                      INT NOT NULL CONSTRAINT DF_PAYMENT_EVENT_Repeats DEFAULT ((1)),
    CreatedAtUtc                 DATETIME2(7) NOT NULL CONSTRAINT DF_PAYMENT_EVENT_Created DEFAULT (sysutcdatetime()),
    LastAtUtc                    DATETIME2(7) NOT NULL CONSTRAINT DF_PAYMENT_EVENT_Last DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_PAYMENT_EVENT PRIMARY KEY CLUSTERED (PaymentEventId)
);
CREATE NONCLUSTERED INDEX IX_PAYMENT_EVENT_Booking ON booking.PAYMENT_EVENT (BookingRef, PaymentEventId) WHERE ([BookingRef] IS NOT NULL);
CREATE NONCLUSTERED INDEX IX_PAYMENT_EVENT_Test ON booking.PAYMENT_EVENT (TestRef, PaymentEventId) WHERE ([TestRef] IS NOT NULL);

-- ------------------------------------------------------------------------------------------------------------
-- booking.PAYMENT_METHOD
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE booking.PAYMENT_METHOD (
    PaymentMethodId              INT IDENTITY(1,1) NOT NULL,
    Name                         NVARCHAR(80) NOT NULL,
    IsOnline                     BIT NOT NULL CONSTRAINT DF_PAYMENT_METHOD_IsOnline DEFAULT ((0)),
    IsActive                     BIT NOT NULL CONSTRAINT DF_PAYMENT_METHOD_IsActive DEFAULT ((1)),
    CONSTRAINT PK_PAYMENT_METHOD PRIMARY KEY CLUSTERED (PaymentMethodId)
);

-- ------------------------------------------------------------------------------------------------------------
-- booking.PAYMENT_WHISH
-- provenance: created by docs/133_sis_sends_branches_bookings.sql : exact
CREATE TABLE booking.PAYMENT_WHISH (
    PaymentId                    INT NOT NULL,
    TransactionNo                VARCHAR(50) NOT NULL,
    IsRefund                     BIT NOT NULL,
    ByUserId                     INT NULL,
    AtUtc                        DATETIME2(3) NOT NULL CONSTRAINT DF_PAYMENT_WHISH_At DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_PAYMENT_WHISH PRIMARY KEY CLUSTERED (PaymentId),
    CONSTRAINT FK_PAYMENT_WHISH_Payment FOREIGN KEY (PaymentId) REFERENCES booking.BOOKING_PAYMENT (PaymentId) ON DELETE CASCADE
);
CREATE UNIQUE NONCLUSTERED INDEX UX_PAYMENT_WHISH_Number ON booking.PAYMENT_WHISH (IsRefund, TransactionNo);

-- ------------------------------------------------------------------------------------------------------------
-- booking.ROOM
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE booking.ROOM (
    RoomId                       INT IDENTITY(1,1) NOT NULL,
    Code                         VARCHAR(30) NOT NULL,
    Name                         NVARCHAR(80) NOT NULL,
    NameAr                       NVARCHAR(80) NULL,
    Seats                        INT NOT NULL,
    MinPersons                   INT NOT NULL CONSTRAINT DF_ROOM_MinPersons DEFAULT ((1)),
    PricePerHour                 DECIMAL(10,2) NOT NULL,
    CurrencyCode                 CHAR(3) NOT NULL CONSTRAINT DF_ROOM_CurrencyCode DEFAULT ('USD'),
    DepositPercent               DECIMAL(5,2) NOT NULL CONSTRAINT DF_ROOM_DepositPercent DEFAULT ((50)),
    MinHours                     INT NULL,
    MaxHours                     INT NULL,
    Description                  NVARCHAR(300) NULL,
    Features                     NVARCHAR(300) NULL,
    PolicyText                   NVARCHAR(1000) NULL,
    PhotoKey                     VARCHAR(100) NULL,
    SortOrder                    INT NOT NULL CONSTRAINT DF_ROOM_SortOrder DEFAULT ((0)),
    IsActive                     BIT NOT NULL CONSTRAINT DF_ROOM_IsActive DEFAULT ((1)),
    CONSTRAINT PK_ROOM PRIMARY KEY CLUSTERED (RoomId),
    CONSTRAINT UQ_ROOM_Code UNIQUE NONCLUSTERED (Code)
);

-- ------------------------------------------------------------------------------------------------------------
-- booking.ROOM_ADDON
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE booking.ROOM_ADDON (
    AddonId                      INT IDENTITY(1,1) NOT NULL,
    RoomId                       INT NOT NULL,
    Name                         NVARCHAR(80) NOT NULL,
    PriceType                    VARCHAR(10) NOT NULL,
    Price                        DECIMAL(10,2) NOT NULL,
    IsActive                     BIT NOT NULL CONSTRAINT DF_ROOM_ADDON_IsActive DEFAULT ((1)),
    CONSTRAINT PK_ROOM_ADDON PRIMARY KEY CLUSTERED (AddonId),
    CONSTRAINT FK_ROOM_ADDON_ROOM FOREIGN KEY (RoomId) REFERENCES booking.ROOM (RoomId)
);

-- ------------------------------------------------------------------------------------------------------------
-- booking.ROOM_BRANCH
-- provenance: created by docs/133_sis_sends_branches_bookings.sql : exact
CREATE TABLE booking.ROOM_BRANCH (
    RoomId                       INT NOT NULL,
    BranchId                     INT NOT NULL,
    ModifiedByUserId             INT NULL,
    ModifiedAtUtc                DATETIME2(3) NOT NULL CONSTRAINT DF_ROOM_BRANCH_Modified DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_ROOM_BRANCH PRIMARY KEY CLUSTERED (RoomId)
);

-- ------------------------------------------------------------------------------------------------------------
-- booking.ROOM_DISCOUNT
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE booking.ROOM_DISCOUNT (
    DiscountId                   INT IDENTITY(1,1) NOT NULL,
    RoomId                       INT NULL,
    MinHours                     DECIMAL(5,2) NOT NULL,
    DiscountPercent              DECIMAL(5,2) NOT NULL,
    IsActive                     BIT NOT NULL CONSTRAINT DF_ROOM_DISCOUNT_IsActive DEFAULT ((1)),
    CONSTRAINT PK_ROOM_DISCOUNT PRIMARY KEY CLUSTERED (DiscountId),
    CONSTRAINT FK_ROOM_DISCOUNT_ROOM FOREIGN KEY (RoomId) REFERENCES booking.ROOM (RoomId)
);

-- ------------------------------------------------------------------------------------------------------------
-- booking.ROOM_HOURS
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE booking.ROOM_HOURS (
    RoomId                       INT NOT NULL,
    DayOfWeek                    TINYINT NOT NULL,
    OpenTime                     TIME(0) NOT NULL,
    CloseTime                    TIME(0) NOT NULL,
    IsClosed                     BIT NOT NULL CONSTRAINT DF_ROOM_HOURS_IsClosed DEFAULT ((0)),
    OpenMin                      AS (datepart(hour,[OpenTime])*(60)+datepart(minute,[OpenTime])) PERSISTED,   -- computed (INT, NOT NULL)
    CloseMin                     AS ((case when [CloseTime]<=[OpenTime] then (1440) else (0) end+datepart(hour,[CloseTime])*(60))+datepart(minute,[CloseTime])) PERSISTED,   -- computed (INT, NOT NULL)
    CONSTRAINT PK_ROOM_HOURS PRIMARY KEY CLUSTERED (RoomId, DayOfWeek),
    CONSTRAINT FK_ROOM_HOURS_ROOM FOREIGN KEY (RoomId) REFERENCES booking.ROOM (RoomId)
);

-- ------------------------------------------------------------------------------------------------------------
-- booking.SIS_BOOKING
-- provenance: created by docs/133_sis_sends_branches_bookings.sql : exact
CREATE TABLE booking.SIS_BOOKING (
    BookingId                    INT NOT NULL,
    BookingRef                   VARCHAR(12) NULL,
    State                        VARCHAR(12) NOT NULL CONSTRAINT DF_SIS_BOOKING_State DEFAULT ('Waiting'),
    HeldReason                   NVARCHAR(400) NULL,
    ConfirmedUtc                 DATETIME2(3) NULL,
    ImportPaymentId              INT NULL,
    ImportFrozen                 BIT NOT NULL CONSTRAINT DF_SIS_BOOKING_Frozen DEFAULT ((0)),
    MaybeInSis                   BIT NOT NULL CONSTRAINT DF_SIS_BOOKING_Maybe DEFAULT ((0)),
    SisInvoiceId                 INT NULL,
    SisInvoiceNumber             NVARCHAR(50) NULL,
    LastMessage                  NVARCHAR(2000) NULL,
    LastSendId                   INT NULL,
    Attempts                     INT NOT NULL CONSTRAINT DF_SIS_BOOKING_Attempts DEFAULT ((0)),
    RetryAfterUtc                DATETIME2(3) NULL,
    ClaimedUtc                   DATETIME2(3) NULL,
    LastTriedUtc                 DATETIME2(3) NULL,
    PostedUtc                    DATETIME2(3) NULL,
    CancelState                  VARCHAR(10) NULL,
    CancelMessage                NVARCHAR(2000) NULL,
    CancelRetryAfterUtc          DATETIME2(3) NULL,
    CancelClaimedUtc             DATETIME2(3) NULL,
    CancelledInSisUtc            DATETIME2(3) NULL,
    CancelSendId                 INT NULL,
    CreatedUtc                   DATETIME2(3) NOT NULL CONSTRAINT DF_SIS_BOOKING_Created DEFAULT (sysutcdatetime()),
    ModifiedUtc                  DATETIME2(3) NOT NULL CONSTRAINT DF_SIS_BOOKING_Modified DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_SIS_BOOKING PRIMARY KEY CLUSTERED (BookingId),
    CONSTRAINT FK_SIS_BOOKING_Booking FOREIGN KEY (BookingId) REFERENCES booking.BOOKING (BookingId) ON DELETE CASCADE,
    CONSTRAINT CK_SIS_BOOKING_Cancel CHECK ([CancelState] IS NULL OR ([CancelState]='Refused' OR [CancelState]='Done' OR [CancelState]='Sending' OR [CancelState]='Waiting')),
    CONSTRAINT CK_SIS_BOOKING_State CHECK ([State]='Skipped' OR [State]='NotAvailable' OR [State]='Refused' OR [State]='Posted' OR [State]='Sending' OR [State]='Waiting')
);

-- ------------------------------------------------------------------------------------------------------------
-- booking.SIS_BOOKING_PAYMENT
-- provenance: created by docs/133_sis_sends_branches_bookings.sql : exact
CREATE TABLE booking.SIS_BOOKING_PAYMENT (
    PaymentId                    INT NOT NULL,
    BookingId                    INT NOT NULL,
    State                        VARCHAR(12) NOT NULL CONSTRAINT DF_SIS_BOOKING_PAYMENT_State DEFAULT ('Waiting'),
    SisPaymentNumber             NVARCHAR(50) NULL,
    LastMessage                  NVARCHAR(2000) NULL,
    LastSendId                   INT NULL,
    Attempts                     INT NOT NULL CONSTRAINT DF_SIS_BOOKING_PAYMENT_Attempts DEFAULT ((0)),
    ClaimedUtc                   DATETIME2(3) NULL,
    LastTriedUtc                 DATETIME2(3) NULL,
    PostedUtc                    DATETIME2(3) NULL,
    CreatedUtc                   DATETIME2(3) NOT NULL CONSTRAINT DF_SIS_BOOKING_PAYMENT_Created DEFAULT (sysutcdatetime()),
    ModifiedUtc                  DATETIME2(3) NOT NULL CONSTRAINT DF_SIS_BOOKING_PAYMENT_Modified DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_SIS_BOOKING_PAYMENT PRIMARY KEY CLUSTERED (PaymentId),
    CONSTRAINT FK_SIS_BOOKING_PAYMENT_Payment FOREIGN KEY (PaymentId) REFERENCES booking.BOOKING_PAYMENT (PaymentId) ON DELETE CASCADE,
    CONSTRAINT CK_SIS_BOOKING_PAYMENT_State CHECK ([State]='Skipped' OR [State]='Lost' OR [State]='Refused' OR [State]='Posted' OR [State]='WithInvoice' OR [State]='Sending' OR [State]='Waiting')
);
CREATE NONCLUSTERED INDEX IX_SIS_BOOKING_PAYMENT_Booking ON booking.SIS_BOOKING_PAYMENT (BookingId, PaymentId);

-- ------------------------------------------------------------------------------------------------------------
-- booking.WEBSITE_FEEDBACK
-- provenance: created by docs/132_website_feedback.sql : exact
CREATE TABLE booking.WEBSITE_FEEDBACK (
    FeedbackId                   INT IDENTITY(1,1) NOT NULL,
    Stars                        TINYINT NOT NULL,
    Text                         NVARCHAR(1000) NULL,
    Source                       NVARCHAR(40) NOT NULL,
    CreatedUtc                   DATETIME2(0) NOT NULL CONSTRAINT DF_WEBSITE_FEEDBACK_Created DEFAULT (sysutcdatetime()),
    IpHash                       CHAR(64) NULL,
    EmailId                      INT NULL,
    CONSTRAINT PK_WEBSITE_FEEDBACK PRIMARY KEY CLUSTERED (FeedbackId),
    CONSTRAINT CK_WEBSITE_FEEDBACK_IpHash CHECK ([IpHash] IS NULL OR NOT ([IpHash]) collate Latin1_General_BIN2 like '%[^0-9a-f]%'),
    CONSTRAINT CK_WEBSITE_FEEDBACK_Source CHECK (len([Source])>=(1) AND len([Source])<=(40) AND NOT ([Source]) collate Latin1_General_BIN2 like N'%[^-a-z0-9_]%'),
    CONSTRAINT CK_WEBSITE_FEEDBACK_Stars CHECK ([Stars]>=(1) AND [Stars]<=(5))
);
CREATE NONCLUSTERED INDEX IX_WEBSITE_FEEDBACK_Created ON booking.WEBSITE_FEEDBACK (CreatedUtc) INCLUDE (Stars, Source);
CREATE NONCLUSTERED INDEX IX_WEBSITE_FEEDBACK_IpHash ON booking.WEBSITE_FEEDBACK (IpHash, CreatedUtc);

-- ------------------------------------------------------------------------------------------------------------
-- TRIGGERS of schema booking (3): name, table, events. No bodies.
--   TRIGGER booking.trg_Booking_Notify ON booking.BOOKING AFTER INSERT, UPDATE
--   TRIGGER booking.trg_BOOKING_PAYMENT_WhishNo ON booking.BOOKING_PAYMENT AFTER INSERT
--   TRIGGER booking.trg_Payment_RefundNotify ON booking.BOOKING_PAYMENT AFTER INSERT
-- VIEWS of schema booking (0): name. No bodies.
--   (none)
-- ROUTINES of schema booking (64): name, kind, parameters with types. No bodies.
--   FUNCTION (scalar) booking.fn_DepositHoldUntil (@Status VARCHAR(12), @OnlineDeposit BIT, @Deposit DECIMAL(10,2)) RETURNS DATETIME2(0)
--   FUNCTION (scalar) booking.fn_DepositPercent (@StartDt DATETIME2(0), @NowLocal DATETIME2(0)) RETURNS DECIMAL(5,2)
--   FUNCTION (scalar) booking.fn_LocalNow () RETURNS DATETIME2(0)
--   FUNCTION (scalar) booking.fn_MailKindForStatus (@Status VARCHAR(12)) RETURNS VARCHAR(20)
--   FUNCTION (scalar) booking.fn_NewBookingStatus (@Source VARCHAR(10), @OnlineDeposit BIT, @Deposit DECIMAL(10,2), @AutoConfirm BIT) RETURNS VARCHAR(12)
--   FUNCTION (inline table) booking.fn_OnlinePaymentRows (@GiveUpMinutes INT) RETURNS TABLE
--   FUNCTION (scalar) booking.fn_PhoneDigits (@Phone VARCHAR(30)) RETURNS VARCHAR(30)
--   FUNCTION (scalar) booking.fn_PhoneNational (@Phone VARCHAR(30)) RETURNS VARCHAR(30)
--   FUNCTION (inline table) booking.fn_PriceQuote (@RoomId INT, @StartMin INT, @EndMin INT, @AddonIds VARCHAR(200)) RETURNS TABLE
--   FUNCTION (scalar) booking.fn_RefundDue (@BookingId INT, @CancelledBy VARCHAR(10)) RETURNS DECIMAL(10,2)
--   FUNCTION (scalar) booking.fn_SettingIsOn (@Key VARCHAR(100)) RETURNS BIT
--   PROCEDURE booking.usp_Availability_GetDay (@RoomId INT, @RoomCode VARCHAR(30), @OnDate DATE)
--   PROCEDURE booking.usp_Availability_GetMonth (@RoomId INT, @RoomCode VARCHAR(30), @MonthDate DATE)
--   PROCEDURE booking.usp_Block_Add (@RoomId INT, @BlockDate DATE, @StartTime TIME(0), @EndTime TIME(0), @Reason NVARCHAR(200), @CreatedByUserId INT)
--   PROCEDURE booking.usp_Block_Create (@RoomId INT, @BlockDate DATE, @StartTime TIME(0), @EndTime TIME(0), @Reason NVARCHAR(200), @CreatedByUserId INT)
--   PROCEDURE booking.usp_Block_Delete (@BlockId INT)
--   PROCEDURE booking.usp_Booking_CancelByGuest (@Ref VARCHAR(12), @Phone VARCHAR(30))
--   PROCEDURE booking.usp_Booking_ConfirmOnlinePayment (@Ref VARCHAR(12), @Amount DECIMAL(10,2), @CurrencyCode CHAR(3), @GatewayOrderId VARCHAR(40), @TransactionId VARCHAR(60), @MethodName NVARCHAR(80))
--   PROCEDURE booking.usp_Booking_Create (@RoomId INT, @RoomCode VARCHAR(30), @BookDate DATE, @StartTime TIME(0), @EndTime TIME(0), @Persons INT, @GuestName NVARCHAR(120), @GuestPhone VARCHAR(30), @GuestEmail NVARCHAR(150), @Note NVARCHAR(500), @AddonIds VARCHAR(200), @Source VARCHAR(10), @CreatedByUserId INT)
--   PROCEDURE booking.usp_Booking_ExpireHolds (@ReturnRows BIT)
--   PROCEDURE booking.usp_Booking_GetByRef (@Ref VARCHAR(12))
--   PROCEDURE booking.usp_Booking_GetForRange (@FromDate DATE, @ToDate DATE, @RoomId INT, @Status VARCHAR(12))
--   PROCEDURE booking.usp_Booking_GetPaymentMode (@Ref VARCHAR(12))
--   PROCEDURE booking.usp_Booking_GetPaymentState (@Ref VARCHAR(12))
--   PROCEDURE booking.usp_Booking_GetReceipt (@BookingId INT)
--   PROCEDURE booking.usp_Booking_ListPaymentsToReconcile (@OpenedMinutesAgo INT)
--   PROCEDURE booking.usp_Booking_PaymentChecked (@Ref VARCHAR(12), @KeepHold BIT)
--   PROCEDURE booking.usp_Booking_QueueEmail (@BookingId INT)
--   PROCEDURE booking.usp_Booking_QueuePaymentAlert (@BookingId INT, @Kind VARCHAR(20), @Detail NVARCHAR(400), @Quiet BIT)
--   PROCEDURE booking.usp_Booking_Quote (@RoomId INT, @RoomCode VARCHAR(30), @BookDate DATE, @StartMin INT, @EndMin INT, @AddonIds VARCHAR(200), @Source VARCHAR(10))
--   PROCEDURE booking.usp_Booking_ReleaseHold (@Ref VARCHAR(12))
--   PROCEDURE booking.usp_Booking_SetPaymentMode (@Ref VARCHAR(12), @Mode VARCHAR(4))
--   PROCEDURE booking.usp_Booking_SetPaymentSession (@Ref VARCHAR(12), @SessionId VARCHAR(60))
--   PROCEDURE booking.usp_Booking_SetStatus (@BookingId INT, @NewStatus VARCHAR(12), @ActedByUserId INT, @Reason NVARCHAR(300), @CancelledBy VARCHAR(10))
--   PROCEDURE booking.usp_Booking_SetWhishPayer (@Ref VARCHAR(12), @ExternalId VARCHAR(40), @Phone VARCHAR(30))
--   PROCEDURE booking.usp_Booking_StartPayment (@Ref VARCHAR(12))
--   PROCEDURE booking.usp_Booking_StartWhishAttempt (@Ref VARCHAR(12))
--   PROCEDURE booking.usp_Booking_Validate (@RoomId INT OUTPUT, @RoomCode VARCHAR(30), @BookDate DATE, @StartMin INT, @EndMin INT, @Persons INT, @Source VARCHAR(10), @Seats INT OUTPUT, @RoomName NVARCHAR(80) OUTPUT, @NowLocal DATETIME2(0) OUTPUT)
--   PROCEDURE booking.usp_Gateway_DeleteKeys (@Gateway VARCHAR(10), @Mode VARCHAR(4), @UserId INT)
--   PROCEDURE booking.usp_Gateway_Get ()
--   PROCEDURE booking.usp_Gateway_History (@Top INT)
--   PROCEDURE booking.usp_Gateway_SaveKeys (@Gateway VARCHAR(10), @Mode VARCHAR(4), @KeysCipher VARBINARY(4000), @UserId INT)
--   PROCEDURE booking.usp_Gateway_SetMode (@Gateway VARCHAR(10), @Mode VARCHAR(4), @UserId INT)
--   PROCEDURE booking.usp_GatewayTest_Add (@TestRef VARCHAR(12), @Gateway VARCHAR(10), @Mode VARCHAR(4), @Amount DECIMAL(10,2), @CurrencyCode CHAR(3), @ReturnUrl NVARCHAR(300), @UserId INT)
--   PROCEDURE booking.usp_GatewayTest_Get (@TestRef VARCHAR(12))
--   PROCEDURE booking.usp_GatewayTest_List (@Top INT)
--   PROCEDURE booking.usp_GatewayTest_Update (@TestRef VARCHAR(12), @Status VARCHAR(12), @GatewayStatus NVARCHAR(80), @Detail NVARCHAR(400), @PayUrl NVARCHAR(600), @PayerPhone VARCHAR(30), @TransactionId VARCHAR(60), @Checked BIT, @Callback BIT, @Returned BIT, @Refunded BIT)
--   PROCEDURE booking.usp_OnlinePayment_Get (@BookingId INT, @GiveUpMinutes INT)
--   PROCEDURE booking.usp_OnlinePayment_List (@FromUtc DATETIME2(7), @ToUtc DATETIME2(7), @Gateway VARCHAR(10), @State VARCHAR(12), @Search NVARCHAR(60), @GiveUpMinutes INT)
--   PROCEDURE booking.usp_Payment_Add (@BookingId INT, @PaymentMethodId INT, @Amount DECIMAL(10,2), @Reference NVARCHAR(80), @ReceivedByUserId INT)
--   PROCEDURE booking.usp_PaymentEvent_Add (@Gateway VARCHAR(10), @EventType VARCHAR(20), @Source VARCHAR(12), @BookingRef VARCHAR(12), @TestRef VARCHAR(12), @Mode VARCHAR(4), @GatewayOrderId VARCHAR(40), @Outcome VARCHAR(20), @GatewayStatus NVARCHAR(80), @Detail NVARCHAR(400), @Amount DECIMAL(10,2), @CurrencyCode CHAR(3), @UserId INT)
--   PROCEDURE booking.usp_PaymentMethod_GetAll ()
--   PROCEDURE booking.usp_Public_GetCatalog ()
--   PROCEDURE booking.usp_Refund_Add (@BookingId INT, @Amount DECIMAL(10,2), @PaymentMethodId INT, @Reference NVARCHAR(80), @ReceivedByUserId INT)
--   PROCEDURE booking.usp_Report_Bookings (@FromDate DATE, @ToDate DATE, @GroupBy VARCHAR(10))
--   PROCEDURE booking.usp_Room_GetAll (@IncludeInactive BIT)
--   PROCEDURE booking.usp_Room_SetHours (@RoomId INT, @DayOfWeek TINYINT, @OpenTime TIME(0), @CloseTime TIME(0), @IsClosed BIT)
--   PROCEDURE booking.usp_Room_Upsert (@RoomId INT, @Code VARCHAR(30), @Name NVARCHAR(80), @NameAr NVARCHAR(80), @Seats INT, @MinPersons INT, @PricePerHour DECIMAL(10,2), @CurrencyCode CHAR(3), @DepositPercent DECIMAL(5,2), @MinHours INT, @MaxHours INT, @Description NVARCHAR(300), @Features NVARCHAR(300), @PolicyText NVARCHAR(1000), @PhotoKey VARCHAR(100), @SortOrder INT, @IsActive BIT)
--   PROCEDURE booking.usp_RoomAddon_Upsert (@AddonId INT, @RoomId INT, @Name NVARCHAR(80), @PriceType VARCHAR(10), @Price DECIMAL(10,2), @IsActive BIT)
--   PROCEDURE booking.usp_RoomDiscount_Upsert (@DiscountId INT, @RoomId INT, @MinHours DECIMAL(5,2), @DiscountPercent DECIMAL(5,2), @IsActive BIT)
--   PROCEDURE booking.usp_WebsiteFeedback_Add (@Stars INT, @Text NVARCHAR(1000), @Source NVARCHAR(40), @IpHash CHAR(64), @Subject NVARCHAR(200), @Body NVARCHAR(MAX))
--   PROCEDURE booking.usp_WebsiteFeedback_GetList (@FromDate DATE, @ToDate DATE, @Source NVARCHAR(40), @Stars INT, @MaxRows INT, @Part VARCHAR(10))
--   PROCEDURE booking.usp_WhishNumber_Find (@TransactionNo VARCHAR(50), @IsRefund BIT)
--   PROCEDURE booking.usp_WhishNumber_Set (@PaymentId INT, @TransactionNo VARCHAR(50), @UserId INT)


-- ############################################################################################################
-- SCHEMA core   (8 tables)
-- ############################################################################################################

-- ------------------------------------------------------------------------------------------------------------
-- core.CURRENCY
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/core_hr_schema_and_procedures.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE core.CURRENCY (
    CurrencyCode                 CHAR(3) NOT NULL,
    Name                         NVARCHAR(50) NOT NULL,
    DecimalPlaces                INT NOT NULL,
    CONSTRAINT PK__CURRENCY__408426BEF67582F6 PRIMARY KEY CLUSTERED (CurrencyCode)
);

-- ------------------------------------------------------------------------------------------------------------
-- core.EMAIL_OUTBOX
-- provenance: created by docs/51_email_notifications.sql : exact
CREATE TABLE core.EMAIL_OUTBOX (
    EmailId                      INT IDENTITY(1,1) NOT NULL,
    ToAddress                    NVARCHAR(150) NOT NULL,
    Subject                      NVARCHAR(200) NOT NULL,
    Body                         NVARCHAR(MAX) NOT NULL,
    RequestInstanceId            INT NULL,
    Status                       VARCHAR(10) NOT NULL CONSTRAINT DF_EMAIL_OUTBOX_Status DEFAULT ('Pending'),
    Error                        NVARCHAR(500) NULL,
    CreatedUtc                   DATETIME2(7) NOT NULL CONSTRAINT DF_EMAIL_OUTBOX_CreatedUtc DEFAULT (sysutcdatetime()),
    SentUtc                      DATETIME2(7) NULL,
    Channel                      VARCHAR(10) NOT NULL CONSTRAINT DF_EMAIL_OUTBOX_Channel DEFAULT ('Email'),   -- INFERRED: in no numbered script (added by the stand-in's base)
    Lang                         CHAR(2) NOT NULL CONSTRAINT DF_EMAIL_OUTBOX_Lang DEFAULT ('en'),   -- INFERRED: in no numbered script (added by the stand-in's base)
    AttemptCount                 INT NOT NULL CONSTRAINT DF_EMAIL_OUTBOX_AttemptCount DEFAULT ((0)),   -- INFERRED: in no numbered script (added by the stand-in's base)
    NextAttemptUtc               DATETIME2(7) NULL,   -- INFERRED: in no numbered script (added by the stand-in's base)
    ClaimedUtc                   DATETIME2(7) NULL,   -- INFERRED: in no numbered script (added by the stand-in's base)
    BookingId                    INT NULL,   -- INFERRED: in no numbered script (added by the stand-in's base)
    MailKind                     VARCHAR(20) NULL,   -- INFERRED: in no numbered script (added by the stand-in's base)
    FromEmail                    NVARCHAR(150) NULL,   -- INFERRED: in no numbered script (added by the stand-in's base)
    FromName                     NVARCHAR(100) NULL,   -- INFERRED: in no numbered script (added by the stand-in's base)
    SmtpAccount                  VARCHAR(20) NULL,   -- INFERRED: in no numbered script (added by the stand-in's base)
    Template                     VARCHAR(60) NULL,   -- INFERRED: in no numbered script (added by the stand-in's base)
    CONSTRAINT PK_EMAIL_OUTBOX PRIMARY KEY CLUSTERED (EmailId)   -- INFERRED: named in no numbered script
);
CREATE UNIQUE NONCLUSTERED INDEX UX_EMAIL_OUTBOX_RequestChannel ON core.EMAIL_OUTBOX (RequestInstanceId, Channel) WHERE ([RequestInstanceId] IS NOT NULL);   -- INFERRED: named in no numbered script
CREATE UNIQUE NONCLUSTERED INDEX UX_EMAIL_OUTBOX_Booking ON core.EMAIL_OUTBOX (BookingId, MailKind, Channel) WHERE ([BookingId] IS NOT NULL AND [MailKind] IS NOT NULL);

-- ------------------------------------------------------------------------------------------------------------
-- core.EXCHANGE_RATE
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/core_hr_schema_and_procedures.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE core.EXCHANGE_RATE (
    ExchangeRateId               INT IDENTITY(1,1) NOT NULL,
    FromCurrency                 CHAR(3) NOT NULL,
    ToCurrency                   CHAR(3) NOT NULL,
    RateType                     VARCHAR(20) NOT NULL,
    EffectiveDate                DATE NOT NULL,
    Rate                         DECIMAL(28,12) NOT NULL,
    CONSTRAINT PK__EXCHANGE__B0560449AB7D9CCE PRIMARY KEY CLUSTERED (ExchangeRateId),
    CONSTRAINT FK__EXCHANGE___FromC__4865BE2A FOREIGN KEY (FromCurrency) REFERENCES core.CURRENCY (CurrencyCode),
    CONSTRAINT FK__EXCHANGE___ToCur__4959E263 FOREIGN KEY (ToCurrency) REFERENCES core.CURRENCY (CurrencyCode),
    CONSTRAINT CK_EXCHANGE_RATE_RatePositive CHECK ([Rate]>(0))   -- named in docs/103_qa3_payroll.sql
);

-- ------------------------------------------------------------------------------------------------------------
-- core.HOLIDAY
-- provenance: created by docs/82_qa2_foundation.sql : exact
CREATE TABLE core.HOLIDAY (
    HolidayId                    INT IDENTITY(1,1) NOT NULL,
    HolidayDate                  DATE NOT NULL,
    Name                         NVARCHAR(100) NOT NULL,
    NameAr                       NVARCHAR(100) NULL,
    IsPaid                       BIT NOT NULL CONSTRAINT DF_HOLIDAY_IsPaid DEFAULT ((1)),
    BranchId                     INT NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_HOLIDAY_CreatedAt DEFAULT (sysutcdatetime()),
    CreatedBy                    INT NULL,
    ModifiedAt                   DATETIME2(7) NULL,
    ModifiedBy                   INT NULL,
    CONSTRAINT PK_HOLIDAY PRIMARY KEY CLUSTERED (HolidayId),
    CONSTRAINT FK_HOLIDAY_Branch FOREIGN KEY (BranchId) REFERENCES hr.BRANCH (BranchId)
);
CREATE UNIQUE NONCLUSTERED INDEX UX_HOLIDAY_Date_All ON core.HOLIDAY (HolidayDate) WHERE ([BranchId] IS NULL);
CREATE UNIQUE NONCLUSTERED INDEX UX_HOLIDAY_Date_Branch ON core.HOLIDAY (HolidayDate, BranchId) WHERE ([BranchId] IS NOT NULL);

-- ------------------------------------------------------------------------------------------------------------
-- core.NOTIFICATION
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/notifications.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE core.NOTIFICATION (
    NotificationId               BIGINT IDENTITY(1,1) NOT NULL,
    UserId                       INT NOT NULL,
    Kind                         VARCHAR(30) NOT NULL,
    Title                        NVARCHAR(200) NOT NULL,
    Body                         NVARCHAR(400) NULL,
    LinkPath                     NVARCHAR(200) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_Notification_CreatedAt DEFAULT (sysutcdatetime()),
    ReadAt                       DATETIME2(7) NULL,
    CONSTRAINT PK_Notification PRIMARY KEY CLUSTERED (NotificationId),
    CONSTRAINT FK_Notification_User FOREIGN KEY (UserId) REFERENCES security.USER (UserId)
);
CREATE NONCLUSTERED INDEX IX_Notification_User_Read_Created ON core.NOTIFICATION (UserId, ReadAt, CreatedAt DESC) INCLUDE (Kind, Title, Body, LinkPath);

-- ------------------------------------------------------------------------------------------------------------
-- core.PREP_BOOK
-- provenance: created by docs/115_recipe_book.sql : exact
CREATE TABLE core.PREP_BOOK (
    BookId                       INT NOT NULL,
    Json                         NVARCHAR(MAX) NOT NULL,
    ETag                         VARCHAR(40) NOT NULL,
    RecipeCount                  INT NOT NULL,
    UploadedAtUtc                DATETIME2(3) NOT NULL CONSTRAINT DF_PREP_BOOK_UploadedAt DEFAULT (sysutcdatetime()),
    UploadedByUserId             INT NULL,
    CONSTRAINT PK_PREP_BOOK PRIMARY KEY CLUSTERED (BookId),
    CONSTRAINT CK_PREP_BOOK_One CHECK ([BookId]=(1))
);

-- ------------------------------------------------------------------------------------------------------------
-- core.PREP_BOOK_SCAN
-- provenance: created by docs/115_recipe_book.sql : exact
CREATE TABLE core.PREP_BOOK_SCAN (
    Kind                         VARCHAR(10) NOT NULL,
    Number                       INT NOT NULL,
    Bytes                        VARBINARY(MAX) NOT NULL,
    CONSTRAINT PK_PREP_BOOK_SCAN PRIMARY KEY CLUSTERED (Kind, Number),
    CONSTRAINT CK_PREP_BOOK_SCAN_Kind CHECK ([Kind]='label' OR [Kind]='page'),
    CONSTRAINT CK_PREP_BOOK_SCAN_Number CHECK ([Number]>=(1) AND [Number]<=(999))
);

-- ------------------------------------------------------------------------------------------------------------
-- core.SETTING
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/attendance_full_v3.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE core.SETTING (
    SettingKey                   VARCHAR(60) NOT NULL,
    SettingValue                 NVARCHAR(200) NOT NULL,
    DataType                     VARCHAR(60) NOT NULL,
    Description                  NVARCHAR(300) NULL,
    ModifiedAt                   DATETIME2(7) NULL,
    ModifiedBy                   INT NULL,
    Section                      VARCHAR(30) NULL,
    SortOrder                    INT NULL,
    CONSTRAINT PK__SETTING__01E719AC4F5F9A05 PRIMARY KEY CLUSTERED (SettingKey),
    CONSTRAINT FK__SETTING__Modifie__08162EEB FOREIGN KEY (ModifiedBy) REFERENCES security.USER (UserId)
);

-- ------------------------------------------------------------------------------------------------------------
-- TRIGGERS of schema core (0): name, table, events. No bodies.
--   (none)
-- VIEWS of schema core (0): name. No bodies.
--   (none)
-- ROUTINES of schema core (41): name, kind, parameters with types. No bodies.
--   FUNCTION (scalar) core.fn_HolidayTouchesPaidDay (@OnDate DATE, @BranchId INT) RETURNS BIT
--   FUNCTION (scalar) core.fn_IsHoliday (@OnDate DATE, @BranchId INT) RETURNS BIT
--   FUNCTION (scalar) core.fn_ListWithAnd (@List NVARCHAR(MAX)) RETURNS NVARCHAR(MAX)
--   FUNCTION (scalar) core.fn_MinutesToLeaveDays (@Minutes INT) RETURNS DECIMAL(6,2)
--   FUNCTION (scalar) core.fn_MinutesToLeaveDaysOn (@Minutes INT, @StandardMinutes INT) RETURNS DECIMAL(6,2)
--   FUNCTION (scalar) core.fn_RequestEmailBody (@RequestInstanceId INT, @Lang CHAR(2)) RETURNS NVARCHAR(MAX)
--   FUNCTION (scalar) core.fn_StandardDayMinutes () RETURNS INT
--   PROCEDURE core.usp_Currency_Delete (@CurrencyCode CHAR(3))
--   PROCEDURE core.usp_Currency_GetAll ()
--   PROCEDURE core.usp_Currency_Upsert (@CurrencyCode CHAR(3), @Name NVARCHAR(50), @DecimalPlaces INT)
--   PROCEDURE core.usp_Dashboard_Get (@UserId INT)
--   PROCEDURE core.usp_Email_GetBookingSenders (@EmailIds VARCHAR(MAX))
--   PROCEDURE core.usp_Email_GetPending ()
--   PROCEDURE core.usp_Email_MarkResult (@EmailId INT, @Ok BIT, @Error NVARCHAR(500))
--   PROCEDURE core.usp_Email_QueueClosedRequests ()
--   PROCEDURE core.usp_Email_QueueForRequest (@RequestInstanceId INT, @QueuedByUserId INT)
--   PROCEDURE core.usp_ExchangeRate_Add (@FromCurrency CHAR(3), @ToCurrency CHAR(3), @RateType VARCHAR(20), @EffectiveDate DATE, @Rate DECIMAL(28,12))
--   PROCEDURE core.usp_ExchangeRate_Create (@FromCurrency CHAR(3), @ToCurrency CHAR(3), @RateType VARCHAR(20), @EffectiveDate DATE, @Rate DECIMAL(18,4))
--   PROCEDURE core.usp_ExchangeRate_Delete (@ExchangeRateId INT)
--   PROCEDURE core.usp_ExchangeRate_GetAll ()
--   PROCEDURE core.usp_ExchangeRate_GetEffective (@FromCurrency CHAR(3), @ToCurrency CHAR(3), @RateType VARCHAR(20), @AsOf DATE)
--   PROCEDURE core.usp_ExchangeRate_SetRate (@ExchangeRateId INT, @Rate DECIMAL(28,12), @EffectiveDate DATE)
--   PROCEDURE core.usp_ExchangeRate_Update (@ExchangeRateId INT, @Rate DECIMAL(18,4), @EffectiveDate DATE)
--   PROCEDURE core.usp_Holiday_Delete (@HolidayId INT, @ActedByUserId INT)
--   PROCEDURE core.usp_Holiday_GetAll (@Year INT, @BranchId INT)
--   PROCEDURE core.usp_Holiday_RecomputeDays (@Date1 DATE, @Branch1 INT, @Date2 DATE, @Branch2 INT)
--   PROCEDURE core.usp_Holiday_RepriceLeave (@Date1 DATE, @Branch1 INT, @Date2 DATE, @Branch2 INT)
--   PROCEDURE core.usp_Holiday_Upsert (@HolidayId INT, @HolidayDate DATE, @Name NVARCHAR(100), @NameAr NVARCHAR(100), @IsPaid BIT, @BranchId INT, @ActedByUserId INT)
--   PROCEDURE core.usp_Notification_Add (@UserId INT, @Kind VARCHAR(30), @Title NVARCHAR(200), @Body NVARCHAR(400), @LinkPath NVARCHAR(200))
--   PROCEDURE core.usp_Notification_GetMine (@UserId INT, @UnreadOnly BIT)
--   PROCEDURE core.usp_Notification_MarkAllRead (@UserId INT)
--   PROCEDURE core.usp_Notification_MarkRead (@NotificationId BIGINT, @UserId INT)
--   PROCEDURE core.usp_Object_GetReferences (@Schema SYSNAME, @Table SYSNAME, @KeyColumn SYSNAME, @Id INT, @Summary NVARCHAR(MAX) OUTPUT, @ExcludeTables NVARCHAR(MAX))
--   PROCEDURE core.usp_PrepBook_Get (@IfNoneMatch VARCHAR(40))
--   PROCEDURE core.usp_PrepBook_GetScan (@Kind VARCHAR(10), @Number INT)
--   PROCEDURE core.usp_PrepBook_PutScan (@Kind VARCHAR(10), @Number INT, @Bytes VARBINARY(MAX))
--   PROCEDURE core.usp_PrepBook_Replace (@Json NVARCHAR(MAX), @ETag VARCHAR(40), @RecipeCount INT, @UploadedByUserId INT)
--   PROCEDURE core.usp_Setting_Get (@SettingKey VARCHAR(60))
--   PROCEDURE core.usp_Setting_GetAll ()
--   PROCEDURE core.usp_Setting_Upsert (@SettingKey VARCHAR(60), @SettingValue NVARCHAR(200), @DataType VARCHAR(60), @Description NVARCHAR(300), @ModifiedBy INT)
--   PROCEDURE core.usp_System_ResetTestData (@Confirm NVARCHAR(100), @ActedByUserId INT)


-- ############################################################################################################
-- SCHEMA dbo   (0 tables)
-- ############################################################################################################

-- ------------------------------------------------------------------------------------------------------------
-- TRIGGERS of schema dbo (0): name, table, events. No bodies.
--   (none)
-- VIEWS of schema dbo (0): name. No bodies.
--   (none)
-- ROUTINES of schema dbo (4): name, kind, parameters with types. No bodies.
--   PROCEDURE dbo.usp_Admin_PruneWorkflowVersions (@Execute BIT, @Renumber BIT)
--   PROCEDURE dbo.usp_Admin_RenumberIds (@Table NVARCHAR(300), @Execute BIT, @SkipColumns NVARCHAR(MAX))
--   PROCEDURE dbo.usp_Admin_RenumberUsers (@Execute BIT, @SkipColumns NVARCHAR(MAX))
--   PROCEDURE dbo.usp_Admin_ReseedIdentities (@Execute BIT)


-- ############################################################################################################
-- SCHEMA hr   (18 tables)
-- ############################################################################################################

-- ------------------------------------------------------------------------------------------------------------
-- hr.APPROVAL_TIER
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE hr.APPROVAL_TIER (
    TierNo                       INT NOT NULL,
    Name                         NVARCHAR(100) NOT NULL,
    NameAr                       NVARCHAR(100) NULL,
    MinBasicSalary               DECIMAL(18,2) NULL,
    MaxBasicSalary               DECIMAL(18,2) NULL,
    SalaryCurrency               CHAR(3) NULL,
    CONSTRAINT PK_APPROVAL_TIER PRIMARY KEY CLUSTERED (TierNo)
);

-- ------------------------------------------------------------------------------------------------------------
-- hr.BRANCH
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/core_hr_schema_and_procedures.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE hr.BRANCH (
    BranchId                     INT IDENTITY(1,1) NOT NULL,
    Name                         NVARCHAR(100) NOT NULL,
    IsActive                     BIT NOT NULL CONSTRAINT DF__BRANCH__IsActive__4C364F0E DEFAULT ((1)),
    ManagerEmployeeId            INT NULL,
    CONSTRAINT PK__BRANCH__A1682FC5BC6F7D0A PRIMARY KEY CLUSTERED (BranchId),
    CONSTRAINT FK_Branch_Manager FOREIGN KEY (ManagerEmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId)
);

-- ------------------------------------------------------------------------------------------------------------
-- hr.COMPONENT_TYPE
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/core_hr_schema_and_procedures.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE hr.COMPONENT_TYPE (
    ComponentTypeId              INT IDENTITY(1,1) NOT NULL,
    Name                         NVARCHAR(60) NOT NULL,
    Category                     VARCHAR(20) NOT NULL,
    Sign                         SMALLINT NOT NULL,
    IsStanding                   BIT NOT NULL CONSTRAINT DF_COMPONENT_TYPE_IsStanding DEFAULT ((1)),
    IsBasicSalary                BIT NOT NULL CONSTRAINT DF_COMPONENT_TYPE_IsBasicSalary DEFAULT ((0)),
    IsActive                     BIT NOT NULL CONSTRAINT DF_COMPONENT_TYPE_IsActive DEFAULT ((1)),   -- added by docs/70_ref_data_delete_rules.sql
    SystemCode                   VARCHAR(30) NULL,   -- added by docs/103_qa3_payroll.sql
    CONSTRAINT PK__COMPONEN__37B2DD86AA12C4F4 PRIMARY KEY CLUSTERED (ComponentTypeId)
);
CREATE UNIQUE NONCLUSTERED INDEX UX_COMPONENT_TYPE_SystemCode ON hr.COMPONENT_TYPE (SystemCode) WHERE ([SystemCode] IS NOT NULL);   -- named in docs/103_qa3_payroll.sql

-- ------------------------------------------------------------------------------------------------------------
-- hr.DEPARTMENT
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/core_hr_schema_and_procedures.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE hr.DEPARTMENT (
    DepartmentId                 INT IDENTITY(1,1) NOT NULL,
    Name                         NVARCHAR(100) NOT NULL,
    IsActive                     BIT NOT NULL CONSTRAINT DF__DEPARTMEN__IsAct__4F12BBB9 DEFAULT ((1)),
    CONSTRAINT PK__DEPARTME__B2079BED14C9C0EB PRIMARY KEY CLUSTERED (DepartmentId)
);

-- ------------------------------------------------------------------------------------------------------------
-- hr.DOCUMENT
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/core_hr_schema_and_procedures.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE hr.DOCUMENT (
    DocumentId                   INT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    FileName                     NVARCHAR(255) NOT NULL,
    StoragePath                  NVARCHAR(500) NOT NULL,
    ContentType                  NVARCHAR(100) NOT NULL,
    SizeBytes                    BIGINT NOT NULL,
    UploadedUtc                  DATETIME2(7) NOT NULL CONSTRAINT DF__DOCUMENT__Upload__67DE6983 DEFAULT (sysutcdatetime()),
    CONSTRAINT PK__DOCUMENT__1ABEEF0F7013976D PRIMARY KEY CLUSTERED (DocumentId),
    CONSTRAINT FK__DOCUMENT__Employ__66EA454A FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId)
);

-- ------------------------------------------------------------------------------------------------------------
-- hr.EMPLOYEE
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/core_hr_schema_and_procedures.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE hr.EMPLOYEE (
    EmployeeId                   INT IDENTITY(1,1) NOT NULL,
    UserId                       INT NULL,
    BranchId                     INT NOT NULL,
    DepartmentId                 INT NOT NULL,
    PositionId                   INT NOT NULL,
    FullName                     NVARCHAR(150) NOT NULL,
    NationalId                   VARCHAR(50) NULL,
    NssfNumber                   VARCHAR(50) NULL,
    HireDate                     DATE NOT NULL,
    TerminationDate              DATE NULL,
    IsDeleted                    BIT NOT NULL CONSTRAINT DF__EMPLOYEE__IsDele__5A846E65 DEFAULT ((0)),
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF__EMPLOYEE__Create__5B78929E DEFAULT (sysutcdatetime()),
    CreatedBy                    INT NULL,
    ModifiedAt                   DATETIME2(7) NULL,
    ModifiedBy                   INT NULL,
    PreferredLanguage            CHAR(2) NOT NULL CONSTRAINT DF_EMPLOYEE_PreferredLanguage DEFAULT ('en'),
    ReportsToEmployeeId          INT NULL,
    ApprovalTier                 INT NOT NULL CONSTRAINT DF_Employee_ApprovalTier DEFAULT ([hr].[fn_ApprovalTier_Lowest]()),
    Email                        NVARCHAR(150) NULL,   -- added by docs/51_email_notifications.sql
    PhoneNumber                  VARCHAR(30) NULL,   -- added by docs/51_email_notifications.sql
    GoogleSignInBlocked          BIT NOT NULL CONSTRAINT DF_Employee_GoogleSignInBlocked DEFAULT ((0)),   -- added by docs/97_google_signin_gate.sql
    IsExempt                     BIT NOT NULL CONSTRAINT DF_EMPLOYEE_IsExempt DEFAULT ((0)),   -- added by docs/124_owner_exemption.sql
    CONSTRAINT PK__EMPLOYEE__7AD04F118DEA3E1C PRIMARY KEY CLUSTERED (EmployeeId),
    CONSTRAINT FK__EMPLOYEE__Branch__57A801BA FOREIGN KEY (BranchId) REFERENCES hr.BRANCH (BranchId),
    CONSTRAINT FK__EMPLOYEE__Depart__589C25F3 FOREIGN KEY (DepartmentId) REFERENCES hr.DEPARTMENT (DepartmentId),
    CONSTRAINT FK__EMPLOYEE__Positi__59904A2C FOREIGN KEY (PositionId) REFERENCES hr.POSITION (PositionId),
    CONSTRAINT FK__EMPLOYEE__UserId__56B3DD81 FOREIGN KEY (UserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_EMPLOYEE_ReportsTo FOREIGN KEY (ReportsToEmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId)
);
CREATE UNIQUE NONCLUSTERED INDEX UQ_Employee_UserId ON hr.EMPLOYEE (UserId) WHERE ([UserId] IS NOT NULL);

-- ------------------------------------------------------------------------------------------------------------
-- hr.EMPLOYEE_BRANCH_HISTORY
-- provenance: created by docs/82_qa2_foundation.sql : exact
CREATE TABLE hr.EMPLOYEE_BRANCH_HISTORY (
    EmployeeBranchHistoryId      INT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    BranchId                     INT NOT NULL,
    EffectiveFrom                DATE NOT NULL,
    Note                         NVARCHAR(300) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_EBH_CreatedAt DEFAULT (sysutcdatetime()),
    CreatedBy                    INT NULL,
    CONSTRAINT PK_EMPLOYEE_BRANCH_HISTORY PRIMARY KEY CLUSTERED (EmployeeBranchHistoryId),
    CONSTRAINT UQ_EBH_Employee_From UNIQUE NONCLUSTERED (EmployeeId, EffectiveFrom),
    CONSTRAINT FK_EBH_Branch FOREIGN KEY (BranchId) REFERENCES hr.BRANCH (BranchId),
    CONSTRAINT FK_EBH_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId)
);

-- ------------------------------------------------------------------------------------------------------------
-- hr.EMPLOYEE_EXEMPT_LOG
-- provenance: created by docs/124_owner_exemption.sql : exact
CREATE TABLE hr.EMPLOYEE_EXEMPT_LOG (
    ExemptLogId                  INT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    IsExempt                     BIT NOT NULL,
    ChangedAtUtc                 DATETIME2(0) NOT NULL CONSTRAINT DF_EMPLOYEE_EXEMPT_LOG_At DEFAULT (sysutcdatetime()),
    ChangedByUserId              INT NULL,
    Note                         NVARCHAR(400) NULL,
    RosterDaysRemoved            INT NOT NULL CONSTRAINT DF_EMPLOYEE_EXEMPT_LOG_Roster DEFAULT ((0)),
    AttendanceDaysRemoved        INT NOT NULL CONSTRAINT DF_EMPLOYEE_EXEMPT_LOG_Days DEFAULT ((0)),
    RequestsClosed               INT NOT NULL CONSTRAINT DF_EMPLOYEE_EXEMPT_LOG_Requests DEFAULT ((0)),
    PayslipsRemoved              INT NOT NULL CONSTRAINT DF_EMPLOYEE_EXEMPT_LOG_Payslips DEFAULT ((0)),
    CONSTRAINT PK_EMPLOYEE_EXEMPT_LOG PRIMARY KEY CLUSTERED (ExemptLogId)
);
CREATE NONCLUSTERED INDEX IX_EMPLOYEE_EXEMPT_LOG_Employee ON hr.EMPLOYEE_EXEMPT_LOG (EmployeeId, ExemptLogId DESC);

-- ------------------------------------------------------------------------------------------------------------
-- hr.EMPLOYEE_TERMINATION_EFFECT
-- provenance: created by docs/106_qa3_webhr.sql : exact
CREATE TABLE hr.EMPLOYEE_TERMINATION_EFFECT (
    EmployeeTerminationEffectId  INT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    TerminationDate              DATE NOT NULL,
    Effect                       VARCHAR(30) NOT NULL,
    Detail                       NVARCHAR(400) NULL,
    AppliedAt                    DATETIME2(0) NOT NULL CONSTRAINT DF_EmpTermEffect_AppliedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_EMPLOYEE_TERMINATION_EFFECT PRIMARY KEY CLUSTERED (EmployeeTerminationEffectId),
    CONSTRAINT FK_EmpTermEffect_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT CK_EmpTermEffect_Effect CHECK ([Effect]='OpenRequests' OR [Effect]='StepsWaiting' OR [Effect]='PinMappingRemoved' OR [Effect]='BranchManagerCleared' OR [Effect]='UserKept' OR [Effect]='UserDisabled' OR [Effect]='Applied')
);
CREATE UNIQUE NONCLUSTERED INDEX UX_EmpTermEffect_Applied ON hr.EMPLOYEE_TERMINATION_EFFECT (EmployeeId, TerminationDate) WHERE ([Effect]='Applied');

-- ------------------------------------------------------------------------------------------------------------
-- hr.LEAVE_ACCRUAL_TIER
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE hr.LEAVE_ACCRUAL_TIER (
    LeaveTypeId                  INT NOT NULL,
    MinServiceYears              INT NOT NULL,
    AnnualDays                   DECIMAL(5,1) NOT NULL,
    CONSTRAINT PK_LEAVE_ACCRUAL_TIER PRIMARY KEY CLUSTERED (LeaveTypeId, MinServiceYears),
    CONSTRAINT FK_LEAVE_ACCRUAL_TIER_LeaveType FOREIGN KEY (LeaveTypeId) REFERENCES hr.LEAVE_TYPE (LeaveTypeId)
);

-- ------------------------------------------------------------------------------------------------------------
-- hr.LEAVE_LEDGER
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/core_hr_schema_and_procedures.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE hr.LEAVE_LEDGER (
    LeaveLedgerId                INT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    LeaveTypeId                  INT NOT NULL,
    PeriodYearMonth              CHAR(7) NOT NULL,
    MovementType                 VARCHAR(20) NOT NULL,
    LeaveRequestId               INT NULL,
    Days                         DECIMAL(6,2) NOT NULL,
    EffectiveDate                DATE NOT NULL,
    Note                         NVARCHAR(200) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF__LEAVE_LED__Creat__6CA31EA0 DEFAULT (sysutcdatetime()),
    CreatedBy                    INT NULL,
    SourceType                   VARCHAR(30) NULL,
    SourceRef                    INT NULL,
    CONSTRAINT PK__LEAVE_LE__FE9D2887540B6C32 PRIMARY KEY CLUSTERED (LeaveLedgerId),
    CONSTRAINT FK__LEAVE_LED__Emplo__6ABAD62E FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK__LEAVE_LED__Leave__6BAEFA67 FOREIGN KEY (LeaveTypeId) REFERENCES hr.LEAVE_TYPE (LeaveTypeId)
);
CREATE NONCLUSTERED INDEX IX_LeaveLedger_Source ON hr.LEAVE_LEDGER (SourceType, SourceRef);

-- ------------------------------------------------------------------------------------------------------------
-- hr.LEAVE_PAY_TIER
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE hr.LEAVE_PAY_TIER (
    LeaveTypeId                  INT NOT NULL,
    MinServiceYears              INT NOT NULL,
    FullPayDays                  INT NOT NULL,
    HalfPayDays                  INT NOT NULL,
    CONSTRAINT PK_LEAVE_PAY_TIER PRIMARY KEY CLUSTERED (LeaveTypeId, MinServiceYears),
    CONSTRAINT FK_LEAVE_PAY_TIER_LeaveType FOREIGN KEY (LeaveTypeId) REFERENCES hr.LEAVE_TYPE (LeaveTypeId)
);

-- ------------------------------------------------------------------------------------------------------------
-- hr.LEAVE_RELATION_ENTITLEMENT
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE hr.LEAVE_RELATION_ENTITLEMENT (
    LeaveTypeId                  INT NOT NULL,
    Relation                     NVARCHAR(30) NOT NULL,
    Days                         DECIMAL(5,1) NOT NULL,
    CONSTRAINT PK_LEAVE_RELATION_ENTITLEMENT PRIMARY KEY CLUSTERED (LeaveTypeId, Relation),
    CONSTRAINT FK_LEAVE_RELATION_ENTITLEMENT_LeaveType FOREIGN KEY (LeaveTypeId) REFERENCES hr.LEAVE_TYPE (LeaveTypeId)
);

-- ------------------------------------------------------------------------------------------------------------
-- hr.LEAVE_TYPE
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/core_hr_schema_and_procedures.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE hr.LEAVE_TYPE (
    LeaveTypeId                  INT IDENTITY(1,1) NOT NULL,
    Name                         NVARCHAR(60) NOT NULL,
    IsPaid                       BIT NOT NULL,
    CarryOver                    BIT NOT NULL CONSTRAINT DF__LEAVE_TYP__Carry__5F492382 DEFAULT ((0)),
    RequiresCertificate          BIT NOT NULL CONSTRAINT DF_LEAVE_TYPE_RequiresCertificate DEFAULT ((0)),
    MinServiceMonthsToUse        INT NOT NULL CONSTRAINT DF_LEAVE_TYPE_MinServiceMonthsToUse DEFAULT ((0)),
    NoticePreferredDays          INT NOT NULL CONSTRAINT DF_LEAVE_TYPE_NoticePreferredDays DEFAULT ((0)),
    FixedEntitlementDays         DECIMAL(5,1) NULL,
    IsDiscretionary              BIT NOT NULL CONSTRAINT DF_LEAVE_TYPE_IsDiscretionary DEFAULT ((0)),
    IsActive                     BIT NOT NULL CONSTRAINT DF_LEAVE_TYPE_IsActive DEFAULT ((1)),   -- added by docs/70_ref_data_delete_rules.sql
    CONSTRAINT PK__LEAVE_TY__43BE8F14E03B9016 PRIMARY KEY CLUSTERED (LeaveTypeId)
);

-- ------------------------------------------------------------------------------------------------------------
-- hr.NSSF_RATE
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE hr.NSSF_RATE (
    NssfRateId                   INT IDENTITY(1,1) NOT NULL,
    Scheme                       NVARCHAR(100) NOT NULL,
    EmployeeRate                 DECIMAL(9,6) NOT NULL,
    EmployerRate                 DECIMAL(9,6) NOT NULL,
    IsCeilinged                  BIT NOT NULL CONSTRAINT DF_NSSF_RATE_IsCeilinged DEFAULT ((0)),
    CeilingAmount                DECIMAL(18,2) NULL,
    EffectiveFrom                DATE NOT NULL,
    EffectiveTo                  DATE NULL,
    Note                         NVARCHAR(300) NULL,
    CONSTRAINT PK_NSSF_RATE PRIMARY KEY CLUSTERED (NssfRateId)
);

-- ------------------------------------------------------------------------------------------------------------
-- hr.POSITION
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/core_hr_schema_and_procedures.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE hr.POSITION (
    PositionId                   INT IDENTITY(1,1) NOT NULL,
    Title                        NVARCHAR(100) NOT NULL,
    IsActive                     BIT NOT NULL CONSTRAINT DF__POSITION__IsActi__51EF2864 DEFAULT ((1)),
    CONSTRAINT PK__POSITION__60BB9A7934A6508C PRIMARY KEY CLUSTERED (PositionId)
);

-- ------------------------------------------------------------------------------------------------------------
-- hr.SALARY_COMPONENT
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/core_hr_schema_and_procedures.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE hr.SALARY_COMPONENT (
    SalaryComponentId            INT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    ComponentTypeId              INT NOT NULL,
    Amount                       DECIMAL(18,2) NOT NULL,
    CurrencyCode                 CHAR(3) NOT NULL,
    EffectiveFrom                DATE NOT NULL,
    EffectiveTo                  DATE NULL,
    CONSTRAINT PK__SALARY_C__0293EF41F15A12FC PRIMARY KEY CLUSTERED (SalaryComponentId),
    CONSTRAINT FK__SALARY_CO__Compo__6319B466 FOREIGN KEY (ComponentTypeId) REFERENCES hr.COMPONENT_TYPE (ComponentTypeId),
    CONSTRAINT FK__SALARY_CO__Curre__640DD89F FOREIGN KEY (CurrencyCode) REFERENCES core.CURRENCY (CurrencyCode),
    CONSTRAINT FK__SALARY_CO__Emplo__6225902D FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId)
);

-- ------------------------------------------------------------------------------------------------------------
-- hr.TAX_BRACKET
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE hr.TAX_BRACKET (
    TaxBracketId                 INT IDENTITY(1,1) NOT NULL,
    MinAnnual                    DECIMAL(18,2) NOT NULL,
    MaxAnnual                    DECIMAL(18,2) NULL,
    Rate                         DECIMAL(9,6) NOT NULL,
    CurrencyCode                 CHAR(3) NOT NULL,
    EffectiveFrom                DATE NOT NULL,
    EffectiveTo                  DATE NULL,
    Note                         NVARCHAR(300) NULL,
    CONSTRAINT PK_TAX_BRACKET PRIMARY KEY CLUSTERED (TaxBracketId)
);

-- ------------------------------------------------------------------------------------------------------------
-- TRIGGERS of schema hr (5): name, table, events. No bodies.
--   TRIGGER hr.tr_EMPLOYEE_EXEMPT_LOG_KeepForever ON hr.EMPLOYEE_EXEMPT_LOG INSTEAD OF UPDATE, DELETE
--   TRIGGER hr.trg_Employee_Hierarchy ON hr.EMPLOYEE AFTER INSERT, UPDATE
--   TRIGGER hr.trg_NssfRate_OneVersion ON hr.NSSF_RATE AFTER INSERT, UPDATE
--   TRIGGER hr.trg_SalaryComponent_TierBand ON hr.SALARY_COMPONENT AFTER INSERT, UPDATE
--   TRIGGER hr.trg_TaxBracket_OneVersion ON hr.TAX_BRACKET AFTER INSERT, UPDATE
-- VIEWS of schema hr (1): name. No bodies.
--   VIEW hr.vw_LEAVE_BALANCE
-- ROUTINES of schema hr (109): name, kind, parameters with types. No bodies.
--   FUNCTION (scalar) hr.fn_ApprovalTier_Lowest () RETURNS INT
--   FUNCTION (scalar) hr.fn_Branch_ActivePeople (@BranchId INT, @Today DATE) RETURNS INT
--   FUNCTION (inline table) hr.fn_CallerScope (@CallerUserId INT) RETURNS TABLE
--   FUNCTION (scalar) hr.fn_EmployeeBranchOn (@EmployeeId INT, @OnDate DATE) RETURNS INT
--   FUNCTION (scalar) hr.fn_GetAnnualEntitlement (@EmployeeId INT, @LeaveTypeId INT, @AsOfDate DATE) RETURNS DECIMAL(5,1)
--   FUNCTION (scalar) hr.fn_GetLineManager (@EmployeeId INT, @Levels INT) RETURNS INT
--   FUNCTION (table) hr.fn_LeaveDays (@EmployeeId INT, @FromDate DATE, @ToDate DATE) RETURNS TABLE
--   FUNCTION (scalar) hr.fn_LeaveFirstPaidMonth (@EmployeeId INT, @FromDate DATE, @ToDate DATE) RETURNS CHAR(7)
--   FUNCTION (table) hr.fn_LeaveRequestDays (@LeaveRequestId INT, @Fresh BIT) RETURNS TABLE
--   FUNCTION (scalar) hr.fn_LeaveWorkingDays (@EmployeeId INT, @FromDate DATE, @ToDate DATE) RETURNS NUMERIC(20,1)
--   PROCEDURE hr.usp_ApprovalTier_Create (@TierNo INT, @Name NVARCHAR(100), @NameAr NVARCHAR(100))
--   PROCEDURE hr.usp_ApprovalTier_Delete (@TierNo INT)
--   PROCEDURE hr.usp_ApprovalTier_GetAll ()
--   PROCEDURE hr.usp_ApprovalTier_SetName (@TierNo INT, @Name NVARCHAR(100), @NameAr NVARCHAR(100))
--   PROCEDURE hr.usp_ApprovalTier_SetSalaryRange (@TierNo INT, @MinBasicSalary DECIMAL(18,2), @MaxBasicSalary DECIMAL(18,2), @SalaryCurrency VARCHAR(10))
--   PROCEDURE hr.usp_Branch_Create (@Name NVARCHAR(100))
--   PROCEDURE hr.usp_Branch_Delete (@BranchId INT)
--   PROCEDURE hr.usp_Branch_GetAll ()
--   PROCEDURE hr.usp_Branch_GetAllWithManager ()
--   PROCEDURE hr.usp_Branch_SetActive (@BranchId INT, @IsActive BIT)
--   PROCEDURE hr.usp_Branch_SetManager (@BranchId INT, @ManagerEmployeeId INT, @ModifiedBy INT)
--   PROCEDURE hr.usp_Branch_Update (@BranchId INT, @Name NVARCHAR(100), @IsActive BIT)
--   PROCEDURE hr.usp_ComponentType_Create (@Name NVARCHAR(60), @Category VARCHAR(20), @Sign SMALLINT, @IsActive BIT)
--   PROCEDURE hr.usp_ComponentType_Delete (@ComponentTypeId INT)
--   PROCEDURE hr.usp_ComponentType_GetAll ()
--   PROCEDURE hr.usp_ComponentType_SetActive (@ComponentTypeId INT, @IsActive BIT)
--   PROCEDURE hr.usp_ComponentType_Update (@ComponentTypeId INT, @Name NVARCHAR(60), @Category VARCHAR(20), @Sign SMALLINT, @IsActive BIT)
--   PROCEDURE hr.usp_Department_Create (@Name NVARCHAR(100))
--   PROCEDURE hr.usp_Department_Delete (@DepartmentId INT)
--   PROCEDURE hr.usp_Department_GetAll ()
--   PROCEDURE hr.usp_Department_SetActive (@DepartmentId INT, @IsActive BIT)
--   PROCEDURE hr.usp_Department_Update (@DepartmentId INT, @Name NVARCHAR(100), @IsActive BIT)
--   PROCEDURE hr.usp_Document_Create (@EmployeeId INT, @FileName NVARCHAR(255), @StoragePath NVARCHAR(500), @ContentType NVARCHAR(100), @SizeBytes BIGINT)
--   PROCEDURE hr.usp_Document_Delete (@DocumentId INT)
--   PROCEDURE hr.usp_Document_GetByEmployee (@EmployeeId INT)
--   PROCEDURE hr.usp_Document_GetById (@DocumentId INT)
--   PROCEDURE hr.usp_Employee_ApplyDueTerminations (@AsOfDate DATE)
--   PROCEDURE hr.usp_Employee_Create (@UserId INT, @BranchId INT, @DepartmentId INT, @PositionId INT, @FullName NVARCHAR(150), @NationalId VARCHAR(50), @NssfNumber VARCHAR(50), @HireDate DATE, @CreatedBy INT, @Email NVARCHAR(150), @PhoneNumber VARCHAR(30), @PreferredLanguage CHAR(2), @ApprovalTier INT)
--   PROCEDURE hr.usp_Employee_GetAll (@CallerUserId INT)
--   PROCEDURE hr.usp_Employee_GetByUserId (@UserId INT)
--   PROCEDURE hr.usp_Employee_GetExemptHistory (@EmployeeId INT)
--   PROCEDURE hr.usp_Employee_GetExemptIds ()
--   PROCEDURE hr.usp_Employee_GetExemptPins ()
--   PROCEDURE hr.usp_Employee_GetLoginStatus (@OnlyMissing BIT)
--   PROCEDURE hr.usp_Employee_GetOrgTree ()
--   PROCEDURE hr.usp_Employee_GetProfile (@EmployeeId INT)
--   PROCEDURE hr.usp_Employee_GetReportingLine (@EmployeeId INT)
--   PROCEDURE hr.usp_Employee_GetSwapCounterparts (@EmployeeId INT, @CallerUserId INT)
--   PROCEDURE hr.usp_Employee_LinkUser (@EmployeeId INT, @UserId INT, @ActedBy INT)
--   PROCEDURE hr.usp_Employee_SetApprovalTier (@EmployeeId INT, @ApprovalTier INT)
--   PROCEDURE hr.usp_Employee_SetExempt (@EmployeeId INT, @IsExempt BIT, @CallerUserId INT, @Note NVARCHAR(400))
--   PROCEDURE hr.usp_Employee_SetReportsTo (@EmployeeId INT, @ReportsToEmployeeId INT)
--   PROCEDURE hr.usp_Employee_SoftDelete (@EmployeeId INT, @ModifiedBy INT)
--   PROCEDURE hr.usp_Employee_UnlinkUser (@EmployeeId INT, @ActedBy INT)
--   PROCEDURE hr.usp_Employee_Update (@EmployeeId INT, @BranchId INT, @DepartmentId INT, @PositionId INT, @FullName NVARCHAR(150), @NationalId VARCHAR(50), @NssfNumber VARCHAR(50), @HireDate DATE, @TerminationDate DATE, @ModifiedBy INT, @Email NVARCHAR(150), @PhoneNumber VARCHAR(30), @PreferredLanguage CHAR(2), @BranchEffectiveFrom DATE)
--   PROCEDURE hr.usp_EmployeeBranch_ApplyDue ()
--   PROCEDURE hr.usp_EmployeeBranchHistory_CancelFuture (@EmployeeBranchHistoryId INT, @ActedByUserId INT)
--   PROCEDURE hr.usp_EmployeeBranchHistory_Get (@EmployeeId INT)
--   PROCEDURE hr.usp_Leave_CountWorkingDays (@EmployeeId INT, @LeaveTypeId INT, @FromDate DATE, @ToDate DATE, @HalfDay CHAR(2))
--   PROCEDURE hr.usp_Leave_GetBalance (@EmployeeId INT, @LeaveTypeId INT)
--   PROCEDURE hr.usp_Leave_GetBalanceByYear (@EmployeeId INT, @Year INT)
--   PROCEDURE hr.usp_LeaveAccrualTier_Delete (@LeaveTypeId INT, @MinServiceYears INT)
--   PROCEDURE hr.usp_LeaveAccrualTier_Set (@LeaveTypeId INT, @MinServiceYears INT, @AnnualDays DECIMAL(5,1))
--   PROCEDURE hr.usp_LeaveBalance_Get (@EmployeeId INT, @PeriodYearMonth CHAR(7))
--   PROCEDURE hr.usp_LeaveCarryOver_Expire (@AsOfDate DATE, @ExpiresOn VARCHAR(5), @EmployeeId INT, @ActedByUserId INT, @Problem NVARCHAR(300) OUTPUT)
--   PROCEDURE hr.usp_LeaveLedger_Delete (@LeaveLedgerId INT)
--   PROCEDURE hr.usp_LeaveLedger_GetByEmployee (@EmployeeId INT, @PeriodYearMonth CHAR(7))
--   PROCEDURE hr.usp_LeaveLedger_GetDaysInRange (@FromDate DATE, @ToDate DATE)
--   PROCEDURE hr.usp_LeaveLedger_PostMovement (@EmployeeId INT, @LeaveTypeId INT, @MovementType VARCHAR(20), @Days DECIMAL(6,2), @EffectiveDate DATE, @LeaveRequestId INT, @Note NVARCHAR(200), @CreatedBy INT, @SourceType VARCHAR(30), @SourceRef INT, @Quiet BIT)
--   PROCEDURE hr.usp_LeaveLedger_PostRequest (@RequestInstanceId INT, @ActorUserId INT, @UsageNote NVARCHAR(300))
--   PROCEDURE hr.usp_LeaveLedger_Reprice (@EmployeeId INT, @FromDate DATE, @ToDate DATE)
--   PROCEDURE hr.usp_LeavePayTier_Delete (@LeaveTypeId INT, @MinServiceYears INT)
--   PROCEDURE hr.usp_LeavePayTier_Set (@LeaveTypeId INT, @MinServiceYears INT, @FullPayDays INT, @HalfPayDays INT)
--   PROCEDURE hr.usp_LeavePolicy_GetAll ()
--   PROCEDURE hr.usp_LeaveRelation_Delete (@LeaveTypeId INT, @Relation NVARCHAR(30))
--   PROCEDURE hr.usp_LeaveRelation_Set (@LeaveTypeId INT, @Relation NVARCHAR(30), @Days DECIMAL(5,1))
--   PROCEDURE hr.usp_LeaveRelationEntitlement_GetAll ()
--   PROCEDURE hr.usp_LeaveType_Create (@Name NVARCHAR(60), @IsPaid BIT, @AccrualPerMonth DECIMAL(5,2), @CarryOver BIT)
--   PROCEDURE hr.usp_LeaveType_Delete (@LeaveTypeId INT)
--   PROCEDURE hr.usp_LeaveType_GetAll ()
--   PROCEDURE hr.usp_LeaveType_SetActive (@LeaveTypeId INT, @IsActive BIT)
--   PROCEDURE hr.usp_LeaveType_Update (@LeaveTypeId INT, @Name NVARCHAR(60), @IsPaid BIT, @AccrualPerMonth DECIMAL(5,2), @CarryOver BIT)
--   PROCEDURE hr.usp_LeaveType_Upsert (@LeaveTypeId INT, @Name NVARCHAR(60), @IsPaid BIT, @CarryOver BIT, @RequiresCertificate BIT, @MinServiceMonthsToUse INT, @NoticePreferredDays INT, @FixedEntitlementDays DECIMAL(5,1), @IsDiscretionary BIT, @IsActive BIT)
--   PROCEDURE hr.usp_LeaveYear_Open (@Year INT, @ActedByUserId INT, @EmployeeId INT, @CarryOverMaxDays DECIMAL(6,2))
--   PROCEDURE hr.usp_LeaveYear_Undo (@Year INT, @ActedByUserId INT, @EmployeeId INT)
--   PROCEDURE hr.usp_NssfRate_Create (@Scheme NVARCHAR(100), @EmployeeRate DECIMAL(9,6), @EmployerRate DECIMAL(9,6), @IsCeilinged BIT, @CeilingAmount DECIMAL(18,2), @EffectiveFrom DATE, @EffectiveTo DATE, @Note NVARCHAR(300))
--   PROCEDURE hr.usp_NssfRate_GetAll ()
--   PROCEDURE hr.usp_NssfRate_Update (@NssfRateId INT, @Scheme NVARCHAR(100), @EmployeeRate DECIMAL(9,6), @EmployerRate DECIMAL(9,6), @IsCeilinged BIT, @CeilingAmount DECIMAL(18,2), @EffectiveFrom DATE, @EffectiveTo DATE, @Note NVARCHAR(300))
--   PROCEDURE hr.usp_Org_GetMaxDepth ()
--   PROCEDURE hr.usp_Position_Create (@Title NVARCHAR(100))
--   PROCEDURE hr.usp_Position_Delete (@PositionId INT)
--   PROCEDURE hr.usp_Position_GetAll ()
--   PROCEDURE hr.usp_Position_SetActive (@PositionId INT, @IsActive BIT)
--   PROCEDURE hr.usp_Position_Update (@PositionId INT, @Title NVARCHAR(100), @IsActive BIT)
--   PROCEDURE hr.usp_SalaryComponent_Create (@EmployeeId INT, @ComponentTypeId INT, @Amount DECIMAL(18,2), @CurrencyCode CHAR(3), @EffectiveFrom DATE, @EffectiveTo DATE)
--   PROCEDURE hr.usp_SalaryComponent_Delete (@SalaryComponentId INT)
--   PROCEDURE hr.usp_SalaryComponent_End (@SalaryComponentId INT, @EffectiveTo DATE, @ActedByUserId INT)
--   PROCEDURE hr.usp_SalaryComponent_GetByEmployee (@EmployeeId INT)
--   PROCEDURE hr.usp_SalaryComponent_GetForEmployee (@EmployeeId INT)
--   PROCEDURE hr.usp_SalaryComponent_Set (@EmployeeId INT, @ComponentTypeId INT, @Amount DECIMAL(18,2), @CurrencyCode CHAR(3), @EffectiveFrom DATE, @ActedByUserId INT)
--   PROCEDURE hr.usp_SalaryComponent_Update (@SalaryComponentId INT, @Amount DECIMAL(18,2), @CurrencyCode CHAR(3), @EffectiveFrom DATE, @EffectiveTo DATE)
--   PROCEDURE hr.usp_Scope_CallerEmployees (@CallerUserId INT, @FromDate DATE, @ToDate DATE)
--   PROCEDURE hr.usp_Scope_CallerSees (@CallerUserId INT, @EmployeeId INT, @AttendanceId BIGINT, @DocumentId INT)
--   PROCEDURE hr.usp_Separation_GetContext (@EmployeeId INT, @LastWorkingDate DATE, @NoticeGivenDate DATE)
--   PROCEDURE hr.usp_TaxBracket_Create (@MinAnnual DECIMAL(18,2), @MaxAnnual DECIMAL(18,2), @Rate DECIMAL(9,6), @CurrencyCode VARCHAR(10), @EffectiveFrom DATE, @EffectiveTo DATE, @Note NVARCHAR(300))
--   PROCEDURE hr.usp_TaxBracket_Delete (@TaxBracketId INT)
--   PROCEDURE hr.usp_TaxBracket_GetAll ()
--   PROCEDURE hr.usp_TaxBracket_Update (@TaxBracketId INT, @MinAnnual DECIMAL(18,2), @MaxAnnual DECIMAL(18,2), @Rate DECIMAL(9,6), @CurrencyCode VARCHAR(10), @EffectiveFrom DATE, @EffectiveTo DATE, @Note NVARCHAR(300))
--   PROCEDURE hr.usp_User_GetUnlinked ()


-- ############################################################################################################
-- SCHEMA payroll   (16 tables)
-- ############################################################################################################

-- ------------------------------------------------------------------------------------------------------------
-- payroll.PAYROLL_ADJUSTMENT
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE payroll.PAYROLL_ADJUSTMENT (
    PayrollAdjustmentId          INT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    ComponentTypeId              INT NOT NULL,
    Amount                       DECIMAL(18,2) NOT NULL,
    CurrencyCode                 CHAR(3) NOT NULL,
    TargetPeriod                 CHAR(7) NOT NULL,
    CorrectsRunId                INT NULL,
    Reason                       NVARCHAR(300) NOT NULL,
    AppliedToPayslipId           INT NULL,
    CreatedByUserId              INT NOT NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_PAYROLL_ADJUSTMENT_CreatedAt DEFAULT (sysutcdatetime()),
    RequestInstanceId            INT NULL,
    CONSTRAINT PK_PAYROLL_ADJUSTMENT PRIMARY KEY CLUSTERED (PayrollAdjustmentId),
    CONSTRAINT FK_PAYROLL_ADJUSTMENT_AppliedToPayslip FOREIGN KEY (AppliedToPayslipId) REFERENCES payroll.PAYSLIP (PayslipId),
    CONSTRAINT FK_PAYROLL_ADJUSTMENT_ComponentType FOREIGN KEY (ComponentTypeId) REFERENCES hr.COMPONENT_TYPE (ComponentTypeId),
    CONSTRAINT FK_PAYROLL_ADJUSTMENT_CorrectsRun FOREIGN KEY (CorrectsRunId) REFERENCES payroll.PAYROLL_RUN (PayrollRunId),
    CONSTRAINT FK_PAYROLL_ADJUSTMENT_CreatedByUser FOREIGN KEY (CreatedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_PAYROLL_ADJUSTMENT_Currency FOREIGN KEY (CurrencyCode) REFERENCES core.CURRENCY (CurrencyCode),
    CONSTRAINT FK_PAYROLL_ADJUSTMENT_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK_PAYROLL_ADJUSTMENT_RequestInstance FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId)
);

-- ------------------------------------------------------------------------------------------------------------
-- payroll.PAYROLL_EDIT_LOG
-- provenance: created by docs/128_pay_basis_and_line_edits.sql : exact
CREATE TABLE payroll.PAYROLL_EDIT_LOG (
    EditLogId                    INT IDENTITY(1,1) NOT NULL,
    PayrollRunId                 INT NOT NULL,
    EmployeeId                   INT NULL,
    Kind                         VARCHAR(12) NOT NULL,
    Action                       VARCHAR(12) NOT NULL,
    LineEditId                   INT NULL,
    ComponentTypeId              INT NULL,
    ComponentName                NVARCHAR(120) NULL,
    SourceType                   VARCHAR(20) NULL,
    SourceId                     INT NULL,
    CurrencyCode                 CHAR(3) NULL,
    OldAmount                    DECIMAL(18,2) NULL,
    NewAmount                    DECIMAL(18,2) NULL,
    OldBasis                     VARCHAR(12) NULL,
    NewBasis                     VARCHAR(12) NULL,
    Reason                       NVARCHAR(400) NOT NULL,
    ActedByUserId                INT NULL,
    ActedAtUtc                   DATETIME2(7) NOT NULL CONSTRAINT DF_PAYROLL_EDIT_LOG_At DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_PAYROLL_EDIT_LOG PRIMARY KEY CLUSTERED (EditLogId),
    CONSTRAINT FK_PAYROLL_EDIT_LOG_Run FOREIGN KEY (PayrollRunId) REFERENCES payroll.PAYROLL_RUN (PayrollRunId) ON DELETE CASCADE,
    CONSTRAINT CK_PAYROLL_EDIT_LOG_Action CHECK ([Action]='Reverted' OR [Action]='Removed' OR [Action]='Changed' OR [Action]='Added' OR [Action]='Confirmed' OR [Action]='Edited' OR [Action]='Cleared' OR [Action]='Set'),
    CONSTRAINT CK_PAYROLL_EDIT_LOG_Kind CHECK ([Kind]='Line' OR [Kind]='EmpBasis' OR [Kind]='RunBasis')
);
CREATE NONCLUSTERED INDEX IX_PAYROLL_EDIT_LOG_Run ON payroll.PAYROLL_EDIT_LOG (PayrollRunId, ActedAtUtc);

-- ------------------------------------------------------------------------------------------------------------
-- payroll.PAYROLL_RUN
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE payroll.PAYROLL_RUN (
    PayrollRunId                 INT IDENTITY(1,1) NOT NULL,
    PeriodYearMonth              CHAR(7) NOT NULL,
    PeriodStart                  DATE NOT NULL,
    PeriodEnd                    DATE NOT NULL,
    Status                       VARCHAR(12) NOT NULL CONSTRAINT DF_PAYROLL_RUN_Status DEFAULT ('Draft'),
    PrimaryCurrency              CHAR(3) NOT NULL,
    Notes                        NVARCHAR(500) NULL,
    CreatedByUserId              INT NOT NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_PAYROLL_RUN_CreatedAt DEFAULT (sysutcdatetime()),
    GeneratedAt                  DATETIME2(7) NULL,
    ApprovedByUserId             INT NULL,
    ApprovedAt                   DATETIME2(7) NULL,
    LockedAt                     DATETIME2(7) NULL,
    CancelledAt                  DATETIME2(7) NULL,
    CancelReason                 NVARCHAR(500) NULL,
    RunType                      VARCHAR(12) NOT NULL CONSTRAINT DF_PAYROLL_RUN_RunType DEFAULT ('Primary'),
    GeneratedUpTo                DATE NULL,   -- added by docs/103_qa3_payroll.sql
    InputsFingerprint            VARBINARY(32) NULL,   -- added by docs/103_qa3_payroll.sql
    LockedEarly                  BIT NULL,   -- added by docs/103_qa3_payroll.sql
    CONSTRAINT PK_PAYROLL_RUN PRIMARY KEY CLUSTERED (PayrollRunId),
    CONSTRAINT FK_PAYROLL_RUN_ApprovedByUser FOREIGN KEY (ApprovedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_PAYROLL_RUN_CreatedByUser FOREIGN KEY (CreatedByUserId) REFERENCES security.USER (UserId)
);
CREATE UNIQUE NONCLUSTERED INDEX UX_PAYROLL_RUN_LivePrimary ON payroll.PAYROLL_RUN (PeriodYearMonth) WHERE ([RunType]='Primary' AND [Status]<>'Cancelled');

-- ------------------------------------------------------------------------------------------------------------
-- payroll.PAYROLL_RUN_BASIS
-- provenance: created by docs/128_pay_basis_and_line_edits.sql : exact
CREATE TABLE payroll.PAYROLL_RUN_BASIS (
    PayrollRunId                 INT NOT NULL,
    PayBasis                     VARCHAR(12) NOT NULL,
    Reason                       NVARCHAR(400) NOT NULL,
    SetByUserId                  INT NULL,
    SetAtUtc                     DATETIME2(7) NOT NULL CONSTRAINT DF_PAYROLL_RUN_BASIS_At DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_PAYROLL_RUN_BASIS PRIMARY KEY CLUSTERED (PayrollRunId),
    CONSTRAINT FK_PAYROLL_RUN_BASIS_Run FOREIGN KEY (PayrollRunId) REFERENCES payroll.PAYROLL_RUN (PayrollRunId) ON DELETE CASCADE,
    CONSTRAINT CK_PAYROLL_RUN_BASIS_Basis CHECK ([PayBasis]='Full' OR [PayBasis]='Attendance')
);

-- ------------------------------------------------------------------------------------------------------------
-- payroll.PAYROLL_RUN_EMPLOYEE_BASIS
-- provenance: created by docs/128_pay_basis_and_line_edits.sql : exact
CREATE TABLE payroll.PAYROLL_RUN_EMPLOYEE_BASIS (
    PayrollRunId                 INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    Basis                        VARCHAR(12) NOT NULL,
    Reason                       NVARCHAR(400) NOT NULL,
    SetByUserId                  INT NULL,
    SetAtUtc                     DATETIME2(7) NOT NULL CONSTRAINT DF_PAYROLL_RUN_EMPLOYEE_BASIS_At DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_PAYROLL_RUN_EMPLOYEE_BASIS PRIMARY KEY CLUSTERED (PayrollRunId, EmployeeId),
    CONSTRAINT FK_PAYROLL_RUN_EMPLOYEE_BASIS_Run FOREIGN KEY (PayrollRunId) REFERENCES payroll.PAYROLL_RUN (PayrollRunId) ON DELETE CASCADE,
    CONSTRAINT CK_PAYROLL_RUN_EMPLOYEE_BASIS_Basis CHECK ([Basis]='Full' OR [Basis]='Attendance')
);

-- ------------------------------------------------------------------------------------------------------------
-- payroll.PAYROLL_RUN_EVENT
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE payroll.PAYROLL_RUN_EVENT (
    PayrollRunEventId            INT IDENTITY(1,1) NOT NULL,
    PayrollRunId                 INT NOT NULL,
    Action                       VARCHAR(20) NOT NULL,
    ActedByUserId                INT NOT NULL,
    ActedAt                      DATETIME2(7) NOT NULL CONSTRAINT DF_PAYROLL_RUN_EVENT_ActedAt DEFAULT (sysutcdatetime()),
    Detail                       NVARCHAR(500) NULL,
    CONSTRAINT PK_PAYROLL_RUN_EVENT PRIMARY KEY CLUSTERED (PayrollRunEventId),
    CONSTRAINT FK_PAYROLL_RUN_EVENT_ActedByUser FOREIGN KEY (ActedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_PAYROLL_RUN_EVENT_Run FOREIGN KEY (PayrollRunId) REFERENCES payroll.PAYROLL_RUN (PayrollRunId)
);

-- ------------------------------------------------------------------------------------------------------------
-- payroll.PAYROLL_RUN_RATE
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE payroll.PAYROLL_RUN_RATE (
    PayrollRunId                 INT NOT NULL,
    FromCurrency                 CHAR(3) NOT NULL,
    ToCurrency                   CHAR(3) NOT NULL,
    Rate                         DECIMAL(28,12) NOT NULL,
    RateType                     VARCHAR(20) NOT NULL,
    SourceEffectiveDate          DATE NOT NULL,
    CONSTRAINT PK_PAYROLL_RUN_RATE PRIMARY KEY CLUSTERED (PayrollRunId, FromCurrency, ToCurrency),
    CONSTRAINT FK_PAYROLL_RUN_RATE_Run FOREIGN KEY (PayrollRunId) REFERENCES payroll.PAYROLL_RUN (PayrollRunId)
);

-- ------------------------------------------------------------------------------------------------------------
-- payroll.PAYSLIP
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE payroll.PAYSLIP (
    PayslipId                    INT IDENTITY(1,1) NOT NULL,
    PayrollRunId                 INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    EmployeeName                 NVARCHAR(150) NOT NULL,
    PositionTitle                NVARCHAR(100) NULL,
    BranchName                   NVARCHAR(100) NULL,
    NssfNumber                   VARCHAR(50) NULL,
    HireDate                     DATE NULL,
    PaidDayFraction              DECIMAL(6,2) NULL,
    UnpaidLeaveDays              DECIMAL(6,2) NULL,
    PaidLeaveDays                DECIMAL(6,2) NULL,
    OvertimeMinutes              INT NULL,
    GrossUsd                     DECIMAL(18,2) NOT NULL CONSTRAINT DF_PAYSLIP_GrossUsd DEFAULT ((0)),
    GrossLbp                     DECIMAL(18,2) NOT NULL CONSTRAINT DF_PAYSLIP_GrossLbp DEFAULT ((0)),
    DeductionsUsd                DECIMAL(18,2) NOT NULL CONSTRAINT DF_PAYSLIP_DeductionsUsd DEFAULT ((0)),
    DeductionsLbp                DECIMAL(18,2) NOT NULL CONSTRAINT DF_PAYSLIP_DeductionsLbp DEFAULT ((0)),
    NetUsd                       DECIMAL(18,2) NOT NULL CONSTRAINT DF_PAYSLIP_NetUsd DEFAULT ((0)),
    NetLbp                       DECIMAL(18,2) NOT NULL CONSTRAINT DF_PAYSLIP_NetLbp DEFAULT ((0)),
    EmployerCostUsd              DECIMAL(18,2) NOT NULL CONSTRAINT DF_PAYSLIP_EmployerCostUsd DEFAULT ((0)),
    EmployerCostLbp              DECIMAL(18,2) NOT NULL CONSTRAINT DF_PAYSLIP_EmployerCostLbp DEFAULT ((0)),
    NetPrimary                   DECIMAL(18,2) NOT NULL CONSTRAINT DF_PAYSLIP_NetPrimary DEFAULT ((0)),
    PaymentMethod                VARCHAR(20) NULL,
    PaymentReference             NVARCHAR(80) NULL,
    PaidAt                       DATETIME2(7) NULL,
    Notes                        NVARCHAR(500) NULL,
    CONSTRAINT PK_PAYSLIP PRIMARY KEY CLUSTERED (PayslipId),
    CONSTRAINT FK_PAYSLIP_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK_PAYSLIP_Run FOREIGN KEY (PayrollRunId) REFERENCES payroll.PAYROLL_RUN (PayrollRunId)
);
CREATE UNIQUE NONCLUSTERED INDEX UX_PAYSLIP_Run_Employee ON payroll.PAYSLIP (PayrollRunId, EmployeeId);

-- ------------------------------------------------------------------------------------------------------------
-- payroll.PAYSLIP_INPUT
-- provenance: created by docs/103_qa3_payroll.sql : exact
CREATE TABLE payroll.PAYSLIP_INPUT (
    PayslipId                    INT NOT NULL,
    Source                       VARCHAR(20) NOT NULL,
    RowsCount                    INT NOT NULL,
    Fingerprint                  VARBINARY(32) NOT NULL,
    CONSTRAINT PK_PAYSLIP_INPUT PRIMARY KEY CLUSTERED (PayslipId, Source),
    CONSTRAINT FK_PAYSLIP_INPUT_Payslip FOREIGN KEY (PayslipId) REFERENCES payroll.PAYSLIP (PayslipId) ON DELETE CASCADE
);

-- ------------------------------------------------------------------------------------------------------------
-- payroll.PAYSLIP_LINE
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE payroll.PAYSLIP_LINE (
    PayslipLineId                INT IDENTITY(1,1) NOT NULL,
    PayslipId                    INT NOT NULL,
    ComponentTypeId              INT NOT NULL,
    ComponentName                NVARCHAR(60) NOT NULL,
    Category                     VARCHAR(20) NOT NULL,
    Sign                         SMALLINT NOT NULL,
    Amount                       DECIMAL(18,2) NOT NULL,
    CurrencyCode                 CHAR(3) NOT NULL,
    SourceType                   VARCHAR(20) NOT NULL,
    SourceId                     INT NULL,
    Quantity                     DECIMAL(18,2) NULL,
    UnitAmount                   DECIMAL(18,4) NULL,
    Note                         NVARCHAR(400) NULL,
    SortOrder                    INT NOT NULL CONSTRAINT DF_PAYSLIP_LINE_SortOrder DEFAULT ((0)),
    CONSTRAINT PK_PAYSLIP_LINE PRIMARY KEY CLUSTERED (PayslipLineId),
    CONSTRAINT FK_PAYSLIP_LINE_ComponentType FOREIGN KEY (ComponentTypeId) REFERENCES hr.COMPONENT_TYPE (ComponentTypeId),
    CONSTRAINT FK_PAYSLIP_LINE_Currency FOREIGN KEY (CurrencyCode) REFERENCES core.CURRENCY (CurrencyCode),
    CONSTRAINT FK_PAYSLIP_LINE_Payslip FOREIGN KEY (PayslipId) REFERENCES payroll.PAYSLIP (PayslipId) ON DELETE CASCADE
);
CREATE NONCLUSTERED INDEX IX_PAYSLIP_LINE_Source ON payroll.PAYSLIP_LINE (SourceType, SourceId) INCLUDE (PayslipId);   -- named in docs/103_qa3_payroll.sql

-- ------------------------------------------------------------------------------------------------------------
-- payroll.PAYSLIP_LINE_EDIT
-- provenance: created by docs/128_pay_basis_and_line_edits.sql : exact
CREATE TABLE payroll.PAYSLIP_LINE_EDIT (
    LineEditId                   INT IDENTITY(1,1) NOT NULL,
    PayrollRunId                 INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    IsAdded                      BIT NOT NULL,
    SourceType                   VARCHAR(20) NOT NULL,
    SourceId                     INT NULL,
    ComponentTypeId              INT NOT NULL,
    CurrencyCode                 CHAR(3) NOT NULL,
    NewAmount                    DECIMAL(18,2) NOT NULL,
    InStatutoryBase              BIT NULL,
    Label                        NVARCHAR(200) NULL,
    Reason                       NVARCHAR(400) NOT NULL,
    EditedByUserId               INT NULL,
    EditedAtUtc                  DATETIME2(7) NOT NULL CONSTRAINT DF_PAYSLIP_LINE_EDIT_At DEFAULT (sysutcdatetime()),
    ComputedAtEdit               DECIMAL(18,2) NULL,
    ComputedAmount               DECIMAL(18,2) NULL,
    AppliedGeneratedAt           DATETIME2(7) NULL,
    SourceLimitAtApproval        DECIMAL(18,2) NULL,
    CONSTRAINT PK_PAYSLIP_LINE_EDIT PRIMARY KEY CLUSTERED (LineEditId),
    CONSTRAINT FK_PAYSLIP_LINE_EDIT_Run FOREIGN KEY (PayrollRunId) REFERENCES payroll.PAYROLL_RUN (PayrollRunId) ON DELETE CASCADE,
    CONSTRAINT CK_PAYSLIP_LINE_EDIT_Amount CHECK ([NewAmount]>=(0)),
    CONSTRAINT CK_PAYSLIP_LINE_EDIT_Kind CHECK ([IsAdded]=(1) AND [SourceType]='Manual' AND [SourceId] IS NULL AND [NewAmount]>(0) AND [InStatutoryBase] IS NOT NULL OR [IsAdded]=(0) AND [SourceType]<>'Manual' AND [InStatutoryBase] IS NULL AND [Label] IS NULL)
);
CREATE UNIQUE NONCLUSTERED INDEX UX_PAYSLIP_LINE_EDIT_Key ON payroll.PAYSLIP_LINE_EDIT (PayrollRunId, EmployeeId, SourceType, SourceId, ComponentTypeId, CurrencyCode) WHERE ([IsAdded]=(0));
CREATE NONCLUSTERED INDEX IX_PAYSLIP_LINE_EDIT_Run ON payroll.PAYSLIP_LINE_EDIT (PayrollRunId, EmployeeId);

-- ------------------------------------------------------------------------------------------------------------
-- payroll.SALARY_ADVANCE
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE payroll.SALARY_ADVANCE (
    SalaryAdvanceId              INT IDENTITY(1,1) NOT NULL,
    EmployeeId                   INT NOT NULL,
    Amount                       DECIMAL(18,2) NOT NULL,
    CurrencyCode                 CHAR(3) NOT NULL,
    AdvanceDate                  DATE NOT NULL,
    MonthlyDeduction             DECIMAL(18,2) NOT NULL,
    RemainingAmount              DECIMAL(18,2) NOT NULL,
    FirstDeductionPeriod         CHAR(7) NOT NULL,
    Reason                       NVARCHAR(300) NULL,
    IsSettled                    BIT NOT NULL CONSTRAINT DF_SALARY_ADVANCE_IsSettled DEFAULT ((0)),
    CreatedByUserId              INT NOT NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_SALARY_ADVANCE_CreatedAt DEFAULT (sysutcdatetime()),
    RequestInstanceId            INT NULL,
    CONSTRAINT PK_SALARY_ADVANCE PRIMARY KEY CLUSTERED (SalaryAdvanceId),
    CONSTRAINT FK_SALARY_ADVANCE_CreatedByUser FOREIGN KEY (CreatedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_SALARY_ADVANCE_Currency FOREIGN KEY (CurrencyCode) REFERENCES core.CURRENCY (CurrencyCode),
    CONSTRAINT FK_SALARY_ADVANCE_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK_SALARY_ADVANCE_RequestInstance FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId)
);

-- ------------------------------------------------------------------------------------------------------------
-- payroll.SIS_BRANCH_MAP
-- provenance: created by docs/127_sis_payroll_posting.sql : exact
CREATE TABLE payroll.SIS_BRANCH_MAP (
    BranchId                     INT NOT NULL,
    SisBranchId                  INT NOT NULL,
    SisBranchName                NVARCHAR(200) NULL,
    ModifiedByUserId             INT NULL,
    ModifiedAtUtc                DATETIME2(7) NOT NULL CONSTRAINT DF_SIS_BRANCH_MAP_Modified DEFAULT (sysutcdatetime()),
    SisBranchCode                NVARCHAR(50) NULL,
    SisIsHeadOffice              BIT NULL,
    CONSTRAINT PK_SIS_BRANCH_MAP PRIMARY KEY CLUSTERED (BranchId),
    CONSTRAINT CK_SIS_BRANCH_MAP_Sis CHECK ([SisBranchId]>(0))
);

-- ------------------------------------------------------------------------------------------------------------
-- payroll.SIS_LINK
-- provenance: created by docs/127_sis_payroll_posting.sql : exact
CREATE TABLE payroll.SIS_LINK (
    LinkId                       TINYINT NOT NULL,
    Enabled                      BIT NOT NULL CONSTRAINT DF_SIS_LINK_Enabled DEFAULT ((0)),
    BaseUrl                      NVARCHAR(200) NULL,
    CompanyRef                   NVARCHAR(100) NULL,
    CategoryName                 NVARCHAR(100) NOT NULL CONSTRAINT DF_SIS_LINK_Category DEFAULT (N'Salaries'),
    PaymentType                  VARCHAR(10) NOT NULL CONSTRAINT DF_SIS_LINK_Payment DEFAULT ('Bank'),
    DateRule                     VARCHAR(10) NOT NULL CONSTRAINT DF_SIS_LINK_DateRule DEFAULT ('PeriodEnd'),
    DefaultSisBranchId           INT NULL,
    DefaultSisBranchName         NVARCHAR(200) NULL,
    CredentialsCipher            VARBINARY(4000) NULL,
    CredentialsByUserId          INT NULL,
    CredentialsAtUtc             DATETIME2(7) NULL,
    ModifiedByUserId             INT NULL,
    ModifiedAtUtc                DATETIME2(7) NOT NULL CONSTRAINT DF_SIS_LINK_Modified DEFAULT (sysutcdatetime()),
    DatabaseKey                  VARCHAR(20) NULL,
    SignInRefusedAtUtc           DATETIME2(7) NULL,
    DefaultSisBranchCode         NVARCHAR(50) NULL,
    DefaultSisIsHeadOffice       BIT NULL,
    CONSTRAINT PK_SIS_LINK PRIMARY KEY CLUSTERED (LinkId),
    CONSTRAINT CK_SIS_LINK_DateRule CHECK ([DateRule]='SendDay' OR [DateRule]='PeriodEnd'),
    CONSTRAINT CK_SIS_LINK_One CHECK ([LinkId]=(1)),
    CONSTRAINT CK_SIS_LINK_Payment CHECK ([PaymentType]='Cash' OR [PaymentType]='Bank')
);

-- ------------------------------------------------------------------------------------------------------------
-- payroll.SIS_POSTING
-- provenance: created by docs/127_sis_payroll_posting.sql : exact
CREATE TABLE payroll.SIS_POSTING (
    SisPostingId                 INT IDENTITY(1,1) NOT NULL,
    PayrollRunId                 INT NOT NULL,
    Attempt                      INT NOT NULL,
    Status                       VARCHAR(10) NOT NULL CONSTRAINT DF_SIS_POSTING_Status DEFAULT ('Pending'),
    Trigger                      VARCHAR(10) NOT NULL,
    BaseUrl                      NVARCHAR(200) NULL,
    CompanyRef                   NVARCHAR(100) NULL,
    ExpenseDate                  DATE NULL,
    TotalUsd                     DECIMAL(18,2) NULL,
    ExpenseNumbers               NVARCHAR(1000) NULL,
    Message                      NVARCHAR(2000) NULL,
    UserId                       INT NULL,
    StartedAtUtc                 DATETIME2(7) NOT NULL CONSTRAINT DF_SIS_POSTING_Started DEFAULT (sysutcdatetime()),
    FinishedAtUtc                DATETIME2(7) NULL,
    RetryAfterUtc                DATETIME2(7) NULL,
    CONSTRAINT PK_SIS_POSTING PRIMARY KEY CLUSTERED (SisPostingId),
    CONSTRAINT UQ_SIS_POSTING_Attempt UNIQUE NONCLUSTERED (PayrollRunId, Attempt),
    CONSTRAINT FK_SIS_POSTING_Run FOREIGN KEY (PayrollRunId) REFERENCES payroll.PAYROLL_RUN (PayrollRunId) ON DELETE CASCADE,
    CONSTRAINT CK_SIS_POSTING_Status CHECK ([Status]='Skipped' OR [Status]='Failed' OR [Status]='Posted' OR [Status]='Pending'),
    CONSTRAINT CK_SIS_POSTING_Trigger CHECK ([Trigger]='Manual' OR [Trigger]='Approve')
);
CREATE UNIQUE NONCLUSTERED INDEX UX_SIS_POSTING_Posted ON payroll.SIS_POSTING (PayrollRunId) WHERE ([Status]='Posted');
CREATE UNIQUE NONCLUSTERED INDEX UX_SIS_POSTING_Pending ON payroll.SIS_POSTING (PayrollRunId) WHERE ([Status]='Pending');

-- ------------------------------------------------------------------------------------------------------------
-- payroll.SIS_POSTING_ROW
-- provenance: created by docs/127_sis_payroll_posting.sql : exact
CREATE TABLE payroll.SIS_POSTING_ROW (
    SisPostingId                 INT NOT NULL,
    RowNo                        INT NOT NULL,
    SisBranchId                  INT NULL,
    SisBranchName                NVARCHAR(200) NULL,
    HrmsBranches                 NVARCHAR(1000) NULL,
    EmployeeCount                INT NULL,
    Amount                       DECIMAL(18,2) NOT NULL,
    Reference                    VARCHAR(100) NULL,
    Description                  NVARCHAR(300) NULL,
    Sent                         BIT NOT NULL CONSTRAINT DF_SIS_POSTING_ROW_Sent DEFAULT ((1)),
    Note                         NVARCHAR(400) NULL,
    ExpenseNumber                NVARCHAR(40) NULL,
    SisExpenseId                 INT NULL,
    SisAction                    VARCHAR(10) NULL,
    SisErrors                    NVARCHAR(2000) NULL,
    SisMessage                   NVARCHAR(400) NULL,
    CONSTRAINT PK_SIS_POSTING_ROW PRIMARY KEY CLUSTERED (SisPostingId, RowNo),
    CONSTRAINT FK_SIS_POSTING_ROW_Posting FOREIGN KEY (SisPostingId) REFERENCES payroll.SIS_POSTING (SisPostingId) ON DELETE CASCADE
);

-- ------------------------------------------------------------------------------------------------------------
-- TRIGGERS of schema payroll (1): name, table, events. No bodies.
--   TRIGGER payroll.tr_PAYROLL_EDIT_LOG_KeepForever ON payroll.PAYROLL_EDIT_LOG AFTER UPDATE, DELETE
-- VIEWS of schema payroll (0): name. No bodies.
--   (none)
-- ROUTINES of schema payroll (75): name, kind, parameters with types. No bodies.
--   FUNCTION (scalar) payroll.fn_DayStandardMinutes (@EmployeeId INT, @WorkDate DATE) RETURNS INT
--   FUNCTION (scalar) payroll.fn_IsPeriodPaid (@EmployeeId INT, @WorkDate DATE) RETURNS BIT
--   FUNCTION (inline table) payroll.fn_LineEdit_ForRun (@PayrollRunId INT) RETURNS TABLE
--   FUNCTION (inline table) payroll.fn_LineEdit_SourceLimit (@SourceType VARCHAR(20), @SourceId INT, @EmployeeId INT, @CurrencyCode CHAR(3)) RETURNS TABLE
--   FUNCTION (inline table) payroll.fn_PayBasis_ForRun (@PayrollRunId INT) RETURNS TABLE
--   FUNCTION (inline table) payroll.fn_PayBasis_FullWaives (@PayrollRunId INT, @EmployeeId INT) RETURNS TABLE
--   FUNCTION (inline table) payroll.fn_PayslipInputs (@PayrollRunId INT, @EmployeeId INT) RETURNS TABLE
--   FUNCTION (inline table) payroll.fn_RunAdjustments (@PayrollRunId INT) RETURNS TABLE
--   FUNCTION (inline table) payroll.fn_RunConfig (@PayrollRunId INT) RETURNS TABLE
--   FUNCTION (inline table) payroll.fn_RunEmployees (@PayrollRunId INT) RETURNS TABLE
--   FUNCTION (inline table) payroll.fn_RunExpenses (@PayrollRunId INT) RETURNS TABLE
--   FUNCTION (inline table) payroll.fn_RunLeavePayouts (@PayrollRunId INT) RETURNS TABLE
--   FUNCTION (scalar) payroll.fn_RunRate (@PayrollRunId INT, @FromCcy CHAR(3), @ToCcy CHAR(3)) RETURNS DECIMAL(28,12)
--   FUNCTION (inline table) payroll.fn_RunSeparations (@PayrollRunId INT) RETURNS TABLE
--   FUNCTION (inline table) payroll.fn_RunStaleness (@PayrollRunId INT) RETURNS TABLE
--   FUNCTION (inline table) payroll.fn_ShortDayList (@From DATE, @To DATE) RETURNS TABLE
--   FUNCTION (inline table) payroll.fn_ShortDays (@From DATE, @To DATE) RETURNS TABLE
--   FUNCTION (scalar) payroll.fn_ToPrimary (@PayrollRunId INT, @Amount DECIMAL(18,2), @Ccy CHAR(3)) RETURNS DECIMAL(18,2)
--   FUNCTION (scalar) payroll.fn_UserHasRole (@UserId INT, @RoleName NVARCHAR(100)) RETURNS BIT
--   PROCEDURE payroll.usp_Adjustment_Create (@EmployeeId INT, @ComponentTypeId INT, @Amount DECIMAL(18,2), @CurrencyCode CHAR(3), @TargetPeriod CHAR(7), @CorrectsRunId INT, @Reason NVARCHAR(300), @CreatedByUserId INT)
--   PROCEDURE payroll.usp_Adjustment_CreateBulk (@ComponentTypeId INT, @Amount DECIMAL(18,2), @CurrencyCode CHAR(3), @TargetPeriod CHAR(7), @Reason NVARCHAR(300), @CreatedByUserId INT, @BranchId INT)
--   PROCEDURE payroll.usp_Adjustment_Delete (@PayrollAdjustmentId INT, @ActedByUserId INT)
--   PROCEDURE payroll.usp_Adjustment_GetForPeriod (@TargetPeriod CHAR(7))
--   PROCEDURE payroll.usp_Advance_Create (@EmployeeId INT, @Amount DECIMAL(18,2), @CurrencyCode CHAR(3), @AdvanceDate DATE, @MonthlyDeduction DECIMAL(18,2), @FirstDeductionPeriod CHAR(7), @Reason NVARCHAR(300), @CreatedByUserId INT)
--   PROCEDURE payroll.usp_Advance_GetList (@EmployeeId INT, @OpenOnly BIT)
--   PROCEDURE payroll.usp_Advance_UpdateMonthly (@SalaryAdvanceId INT, @MonthlyDeduction DECIMAL(18,2), @ActedByUserId INT)
--   PROCEDURE payroll.usp_AssertPeriodOpen (@EmployeeId INT, @WorkDate DATE)
--   PROCEDURE payroll.usp_LineEdit_Add (@PayrollRunId INT, @EmployeeId INT, @ComponentTypeId INT, @Amount DECIMAL(18,2), @CurrencyCode CHAR(3), @InStatutoryBase BIT, @Label NVARCHAR(MAX), @Reason NVARCHAR(MAX), @ActedByUserId INT)
--   PROCEDURE payroll.usp_LineEdit_ApplySupplemental (@PayrollRunId INT, @ActedByUserId INT)
--   PROCEDURE payroll.usp_LineEdit_FindPayslip (@PayrollRunId INT, @EmployeeId INT)
--   PROCEDURE payroll.usp_LineEdit_GetExtraBase (@PayrollRunId INT)
--   PROCEDURE payroll.usp_LineEdit_GetForPayslip (@PayslipId INT, @ViewerUserId INT)
--   PROCEDURE payroll.usp_LineEdit_GetForRun (@PayrollRunId INT, @ViewerUserId INT)
--   PROCEDURE payroll.usp_LineEdit_GetMarks (@PayrollRunId INT, @ViewerUserId INT)
--   PROCEDURE payroll.usp_LineEdit_LockRun (@PayrollRunId INT)
--   PROCEDURE payroll.usp_LineEdit_Revert (@LineEditId INT, @Reason NVARCHAR(MAX), @ActedByUserId INT)
--   PROCEDURE payroll.usp_LineEdit_Save (@PayrollRunId INT, @EmployeeId INT, @SourceType VARCHAR(20), @SourceId INT, @ComponentTypeId INT, @CurrencyCode CHAR(3), @LineEditId INT, @SeenAmount DECIMAL(18,2), @NewAmount DECIMAL(18,2), @Reason NVARCHAR(MAX), @ActedByUserId INT)
--   PROCEDURE payroll.usp_PayBasis_CreateRun (@PeriodYearMonth CHAR(7), @CreatedByUserId INT, @Notes NVARCHAR(500), @Reason NVARCHAR(MAX), @AsOfDate DATE)
--   PROCEDURE payroll.usp_PayBasis_GetForPayslip (@PayslipId INT)
--   PROCEDURE payroll.usp_PayBasis_GetFullRuns ()
--   PROCEDURE payroll.usp_PayBasis_GetPeople (@PayrollRunId INT, @AsOfDate DATE, @ViewerUserId INT)
--   PROCEDURE payroll.usp_PayBasis_SetEmployee (@PayrollRunId INT, @EmployeeId INT, @Basis VARCHAR(12), @Reason NVARCHAR(MAX), @ActedByUserId INT)
--   PROCEDURE payroll.usp_PayBasis_SetRun (@PayrollRunId INT, @PayBasis VARCHAR(12), @Reason NVARCHAR(MAX), @ActedByUserId INT)
--   PROCEDURE payroll.usp_PayrollRun_Approve (@PayrollRunId INT, @ActedByUserId INT, @AllowEarlyLock BIT, @AsOfDate DATE, @ExpectedGeneratedAt DATETIME2(7))
--   PROCEDURE payroll.usp_PayrollRun_AssertReady (@PeriodYearMonth CHAR(7), @AsOfDate DATE, @PayrollRunId INT)
--   PROCEDURE payroll.usp_PayrollRun_Cancel (@PayrollRunId INT, @ActedByUserId INT, @Reason NVARCHAR(500))
--   PROCEDURE payroll.usp_PayrollRun_Create (@PeriodYearMonth CHAR(7), @CreatedByUserId INT, @Notes NVARCHAR(500), @RunType VARCHAR(12), @AsOfDate DATE)
--   PROCEDURE payroll.usp_PayrollRun_DropExemptPayslips (@PayrollRunId INT, @ActedByUserId INT)
--   PROCEDURE payroll.usp_PayrollRun_Generate (@PayrollRunId INT, @ActedByUserId INT, @AsOfDate DATE)
--   PROCEDURE payroll.usp_PayrollRun_GenerateSupplemental (@PayrollRunId INT, @ActedByUserId INT)
--   PROCEDURE payroll.usp_PayrollRun_Get (@PayrollRunId INT)
--   PROCEDURE payroll.usp_PayrollRun_GetList ()
--   PROCEDURE payroll.usp_PayrollRun_GetPaymentSheet (@PayrollRunId INT)
--   PROCEDURE payroll.usp_PayrollRun_GetPayslips (@PayrollRunId INT)
--   PROCEDURE payroll.usp_PayrollRun_GetStaleness (@PayrollRunId INT)
--   PROCEDURE payroll.usp_PayrollRun_GetStatutoryReport (@PayrollRunId INT)
--   PROCEDURE payroll.usp_PayrollRun_SendToReview (@PayrollRunId INT, @ActedByUserId INT)
--   PROCEDURE payroll.usp_PayrollRun_SendToReviewChecked (@PayrollRunId INT, @ActedByUserId INT)
--   PROCEDURE payroll.usp_Payslip_Get (@PayslipId INT)
--   PROCEDURE payroll.usp_Payslip_GetForEmployee (@EmployeeId INT)
--   PROCEDURE payroll.usp_Payslip_GetMine (@UserId INT)
--   PROCEDURE payroll.usp_Payslip_GetMyStatus (@UserId INT)
--   PROCEDURE payroll.usp_Payslip_SetPayment (@PayslipId INT, @PaymentMethod VARCHAR(20), @PaymentReference NVARCHAR(80), @ActedByUserId INT)
--   PROCEDURE payroll.usp_Payslip_ShortDays (@PayslipId INT)
--   PROCEDURE payroll.usp_PayslipLine_Lookup (@SourceType VARCHAR(20), @SourceId INT)
--   PROCEDURE payroll.usp_SisLink_DeleteCredentials (@UserId INT)
--   PROCEDURE payroll.usp_SisLink_Get (@Part VARCHAR(10))
--   PROCEDURE payroll.usp_SisLink_Save (@Enabled BIT, @BaseUrl NVARCHAR(200), @CompanyRef NVARCHAR(100), @CategoryName NVARCHAR(100), @PaymentType VARCHAR(10), @DateRule VARCHAR(10), @DefaultSisBranchId INT, @DefaultSisBranchName NVARCHAR(200), @UserId INT, @DatabaseKey VARCHAR(20))
--   PROCEDURE payroll.usp_SisLink_SaveBranchMap (@MapJson NVARCHAR(MAX), @UserId INT)
--   PROCEDURE payroll.usp_SisLink_SaveCredentials (@CredentialsCipher VARBINARY(4000), @UserId INT)
--   PROCEDURE payroll.usp_SisLink_SignInRefused (@CredentialsCipher VARBINARY(4000), @ModifiedAtUtc DATETIME2(7), @Marked BIT OUTPUT)
--   PROCEDURE payroll.usp_SisPosting_Costs (@PayrollRunId INT, @Part VARCHAR(10))
--   PROCEDURE payroll.usp_SisPosting_Finish (@SisPostingId INT, @Status VARCHAR(10), @Message NVARCHAR(2000), @ExpenseDate DATE, @TotalUsd DECIMAL(18,2), @ExpenseNumbers NVARCHAR(1000), @RowsJson NVARCHAR(MAX), @RetryAfterSeconds INT)
--   PROCEDURE payroll.usp_SisPosting_GetForRun (@PayrollRunId INT, @Part VARCHAR(10))
--   PROCEDURE payroll.usp_SisPosting_Start (@PayrollRunId INT, @Trigger VARCHAR(10), @UserId INT, @BaseUrl NVARCHAR(200), @CompanyRef NVARCHAR(100), @StaleMinutes INT, @SisPostingId INT OUTPUT, @Attempt INT OUTPUT, @Quiet BIT)


-- ############################################################################################################
-- SCHEMA report   (0 tables)
-- ############################################################################################################

-- ------------------------------------------------------------------------------------------------------------
-- TRIGGERS of schema report (0): name, table, events. No bodies.
--   (none)
-- VIEWS of schema report (0): name. No bodies.
--   (none)
-- ROUTINES of schema report (7): name, kind, parameters with types. No bodies.
--   PROCEDURE report.usp_Report_DailyAttendance (@WorkDate DATE, @BranchId INT)
--   PROCEDURE report.usp_Report_LeaveBalance (@AsOfYearMonth CHAR(7), @EmployeeId INT, @BranchId INT)
--   PROCEDURE report.usp_Report_MonthlyAttendance (@PeriodYearMonth CHAR(7), @BranchId INT)
--   PROCEDURE report.usp_Report_WorkedTime_Days (@From DATE, @To DATE, @BranchId INT, @EmployeeId INT)
--   PROCEDURE report.usp_Report_WorkedTime_PunchDays (@From DATE, @To DATE, @EmployeeId INT)
--   PROCEDURE report.usp_Report_WorkedTime_PunchDaysByShift (@From DATE, @To DATE, @EmployeeId INT)
--   PROCEDURE report.usp_Report_WorkedTime_PunchDaysRead (@From DATE, @To DATE, @EmployeeId INT)


-- ############################################################################################################
-- SCHEMA security   (9 tables)
-- ############################################################################################################

-- ------------------------------------------------------------------------------------------------------------
-- security.GATE_EXTRA_EMAIL
-- provenance: created by docs/97_google_signin_gate.sql : exact
CREATE TABLE security.GATE_EXTRA_EMAIL (
    GateExtraEmailId             INT IDENTITY(1,1) NOT NULL,
    Email                        NVARCHAR(254) NOT NULL,
    EmailNorm                    NVARCHAR(320) NOT NULL,
    Note                         NVARCHAR(200) NULL,
    IsActive                     BIT NOT NULL CONSTRAINT DF_GateExtraEmail_IsActive DEFAULT ((1)),
    CreatedAt                    DATETIME2(3) NOT NULL CONSTRAINT DF_GateExtraEmail_CreatedAt DEFAULT (sysutcdatetime()),
    CreatedBy                    INT NULL,
    ModifiedAt                   DATETIME2(3) NULL,
    ModifiedBy                   INT NULL,
    CONSTRAINT PK_GATE_EXTRA_EMAIL PRIMARY KEY CLUSTERED (GateExtraEmailId)
);
CREATE UNIQUE NONCLUSTERED INDEX UQ_GateExtraEmail_EmailNorm ON security.GATE_EXTRA_EMAIL (EmailNorm);

-- ------------------------------------------------------------------------------------------------------------
-- security.GATE_SIGNIN_LOG
-- provenance: created by docs/97_google_signin_gate.sql : exact
CREATE TABLE security.GATE_SIGNIN_LOG (
    GateSignInLogId              BIGINT IDENTITY(1,1) NOT NULL,
    AttemptedAt                  DATETIME2(3) NOT NULL CONSTRAINT DF_GateSignInLog_AttemptedAt DEFAULT (sysutcdatetime()),
    Email                        NVARCHAR(320) NOT NULL,
    GoogleSub                    VARCHAR(255) NULL,
    Outcome                      VARCHAR(20) NOT NULL,
    EmployeeId                   INT NULL,
    GateExtraEmailId             INT NULL,
    Ip                           VARCHAR(45) NULL,
    UserAgent                    NVARCHAR(300) NULL,
    CONSTRAINT PK_GATE_SIGNIN_LOG PRIMARY KEY CLUSTERED (GateSignInLogId)
);
CREATE NONCLUSTERED INDEX IX_GateSignInLog_AttemptedAt ON security.GATE_SIGNIN_LOG (AttemptedAt);

-- ------------------------------------------------------------------------------------------------------------
-- security.PERMISSION
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE security.PERMISSION (
    PermissionId                 INT IDENTITY(1,1) NOT NULL,
    Code                         VARCHAR(50) NOT NULL,
    Name                         NVARCHAR(150) NOT NULL,
    Module                       NVARCHAR(50) NOT NULL,
    CONSTRAINT PK_PERMISSION PRIMARY KEY CLUSTERED (PermissionId),
    CONSTRAINT UQ_PERMISSION_Code UNIQUE NONCLUSTERED (Code)
);

-- ------------------------------------------------------------------------------------------------------------
-- security.REFRESH_TOKEN
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE security.REFRESH_TOKEN (
    RefreshTokenId               BIGINT IDENTITY(1,1) NOT NULL,
    UserId                       INT NOT NULL,
    TokenHash                    NVARCHAR(256) NOT NULL,
    ExpiresAt                    DATETIME2(7) NOT NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_REFRESH_TOKEN_CreatedAt DEFAULT (sysutcdatetime()),
    CreatedByIp                  VARCHAR(45) NULL,
    RevokedAt                    DATETIME2(7) NULL,
    ReplacedByHash               NVARCHAR(256) NULL,   -- added by docs/105_qa3_security.sql
    CONSTRAINT PK_REFRESH_TOKEN PRIMARY KEY CLUSTERED (RefreshTokenId),
    CONSTRAINT FK_REFRESH_TOKEN_USER FOREIGN KEY (UserId) REFERENCES security.USER (UserId)
);
CREATE NONCLUSTERED INDEX IX_REFRESH_TOKEN_TokenHash ON security.REFRESH_TOKEN (TokenHash);
CREATE NONCLUSTERED INDEX IX_REFRESH_TOKEN_UserId ON security.REFRESH_TOKEN (UserId);

-- ------------------------------------------------------------------------------------------------------------
-- security.ROLE
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE security.ROLE (
    RoleId                       INT IDENTITY(1,1) NOT NULL,
    Name                         NVARCHAR(100) NOT NULL,
    IsSystem                     BIT NOT NULL CONSTRAINT DF_ROLE_IsSystem DEFAULT ((0)),
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_ROLE_CreatedAt DEFAULT (sysutcdatetime()),
    CreatedBy                    INT NULL,
    ModifiedAt                   DATETIME2(7) NULL,
    ModifiedBy                   INT NULL,
    UsableAsApprover             BIT NOT NULL CONSTRAINT DF_ROLE_UsableAsApprover DEFAULT ((1)),
    RejectionEndsRequest         BIT NOT NULL CONSTRAINT DF_ROLE_RejectionEndsRequest DEFAULT ((0)),
    RequiresSignaturePassword    BIT NOT NULL CONSTRAINT DF_ROLE_RequiresSignaturePassword DEFAULT ((0)),
    CONSTRAINT PK_ROLE PRIMARY KEY CLUSTERED (RoleId),
    CONSTRAINT UQ_ROLE_Name UNIQUE NONCLUSTERED (Name)
);

-- ------------------------------------------------------------------------------------------------------------
-- security.ROLE_PERMISSION
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE security.ROLE_PERMISSION (
    RoleId                       INT NOT NULL,
    PermissionId                 INT NOT NULL,
    AssignedAt                   DATETIME2(7) NOT NULL CONSTRAINT DF_ROLE_PERMISSION_AssignedAt DEFAULT (sysutcdatetime()),
    AssignedBy                   INT NULL,
    CONSTRAINT PK_ROLE_PERMISSION PRIMARY KEY CLUSTERED (RoleId, PermissionId),
    CONSTRAINT FK_ROLE_PERMISSION_PERMISSION FOREIGN KEY (PermissionId) REFERENCES security.PERMISSION (PermissionId),
    CONSTRAINT FK_ROLE_PERMISSION_ROLE FOREIGN KEY (RoleId) REFERENCES security.ROLE (RoleId)
);

-- ------------------------------------------------------------------------------------------------------------
-- security.USER
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE security.USER (
    UserId                       INT IDENTITY(1,1) NOT NULL,
    Username                     NVARCHAR(100) NOT NULL,
    PasswordHash                 NVARCHAR(500) NOT NULL,
    IsActive                     BIT NOT NULL CONSTRAINT DF_USER_IsActive DEFAULT ((1)),
    FailedLoginAttempts          INT NOT NULL CONSTRAINT DF_USER_FailedLoginAttempts DEFAULT ((0)),
    LockoutEnd                   DATETIME2(7) NULL,
    PasswordResetToken           NVARCHAR(256) NULL,
    PasswordResetExpiry          DATETIME2(7) NULL,
    LastLoginAt                  DATETIME2(7) NULL,
    PasswordChangedAt            DATETIME2(7) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_USER_CreatedAt DEFAULT (sysutcdatetime()),
    CreatedBy                    INT NULL,
    ModifiedAt                   DATETIME2(7) NULL,
    ModifiedBy                   INT NULL,
    SessionStamp                 UNIQUEIDENTIFIER NULL,   -- added by docs/105_qa3_security.sql
    CONSTRAINT PK_USER PRIMARY KEY CLUSTERED (UserId),
    CONSTRAINT UQ_USER_Username UNIQUE NONCLUSTERED (Username)
);

-- ------------------------------------------------------------------------------------------------------------
-- security.USER_ROLE
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE security.USER_ROLE (
    UserId                       INT NOT NULL,
    RoleId                       INT NOT NULL,
    AssignedAt                   DATETIME2(7) NOT NULL CONSTRAINT DF_USER_ROLE_AssignedAt DEFAULT (sysutcdatetime()),
    AssignedBy                   INT NULL,
    CONSTRAINT PK_USER_ROLE PRIMARY KEY CLUSTERED (UserId, RoleId),
    CONSTRAINT FK_USER_ROLE_ROLE FOREIGN KEY (RoleId) REFERENCES security.ROLE (RoleId),
    CONSTRAINT FK_USER_ROLE_USER FOREIGN KEY (UserId) REFERENCES security.USER (UserId)
);

-- ------------------------------------------------------------------------------------------------------------
-- security.USER_SIGNATURE
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE security.USER_SIGNATURE (
    UserId                       INT NOT NULL,
    ImageBytes                   VARBINARY(MAX) NOT NULL,
    ContentType                  VARCHAR(30) NOT NULL,
    FileName                     NVARCHAR(260) NULL,
    ByteSize                     INT NOT NULL,
    UpdatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_USER_SIGNATURE_UpdatedAt DEFAULT (sysutcdatetime()),
    UpdatedBy                    INT NULL,
    CONSTRAINT PK_USER_SIGNATURE PRIMARY KEY CLUSTERED (UserId),
    CONSTRAINT FK_USER_SIGNATURE_USER FOREIGN KEY (UserId) REFERENCES security.USER (UserId)
);

-- ------------------------------------------------------------------------------------------------------------
-- TRIGGERS of schema security (0): name, table, events. No bodies.
--   (none)
-- VIEWS of schema security (1): name. No bodies.
--   VIEW security.vw_RolePermissionEffective
-- ROUTINES of schema security (42): name, kind, parameters with types. No bodies.
--   FUNCTION (scalar) security.fn_FullAccess_HeaderAt (@Text NVARCHAR(MAX), @Name NVARCHAR(300)) RETURNS INT
--   FUNCTION (inline table) security.fn_FullAccess_Patches () RETURNS TABLE
--   FUNCTION (inline table) security.fn_FullAccess_Pending () RETURNS TABLE
--   FUNCTION (inline table) security.fn_FullAccessRoles () RETURNS TABLE
--   FUNCTION (scalar) security.fn_GateNormalizeEmail (@Email NVARCHAR(320)) RETURNS NVARCHAR(320)
--   FUNCTION (scalar) security.fn_UserHasFullAccess (@UserId INT) RETURNS BIT
--   FUNCTION (scalar) security.fn_UserHasPermission (@UserId INT, @Code VARCHAR(50)) RETURNS BIT
--   PROCEDURE security.usp_FullAccess_Align ()
--   PROCEDURE security.usp_Gate_ExtraEmail_Delete (@GateExtraEmailId INT, @CallerUserId INT)
--   PROCEDURE security.usp_Gate_ExtraEmail_Save (@GateExtraEmailId INT, @Email NVARCHAR(254), @Note NVARCHAR(200), @IsActive BIT, @CallerUserId INT)
--   PROCEDURE security.usp_Gate_GetAdmin (@CallerUserId INT)
--   PROCEDURE security.usp_Gate_GetState ()
--   PROCEDURE security.usp_Gate_SaveSettings (@Required BIT, @ClientId NVARCHAR(200), @Days INT, @CallerUserId INT)
--   PROCEDURE security.usp_Gate_SetBlocked (@EmployeeId INT, @Blocked BIT, @CallerUserId INT)
--   PROCEDURE security.usp_Gate_SignIn (@Email NVARCHAR(320), @GoogleSub VARCHAR(255), @Ip VARCHAR(45), @UserAgent NVARCHAR(300))
--   PROCEDURE security.usp_Gate_SignOutEveryone (@CallerUserId INT)
--   PROCEDURE security.usp_Permission_Holders (@Code VARCHAR(50))
--   PROCEDURE security.usp_RefreshToken_Issue (@UserId INT, @PasswordHash NVARCHAR(1000), @TokenHash NVARCHAR(256), @ExpiresAt DATETIME2(7), @CreatedByIp VARCHAR(45))
--   PROCEDURE security.usp_RefreshToken_Revoke (@TokenHash NVARCHAR(256))
--   PROCEDURE security.usp_RefreshToken_Rotate (@OldTokenHash NVARCHAR(256), @NewTokenHash NVARCHAR(256), @ExpiresAt DATETIME2(7), @CreatedByIp VARCHAR(45))
--   PROCEDURE security.usp_RefreshToken_RotateChecked (@OldTokenHash NVARCHAR(256), @NewTokenHash NVARCHAR(256), @ExpiresAt DATETIME2(7), @CreatedByIp VARCHAR(45))
--   PROCEDURE security.usp_Role_GetApprovers ()
--   PROCEDURE security.usp_Role_GetRejectionBehaviour ()
--   PROCEDURE security.usp_Role_GetSignatureRequirements ()
--   PROCEDURE security.usp_Role_SavePermissions (@RoleId INT, @PermissionIds NVARCHAR(MAX), @AssignedBy INT)
--   PROCEDURE security.usp_Role_SetApproverUsage (@RoleId INT, @UsableAsApprover BIT)
--   PROCEDURE security.usp_Role_SetRejectionBehaviour (@RoleId INT, @RejectionEndsRequest BIT)
--   PROCEDURE security.usp_Role_SetSignatureRequirement (@RoleId INT, @RequiresSignaturePassword BIT)
--   PROCEDURE security.usp_User_AssertOwnerRoleChange (@UserId INT, @RoleIds NVARCHAR(MAX), @ActedBy INT)
--   PROCEDURE security.usp_User_ChangePassword (@UserId INT, @NewPasswordHash NVARCHAR(500))
--   PROCEDURE security.usp_User_ClearLoginFailures (@UserId INT)
--   PROCEDURE security.usp_User_EndSessions (@UserId INT)
--   PROCEDURE security.usp_User_GetAll ()
--   PROCEDURE security.usp_User_GetForLogin (@Username NVARCHAR(100))
--   PROCEDURE security.usp_User_GetPermissions (@UserId INT)
--   PROCEDURE security.usp_User_RegisterLoginFailure (@UserId INT, @MaxAttempts INT, @LockoutMinutes INT)
--   PROCEDURE security.usp_User_RegisterLoginSuccess (@UserId INT)
--   PROCEDURE security.usp_User_SetRoles (@UserId INT, @RoleIds NVARCHAR(MAX), @AssignedBy INT)
--   PROCEDURE security.usp_UserSignature_Delete (@UserId INT)
--   PROCEDURE security.usp_UserSignature_GetAll ()
--   PROCEDURE security.usp_UserSignature_GetImage (@UserId INT)
--   PROCEDURE security.usp_UserSignature_Upsert (@UserId INT, @ImageBytes VARBINARY(MAX), @ContentType VARCHAR(30), @FileName NVARCHAR(260), @UpdatedBy INT)


-- ############################################################################################################
-- SCHEMA sis   (3 tables)
-- ############################################################################################################

-- ------------------------------------------------------------------------------------------------------------
-- sis.PAYMENT_METHOD_MAP
-- provenance: created by docs/133_sis_sends_branches_bookings.sql : exact
CREATE TABLE sis.PAYMENT_METHOD_MAP (
    PaymentMethodId              INT NOT NULL,
    SisPaymentName               NVARCHAR(100) NOT NULL,
    ModifiedByUserId             INT NULL,
    ModifiedAtUtc                DATETIME2(3) NOT NULL CONSTRAINT DF_SIS_PAYMENT_METHOD_MAP_Modified DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_SIS_PAYMENT_METHOD_MAP PRIMARY KEY CLUSTERED (PaymentMethodId)
);

-- ------------------------------------------------------------------------------------------------------------
-- sis.SEND_LOG
-- provenance: created by docs/133_sis_sends_branches_bookings.sql : exact
CREATE TABLE sis.SEND_LOG (
    SendId                       INT IDENTITY(1,1) NOT NULL,
    Kind                         VARCHAR(20) NOT NULL,
    RunId                        INT NULL,
    PostingId                    INT NULL,
    BookingId                    INT NULL,
    PaymentId                    INT NULL,
    UserId                       INT NULL,
    StartedUtc                   DATETIME2(3) NOT NULL CONSTRAINT DF_SIS_SEND_LOG_Started DEFAULT (sysutcdatetime()),
    FinishedUtc                  DATETIME2(3) NULL,
    DryRun                       BIT NOT NULL CONSTRAINT DF_SIS_SEND_LOG_DryRun DEFAULT ((0)),
    Host                         NVARCHAR(200) NULL,
    Path                         NVARCHAR(200) NULL,
    HttpStatus                   INT NULL,
    Saved                        BIT NULL,
    Outcome                      VARCHAR(20) NULL,
    RequestJson                  NVARCHAR(MAX) NULL,
    ResponseJson                 NVARCHAR(MAX) NULL,
    Message                      NVARCHAR(2000) NULL,
    CONSTRAINT PK_SIS_SEND_LOG PRIMARY KEY CLUSTERED (SendId),
    CONSTRAINT CK_SIS_SEND_LOG_Kind CHECK ([Kind]='BookingCancel' OR [Kind]='BookingPay' OR [Kind]='Booking' OR [Kind]='BookingCheck' OR [Kind]='Payroll' OR [Kind]='PayrollCheck'),
    CONSTRAINT CK_SIS_SEND_LOG_Outcome CHECK ([Outcome] IS NULL OR ([Outcome]='Error' OR [Outcome]='Lost' OR [Outcome]='NotAvailable' OR [Outcome]='Refused' OR [Outcome]='NotSaved' OR [Outcome]='Saved')),
    CONSTRAINT CK_SIS_SEND_LOG_Response CHECK ([ResponseJson] IS NULL OR len([ResponseJson])<=(64000))
);
CREATE NONCLUSTERED INDEX IX_SIS_SEND_LOG_Run ON sis.SEND_LOG (RunId, SendId) WHERE ([RunId] IS NOT NULL);
CREATE NONCLUSTERED INDEX IX_SIS_SEND_LOG_Booking ON sis.SEND_LOG (BookingId, SendId) WHERE ([BookingId] IS NOT NULL);

-- ------------------------------------------------------------------------------------------------------------
-- sis.SETTINGS
-- provenance: created by docs/133_sis_sends_branches_bookings.sql : exact
CREATE TABLE sis.SETTINGS (
    SettingsId                   TINYINT NOT NULL,
    InstalledAtUtc               DATETIME2(3) NOT NULL CONSTRAINT DF_SIS_SETTINGS_Installed DEFAULT (sysutcdatetime()),
    LinkSinceUtc                 DATETIME2(3) NULL,
    BookingsOn                   BIT NULL,
    BookingsFromDate             DATE NULL,
    BookingsBranchId             INT NULL,
    BookingsChangedByUserId      INT NULL,
    BookingsChangedAtUtc         DATETIME2(3) NULL,
    CONSTRAINT PK_SIS_SETTINGS PRIMARY KEY CLUSTERED (SettingsId),
    CONSTRAINT CK_SIS_SETTINGS_One CHECK ([SettingsId]=(1))
);

-- ------------------------------------------------------------------------------------------------------------
-- TRIGGERS of schema sis (0): name, table, events. No bodies.
--   (none)
-- VIEWS of schema sis (0): name. No bodies.
--   (none)
-- ROUTINES of schema sis (23): name, kind, parameters with types. No bodies.
--   PROCEDURE sis.usp_Bookings_Claim (@BookingId INT, @Part VARCHAR(10), @PaymentId INT, @Claimed BIT OUTPUT, @ImportPaymentId INT OUTPUT)
--   PROCEDURE sis.usp_Bookings_FinishCancel (@BookingId INT, @Outcome VARCHAR(12), @Message NVARCHAR(2000), @SendId INT, @RetryAfterSeconds INT)
--   PROCEDURE sis.usp_Bookings_FinishImport (@BookingId INT, @Outcome VARCHAR(12), @Message NVARCHAR(2000), @SisInvoiceId INT, @SisInvoiceNumber NVARCHAR(50), @SendId INT, @RetryAfterSeconds INT, @RealSent BIT, @ImportPaymentState VARCHAR(12), @ImportPaymentMessage NVARCHAR(2000))
--   PROCEDURE sis.usp_Bookings_FinishPayment (@PaymentId INT, @Outcome VARCHAR(12), @Message NVARCHAR(2000), @SisPaymentNumber NVARCHAR(50), @SendId INT, @RealSent BIT)
--   PROCEDURE sis.usp_Bookings_Get (@BookingId INT)
--   PROCEDURE sis.usp_Bookings_GetDue (@Take INT)
--   PROCEDURE sis.usp_Bookings_GetSettings (@Part VARCHAR(10))
--   PROCEDURE sis.usp_Bookings_MarkNotAvailable (@Message NVARCHAR(2000), @RetryAfterSeconds INT)
--   PROCEDURE sis.usp_Bookings_SaveSettings (@On BIT, @BranchId INT, @RoomsJson NVARCHAR(MAX), @MethodsJson NVARCHAR(MAX), @UserId INT)
--   PROCEDURE sis.usp_Bookings_SendAgain (@BookingId INT, @CheckedInSis BIT)
--   PROCEDURE sis.usp_Bookings_Sync ()
--   PROCEDURE sis.usp_BranchMap_Get (@Part VARCHAR(10))
--   PROCEDURE sis.usp_BranchMap_Save (@MapJson NVARCHAR(MAX), @SetNoBranch BIT, @NoBranchSisBranchId INT, @NoBranchSisBranchCode NVARCHAR(50), @NoBranchSisBranchName NVARCHAR(200), @NoBranchIsHeadOffice BIT, @UserId INT)
--   PROCEDURE sis.usp_PayrollNoBranch_Get (@PayrollRunId INT)
--   PROCEDURE sis.usp_PayrollSweep_GetDue (@Take INT)
--   PROCEDURE sis.usp_PostingRows_GetResults (@PayrollRunId INT)
--   PROCEDURE sis.usp_PostingRows_SetResults (@SisPostingId INT, @ResultsJson NVARCHAR(MAX))
--   PROCEDURE sis.usp_SendLog_Error (@Kind VARCHAR(20), @Message NVARCHAR(2000), @RunId INT, @BookingId INT, @PaymentId INT, @UserId INT)
--   PROCEDURE sis.usp_SendLog_Finish (@SendId INT, @Outcome VARCHAR(20), @HttpStatus INT, @Saved BIT, @ResponseJson NVARCHAR(MAX), @Message NVARCHAR(2000))
--   PROCEDURE sis.usp_SendLog_Get (@SendId INT)
--   PROCEDURE sis.usp_SendLog_GetRecent (@Take INT, @RunId INT, @BookingId INT)
--   PROCEDURE sis.usp_SendLog_Start (@Kind VARCHAR(20), @DryRun BIT, @Host NVARCHAR(200), @Path NVARCHAR(200), @RequestJson NVARCHAR(MAX), @RunId INT, @PostingId INT, @BookingId INT, @PaymentId INT, @UserId INT, @SendId INT OUTPUT)
--   PROCEDURE sis.usp_Summary_Get (@Take INT, @Part VARCHAR(10))


-- ############################################################################################################
-- SCHEMA workflow   (29 tables)
-- ############################################################################################################

-- ------------------------------------------------------------------------------------------------------------
-- workflow.AVAILABILITY_CHANGE
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.AVAILABILITY_CHANGE (
    AvailabilityChangeId         INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    EffectiveFrom                DATE NOT NULL,
    Reason                       NVARCHAR(500) NULL,
    AppliedAt                    DATETIME2(7) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_AVAILABILITY_CHANGE_CreatedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_AVAILABILITY_CHANGE PRIMARY KEY CLUSTERED (AvailabilityChangeId),
    CONSTRAINT UQ_AVAILABILITY_CHANGE_Request UNIQUE NONCLUSTERED (RequestInstanceId),
    CONSTRAINT FK_AVAILABILITY_CHANGE_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK_AVAILABILITY_CHANGE_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.AVAILABILITY_CHANGE_DAY
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.AVAILABILITY_CHANGE_DAY (
    AvailabilityChangeId         INT NOT NULL,
    DayOfWeek                    TINYINT NOT NULL,
    IsAvailable                  BIT NOT NULL,
    ShiftId                      INT NULL,
    CONSTRAINT PK_AVAILABILITY_CHANGE_DAY PRIMARY KEY CLUSTERED (AvailabilityChangeId, DayOfWeek),
    CONSTRAINT FK_AVAILABILITY_CHANGE_DAY_Change FOREIGN KEY (AvailabilityChangeId) REFERENCES workflow.AVAILABILITY_CHANGE (AvailabilityChangeId) ON DELETE CASCADE,
    CONSTRAINT CK_AVAILABILITY_CHANGE_DAY_Day CHECK ([DayOfWeek]>=(1) AND [DayOfWeek]<=(7))
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.DECISION_DETAIL
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.DECISION_DETAIL (
    DecisionDetailId             INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    StepNo                       INT NULL,
    DecisionCode                 VARCHAR(30) NULL,
    Detail                       NVARCHAR(MAX) NULL,
    CreatedByUserId              INT NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_DECISION_DETAIL_CreatedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_DECISION_DETAIL PRIMARY KEY CLUSTERED (DecisionDetailId),
    CONSTRAINT FK_DECISION_DETAIL_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.DECISION_TYPE
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/workflow_decision_types.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE workflow.DECISION_TYPE (
    DecisionTypeId               INT IDENTITY(1,1) NOT NULL,
    Code                         VARCHAR(30) NOT NULL,
    Label                        NVARCHAR(60) NOT NULL,
    Description                  NVARCHAR(300) NULL,
    EngineAction                 VARCHAR(20) NOT NULL,
    Tone                         VARCHAR(10) NOT NULL CONSTRAINT DF__DECISION_T__Tone__24485945 DEFAULT ('Neutral'),
    RequiresComment              BIT NOT NULL CONSTRAINT DF__DECISION___Requi__253C7D7E DEFAULT ((0)),
    RequiresAttachment           BIT NOT NULL CONSTRAINT DF__DECISION___Requi__2630A1B7 DEFAULT ((0)),
    RequiresTargetUser           BIT NOT NULL CONSTRAINT DF__DECISION___Requi__2724C5F0 DEFAULT ((0)),
    AllowsValueChange            BIT NOT NULL CONSTRAINT DF__DECISION___Allow__2818EA29 DEFAULT ((0)),
    WaitingOnRequester           BIT NOT NULL CONSTRAINT DF__DECISION___Waiti__290D0E62 DEFAULT ((0)),
    IsPrimary                    BIT NOT NULL CONSTRAINT DF__DECISION___IsPri__2A01329B DEFAULT ((0)),
    IsSelectable                 BIT NOT NULL CONSTRAINT DF__DECISION___IsSel__2AF556D4 DEFAULT ((1)),
    IsSystem                     BIT NOT NULL CONSTRAINT DF__DECISION___IsSys__2BE97B0D DEFAULT ((0)),
    IsActive                     BIT NOT NULL CONSTRAINT DF__DECISION___IsAct__2CDD9F46 DEFAULT ((1)),
    Icon                         VARCHAR(40) NULL,
    SortOrder                    INT NOT NULL CONSTRAINT DF__DECISION___SortO__2DD1C37F DEFAULT ((0)),
    CONSTRAINT PK__DECISION__5765D7FD31726E7E PRIMARY KEY CLUSTERED (DecisionTypeId),
    CONSTRAINT UQ__DECISION__A25C5AA7438C60D3 UNIQUE NONCLUSTERED (Code),
    CONSTRAINT CK_DecType_Action CHECK ([EngineAction]='Delegate' OR [EngineAction]='Hold' OR [EngineAction]='Reject' OR [EngineAction]='Approve'),
    CONSTRAINT CK_DecType_Target CHECK ([EngineAction]<>'Delegate' OR [RequiresTargetUser]=(1)),
    CONSTRAINT CK_DecType_Tone CHECK ([Tone]='Neutral' OR [Tone]='Negative' OR [Tone]='Positive')
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.EXIT_PERMISSION
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/workflow_exit_permission.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE workflow.EXIT_PERMISSION (
    ExitPermissionId             INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    ExitDate                     DATE NOT NULL,
    FromTime                     TIME(7) NOT NULL,
    ToTime                       TIME(7) NOT NULL,
    RequestedMinutes             INT NOT NULL,
    Reason                       NVARCHAR(300) NOT NULL,
    ConvertToLeave               BIT NOT NULL CONSTRAINT DF__EXIT_PERM__Conve__07AC1A97 DEFAULT ((1)),
    AppliedToAttendanceAt        DATETIME2(7) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF__EXIT_PERM__Creat__08A03ED0 DEFAULT (sysutcdatetime()),
    ApprovedMinutes              INT NULL,   -- added by docs/100_qa3_attendance.sql
    CONSTRAINT PK__EXIT_PER__13F02DF6F096AF47 PRIMARY KEY CLUSTERED (ExitPermissionId),
    CONSTRAINT UQ__EXIT_PER__F55CBDD2F9180AA0 UNIQUE NONCLUSTERED (RequestInstanceId),
    CONSTRAINT FK__EXIT_PERM__Emplo__06B7F65E FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK__EXIT_PERM__Reque__05C3D225 FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE,
    CONSTRAINT CK_ExitPerm_Minutes CHECK ([RequestedMinutes]>(0)),   -- named in docs/100_qa3_attendance.sql
    CONSTRAINT CK_ExitPerm_Times CHECK ([ToTime]>[FromTime])
);
CREATE NONCLUSTERED INDEX IX_ExitPerm_EmpDate ON workflow.EXIT_PERMISSION (EmployeeId, ExitDate);
CREATE NONCLUSTERED INDEX IX_ExitPerm_Pending ON workflow.EXIT_PERMISSION (AppliedToAttendanceAt) INCLUDE (EmployeeId, ExitDate);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.EXPENSE_REIMBURSEMENT
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.EXPENSE_REIMBURSEMENT (
    ExpenseReimbursementId       INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    ExpenseDate                  DATE NOT NULL,
    Category                     NVARCHAR(60) NOT NULL,
    Amount                       DECIMAL(18,2) NOT NULL,
    CurrencyCode                 CHAR(3) NOT NULL,
    AmountUsd                    DECIMAL(18,2) NULL,
    RateUsed                     DECIMAL(28,12) NULL,
    ThresholdUsd                 DECIMAL(18,2) NULL,
    ApprovedAmount               DECIMAL(18,2) NULL,
    Description                  NVARCHAR(500) NULL,
    ReimbursedInPayrollAt        DATETIME2(7) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_EXPENSE_REIMBURSEMENT_CreatedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_EXPENSE_REIMBURSEMENT PRIMARY KEY CLUSTERED (ExpenseReimbursementId),
    CONSTRAINT UQ_EXPENSE_REIMBURSEMENT_Request UNIQUE NONCLUSTERED (RequestInstanceId),
    CONSTRAINT FK_EXPENSE_REIMBURSEMENT_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK_EXPENSE_REIMBURSEMENT_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE,
    CONSTRAINT CK_EXPENSE_REIMBURSEMENT_Amount CHECK ([Amount]>(0))
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.LEAVE_REQUEST
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.LEAVE_REQUEST (
    LeaveRequestId               INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    LeaveTypeId                  INT NOT NULL,
    FromDate                     DATE NOT NULL,
    ToDate                       DATE NOT NULL,
    DaysRequested                DECIMAL(6,2) NOT NULL,
    DaysApproved                 DECIMAL(6,2) NULL,
    Reason                       NVARCHAR(500) NULL,
    RelationToEmployee           NVARCHAR(30) NULL,
    IsDiscretionary              BIT NOT NULL CONSTRAINT DF_LEAVE_REQUEST_IsDiscretionary DEFAULT ((0)),
    AppliedToLedgerAt            DATETIME2(7) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_LEAVE_REQUEST_CreatedAt DEFAULT (sysutcdatetime()),
    HalfDay                      CHAR(2) NULL,   -- added by docs/82_qa2_foundation.sql
    ApprovedToDate               DATE NULL,   -- added by docs/99_qa3_leave.sql
    PaidSnapshot                 BIT NULL,   -- added by docs/99_qa3_leave.sql
    CONSTRAINT PK_LEAVE_REQUEST PRIMARY KEY CLUSTERED (LeaveRequestId),
    CONSTRAINT UQ_LEAVE_REQUEST_Request UNIQUE NONCLUSTERED (RequestInstanceId),
    CONSTRAINT FK_LEAVE_REQUEST_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK_LEAVE_REQUEST_LeaveType FOREIGN KEY (LeaveTypeId) REFERENCES hr.LEAVE_TYPE (LeaveTypeId),
    CONSTRAINT FK_LEAVE_REQUEST_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE,
    CONSTRAINT CK_LEAVE_REQUEST_ApprovedToDate CHECK ([ApprovedToDate] IS NULL OR [ApprovedToDate]>=[FromDate] AND [ApprovedToDate]<=[ToDate]),   -- named in docs/99_qa3_leave.sql
    CONSTRAINT CK_LEAVE_REQUEST_Dates CHECK ([ToDate]>=[FromDate]),
    CONSTRAINT CK_LEAVE_REQUEST_HalfDay CHECK ([HalfDay] IS NULL OR ([HalfDay]='PM' OR [HalfDay]='AM'))   -- named in docs/82_qa2_foundation.sql
);
CREATE NONCLUSTERED INDEX IX_LEAVE_REQUEST_EmployeeDates ON workflow.LEAVE_REQUEST (EmployeeId, FromDate, ToDate);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.ONBOARDING
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.ONBOARDING (
    OnboardingId                 INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    CandidateName                NVARCHAR(150) NOT NULL,
    BranchId                     INT NOT NULL,
    DepartmentId                 INT NOT NULL,
    PositionId                   INT NOT NULL,
    StartDate                    DATE NOT NULL,
    NationalId                   NVARCHAR(50) NULL,
    NssfNumber                   NVARCHAR(50) NULL,
    TaxNumber                    NVARCHAR(50) NULL,
    BankAccount                  NVARCHAR(100) NULL,
    Notes                        NVARCHAR(500) NULL,
    CreatedEmployeeId            INT NULL,
    EmployeeCreatedAt            DATETIME2(7) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_ONBOARDING_CreatedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_ONBOARDING PRIMARY KEY CLUSTERED (OnboardingId),
    CONSTRAINT UQ_ONBOARDING_Request UNIQUE NONCLUSTERED (RequestInstanceId),
    CONSTRAINT FK_ONBOARDING_Branch FOREIGN KEY (BranchId) REFERENCES hr.BRANCH (BranchId),
    CONSTRAINT FK_ONBOARDING_CreatedEmployee FOREIGN KEY (CreatedEmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK_ONBOARDING_Department FOREIGN KEY (DepartmentId) REFERENCES hr.DEPARTMENT (DepartmentId),
    CONSTRAINT FK_ONBOARDING_Position FOREIGN KEY (PositionId) REFERENCES hr.POSITION (PositionId),
    CONSTRAINT FK_ONBOARDING_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.ONBOARDING_TASK
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.ONBOARDING_TASK (
    OnboardingTaskId             INT IDENTITY(1,1) NOT NULL,
    OnboardingId                 INT NOT NULL,
    Code                         VARCHAR(30) NOT NULL,
    Name                         NVARCHAR(100) NOT NULL,
    IsRequired                   BIT NOT NULL CONSTRAINT DF_ONBOARDING_TASK_IsRequired DEFAULT ((1)),
    SortOrder                    INT NOT NULL CONSTRAINT DF_ONBOARDING_TASK_SortOrder DEFAULT ((0)),
    CompletedAt                  DATETIME2(7) NULL,
    CompletedByUserId            INT NULL,
    Note                         NVARCHAR(300) NULL,
    CONSTRAINT PK_ONBOARDING_TASK PRIMARY KEY CLUSTERED (OnboardingTaskId),
    CONSTRAINT UQ_ONBOARDING_TASK UNIQUE NONCLUSTERED (OnboardingId, Code),
    CONSTRAINT FK_ONBOARDING_TASK_CompletedBy FOREIGN KEY (CompletedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_ONBOARDING_TASK_Onboarding FOREIGN KEY (OnboardingId) REFERENCES workflow.ONBOARDING (OnboardingId) ON DELETE CASCADE
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.ONBOARDING_TASK_TEMPLATE
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.ONBOARDING_TASK_TEMPLATE (
    Code                         VARCHAR(30) NOT NULL,
    Name                         NVARCHAR(100) NOT NULL,
    IsRequired                   BIT NOT NULL CONSTRAINT DF_ONBOARDING_TASK_TEMPLATE_IsRequired DEFAULT ((1)),
    SortOrder                    INT NOT NULL CONSTRAINT DF_ONBOARDING_TASK_TEMPLATE_SortOrder DEFAULT ((0)),
    IsActive                     BIT NOT NULL CONSTRAINT DF_ONBOARDING_TASK_TEMPLATE_IsActive DEFAULT ((1)),
    CONSTRAINT PK_ONBOARDING_TASK_TEMPLATE PRIMARY KEY CLUSTERED (Code)
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.OVERTIME_REQUEST
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.OVERTIME_REQUEST (
    OvertimeRequestId            INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    WorkDate                     DATE NOT NULL,
    RequestedMinutes             INT NOT NULL,
    ApprovedMinutes              INT NULL,
    RateMultiplier               DECIMAL(4,2) NOT NULL CONSTRAINT DF_OVERTIME_REQUEST_RateMultiplier DEFAULT ((1.50)),
    Reason                       NVARCHAR(500) NULL,
    AppliedToAttendanceAt        DATETIME2(7) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_OVERTIME_REQUEST_CreatedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_OVERTIME_REQUEST PRIMARY KEY CLUSTERED (OvertimeRequestId),
    CONSTRAINT UQ_OVERTIME_REQUEST_Request UNIQUE NONCLUSTERED (RequestInstanceId),
    CONSTRAINT FK_OVERTIME_REQUEST_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK_OVERTIME_REQUEST_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE,
    CONSTRAINT CK_OVERTIME_REQUEST_Minutes CHECK ([RequestedMinutes]>(0))
);
CREATE NONCLUSTERED INDEX IX_OVERTIME_REQUEST_EmployeeDate ON workflow.OVERTIME_REQUEST (EmployeeId, WorkDate);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.PAYROLL_ADJUSTMENT_REQUEST
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.PAYROLL_ADJUSTMENT_REQUEST (
    PayrollAdjustmentRequestId   INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    ComponentTypeId              INT NOT NULL,
    Amount                       DECIMAL(18,2) NOT NULL,
    CurrencyCode                 CHAR(3) NOT NULL,
    TargetPeriod                 CHAR(7) NOT NULL,
    CorrectsRunId                INT NULL,
    Reason                       NVARCHAR(300) NOT NULL,
    ApprovedAmount               DECIMAL(18,2) NULL,
    CreatedAdjustmentId          INT NULL,
    AdjustmentCreatedAt          DATETIME2(7) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_PAYROLL_ADJUSTMENT_REQUEST_CreatedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_PAYROLL_ADJUSTMENT_REQUEST PRIMARY KEY CLUSTERED (PayrollAdjustmentRequestId),
    CONSTRAINT UQ_PAYROLL_ADJUSTMENT_REQUEST_Request UNIQUE NONCLUSTERED (RequestInstanceId),
    CONSTRAINT FK_PAYROLL_ADJUSTMENT_REQUEST_ComponentType FOREIGN KEY (ComponentTypeId) REFERENCES hr.COMPONENT_TYPE (ComponentTypeId),
    CONSTRAINT FK_PAYROLL_ADJUSTMENT_REQUEST_CreatedAdjustment FOREIGN KEY (CreatedAdjustmentId) REFERENCES payroll.PAYROLL_ADJUSTMENT (PayrollAdjustmentId),
    CONSTRAINT FK_PAYROLL_ADJUSTMENT_REQUEST_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK_PAYROLL_ADJUSTMENT_REQUEST_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE,
    CONSTRAINT CK_PAYROLL_ADJUSTMENT_REQUEST_Amount CHECK ([Amount]>(0))
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.REQUEST_ATTACHMENT
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.REQUEST_ATTACHMENT (
    AttachmentId                 INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    StepNo                       INT NULL,
    UploadedByUserId             INT NOT NULL,
    FileName                     NVARCHAR(260) NOT NULL,
    ContentType                  VARCHAR(100) NOT NULL,
    ByteSize                     BIGINT NOT NULL,
    FileBytes                    VARBINARY(MAX) NOT NULL,
    Caption                      NVARCHAR(300) NULL,
    UploadedAt                   DATETIME2(7) NOT NULL CONSTRAINT DF_REQUEST_ATTACHMENT_UploadedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_REQUEST_ATTACHMENT PRIMARY KEY CLUSTERED (AttachmentId),
    CONSTRAINT FK_REQUEST_ATTACHMENT_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE,
    CONSTRAINT FK_REQUEST_ATTACHMENT_UploadedBy FOREIGN KEY (UploadedByUserId) REFERENCES security.USER (UserId)
);
CREATE NONCLUSTERED INDEX IX_REQUEST_ATTACHMENT_Request ON workflow.REQUEST_ATTACHMENT (RequestInstanceId, StepNo);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.REQUEST_INSTANCE
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/workflow_core.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE workflow.REQUEST_INSTANCE (
    RequestInstanceId            INT IDENTITY(1,1) NOT NULL,
    RequestTypeId                INT NOT NULL,
    WorkflowDefinitionId         INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    RaisedByUserId               INT NOT NULL,
    Status                       VARCHAR(20) NOT NULL CONSTRAINT DF__REQUEST_I__Statu__2FEF161B DEFAULT ('Pending'),
    CurrentStepNo                INT NULL,
    Title                        NVARCHAR(150) NULL,
    SubmittedAt                  DATETIME2(7) NOT NULL CONSTRAINT DF__REQUEST_I__Submi__30E33A54 DEFAULT (sysutcdatetime()),
    ClosedAt                     DATETIME2(7) NULL,
    ClosedReason                 NVARCHAR(300) NULL,
    OriginalWorkflowDefinitionId INT NULL,   -- added by docs/101_qa3_workflow.sql
    VersionMovedAt               DATETIME2(7) NULL,
    VersionMovedBy               INT NULL,
    CONSTRAINT PK__REQUEST___F55CBDD3553DA761 PRIMARY KEY CLUSTERED (RequestInstanceId),
    CONSTRAINT FK__REQUEST_I__Emplo__2E06CDA9 FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK__REQUEST_I__Origi__31D75E8D FOREIGN KEY (OriginalWorkflowDefinitionId) REFERENCES workflow.WORKFLOW_DEFINITION (WorkflowDefinitionId),
    CONSTRAINT FK__REQUEST_I__Raise__2EFAF1E2 FOREIGN KEY (RaisedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK__REQUEST_I__Reque__2C1E8537 FOREIGN KEY (RequestTypeId) REFERENCES workflow.REQUEST_TYPE (RequestTypeId),
    CONSTRAINT FK__REQUEST_I__Versi__32CB82C6 FOREIGN KEY (VersionMovedBy) REFERENCES security.USER (UserId),
    CONSTRAINT FK__REQUEST_I__Workf__2D12A970 FOREIGN KEY (WorkflowDefinitionId) REFERENCES workflow.WORKFLOW_DEFINITION (WorkflowDefinitionId),
    CONSTRAINT CK_ReqInst_Status CHECK ([Status]='Cancelled' OR [Status]='Rejected' OR [Status]='Approved' OR [Status]='OnHold' OR [Status]='Pending' OR [Status]='Draft')
);
CREATE NONCLUSTERED INDEX IX_ReqInst_Employee ON workflow.REQUEST_INSTANCE (EmployeeId, Status);
CREATE NONCLUSTERED INDEX IX_ReqInst_Status ON workflow.REQUEST_INSTANCE (Status, SubmittedAt);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.REQUEST_NOTE
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.REQUEST_NOTE (
    NoteId                       INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    StepNo                       INT NULL,
    AuthorUserId                 INT NOT NULL,
    NoteText                     NVARCHAR(2000) NOT NULL,
    IsHoldResponse               BIT NOT NULL CONSTRAINT DF_REQUEST_NOTE_IsHoldResponse DEFAULT ((0)),
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_REQUEST_NOTE_CreatedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_REQUEST_NOTE PRIMARY KEY CLUSTERED (NoteId),
    CONSTRAINT FK_REQUEST_NOTE_Author FOREIGN KEY (AuthorUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_REQUEST_NOTE_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE
);
CREATE NONCLUSTERED INDEX IX_REQUEST_NOTE_Request ON workflow.REQUEST_NOTE (RequestInstanceId, CreatedAt);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.REQUEST_REVERSAL
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.REQUEST_REVERSAL (
    ReversalId                   INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    Kind                         VARCHAR(20) NOT NULL,
    Reason                       NVARCHAR(300) NOT NULL,
    FirstSignUserId              INT NOT NULL,
    FirstSignRole                NVARCHAR(30) NOT NULL,
    SecondSignUserId             INT NULL,
    SecondSignRole               NVARCHAR(30) NULL,
    CompletedAt                  DATETIME2(7) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_REQUEST_REVERSAL_CreatedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_REQUEST_REVERSAL PRIMARY KEY CLUSTERED (ReversalId),
    CONSTRAINT FK_REQUEST_REVERSAL_FirstSign FOREIGN KEY (FirstSignUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_REQUEST_REVERSAL_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE,
    CONSTRAINT FK_REQUEST_REVERSAL_SecondSign FOREIGN KEY (SecondSignUserId) REFERENCES security.USER (UserId),
    CONSTRAINT CK_REQUEST_REVERSAL_Kind CHECK ([Kind]='Reopen' OR [Kind]='Retract')
);
CREATE NONCLUSTERED INDEX IX_REQUEST_REVERSAL_Request ON workflow.REQUEST_REVERSAL (RequestInstanceId, Kind, CompletedAt);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.REQUEST_STEP_INSTANCE
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/workflow_core.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE workflow.REQUEST_STEP_INSTANCE (
    RequestStepInstanceId        INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    StepNo                       INT NOT NULL,
    Name                         NVARCHAR(80) NOT NULL,
    ApproverType                 VARCHAR(20) NOT NULL,
    ResolvedUserId               INT NULL,
    ApproverRoleId               INT NULL,
    Status                       VARCHAR(20) NOT NULL CONSTRAINT DF__REQUEST_S__Statu__3A6CA48E DEFAULT ('Pending'),
    ActedByUserId                INT NULL,
    ActedAt                      DATETIME2(7) NULL,
    Comment                      NVARCHAR(1000) NULL,
    SkipReason                   NVARCHAR(200) NULL,
    FallbackRoleId               INT NULL,
    Decision                     VARCHAR(30) NULL,
    RejectionEndsRequest         BIT NOT NULL CONSTRAINT DF_REQUEST_STEP_INSTANCE_RejectionEndsRequest DEFAULT ((0)),
    HoldReason                   NVARCHAR(500) NULL,
    HoldSetAt                    DATETIME2(7) NULL,
    HoldSetByUserId              INT NULL,
    WaitingOnRequester           BIT NOT NULL CONSTRAINT DF_REQUEST_STEP_INSTANCE_WaitingOnRequester DEFAULT ((0)),
    SignedWithPassword           BIT NOT NULL CONSTRAINT DF_REQUEST_STEP_INSTANCE_SignedWithPassword DEFAULT ((0)),
    DelegatedToDeputyAt          DATETIME2(7) NULL,
    DeputyDelegatedByUserId      INT NULL,
    ValueBefore                  NVARCHAR(100) NULL,
    DelegatedFromUserId          INT NULL,
    DelegatedAt                  DATETIME2(7) NULL,
    DelegatedToUserId            INT NULL,
    DraftDecisionCode            VARCHAR(30) NULL,
    DraftComment                 NVARCHAR(1000) NULL,
    DraftValue                   NVARCHAR(100) NULL,
    DraftTargetUserId            INT NULL,
    DraftWaitingOnRequester      BIT NOT NULL CONSTRAINT DF__REQUEST_S__Draft__3EFC4F81 DEFAULT ((0)),
    DraftSavedByUserId           INT NULL,
    DraftSavedAt                 DATETIME2(7) NULL,
    CONSTRAINT PK__REQUEST___A7408EA8238CBA82 PRIMARY KEY CLUSTERED (RequestStepInstanceId),
    CONSTRAINT UQ_ReqStep UNIQUE NONCLUSTERED (RequestInstanceId, StepNo),
    CONSTRAINT FK__REQUEST_S__Acted__3B60C8C7 FOREIGN KEY (ActedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK__REQUEST_S__Appro__39788055 FOREIGN KEY (ApproverRoleId) REFERENCES security.ROLE (RoleId),
    CONSTRAINT FK__REQUEST_S__Deleg__3572E547 FOREIGN KEY (DelegatedFromUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK__REQUEST_S__Deleg__3C1FE2D6 FOREIGN KEY (DelegatedToUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK__REQUEST_S__Draft__3FF073BA FOREIGN KEY (DraftTargetUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK__REQUEST_S__Draft__40E497F3 FOREIGN KEY (DraftSavedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK__REQUEST_S__Reque__379037E3 FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE,
    CONSTRAINT FK__REQUEST_S__Resol__38845C1C FOREIGN KEY (ResolvedUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_REQUEST_STEP_INSTANCE_DeputyDelegatedBy FOREIGN KEY (DeputyDelegatedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_REQUEST_STEP_INSTANCE_FallbackRole FOREIGN KEY (FallbackRoleId) REFERENCES security.ROLE (RoleId),
    CONSTRAINT FK_REQUEST_STEP_INSTANCE_HoldSetBy FOREIGN KEY (HoldSetByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT CK_ReqStep_Status CHECK ([Status]='Skipped' OR [Status]='Rejected' OR [Status]='Approved' OR [Status]='OnHold' OR [Status]='Pending')
);
CREATE NONCLUSTERED INDEX IX_ReqStep_Pending ON workflow.REQUEST_STEP_INSTANCE (Status, ResolvedUserId) INCLUDE (RequestInstanceId, StepNo);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.REQUEST_TYPE
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/workflow_core.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE workflow.REQUEST_TYPE (
    RequestTypeId                INT IDENTITY(1,1) NOT NULL,
    Code                         VARCHAR(30) NOT NULL,
    Name                         NVARCHAR(80) NOT NULL,
    Description                  NVARCHAR(300) NULL,
    IsActive                     BIT NOT NULL CONSTRAINT DF__REQUEST_T__IsAct__18178C8A DEFAULT ((1)),
    Icon                         VARCHAR(40) NULL,
    MenuLabel                    NVARCHAR(60) NULL,
    SortOrder                    INT NOT NULL CONSTRAINT DF__REQUEST_T__SortO__45A94D10 DEFAULT ((0)),
    CONSTRAINT PK__REQUEST___4D328B83338A19F4 PRIMARY KEY CLUSTERED (RequestTypeId),
    CONSTRAINT UQ__REQUEST___A25C5AA71775E566 UNIQUE NONCLUSTERED (Code)
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.ROSTER_APPROVAL
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.ROSTER_APPROVAL (
    RosterApprovalId             INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    BranchId                     INT NOT NULL,
    MonthDate                    DATE NOT NULL,
    AppliedAt                    DATETIME2(7) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_ROSTER_APPROVAL_CreatedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_ROSTER_APPROVAL PRIMARY KEY CLUSTERED (RosterApprovalId),
    CONSTRAINT UQ_ROSTER_APPROVAL_Request UNIQUE NONCLUSTERED (RequestInstanceId),
    CONSTRAINT FK_ROSTER_APPROVAL_Branch FOREIGN KEY (BranchId) REFERENCES hr.BRANCH (BranchId),
    CONSTRAINT FK_ROSTER_APPROVAL_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE
);
CREATE NONCLUSTERED INDEX IX_ROSTER_APPROVAL_BranchMonth ON workflow.ROSTER_APPROVAL (BranchId, MonthDate);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.SALARY_ADVANCE_REQUEST
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.SALARY_ADVANCE_REQUEST (
    SalaryAdvanceRequestId       INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    Amount                       DECIMAL(18,2) NOT NULL,
    CurrencyCode                 CHAR(3) NOT NULL,
    MonthlyDeduction             DECIMAL(18,2) NOT NULL,
    FirstDeductionPeriod         CHAR(7) NOT NULL,
    Reason                       NVARCHAR(300) NULL,
    ApprovedAmount               DECIMAL(18,2) NULL,
    ApprovedMonthlyDeduction     DECIMAL(18,2) NULL,
    CreatedAdvanceId             INT NULL,
    AdvanceCreatedAt             DATETIME2(7) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_SALARY_ADVANCE_REQUEST_CreatedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_SALARY_ADVANCE_REQUEST PRIMARY KEY CLUSTERED (SalaryAdvanceRequestId),
    CONSTRAINT UQ_SALARY_ADVANCE_REQUEST_Request UNIQUE NONCLUSTERED (RequestInstanceId),
    CONSTRAINT FK_SALARY_ADVANCE_REQUEST_CreatedAdvance FOREIGN KEY (CreatedAdvanceId) REFERENCES payroll.SALARY_ADVANCE (SalaryAdvanceId),
    CONSTRAINT FK_SALARY_ADVANCE_REQUEST_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK_SALARY_ADVANCE_REQUEST_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE,
    CONSTRAINT CK_SALARY_ADVANCE_REQUEST_Amount CHECK ([Amount]>(0) AND [MonthlyDeduction]>(0))
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.SEPARATION
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.SEPARATION (
    SeparationId                 INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    SeparationType               VARCHAR(20) NULL,
    NoticeGivenDate              DATE NULL,
    LastWorkingDate              DATE NOT NULL,
    ServiceYears                 DECIMAL(6,2) NULL,
    RequiredNoticeDays           INT NULL,
    NoticeGivenDays              INT NULL,
    NoticeShortfallDays          INT NULL,
    Reason                       NVARCHAR(500) NULL,
    CurrencyCode                 CHAR(3) NULL,
    UnusedLeaveDays              DECIMAL(6,2) NULL,
    UnusedLeaveAmount            DECIMAL(18,2) NULL,
    IndemnityAmount              DECIMAL(18,2) NULL,
    NoticePayAmount              DECIMAL(18,2) NULL,
    OtherDues                    DECIMAL(18,2) NULL,
    Deductions                   DECIMAL(18,2) NULL,
    SettlementNote               NVARCHAR(500) NULL,
    PreparedAt                   DATETIME2(7) NULL,
    PreparedByUserId             INT NULL,
    AppliedAt                    DATETIME2(7) NULL,
    LeaveClearedAt               DATETIME2(7) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_SEPARATION_CreatedAt DEFAULT (sysutcdatetime()),
    PaidInPayslipId              INT NULL,   -- added by docs/103_qa3_payroll.sql
    CONSTRAINT PK_SEPARATION PRIMARY KEY CLUSTERED (SeparationId),
    CONSTRAINT UQ_SEPARATION_Request UNIQUE NONCLUSTERED (RequestInstanceId),
    CONSTRAINT FK_SEPARATION_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK_SEPARATION_PreparedBy FOREIGN KEY (PreparedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_SEPARATION_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE,
    CONSTRAINT CK_SEPARATION_Type CHECK ([SeparationType] IS NULL OR ([SeparationType]='Retirement' OR [SeparationType]='EndOfContract' OR [SeparationType]='Termination' OR [SeparationType]='Resignation'))
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.SHIFT_SWAP
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.SHIFT_SWAP (
    ShiftSwapId                  INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    RequesterEmployeeId          INT NOT NULL,
    CounterpartEmployeeId        INT NOT NULL,
    RequesterDate                DATE NOT NULL,
    CounterpartDate              DATE NOT NULL,
    ConsentAssertedByUserId      INT NULL,
    AppliedAt                    DATETIME2(7) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_SHIFT_SWAP_CreatedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_SHIFT_SWAP PRIMARY KEY CLUSTERED (ShiftSwapId),
    CONSTRAINT UQ_SHIFT_SWAP_Request UNIQUE NONCLUSTERED (RequestInstanceId),
    CONSTRAINT FK_SHIFT_SWAP_ConsentAssertedBy FOREIGN KEY (ConsentAssertedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK_SHIFT_SWAP_Counterpart FOREIGN KEY (CounterpartEmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT FK_SHIFT_SWAP_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE,
    CONSTRAINT FK_SHIFT_SWAP_Requester FOREIGN KEY (RequesterEmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId),
    CONSTRAINT CK_SHIFT_SWAP_People CHECK ([RequesterEmployeeId]<>[CounterpartEmployeeId])
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.TIP_DISTRIBUTION
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.TIP_DISTRIBUTION (
    TipDistributionId            INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    BranchId                     INT NOT NULL,
    ShiftDate                    DATE NOT NULL,
    FinalizedAt                  DATETIME2(7) NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF_TIP_DISTRIBUTION_CreatedAt DEFAULT (sysutcdatetime()),
    CONSTRAINT PK_TIP_DISTRIBUTION PRIMARY KEY CLUSTERED (TipDistributionId),
    CONSTRAINT UQ_TIP_DISTRIBUTION_Request UNIQUE NONCLUSTERED (RequestInstanceId),
    CONSTRAINT FK_TIP_DISTRIBUTION_Branch FOREIGN KEY (BranchId) REFERENCES hr.BRANCH (BranchId),
    CONSTRAINT FK_TIP_DISTRIBUTION_Request FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.TIP_DISTRIBUTION_AMOUNT
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.TIP_DISTRIBUTION_AMOUNT (
    TipDistributionId            INT NOT NULL,
    CurrencyCode                 CHAR(3) NOT NULL,
    TotalAmount                  DECIMAL(18,2) NOT NULL,
    CONSTRAINT PK_TIP_DISTRIBUTION_AMOUNT PRIMARY KEY CLUSTERED (TipDistributionId, CurrencyCode),
    CONSTRAINT FK_TIP_DISTRIBUTION_AMOUNT_Distribution FOREIGN KEY (TipDistributionId) REFERENCES workflow.TIP_DISTRIBUTION (TipDistributionId) ON DELETE CASCADE,
    CONSTRAINT CK_TIP_DISTRIBUTION_AMOUNT_Positive CHECK ([TotalAmount]>(0))
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.TIP_DISTRIBUTION_LINE
-- provenance: base table: columns INFERRED from the code, not verified against production
CREATE TABLE workflow.TIP_DISTRIBUTION_LINE (
    TipDistributionLineId        INT IDENTITY(1,1) NOT NULL,
    TipDistributionId            INT NOT NULL,
    EmployeeId                   INT NOT NULL,
    CurrencyCode                 CHAR(3) NOT NULL,
    Amount                       DECIMAL(18,2) NOT NULL,
    CONSTRAINT PK_TIP_DISTRIBUTION_LINE PRIMARY KEY CLUSTERED (TipDistributionLineId),
    CONSTRAINT UQ_TIP_DISTRIBUTION_LINE UNIQUE NONCLUSTERED (TipDistributionId, EmployeeId, CurrencyCode),
    CONSTRAINT FK_TIP_DISTRIBUTION_LINE_Distribution FOREIGN KEY (TipDistributionId) REFERENCES workflow.TIP_DISTRIBUTION (TipDistributionId) ON DELETE CASCADE,
    CONSTRAINT FK_TIP_DISTRIBUTION_LINE_Employee FOREIGN KEY (EmployeeId) REFERENCES hr.EMPLOYEE (EmployeeId)
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.WORKFLOW_DEFINITION
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/workflow_core.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE workflow.WORKFLOW_DEFINITION (
    WorkflowDefinitionId         INT IDENTITY(1,1) NOT NULL,
    RequestTypeId                INT NOT NULL,
    Version                      INT NOT NULL,
    Status                       VARCHAR(20) NOT NULL CONSTRAINT DF__WORKFLOW___Statu__1CDC41A7 DEFAULT ('Draft'),
    Notes                        NVARCHAR(300) NULL,
    PublishedAt                  DATETIME2(7) NULL,
    PublishedBy                  INT NULL,
    CreatedAt                    DATETIME2(7) NOT NULL CONSTRAINT DF__WORKFLOW___Creat__1EC48A19 DEFAULT (sysutcdatetime()),
    CreatedBy                    INT NULL,
    MinRequesterTier             INT NULL,
    CONSTRAINT PK__WORKFLOW__30FF7BF6D430581D PRIMARY KEY CLUSTERED (WorkflowDefinitionId),
    CONSTRAINT UQ_WfDef_Version UNIQUE NONCLUSTERED (RequestTypeId, Version),
    CONSTRAINT FK__WORKFLOW___Creat__1FB8AE52 FOREIGN KEY (CreatedBy) REFERENCES security.USER (UserId),
    CONSTRAINT FK__WORKFLOW___Publi__1DD065E0 FOREIGN KEY (PublishedBy) REFERENCES security.USER (UserId),
    CONSTRAINT FK__WORKFLOW___Reque__1BE81D6E FOREIGN KEY (RequestTypeId) REFERENCES workflow.REQUEST_TYPE (RequestTypeId),
    CONSTRAINT CK_WfDef_Status CHECK ([Status]='Retired' OR [Status]='Active' OR [Status]='Draft')
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.WORKFLOW_SIGNATURE
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/workflow_core.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE workflow.WORKFLOW_SIGNATURE (
    SignatureId                  INT IDENTITY(1,1) NOT NULL,
    RequestInstanceId            INT NOT NULL,
    StepNo                       INT NULL,
    Action                       VARCHAR(20) NOT NULL,
    ActedByUserId                INT NULL,
    ActedAt                      DATETIME2(7) NOT NULL CONSTRAINT DF__WORKFLOW___Acted__4119A21D DEFAULT (sysutcdatetime()),
    Comment                      NVARCHAR(300) NULL,
    SignedWithPassword           BIT NOT NULL CONSTRAINT DF_WORKFLOW_SIGNATURE_SignedWithPassword DEFAULT ((0)),
    SignatureImage               VARBINARY(MAX) NULL,
    SignatureContentType         VARCHAR(30) NULL,
    RetractedAt                  DATETIME2(7) NULL,
    RetractedReason              NVARCHAR(300) NULL,
    CONSTRAINT PK__WORKFLOW__3DCA57A90B6186E1 PRIMARY KEY CLUSTERED (SignatureId),
    CONSTRAINT FK__WORKFLOW___Acted__40257DE4 FOREIGN KEY (ActedByUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK__WORKFLOW___Reque__3F3159AB FOREIGN KEY (RequestInstanceId) REFERENCES workflow.REQUEST_INSTANCE (RequestInstanceId) ON DELETE CASCADE,
    CONSTRAINT CK_WfSig_Action CHECK ([Action]='Reclaimed' OR [Action]='Delegated' OR [Action]='Reopened' OR [Action]='Withdrawn' OR [Action]='Resumed' OR [Action]='OnHold' OR [Action]='VersionMoved' OR [Action]='Cancelled' OR [Action]='Skipped' OR [Action]='Rejected' OR [Action]='Approved' OR [Action]='Submitted')
);
CREATE NONCLUSTERED INDEX IX_WfSig_Request ON workflow.WORKFLOW_SIGNATURE (RequestInstanceId, ActedAt);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.WORKFLOW_STEP
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/workflow_core.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE workflow.WORKFLOW_STEP (
    WorkflowStepId               INT IDENTITY(1,1) NOT NULL,
    WorkflowDefinitionId         INT NOT NULL,
    StepNo                       INT NOT NULL,
    Name                         NVARCHAR(80) NOT NULL,
    ApproverType                 VARCHAR(20) NOT NULL,
    ApproverRoleId               INT NULL,
    ApproverUserId               INT NULL,
    IsMandatory                  BIT NOT NULL CONSTRAINT DF__WORKFLOW___IsMan__2759D01A DEFAULT ((1)),
    FallbackRoleId               INT NULL,
    CanAdjust                    BIT NOT NULL CONSTRAINT DF_WORKFLOW_STEP_CanAdjust DEFAULT ((0)),
    RequiresComment              BIT NOT NULL CONSTRAINT DF_WORKFLOW_STEP_RequiresComment DEFAULT ((0)),
    RequiresSignature            BIT NOT NULL CONSTRAINT DF_WORKFLOW_STEP_RequiresSignature DEFAULT ((0)),
    EscalationLevels             INT NOT NULL CONSTRAINT DF_WORKFLOW_STEP_EscalationLevels DEFAULT ((1)),
    CONSTRAINT PK__WORKFLOW__36121461B4101015 PRIMARY KEY CLUSTERED (WorkflowStepId),
    CONSTRAINT UQ_WfStep UNIQUE NONCLUSTERED (WorkflowDefinitionId, StepNo),
    CONSTRAINT FK__WORKFLOW___Appro__257187A8 FOREIGN KEY (ApproverRoleId) REFERENCES security.ROLE (RoleId),
    CONSTRAINT FK__WORKFLOW___Appro__2665ABE1 FOREIGN KEY (ApproverUserId) REFERENCES security.USER (UserId),
    CONSTRAINT FK__WORKFLOW___Workf__247D636F FOREIGN KEY (WorkflowDefinitionId) REFERENCES workflow.WORKFLOW_DEFINITION (WorkflowDefinitionId) ON DELETE CASCADE,
    CONSTRAINT FK_WORKFLOW_STEP_FallbackRole FOREIGN KEY (FallbackRoleId) REFERENCES security.ROLE (RoleId),
    CONSTRAINT CK_WfStep_Target CHECK ([ApproverType]='Role' AND [ApproverRoleId] IS NOT NULL OR [ApproverType]='SpecificUser' AND [ApproverUserId] IS NOT NULL OR [ApproverType]='BranchManager' OR [ApproverType]='LineManager'),
    CONSTRAINT CK_WfStep_Type CHECK ([ApproverType]='LineManager' OR [ApproverType]='BranchManager' OR [ApproverType]='Role' OR [ApproverType]='SpecificUser')
);

-- ------------------------------------------------------------------------------------------------------------
-- workflow.WORKFLOW_STEP_DECISION
-- provenance: base table: columns INFERRED from the code, not verified against production (an unnumbered script, docs/workflow_decision_types.sql, older than production, has a CREATE TABLE for it)
CREATE TABLE workflow.WORKFLOW_STEP_DECISION (
    WorkflowStepId               INT NOT NULL,
    DecisionTypeId               INT NOT NULL,
    CONSTRAINT PK_StepDecision PRIMARY KEY CLUSTERED (WorkflowStepId, DecisionTypeId),
    CONSTRAINT FK__WORKFLOW___Decis__347EC10E FOREIGN KEY (DecisionTypeId) REFERENCES workflow.DECISION_TYPE (DecisionTypeId),
    CONSTRAINT FK__WORKFLOW___Workf__338A9CD5 FOREIGN KEY (WorkflowStepId) REFERENCES workflow.WORKFLOW_STEP (WorkflowStepId) ON DELETE CASCADE
);

-- ------------------------------------------------------------------------------------------------------------
-- TRIGGERS of schema workflow (0): name, table, events. No bodies.
--   (none)
-- VIEWS of schema workflow (0): name. No bodies.
--   (none)
-- ROUTINES of schema workflow (115): name, kind, parameters with types. No bodies.
--   FUNCTION (scalar) workflow.fn_ApproverIsAbsent (@UserId INT) RETURNS BIT
--   FUNCTION (scalar) workflow.fn_CanUserActOnStep (@RequestStepInstanceId INT, @UserId INT) RETURNS BIT
--   FUNCTION (scalar) workflow.fn_ReopenConflict (@RequestInstanceId INT) RETURNS NVARCHAR(300)
--   FUNCTION (scalar) workflow.fn_ResolveApprover (@ApproverType VARCHAR(20), @ApproverUserId INT, @EmployeeId INT, @EscalationLevels INT) RETURNS INT
--   FUNCTION (scalar) workflow.fn_ReversalBlockReason (@RequestInstanceId INT) RETURNS NVARCHAR(300)
--   FUNCTION (scalar) workflow.fn_ReversalUndoBlock (@RequestInstanceId INT) RETURNS NVARCHAR(300)
--   PROCEDURE workflow.usp_Attachment_Add (@RequestInstanceId INT, @StepNo INT, @UploadedByUserId INT, @FileName NVARCHAR(260), @ContentType VARCHAR(100), @FileBytes VARBINARY(MAX), @Caption NVARCHAR(300))
--   PROCEDURE workflow.usp_Attachment_Delete (@AttachmentId INT, @ActedByUserId INT)
--   PROCEDURE workflow.usp_Attachment_GetFile (@AttachmentId INT)
--   PROCEDURE workflow.usp_Attachment_GetForRequest (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_Availability_Create (@EmployeeId INT, @RaisedByUserId INT, @EffectiveFrom DATE, @DaysJson NVARCHAR(MAX), @Reason NVARCHAR(500), @Title NVARCHAR(150))
--   PROCEDURE workflow.usp_Availability_Decide (@RequestInstanceId INT, @ActedByUserId INT, @DaysJson NVARCHAR(MAX), @Comment NVARCHAR(1000), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_Availability_GetConflicts (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_Availability_GetPayload (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_DecisionType_GetAll (@IncludeInactive BIT)
--   PROCEDURE workflow.usp_DecisionType_Upsert (@Code VARCHAR(30), @Label NVARCHAR(60), @Description NVARCHAR(300), @EngineAction VARCHAR(20), @Tone VARCHAR(10), @RequiresComment BIT, @RequiresAttachment BIT, @RequiresTargetUser BIT, @AllowsValueChange BIT, @WaitingOnRequester BIT, @IsActive BIT, @Icon VARCHAR(40), @SortOrder INT)
--   PROCEDURE workflow.usp_Definition_AddStep (@WorkflowDefinitionId INT, @StepNo INT, @Name NVARCHAR(80), @ApproverType VARCHAR(20), @ApproverRoleId INT, @ApproverUserId INT, @FallbackRoleId INT, @IsMandatory BIT, @CanAdjust BIT, @RequiresComment BIT, @RequiresSignature BIT, @EscalationLevels INT)
--   PROCEDURE workflow.usp_Definition_CopyStepsFrom (@TargetDefinitionId INT, @SourceDefinitionId INT, @ReplaceExisting BIT)
--   PROCEDURE workflow.usp_Definition_CreateDraft (@RequestTypeId INT, @Notes NVARCHAR(300), @CreatedBy INT)
--   PROCEDURE workflow.usp_Definition_DeleteDraft (@WorkflowDefinitionId INT)
--   PROCEDURE workflow.usp_Definition_GetActive (@RequestTypeCode VARCHAR(30), @ForEmployeeId INT)
--   PROCEDURE workflow.usp_Definition_GetAll (@RequestTypeId INT)
--   PROCEDURE workflow.usp_Definition_GetCopySources ()
--   PROCEDURE workflow.usp_Definition_GetSteps (@WorkflowDefinitionId INT)
--   PROCEDURE workflow.usp_Definition_Publish (@WorkflowDefinitionId INT, @PublishedBy INT)
--   PROCEDURE workflow.usp_Definition_SetMinTier (@WorkflowDefinitionId INT, @MinRequesterTier INT)
--   PROCEDURE workflow.usp_Definition_SetStepDecisions (@WorkflowStepId INT, @DecisionCodes NVARCHAR(500))
--   PROCEDURE workflow.usp_ExitPermission_ApplyToAttendance (@ExitPermissionId INT, @WorkDate DATE, @Quiet BIT)
--   PROCEDURE workflow.usp_ExitPermission_Create (@EmployeeId INT, @RaisedByUserId INT, @ExitDate DATE, @FromTime TIME(7), @ToTime TIME(7), @Reason NVARCHAR(300), @ConvertToLeave BIT, @Title NVARCHAR(150))
--   PROCEDURE workflow.usp_ExitPermission_Decide (@RequestInstanceId INT, @ActedByUserId INT, @ApprovedMinutes INT, @Comment NVARCHAR(1000), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_ExitPermission_GetByRequest (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_ExitPermission_GetForEmployee (@EmployeeId INT, @FromDate DATE, @ToDate DATE)
--   PROCEDURE workflow.usp_ExitPermission_GetPendingApplication ()
--   PROCEDURE workflow.usp_ExitPermission_PostDay (@EmployeeId INT, @WorkDate DATE, @LeaveTypeId INT, @PostedBy INT, @Note NVARCHAR(200), @LedgerRowPosted BIT OUTPUT)
--   PROCEDURE workflow.usp_ExitPermission_PostLeaveUsage (@PeriodYearMonth CHAR(7), @LeaveTypeId INT, @PostedBy INT)
--   PROCEDURE workflow.usp_ExitPermission_RepostDay (@EmployeeId INT, @WorkDate DATE)
--   PROCEDURE workflow.usp_ExitPermission_WithdrawDecision (@RequestInstanceId INT, @StepNo INT, @ActedByUserId INT, @Reason NVARCHAR(500), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_Expense_Create (@EmployeeId INT, @RaisedByUserId INT, @ExpenseDate DATE, @Category NVARCHAR(60), @Amount DECIMAL(18,2), @CurrencyCode CHAR(3), @Description NVARCHAR(500), @Title NVARCHAR(150))
--   PROCEDURE workflow.usp_Expense_Decide (@RequestInstanceId INT, @ActedByUserId INT, @ApprovedAmount DECIMAL(18,2), @Comment NVARCHAR(1000), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_Expense_GetForEmployee (@EmployeeId INT, @FromDate DATE, @ToDate DATE)
--   PROCEDURE workflow.usp_Expense_GetPayload (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_LeaveRequest_Create (@EmployeeId INT, @RaisedByUserId INT, @LeaveTypeId INT, @FromDate DATE, @ToDate DATE, @Reason NVARCHAR(500), @Title NVARCHAR(150), @RelationToEmployee NVARCHAR(30), @HalfDay CHAR(2))
--   PROCEDURE workflow.usp_LeaveRequest_Decide (@RequestInstanceId INT, @ActedByUserId INT, @ApprovedDays NUMERIC(20,1), @Comment NVARCHAR(1000), @SignedWithPassword BIT, @MakeDiscretionary BIT)
--   PROCEDURE workflow.usp_LeaveRequest_GetForEmployee (@EmployeeId INT, @FromDate DATE, @ToDate DATE)
--   PROCEDURE workflow.usp_LeaveRequest_GetPayload (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_Onboarding_Create (@RaisedByUserId INT, @CandidateName NVARCHAR(150), @BranchId INT, @DepartmentId INT, @PositionId INT, @StartDate DATE, @NationalId VARCHAR(50), @NssfNumber VARCHAR(50), @TaxNumber VARCHAR(50), @BankAccount NVARCHAR(100), @Notes NVARCHAR(500), @Title NVARCHAR(150))
--   PROCEDURE workflow.usp_Onboarding_Decide (@RequestInstanceId INT, @ActedByUserId INT, @Comment NVARCHAR(1000), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_Onboarding_GetPayload (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_Onboarding_SetTask (@RequestInstanceId INT, @Code VARCHAR(30), @IsComplete BIT, @ActedByUserId INT, @Note NVARCHAR(300))
--   PROCEDURE workflow.usp_Overtime_ApplyToAttendance (@WorkDate DATE)
--   PROCEDURE workflow.usp_Overtime_Create (@EmployeeId INT, @RaisedByUserId INT, @WorkDate DATE, @RequestedMinutes INT, @Reason NVARCHAR(500), @Title NVARCHAR(150))
--   PROCEDURE workflow.usp_Overtime_Decide (@RequestInstanceId INT, @ActedByUserId INT, @ApprovedMinutes INT, @Comment NVARCHAR(1000), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_Overtime_GetForEmployee (@EmployeeId INT, @FromDate DATE, @ToDate DATE)
--   PROCEDURE workflow.usp_Overtime_GetPayload (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_PayrollAdjustment_Create (@EmployeeId INT, @RaisedByUserId INT, @ComponentTypeId INT, @Amount DECIMAL(18,2), @CurrencyCode CHAR(3), @TargetPeriod CHAR(7), @CorrectsRunId INT, @Reason NVARCHAR(300), @Title NVARCHAR(150))
--   PROCEDURE workflow.usp_PayrollAdjustment_Decide (@RequestInstanceId INT, @ActedByUserId INT, @ApprovedAmount DECIMAL(18,2), @Comment NVARCHAR(1000), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_PayrollAdjustment_GetPayload (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_Request_ApplyApprovalEffects (@RequestInstanceId INT, @ActorUserId INT)
--   PROCEDURE workflow.usp_Request_Approve (@RequestInstanceId INT, @ActedByUserId INT, @Comment NVARCHAR(1000), @ChangeSummary NVARCHAR(300), @SignedWithPassword BIT, @ExpectedStepNo INT)
--   PROCEDURE workflow.usp_Request_Cancel (@RequestInstanceId INT, @ActedByUserId INT, @Reason NVARCHAR(300))
--   PROCEDURE workflow.usp_Request_Delegate (@RequestInstanceId INT, @ActedByUserId INT, @ToUserId INT, @Reason NVARCHAR(500))
--   PROCEDURE workflow.usp_Request_GetById (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_Request_GetCountsForUser (@UserId INT)
--   PROCEDURE workflow.usp_Request_GetDelegateCandidates (@RequestInstanceId INT, @ForUserId INT)
--   PROCEDURE workflow.usp_Request_GetForEmployee (@EmployeeId INT, @Status VARCHAR(20))
--   PROCEDURE workflow.usp_Request_GetForUser (@UserId INT, @Status VARCHAR(20), @IncludeClosed BIT, @RequestTypeId INT, @FromDate DATE, @ToDate DATE)
--   PROCEDURE workflow.usp_Request_GetLongHolds (@OlderThanDays INT)
--   PROCEDURE workflow.usp_Request_GetOnOldVersions (@RequestTypeId INT)
--   PROCEDURE workflow.usp_Request_GetPendingForUser (@UserId INT)
--   PROCEDURE workflow.usp_Request_GetSignatureImage (@RequestInstanceId INT, @StepNo INT)
--   PROCEDURE workflow.usp_Request_GetStaleDrafts (@OlderThanDays INT)
--   PROCEDURE workflow.usp_Request_GetSteps (@RequestInstanceId INT, @ForUserId INT)
--   PROCEDURE workflow.usp_Request_MoveToVersion (@RequestInstanceId INT, @TargetWorkflowDefinitionId INT, @ActedByUserId INT, @Reason NVARCHAR(300), @ConfirmClose BIT)
--   PROCEDURE workflow.usp_Request_PutOnHold (@RequestInstanceId INT, @ActedByUserId INT, @Reason NVARCHAR(500), @WaitingOnRequester BIT)
--   PROCEDURE workflow.usp_Request_ReclaimDelegation (@RequestInstanceId INT, @ActedByUserId INT, @Reason NVARCHAR(500))
--   PROCEDURE workflow.usp_Request_Reject (@RequestInstanceId INT, @ActedByUserId INT, @Reason NVARCHAR(1000), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_Request_Reopen (@RequestInstanceId INT, @ActedByUserId INT, @Reason NVARCHAR(300), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_Request_ReopenClosed (@RequestInstanceId INT, @ActedByUserId INT, @Reason NVARCHAR(500))
--   PROCEDURE workflow.usp_Request_RestoreFigure (@RequestInstanceId INT, @StepNo INT)
--   PROCEDURE workflow.usp_Request_Resume (@RequestInstanceId INT, @ActedByUserId INT, @Note NVARCHAR(500))
--   PROCEDURE workflow.usp_Request_RetractLastDecision (@RequestInstanceId INT, @ActedByUserId INT, @Reason NVARCHAR(300), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_Request_Submit (@RequestTypeCode VARCHAR(30), @EmployeeId INT, @RaisedByUserId INT, @Title NVARCHAR(150))
--   PROCEDURE workflow.usp_Request_SupersedeOutbox (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_Request_WithdrawDecision (@RequestInstanceId INT, @StepNo INT, @ActedByUserId INT, @Reason NVARCHAR(500), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_RequestNote_Add (@RequestInstanceId INT, @AuthorUserId INT, @NoteText NVARCHAR(2000), @StepNo INT, @IsHoldResponse BIT)
--   PROCEDURE workflow.usp_RequestNote_GetForRequest (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_RequestType_GetAll ()
--   PROCEDURE workflow.usp_RequestType_GetAllWithChainState ()
--   PROCEDURE workflow.usp_RequestType_GetRaisable ()
--   PROCEDURE workflow.usp_RequestType_Upsert (@Code VARCHAR(30), @Name NVARCHAR(80), @Description NVARCHAR(300), @IsActive BIT)
--   PROCEDURE workflow.usp_Reversal_Rederive (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_Reversal_UndoEffects (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_RosterApproval_Create (@EmployeeId INT, @RaisedByUserId INT, @BranchId INT, @MonthDate DATE, @Title NVARCHAR(150))
--   PROCEDURE workflow.usp_SalaryAdvance_Create (@EmployeeId INT, @RaisedByUserId INT, @Amount DECIMAL(18,2), @CurrencyCode CHAR(3), @MonthlyDeduction DECIMAL(18,2), @FirstDeductionPeriod CHAR(7), @Reason NVARCHAR(300), @Title NVARCHAR(150))
--   PROCEDURE workflow.usp_SalaryAdvance_Decide (@RequestInstanceId INT, @ActedByUserId INT, @ApprovedAmount DECIMAL(18,2), @ApprovedMonthlyDeduction DECIMAL(18,2), @Comment NVARCHAR(1000), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_SalaryAdvance_GetPayload (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_Separation_Create (@EmployeeId INT, @RaisedByUserId INT, @SeparationType VARCHAR(20), @NoticeGivenDate DATE, @LastWorkingDate DATE, @Reason NVARCHAR(500), @Title NVARCHAR(150))
--   PROCEDURE workflow.usp_Separation_Decide (@RequestInstanceId INT, @ActedByUserId INT, @Comment NVARCHAR(1000), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_Separation_GetPayload (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_Separation_SetSettlement (@RequestInstanceId INT, @ActedByUserId INT, @CurrencyCode CHAR(3), @UnusedLeaveDays DECIMAL(6,2), @UnusedLeaveAmount DECIMAL(18,2), @IndemnityAmount DECIMAL(18,2), @NoticePayAmount DECIMAL(18,2), @OtherDues DECIMAL(18,2), @Deductions DECIMAL(18,2), @SettlementNote NVARCHAR(500))
--   PROCEDURE workflow.usp_ShiftSwap_Create (@EmployeeId INT, @RaisedByUserId INT, @CounterpartEmployeeId INT, @RequesterDate DATE, @CounterpartDate DATE, @CounterpartHasAgreed BIT, @Title NVARCHAR(150))
--   PROCEDURE workflow.usp_ShiftSwap_Decide (@RequestInstanceId INT, @ActedByUserId INT, @Comment NVARCHAR(1000), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_ShiftSwap_GetPayload (@RequestInstanceId INT)
--   PROCEDURE workflow.usp_Signature_GetFrozenImage (@SignatureId INT)
--   PROCEDURE workflow.usp_Step_DelegateToDeputy (@RequestInstanceId INT, @StepNo INT, @ActedByUserId INT, @Undo BIT)
--   PROCEDURE workflow.usp_Step_DiscardDraftDecision (@RequestInstanceId INT, @ActedByUserId INT)
--   PROCEDURE workflow.usp_Step_GetAvailableDecisions (@RequestInstanceId INT, @UserId INT)
--   PROCEDURE workflow.usp_Step_GetDraftDecision (@RequestInstanceId INT, @ForUserId INT)
--   PROCEDURE workflow.usp_Step_GetSignatureRequirement (@RequestInstanceId INT, @UserId INT)
--   PROCEDURE workflow.usp_Step_SaveDraftDecision (@RequestInstanceId INT, @ActedByUserId INT, @DecisionCode VARCHAR(30), @Comment NVARCHAR(1000), @Value NVARCHAR(100), @TargetUserId INT, @WaitingOnRequester BIT)
--   PROCEDURE workflow.usp_TierChains_Align ()
--   PROCEDURE workflow.usp_TierChains_Probe (@Rule VARCHAR(10) OUTPUT, @Detail NVARCHAR(400) OUTPUT, @Quiet BIT)
--   PROCEDURE workflow.usp_TipDistribution_Create (@RaisedByUserId INT, @BranchId INT, @ShiftDate DATE, @AmountsJson NVARCHAR(MAX), @ParticipantIds NVARCHAR(MAX), @Title NVARCHAR(150))
--   PROCEDURE workflow.usp_TipDistribution_Decide (@RequestInstanceId INT, @ActedByUserId INT, @LinesJson NVARCHAR(MAX), @Comment NVARCHAR(1000), @SignedWithPassword BIT)
--   PROCEDURE workflow.usp_TipDistribution_GetPayload (@RequestInstanceId INT)

-- end of file
