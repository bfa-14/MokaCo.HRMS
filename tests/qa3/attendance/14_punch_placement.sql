/* ============================================================================
   tests/qa3/attendance/14_punch_placement.sql - script 131 (docs/131_punch_placement.sql): PUNCHES ON THE RIGHT DAY.
   The people are the prototype's (19 cases, each with the figures the design expects) and a few of this file's own
   (EK1 / EKU, OFS, NB1, PB in the table below; EAT and three terminals' people made in their phases): the owner's case
   (EA0: an approved Evening 15-23, the IN forgotten, the OUT at 00:40 the next morning stored as check-in),
   its variants (unrostered, outs after midnight, a stay until 00:40, an evening to midnight, a night whose IN was
   forgotten, a rest day worked as a night, unrostered nights, a roster that says Morning for a night worker, a real
   double shift, a double press) with controls that must not move (CN, CM, CB, UM0), and an evening employee's November three
   times: on a terminal whose check-out keys are trusted (ALI), ignored (ALK) and always 0 (AL0).
     inert                    PunchAutoFrom empty, no placement: the days are exactly what the old rule made of them (the
                              prototype's figures before 131), and re-deriving November, the processor and the re-process
                              of a span change nothing
     switch_off               switched on for November: every day, placement and check is the design's; switched off again
                              (PunchAutoFrom empty + usp_PunchPlacement_RemoveAuto): every day is the old rule's again
     month_dry_run            the month's dry run (usp_PunchPlacement_AutoRange @DryRun = 1) with the switch empty runs "as
                              if" for its own transaction only and writes nothing
     owner_rostered, owner_timeline, owner_key1, owner_unrostered, evening_outs_after_midnight, stayed_late,
     evening_to_midnight, night_forgot_in, night_controls, controls, rest_day_worked, unrostered_nights, wrong_roster,
     double_shift, repeat_press, ali_trusted, ali_untrusted, ali_manual_23rd
                              the cases one by one, with the figures of the design (12.1) and the HR action each needs
     punch_check_decisions    the check's own decisions, Correct and an off-shift Excuse refused, decide-all leaves it, a
                              manual entry / an approved correction / Adjust day answer it
     decision_withdrawn       a new last out withdraws "It was worked" with its note and holds the overtime again
     holiday_cap, readiness, neighbours, paid_boundary, keys_measure, correction_next_morning, rebuild_agrees
     placed_then_manual, placed_then_paid
                              (trap 43) an automatic placement stays once its day is entered by hand or paid: the
                              processor, the nightly re-process, a month's run and the switch-off leave it alone
     day_before_of_a_run, take_back_refusals, branch_scope_each_day, following_only_the_pattern, inverted_day,
     long_day_with_request    the second review: a month's run works out the day before its span again; take back is
                              refused off a manual day and onto a manual or paid one; a branch manager writes only days
                              of the branch they manage; "the same for the following days" only for the time out of the
                              day before and the kept first punch; a check-out key pressed at arrival, and an OUT before
                              the only IN; an approved overtime request widens the long day by its own minutes
     concurrency              the single-session half: every procedure that changes placements takes the processor's
                              application lock first and refuses while it is not free (the two-session check is manual,
                              at the end of this file)
     refusals                 last (traps 21, 51): each is checked before anything is written
     idempotence              every block of 131 is in its object exactly once (a second run of 131 added nothing)
   report_parity lives in 11_worked_time_punch_days.sql (the 117 report's own parity test).
   A few successful calls print their result sets: usp_PunchPlacement_Place, usp_Attendance_GiveBackDay and
   usp_PunchPlacement_AutoRange answer several, which INSERT ... EXEC cannot hold, and a Correct decision or a correction's
   approval capture the manual writer themselves (their shapes are the API's to read); the checks read the tables.
   Each phase runs in its own transaction, rolled back; seeded rows start with 'QA3 PP '; the phases make their own
   shifts (the database's own are made inactive inside the transaction: the rule reads every active shift).
   Runs on a dev database with every numbered script up to 131 (stand-in: lead108 + docs/124..131).
   sqlcmd -I -b -i tests/qa3/attendance/14_punch_placement.sql   ->  prints 'ok 14_punch_placement_<phase>' for each phase
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF OBJECT_ID('attendance.usp_PunchCheck_Decide') IS NULL OR OBJECT_ID('attendance.PUNCH_PLACEMENT') IS NULL
    RAISERROR('14: attendance.usp_PunchCheck_Decide or attendance.PUNCH_PLACEMENT is missing (is script 131 applied?).', 16, 1);
GO

/* ---------------------------------------- the cases, once for the session ---------------------------------------- */
IF OBJECT_ID('tempdb..#s131t_people') IS NOT NULL DROP TABLE #s131t_people;
IF OBJECT_ID('tempdb..#s131t_punch') IS NOT NULL DROP TABLE #s131t_punch;
IF OBJECT_ID('tempdb..#s131t_expect') IS NOT NULL DROP TABLE #s131t_expect;
IF OBJECT_ID('tempdb..#s131t_snap') IS NOT NULL DROP TABLE #s131t_snap;
IF OBJECT_ID('tempdb..#s131t_ctx') IS NOT NULL DROP TABLE #s131t_ctx;
/* Br: R = the rostered branch (November approved, rows 9-14 Nov), U = the unrostered one. Sh: M Morning 08-16, E Evening
   15-23, N Night 22-06 (crosses), EB Evening 16-00 (crosses). Dev: R keys not measured, U trusted, K ignored, Z always 0.
   Extra = 1: this file's own people, seeded only when a phase names them. */
CREATE TABLE #s131t_people (Code VARCHAR(10) PRIMARY KEY, Br CHAR(1), Sh VARCHAR(2) NULL, Pin VARCHAR(10), Dev CHAR(1), Extra BIT);
INSERT INTO #s131t_people (Code, Br, Sh, Pin, Dev, Extra) VALUES
('EA0','R','E','901','R',0),
('EV1','R','E','902','R',0),
('V3','R','M','903','R',0),
('M0','R','N','904','R',0),
('CN','R','N','905','R',0),
('EB0','R','EB','912','R',0),
('V7','R','N','913','R',0),
('ALI','U',NULL,'906','U',0),
('ALK','U',NULL,'920','K',0),
('AL0','U',NULL,'921','Z',0),
('UE0','U',NULL,'907','K',0),
('V6','U',NULL,'908','K',0),
('CB','U',NULL,'909','K',0),
('CM','U',NULL,'910','K',0),
('UE2','U',NULL,'911','K',0),
('DBL','U',NULL,'914','K',0),
('UM0','U',NULL,'915','K',0),
('RP','U',NULL,'916','K',0),
('UNN','U',NULL,'917','K',0),
('EK1','R','E','931','R',1),
('EKU','R','E','932','U',1),
('OFS','R','M','933','R',1),
('NB1','U',NULL,'934','K',1),
('PB','U',NULL,'935','K',1)
;
CREATE TABLE #s131t_punch (Code VARCHAR(10), T DATETIME2, K SMALLINT, PRIMARY KEY (Code, T));
INSERT INTO #s131t_punch (Code, T, K) VALUES
('EA0','2026-11-09 14:56',0),
('EA0','2026-11-09 23:04',1),
('EA0','2026-11-11 00:40',0),
('EA0','2026-11-11 14:55',0),
('EA0','2026-11-11 23:05',1),
('EA0','2026-11-12 14:58',0),
('EA0','2026-11-12 23:02',1),
('EA0','2026-11-13 14:57',0),
('EA0','2026-11-13 23:01',1),
('EV1','2026-11-09 14:56',0),
('EV1','2026-11-09 23:04',1),
('EV1','2026-11-10 14:57',0),
('EV1','2026-11-11 00:40',0),
('EV1','2026-11-11 14:55',0),
('EV1','2026-11-11 23:05',1),
('EV1','2026-11-12 14:58',0),
('EV1','2026-11-12 23:02',1),
('V3','2026-11-09 21:56',0),
('V3','2026-11-10 06:04',1),
('V3','2026-11-11 06:05',0),
('V3','2026-11-11 21:55',0),
('V3','2026-11-12 06:02',1),
('V3','2026-11-12 21:57',0),
('V3','2026-11-13 06:03',1),
('M0','2026-11-09 21:56',0),
('M0','2026-11-10 06:04',1),
('M0','2026-11-11 06:05',0),
('M0','2026-11-11 21:57',0),
('M0','2026-11-12 06:03',1),
('M0','2026-11-12 21:58',0),
('M0','2026-11-13 06:02',1),
('CN','2026-11-09 21:56',0),
('CN','2026-11-10 06:04',1),
('CN','2026-11-10 21:55',0),
('CN','2026-11-11 06:02',1),
('CN','2026-11-11 21:58',0),
('CN','2026-11-12 06:01',1),
('EB0','2026-11-09 15:57',0),
('EB0','2026-11-10 00:03',1),
('EB0','2026-11-11 00:20',0),
('EB0','2026-11-11 15:58',0),
('EB0','2026-11-12 00:02',1),
('EB0','2026-11-12 15:59',0),
('EB0','2026-11-13 00:04',1),
('V7','2026-11-09 21:56',0),
('V7','2026-11-10 06:04',1),
('V7','2026-11-11 06:05',0),
('V7','2026-11-11 21:55',0),
('V7','2026-11-12 06:02',1),
('V7','2026-11-12 21:57',0),
('V7','2026-11-13 06:01',1),
('UE0','2026-11-09 14:56',0),
('UE0','2026-11-09 23:04',1),
('UE0','2026-11-11 00:20',0),
('UE0','2026-11-11 14:57',0),
('UE0','2026-11-11 23:03',1),
('UE0','2026-11-12 14:58',0),
('UE0','2026-11-12 23:02',1),
('V6','2026-11-09 21:56',0),
('V6','2026-11-10 06:04',1),
('V6','2026-11-11 06:05',0),
('V6','2026-11-11 21:55',0),
('V6','2026-11-12 06:02',1),
('V6','2026-11-12 21:57',0),
('V6','2026-11-13 06:03',1),
('CB','2026-11-10 20:00',0),
('CB','2026-11-11 04:30',0),
('CB','2026-11-11 12:30',1),
('CB','2026-11-12 04:28',0),
('CB','2026-11-12 12:31',1),
('CM','2026-11-09 08:00',0),
('CM','2026-11-09 16:00',1),
('CM','2026-11-10 08:01',0),
('CM','2026-11-10 16:02',1),
('CM','2026-11-11 07:58',0),
('CM','2026-11-11 16:00',1),
('UE2','2026-11-09 15:00',0),
('UE2','2026-11-10 00:10',1),
('UE2','2026-11-11 00:30',0),
('UE2','2026-11-11 15:02',0),
('UE2','2026-11-12 00:20',1),
('UE2','2026-11-12 15:01',0),
('UE2','2026-11-13 00:15',1),
('DBL','2026-11-10 07:00',0),
('DBL','2026-11-10 23:00',1),
('DBL','2026-11-11 08:00',0),
('DBL','2026-11-11 16:00',1),
('UM0','2026-11-10 08:00',0),
('UM0','2026-11-11 07:58',0),
('UM0','2026-11-11 16:00',1),
('UM0','2026-11-12 08:01',0),
('UM0','2026-11-12 16:02',1),
('RP','2026-11-10 08:00',0),
('RP','2026-11-10 08:03',0),
('RP','2026-11-10 16:00',1),
('RP','2026-11-11 08:00',0),
('RP','2026-11-11 16:01',1),
('UNN','2026-11-09 21:56',0),
('UNN','2026-11-10 06:02',1),
('UNN','2026-11-10 21:57',0),
('UNN','2026-11-11 06:01',1),
('UNN','2026-11-11 21:58',0),
('UNN','2026-11-12 06:03',1),
('EK1','2026-11-09 14:56',0),
('EKU','2026-11-09 14:56',0),
('EK1','2026-11-09 23:04',1),
('EKU','2026-11-09 23:04',1),
('EK1','2026-11-11 00:40',1),
('EKU','2026-11-11 00:40',1),
('EK1','2026-11-11 14:55',0),
('EKU','2026-11-11 14:55',0),
('EK1','2026-11-11 23:05',1),
('EKU','2026-11-11 23:05',1),
('EK1','2026-11-12 14:58',0),
('EKU','2026-11-12 14:58',0),
('EK1','2026-11-12 23:02',1),
('EKU','2026-11-12 23:02',1),
('EK1','2026-11-13 14:57',0),
('EKU','2026-11-13 14:57',0),
('EK1','2026-11-13 23:01',1),
('EKU','2026-11-13 23:01',1),
('OFS','2026-11-10 16:30',0),
('OFS','2026-11-10 23:30',1),
('NB1','2026-11-10 15:00',0),
('NB1','2026-11-11 00:20',0),
('NB1','2026-11-12 09:00',0),
('NB1','2026-11-12 17:00',1),
('PB','2026-10-31 15:00',0),
('PB','2026-11-01 00:40',0),
('PB','2026-11-01 15:00',0),
('PB','2026-11-01 23:00',1),
('ALI','2026-11-04 13:45',0),
('ALK','2026-11-04 13:45',0),
('AL0','2026-11-04 13:45',0),
('ALI','2026-11-05 08:53',0),
('ALK','2026-11-05 08:53',0),
('AL0','2026-11-05 08:53',0),
('ALI','2026-11-05 16:28',5),
('ALK','2026-11-05 16:28',5),
('AL0','2026-11-05 16:28',0),
('ALI','2026-11-06 09:03',0),
('ALK','2026-11-06 09:03',0),
('AL0','2026-11-06 09:03',0),
('ALI','2026-11-06 17:26',1),
('ALK','2026-11-06 17:26',1),
('AL0','2026-11-06 17:26',0),
('ALI','2026-11-07 08:43',0),
('ALK','2026-11-07 08:43',0),
('AL0','2026-11-07 08:43',0),
('ALI','2026-11-07 13:16',1),
('ALK','2026-11-07 13:16',1),
('AL0','2026-11-07 13:16',0),
('ALI','2026-11-09 09:17',0),
('ALK','2026-11-09 09:17',0),
('AL0','2026-11-09 09:17',0),
('ALI','2026-11-09 16:43',1),
('ALK','2026-11-09 16:43',1),
('AL0','2026-11-09 16:43',0),
('ALI','2026-11-10 09:00',0),
('ALK','2026-11-10 09:00',0),
('AL0','2026-11-10 09:00',0),
('ALI','2026-11-10 14:53',1),
('ALK','2026-11-10 14:53',1),
('AL0','2026-11-10 14:53',0),
('ALI','2026-11-11 08:41',0),
('ALK','2026-11-11 08:41',0),
('AL0','2026-11-11 08:41',0),
('ALI','2026-11-11 17:26',5),
('ALK','2026-11-11 17:26',5),
('AL0','2026-11-11 17:26',0),
('ALI','2026-11-12 09:01',0),
('ALK','2026-11-12 09:01',0),
('AL0','2026-11-12 09:01',0),
('ALI','2026-11-12 16:07',1),
('ALK','2026-11-12 16:07',1),
('AL0','2026-11-12 16:07',0),
('ALI','2026-11-13 11:15',0),
('ALK','2026-11-13 11:15',0),
('AL0','2026-11-13 11:15',0),
('ALI','2026-11-13 19:21',1),
('ALK','2026-11-13 19:21',1),
('AL0','2026-11-13 19:21',0),
('ALI','2026-11-14 08:54',0),
('ALK','2026-11-14 08:54',0),
('AL0','2026-11-14 08:54',0),
('ALI','2026-11-14 17:24',1),
('ALK','2026-11-14 17:24',1),
('AL0','2026-11-14 17:24',0),
('ALI','2026-11-16 13:38',0),
('ALK','2026-11-16 13:38',0),
('AL0','2026-11-16 13:38',0),
('ALI','2026-11-16 21:01',1),
('ALK','2026-11-16 21:01',1),
('AL0','2026-11-16 21:01',0),
('ALI','2026-11-17 13:44',0),
('ALK','2026-11-17 13:44',0),
('AL0','2026-11-17 13:44',0),
('ALI','2026-11-17 20:58',1),
('ALK','2026-11-17 20:58',1),
('AL0','2026-11-17 20:58',0),
('ALI','2026-11-18 13:41',0),
('ALK','2026-11-18 13:41',0),
('AL0','2026-11-18 13:41',0),
('ALI','2026-11-18 21:07',1),
('ALK','2026-11-18 21:07',1),
('AL0','2026-11-18 21:07',0),
('ALI','2026-11-19 07:22',0),
('ALK','2026-11-19 07:22',0),
('AL0','2026-11-19 07:22',0),
('ALI','2026-11-19 22:11',1),
('ALK','2026-11-19 22:11',1),
('AL0','2026-11-19 22:11',0),
('ALI','2026-11-20 10:19',0),
('ALK','2026-11-20 10:19',0),
('AL0','2026-11-20 10:19',0),
('ALI','2026-11-20 14:41',1),
('ALK','2026-11-20 14:41',1),
('AL0','2026-11-20 14:41',0),
('ALI','2026-11-20 18:34',1),
('ALK','2026-11-20 18:34',1),
('AL0','2026-11-20 18:34',0),
('ALI','2026-11-21 08:12',0),
('ALK','2026-11-21 08:12',0),
('AL0','2026-11-21 08:12',0),
('ALI','2026-11-21 14:44',1),
('ALK','2026-11-21 14:44',1),
('AL0','2026-11-21 14:44',0),
('ALI','2026-11-23 15:45',0),
('ALK','2026-11-23 15:45',0),
('AL0','2026-11-23 15:45',0),
('ALI','2026-11-24 00:16',1),
('ALK','2026-11-24 00:16',1),
('AL0','2026-11-24 00:16',0),
('ALI','2026-11-24 06:49',0),
('ALK','2026-11-24 06:49',0),
('AL0','2026-11-24 06:49',0),
('ALI','2026-11-25 00:49',1),
('ALK','2026-11-25 00:49',1),
('AL0','2026-11-25 00:49',0),
('ALI','2026-11-25 06:58',0),
('ALK','2026-11-25 06:58',0),
('AL0','2026-11-25 06:58',0),
('ALI','2026-11-26 00:40',1),
('ALK','2026-11-26 00:40',1),
('AL0','2026-11-26 00:40',0),
('ALI','2026-11-26 07:02',0),
('ALK','2026-11-26 07:02',0),
('AL0','2026-11-26 07:02',0),
('ALI','2026-11-27 00:13',1),
('ALK','2026-11-27 00:13',1),
('AL0','2026-11-27 00:13',0),
('ALI','2026-11-27 10:16',0),
('ALK','2026-11-27 10:16',0),
('AL0','2026-11-27 10:16',0),
('ALI','2026-11-28 00:29',1),
('ALK','2026-11-28 00:29',1),
('AL0','2026-11-28 00:29',0),
('ALI','2026-11-28 07:08',0),
('ALK','2026-11-28 07:08',0),
('AL0','2026-11-28 07:08',0),
('ALI','2026-11-29 00:19',1),
('ALK','2026-11-29 00:19',1),
('AL0','2026-11-29 00:19',0),
('ALI','2026-11-29 15:50',0),
('ALK','2026-11-29 15:50',0),
('AL0','2026-11-29 15:50',0),
('ALI','2026-11-30 00:28',1),
('ALK','2026-11-30 00:28',1),
('AL0','2026-11-30 00:28',0)
;
/* the days as the prototype measured them (standard 450, break 30, limit 720, cutoff 04:00): 'classic' = the old rule
   (before 131, and 131 switched off), 'after' = 131 switched on from 1 Nov. One line per record:
   Status|FirstIn|LastOut|Worked|Overtime|Late|Early|DayFraction|Manual|pairs|anomalies (undecided or not, by name) */
CREATE TABLE #s131t_expect (Tag VARCHAR(10), Who VARCHAR(10), D INT, Line NVARCHAR(400), PRIMARY KEY (Tag, Who, D));
INSERT INTO #s131t_expect (Tag, Who, D, Line) VALUES
('classic','EA0',09,'Present|09 14:56|09 23:04|450|4|0|0|1.00|0|09 14:56>09 23:04|-'),
('classic','EA0',10,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('classic','EA0',11,'Present|11 00:40|11 14:55|0|0|0|480|1.00|0|11 00:40>11 14:55|EarlyDeparture,MissingPunch'),
('classic','EA0',12,'Present|12 14:58|12 23:02|450|2|0|0|1.00|0|12 14:58>12 23:02|-'),
('classic','EA0',13,'Present|13 14:57|13 23:01|450|1|0|0|1.00|0|13 14:57>13 23:01|-'),
('classic','EA0',14,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('classic','EV1',09,'Present|09 14:56|09 23:04|450|4|0|0|1.00|0|09 14:56>09 23:04|-'),
('classic','EV1',10,'Present|10 14:57|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','EV1',11,'Present|11 00:40|11 14:55|0|0|0|480|1.00|0|11 00:40>11 14:55|EarlyDeparture,MissingPunch'),
('classic','EV1',12,'Present|12 14:58|12 23:02|450|2|0|0|1.00|0|12 14:58>12 23:02|-'),
('classic','EV1',13,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('classic','EV1',14,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('classic','V3',09,'Present|09 21:56|-|0|0|836|0|1.00|0|-|LateArrival,MissingPunch'),
('classic','V3',10,'Present|10 06:04|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','V3',11,'Present|11 06:05|11 21:55|450|355|0|0|1.00|0|11 06:05>11 21:55|-'),
('classic','V3',12,'Present|12 06:02|12 21:57|450|357|0|0|1.00|0|12 06:02>12 21:57|-'),
('classic','V3',13,'Present|13 06:03|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','V3',14,'RestDay|-|-|0|0|0|0|-|0|-|-'),
('classic','M0',09,'Present|09 21:56|10 06:04|450|4|0|0|1.00|0|09 21:56>10 06:04|-'),
('classic','M0',10,'Present|11 06:05|-|0|0|485|0|1.00|0|-|LateArrival,MissingPunch'),
('classic','M0',11,'Present|11 21:57|12 06:03|450|3|0|0|1.00|0|11 21:57>12 06:03|-'),
('classic','M0',12,'Present|12 21:58|13 06:02|450|2|0|0|1.00|0|12 21:58>13 06:02|-'),
('classic','M0',13,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('classic','M0',14,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('classic','CN',09,'Present|09 21:56|10 06:04|450|4|0|0|1.00|0|09 21:56>10 06:04|-'),
('classic','CN',10,'Present|10 21:55|11 06:02|450|2|0|0|1.00|0|10 21:55>11 06:02|-'),
('classic','CN',11,'Present|11 21:58|12 06:01|450|1|0|0|1.00|0|11 21:58>12 06:01|-'),
('classic','CN',12,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('classic','CN',13,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('classic','CN',14,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('classic','EB0',09,'Present|09 15:57|10 00:03|450|3|0|0|1.00|0|09 15:57>10 00:03|-'),
('classic','EB0',10,'Present|11 00:20|-|0|0|500|0|1.00|0|-|LateArrival,MissingPunch'),
('classic','EB0',11,'Present|11 15:58|12 00:02|450|2|0|0|1.00|0|11 15:58>12 00:02|-'),
('classic','EB0',12,'Present|12 15:59|13 00:04|450|4|0|0|1.00|0|12 15:59>13 00:04|-'),
('classic','EB0',13,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('classic','EB0',14,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('classic','V7',09,'Present|09 21:56|10 06:04|450|4|0|0|1.00|0|09 21:56>10 06:04|-'),
('classic','V7',10,'RestDay|-|-|0|0|0|0|-|0|-|-'),
('classic','V7',11,'Present|11 06:05|11 21:55|0|0|0|480|1.00|0|11 06:05>11 21:55|EarlyDeparture,MissingPunch'),
('classic','V7',12,'Present|12 21:57|13 06:01|450|1|0|0|1.00|0|12 21:57>13 06:01|-'),
('classic','V7',13,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('classic','V7',14,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('classic','ALI',04,'Present|04 13:45|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','ALI',05,'Present|05 08:53|05 16:28|425|0|0|0|0.94|0|05 08:53>05 16:28|-'),
('classic','ALI',06,'Present|06 09:03|06 17:26|473|23|0|0|1.00|0|06 09:03>06 17:26|-'),
('classic','ALI',07,'Present|07 08:43|07 13:16|243|0|0|0|0.54|0|07 08:43>07 13:16|-'),
('classic','ALI',09,'Present|09 09:17|09 16:43|416|0|0|0|0.92|0|09 09:17>09 16:43|-'),
('classic','ALI',10,'Present|10 09:00|10 14:53|323|0|0|0|0.72|0|10 09:00>10 14:53|-'),
('classic','ALI',11,'Present|11 08:41|11 17:26|495|45|0|0|1.00|0|11 08:41>11 17:26|-'),
('classic','ALI',12,'Present|12 09:01|12 16:07|396|0|0|0|0.88|0|12 09:01>12 16:07|-'),
('classic','ALI',13,'Present|13 11:15|13 19:21|456|6|0|0|1.00|0|13 11:15>13 19:21|-'),
('classic','ALI',14,'Present|14 08:54|14 17:24|480|30|0|0|1.00|0|14 08:54>14 17:24|-'),
('classic','ALI',16,'Present|16 13:38|16 21:01|413|0|0|0|0.92|0|16 13:38>16 21:01|-'),
('classic','ALI',17,'Present|17 13:44|17 20:58|404|0|0|0|0.90|0|17 13:44>17 20:58|-'),
('classic','ALI',18,'Present|18 13:41|18 21:07|416|0|0|0|0.92|0|18 13:41>18 21:07|-'),
('classic','ALI',19,'Present|19 07:22|19 22:11|859|409|0|0|1.00|0|19 07:22>19 22:11|-'),
('classic','ALI',20,'Present|20 10:19|20 14:41|232|0|0|0|0.52|0|20 10:19>20 14:41|MissingPunch'),
('classic','ALI',21,'Present|21 08:12|21 14:44|362|0|0|0|0.80|0|21 08:12>21 14:44|-'),
('classic','ALI',23,'Present|23 15:45|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','ALI',24,'Present|24 00:16|24 06:49|363|0|0|0|0.81|0|24 00:16>24 06:49|-'),
('classic','ALI',25,'Present|25 00:49|25 06:58|339|0|0|0|0.75|0|25 00:49>25 06:58|-'),
('classic','ALI',26,'Present|26 00:40|26 07:02|352|0|0|0|0.78|0|26 00:40>26 07:02|-'),
('classic','ALI',27,'Present|27 00:13|27 10:16|573|123|0|0|1.00|0|27 00:13>27 10:16|-'),
('classic','ALI',28,'Present|28 00:29|28 07:08|369|0|0|0|0.82|0|28 00:29>28 07:08|-'),
('classic','ALI',29,'Present|29 00:19|29 15:50|901|451|0|0|1.00|0|29 00:19>29 15:50|-'),
('classic','ALI',30,'Present|30 00:28|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','ALK',04,'Present|04 13:45|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','ALK',05,'Present|05 08:53|05 16:28|425|0|0|0|0.94|0|05 08:53>05 16:28|-'),
('classic','ALK',06,'Present|06 09:03|06 17:26|473|23|0|0|1.00|0|06 09:03>06 17:26|-'),
('classic','ALK',07,'Present|07 08:43|07 13:16|243|0|0|0|0.54|0|07 08:43>07 13:16|-'),
('classic','ALK',09,'Present|09 09:17|09 16:43|416|0|0|0|0.92|0|09 09:17>09 16:43|-'),
('classic','ALK',10,'Present|10 09:00|10 14:53|323|0|0|0|0.72|0|10 09:00>10 14:53|-'),
('classic','ALK',11,'Present|11 08:41|11 17:26|495|45|0|0|1.00|0|11 08:41>11 17:26|-'),
('classic','ALK',12,'Present|12 09:01|12 16:07|396|0|0|0|0.88|0|12 09:01>12 16:07|-'),
('classic','ALK',13,'Present|13 11:15|13 19:21|456|6|0|0|1.00|0|13 11:15>13 19:21|-'),
('classic','ALK',14,'Present|14 08:54|14 17:24|480|30|0|0|1.00|0|14 08:54>14 17:24|-'),
('classic','ALK',16,'Present|16 13:38|16 21:01|413|0|0|0|0.92|0|16 13:38>16 21:01|-'),
('classic','ALK',17,'Present|17 13:44|17 20:58|404|0|0|0|0.90|0|17 13:44>17 20:58|-'),
('classic','ALK',18,'Present|18 13:41|18 21:07|416|0|0|0|0.92|0|18 13:41>18 21:07|-'),
('classic','ALK',19,'Present|19 07:22|19 22:11|859|409|0|0|1.00|0|19 07:22>19 22:11|-'),
('classic','ALK',20,'Present|20 10:19|20 14:41|232|0|0|0|0.52|0|20 10:19>20 14:41|MissingPunch'),
('classic','ALK',21,'Present|21 08:12|21 14:44|362|0|0|0|0.80|0|21 08:12>21 14:44|-'),
('classic','ALK',23,'Present|23 15:45|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','ALK',24,'Present|24 00:16|24 06:49|363|0|0|0|0.81|0|24 00:16>24 06:49|-'),
('classic','ALK',25,'Present|25 00:49|25 06:58|339|0|0|0|0.75|0|25 00:49>25 06:58|-'),
('classic','ALK',26,'Present|26 00:40|26 07:02|352|0|0|0|0.78|0|26 00:40>26 07:02|-'),
('classic','ALK',27,'Present|27 00:13|27 10:16|573|123|0|0|1.00|0|27 00:13>27 10:16|-'),
('classic','ALK',28,'Present|28 00:29|28 07:08|369|0|0|0|0.82|0|28 00:29>28 07:08|-'),
('classic','ALK',29,'Present|29 00:19|29 15:50|901|451|0|0|1.00|0|29 00:19>29 15:50|-'),
('classic','ALK',30,'Present|30 00:28|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','AL0',04,'Present|04 13:45|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','AL0',05,'Present|05 08:53|05 16:28|425|0|0|0|0.94|0|05 08:53>05 16:28|-'),
('classic','AL0',06,'Present|06 09:03|06 17:26|473|23|0|0|1.00|0|06 09:03>06 17:26|-'),
('classic','AL0',07,'Present|07 08:43|07 13:16|243|0|0|0|0.54|0|07 08:43>07 13:16|-'),
('classic','AL0',09,'Present|09 09:17|09 16:43|416|0|0|0|0.92|0|09 09:17>09 16:43|-'),
('classic','AL0',10,'Present|10 09:00|10 14:53|323|0|0|0|0.72|0|10 09:00>10 14:53|-'),
('classic','AL0',11,'Present|11 08:41|11 17:26|495|45|0|0|1.00|0|11 08:41>11 17:26|-'),
('classic','AL0',12,'Present|12 09:01|12 16:07|396|0|0|0|0.88|0|12 09:01>12 16:07|-'),
('classic','AL0',13,'Present|13 11:15|13 19:21|456|6|0|0|1.00|0|13 11:15>13 19:21|-'),
('classic','AL0',14,'Present|14 08:54|14 17:24|480|30|0|0|1.00|0|14 08:54>14 17:24|-'),
('classic','AL0',16,'Present|16 13:38|16 21:01|413|0|0|0|0.92|0|16 13:38>16 21:01|-'),
('classic','AL0',17,'Present|17 13:44|17 20:58|404|0|0|0|0.90|0|17 13:44>17 20:58|-'),
('classic','AL0',18,'Present|18 13:41|18 21:07|416|0|0|0|0.92|0|18 13:41>18 21:07|-'),
('classic','AL0',19,'Present|19 07:22|19 22:11|859|409|0|0|1.00|0|19 07:22>19 22:11|-'),
('classic','AL0',20,'Present|20 10:19|20 14:41|232|0|0|0|0.52|0|20 10:19>20 14:41|MissingPunch'),
('classic','AL0',21,'Present|21 08:12|21 14:44|362|0|0|0|0.80|0|21 08:12>21 14:44|-'),
('classic','AL0',23,'Present|23 15:45|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','AL0',24,'Present|24 00:16|24 06:49|363|0|0|0|0.81|0|24 00:16>24 06:49|-'),
('classic','AL0',25,'Present|25 00:49|25 06:58|339|0|0|0|0.75|0|25 00:49>25 06:58|-'),
('classic','AL0',26,'Present|26 00:40|26 07:02|352|0|0|0|0.78|0|26 00:40>26 07:02|-'),
('classic','AL0',27,'Present|27 00:13|27 10:16|573|123|0|0|1.00|0|27 00:13>27 10:16|-'),
('classic','AL0',28,'Present|28 00:29|28 07:08|369|0|0|0|0.82|0|28 00:29>28 07:08|-'),
('classic','AL0',29,'Present|29 00:19|29 15:50|901|451|0|0|1.00|0|29 00:19>29 15:50|-'),
('classic','AL0',30,'Present|30 00:28|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','UE0',09,'Present|09 14:56|09 23:04|458|8|0|0|1.00|0|09 14:56>09 23:04|-'),
('classic','UE0',11,'Present|11 00:20|11 14:57|847|397|0|0|1.00|0|11 00:20>11 14:57|MissingPunch'),
('classic','UE0',12,'Present|12 14:58|12 23:02|454|4|0|0|1.00|0|12 14:58>12 23:02|-'),
('classic','V6',09,'Present|09 21:56|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','V6',10,'Present|10 06:04|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','V6',11,'Present|11 06:05|11 21:55|920|470|0|0|1.00|0|11 06:05>11 21:55|-'),
('classic','V6',12,'Present|12 06:02|12 21:57|925|475|0|0|1.00|0|12 06:02>12 21:57|-'),
('classic','V6',13,'Present|13 06:03|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','CB',10,'Present|10 20:00|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','CB',11,'Present|11 04:30|11 12:30|450|0|0|0|1.00|0|11 04:30>11 12:30|-'),
('classic','CB',12,'Present|12 04:28|12 12:31|453|3|0|0|1.00|0|12 04:28>12 12:31|-'),
('classic','CM',09,'Present|09 08:00|09 16:00|450|0|0|0|1.00|0|09 08:00>09 16:00|-'),
('classic','CM',10,'Present|10 08:01|10 16:02|451|1|0|0|1.00|0|10 08:01>10 16:02|-'),
('classic','CM',11,'Present|11 07:58|11 16:00|452|2|0|0|1.00|0|11 07:58>11 16:00|-'),
('classic','UE2',09,'Present|09 15:00|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','UE2',10,'Present|10 00:10|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','UE2',11,'Present|11 00:30|11 15:02|842|392|0|0|1.00|0|11 00:30>11 15:02|-'),
('classic','UE2',12,'Present|12 00:20|12 15:01|851|401|0|0|1.00|0|12 00:20>12 15:01|-'),
('classic','UE2',13,'Present|13 00:15|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','DBL',10,'Present|10 07:00|10 23:00|930|480|0|0|1.00|0|10 07:00>10 23:00|-'),
('classic','DBL',11,'Present|11 08:00|11 16:00|450|0|0|0|1.00|0|11 08:00>11 16:00|-'),
('classic','UM0',10,'Present|10 08:00|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','UM0',11,'Present|11 07:58|11 16:00|452|2|0|0|1.00|0|11 07:58>11 16:00|-'),
('classic','UM0',12,'Present|12 08:01|12 16:02|451|1|0|0|1.00|0|12 08:01>12 16:02|-'),
('classic','RP',10,'Present|10 08:00|10 08:03|0|0|0|0|0.00|0|10 08:00>10 08:03|MissingPunch'),
('classic','RP',11,'Present|11 08:00|11 16:01|451|1|0|0|1.00|0|11 08:00>11 16:01|-'),
('classic','UNN',09,'Present|09 21:56|-|0|0|0|0|0.00|0|-|MissingPunch'),
('classic','UNN',10,'Present|10 06:02|10 21:57|925|475|0|0|1.00|0|10 06:02>10 21:57|-'),
('classic','UNN',11,'Present|11 06:01|11 21:58|927|477|0|0|1.00|0|11 06:01>11 21:58|-'),
('classic','UNN',12,'Present|12 06:03|-|0|0|0|0|0.00|0|-|MissingPunch')
;
INSERT INTO #s131t_expect (Tag, Who, D, Line) VALUES
('after','EA0',09,'Present|09 14:56|09 23:04|450|4|0|0|1.00|0|09 14:56>09 23:04|-'),
('after','EA0',10,'Present|-|11 00:40|450|0|0|0|1.00|0|-|MissingPunch'),
('after','EA0',11,'Present|11 14:55|11 23:05|450|5|0|0|1.00|0|11 14:55>11 23:05|-'),
('after','EA0',12,'Present|12 14:58|12 23:02|450|2|0|0|1.00|0|12 14:58>12 23:02|-'),
('after','EA0',13,'Present|13 14:57|13 23:01|450|1|0|0|1.00|0|13 14:57>13 23:01|-'),
('after','EA0',14,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('after','EV1',09,'Present|09 14:56|09 23:04|450|4|0|0|1.00|0|09 14:56>09 23:04|-'),
('after','EV1',10,'Present|10 14:57|11 00:40|450|100|0|0|1.00|0|10 14:57>11 00:40|-'),
('after','EV1',11,'Present|11 14:55|11 23:05|450|5|0|0|1.00|0|11 14:55>11 23:05|-'),
('after','EV1',12,'Present|12 14:58|12 23:02|450|2|0|0|1.00|0|12 14:58>12 23:02|-'),
('after','EV1',13,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('after','EV1',14,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('after','V3',09,'Present|09 21:56|-|0|0|836|0|1.00|0|-|LateArrival,MissingPunch'),
('after','V3',10,'Present|10 06:04|-|0|0|0|0|0.00|0|-|MissingPunch'),
('after','V3',11,'Present|11 06:05|11 21:55|450|0|0|0|1.00|0|11 06:05>11 21:55|PunchCheck'),
('after','V3',12,'Present|12 06:02|12 21:57|450|0|0|0|1.00|0|12 06:02>12 21:57|PunchCheck'),
('after','V3',13,'Present|13 06:03|-|0|0|0|0|0.00|0|-|MissingPunch'),
('after','V3',14,'RestDay|-|-|0|0|0|0|-|0|-|-'),
('after','M0',09,'Present|09 21:56|10 06:04|450|4|0|0|1.00|0|09 21:56>10 06:04|-'),
('after','M0',10,'Present|-|11 06:05|450|0|0|0|1.00|0|-|MissingPunch'),
('after','M0',11,'Present|11 21:57|12 06:03|450|3|0|0|1.00|0|11 21:57>12 06:03|-'),
('after','M0',12,'Present|12 21:58|13 06:02|450|2|0|0|1.00|0|12 21:58>13 06:02|-'),
('after','M0',13,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('after','M0',14,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('after','CN',09,'Present|09 21:56|10 06:04|450|4|0|0|1.00|0|09 21:56>10 06:04|-'),
('after','CN',10,'Present|10 21:55|11 06:02|450|2|0|0|1.00|0|10 21:55>11 06:02|-'),
('after','CN',11,'Present|11 21:58|12 06:01|450|1|0|0|1.00|0|11 21:58>12 06:01|-'),
('after','CN',12,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('after','CN',13,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('after','CN',14,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('after','EB0',09,'Present|09 15:57|10 00:03|450|3|0|0|1.00|0|09 15:57>10 00:03|-'),
('after','EB0',10,'Present|-|11 00:20|450|0|0|0|1.00|0|-|MissingPunch'),
('after','EB0',11,'Present|11 15:58|12 00:02|450|2|0|0|1.00|0|11 15:58>12 00:02|-'),
('after','EB0',12,'Present|12 15:59|13 00:04|450|4|0|0|1.00|0|12 15:59>13 00:04|-'),
('after','EB0',13,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('after','EB0',14,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('after','V7',09,'Present|09 21:56|10 06:04|450|4|0|0|1.00|0|09 21:56>10 06:04|-'),
('after','V7',10,'RestDay|-|11 06:05|0|0|0|0|-|0|-|MissingPunch'),
('after','V7',11,'Present|11 21:55|12 06:02|450|2|0|0|1.00|0|11 21:55>12 06:02|-'),
('after','V7',12,'Present|12 21:57|13 06:01|450|1|0|0|1.00|0|12 21:57>13 06:01|-'),
('after','V7',13,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('after','V7',14,'Absent|-|-|0|0|0|0|0.00|0|-|-'),
('after','ALI',04,'Present|04 13:45|-|0|0|0|0|0.00|0|-|MissingPunch'),
('after','ALI',05,'Present|05 08:53|05 16:28|425|0|0|0|0.94|0|05 08:53>05 16:28|-'),
('after','ALI',06,'Present|06 09:03|06 17:26|473|23|0|0|1.00|0|06 09:03>06 17:26|-'),
('after','ALI',07,'Present|07 08:43|07 13:16|243|0|0|0|0.54|0|07 08:43>07 13:16|-'),
('after','ALI',09,'Present|09 09:17|09 16:43|416|0|0|0|0.92|0|09 09:17>09 16:43|-'),
('after','ALI',10,'Present|10 09:00|10 14:53|323|0|0|0|0.72|0|10 09:00>10 14:53|-'),
('after','ALI',11,'Present|11 08:41|11 17:26|495|45|0|0|1.00|0|11 08:41>11 17:26|-'),
('after','ALI',12,'Present|12 09:01|12 16:07|396|0|0|0|0.88|0|12 09:01>12 16:07|-'),
('after','ALI',13,'Present|13 11:15|13 19:21|456|6|0|0|1.00|0|13 11:15>13 19:21|-'),
('after','ALI',14,'Present|14 08:54|14 17:24|480|30|0|0|1.00|0|14 08:54>14 17:24|-'),
('after','ALI',16,'Present|16 13:38|16 21:01|413|0|0|0|0.92|0|16 13:38>16 21:01|-'),
('after','ALI',17,'Present|17 13:44|17 20:58|404|0|0|0|0.90|0|17 13:44>17 20:58|-'),
('after','ALI',18,'Present|18 13:41|18 21:07|416|0|0|0|0.92|0|18 13:41>18 21:07|-'),
('after','ALI',19,'Present|19 07:22|19 22:11|859|0|0|0|1.00|0|19 07:22>19 22:11|PunchCheck'),
('after','ALI',20,'Present|20 10:19|20 14:41|232|0|0|0|0.52|0|20 10:19>20 14:41|MissingPunch'),
('after','ALI',21,'Present|21 08:12|21 14:44|362|0|0|0|0.80|0|21 08:12>21 14:44|-'),
('after','ALI',23,'Present|23 15:45|24 00:16|481|31|0|0|1.00|0|23 15:45>24 00:16|-'),
('after','ALI',24,'Present|24 06:49|25 00:49|1050|0|0|0|1.00|0|24 06:49>25 00:49|PunchCheck'),
('after','ALI',25,'Present|25 06:58|26 00:40|1032|0|0|0|1.00|0|25 06:58>26 00:40|PunchCheck'),
('after','ALI',26,'Present|26 07:02|27 00:13|1001|0|0|0|1.00|0|26 07:02>27 00:13|PunchCheck'),
('after','ALI',27,'Present|27 10:16|28 00:29|823|0|0|0|1.00|0|27 10:16>28 00:29|PunchCheck'),
('after','ALI',28,'Present|28 07:08|29 00:19|1001|0|0|0|1.00|0|28 07:08>29 00:19|PunchCheck'),
('after','ALI',29,'Present|29 15:50|30 00:28|488|38|0|0|1.00|0|29 15:50>30 00:28|-'),
('after','ALK',04,'Present|04 13:45|-|0|0|0|0|0.00|0|-|MissingPunch'),
('after','ALK',05,'Present|05 08:53|05 16:28|425|0|0|0|0.94|0|05 08:53>05 16:28|-'),
('after','ALK',06,'Present|06 09:03|06 17:26|473|23|0|0|1.00|0|06 09:03>06 17:26|-'),
('after','ALK',07,'Present|07 08:43|07 13:16|243|0|0|0|0.54|0|07 08:43>07 13:16|-'),
('after','ALK',09,'Present|09 09:17|09 16:43|416|0|0|0|0.92|0|09 09:17>09 16:43|-'),
('after','ALK',10,'Present|10 09:00|10 14:53|323|0|0|0|0.72|0|10 09:00>10 14:53|-'),
('after','ALK',11,'Present|11 08:41|11 17:26|495|45|0|0|1.00|0|11 08:41>11 17:26|-'),
('after','ALK',12,'Present|12 09:01|12 16:07|396|0|0|0|0.88|0|12 09:01>12 16:07|-'),
('after','ALK',13,'Present|13 11:15|13 19:21|456|6|0|0|1.00|0|13 11:15>13 19:21|-'),
('after','ALK',14,'Present|14 08:54|14 17:24|480|30|0|0|1.00|0|14 08:54>14 17:24|-'),
('after','ALK',16,'Present|16 13:38|16 21:01|413|0|0|0|0.92|0|16 13:38>16 21:01|-'),
('after','ALK',17,'Present|17 13:44|17 20:58|404|0|0|0|0.90|0|17 13:44>17 20:58|-'),
('after','ALK',18,'Present|18 13:41|18 21:07|416|0|0|0|0.92|0|18 13:41>18 21:07|-'),
('after','ALK',19,'Present|19 07:22|19 22:11|859|0|0|0|1.00|0|19 07:22>19 22:11|PunchCheck'),
('after','ALK',20,'Present|20 10:19|20 14:41|232|0|0|0|0.52|0|20 10:19>20 14:41|MissingPunch'),
('after','ALK',21,'Present|21 08:12|21 14:44|362|0|0|0|0.80|0|21 08:12>21 14:44|-'),
('after','ALK',23,'Present|23 15:45|24 00:16|481|31|0|0|1.00|0|23 15:45>24 00:16|-'),
('after','ALK',24,'Present|24 06:49|-|0|0|0|0|0.00|0|-|MissingPunch'),
('after','ALK',25,'Present|25 00:49|25 06:58|339|0|0|0|0.75|0|25 00:49>25 06:58|PunchCheck'),
('after','ALK',26,'Present|26 00:40|26 07:02|352|0|0|0|0.78|0|26 00:40>26 07:02|PunchCheck'),
('after','ALK',27,'Present|27 00:13|27 10:16|573|0|0|0|1.00|0|27 00:13>27 10:16|PunchCheck'),
('after','ALK',28,'Present|28 00:29|28 07:08|369|0|0|0|0.82|0|28 00:29>28 07:08|PunchCheck'),
('after','ALK',29,'Present|29 00:19|29 15:50|901|0|0|0|1.00|0|29 00:19>29 15:50|PunchCheck'),
('after','ALK',30,'Present|30 00:28|-|0|0|0|0|0.00|0|-|MissingPunch,PunchCheck'),
('after','AL0',04,'Present|04 13:45|-|0|0|0|0|0.00|0|-|MissingPunch'),
('after','AL0',05,'Present|05 08:53|05 16:28|425|0|0|0|0.94|0|05 08:53>05 16:28|-'),
('after','AL0',06,'Present|06 09:03|06 17:26|473|23|0|0|1.00|0|06 09:03>06 17:26|-'),
('after','AL0',07,'Present|07 08:43|07 13:16|243|0|0|0|0.54|0|07 08:43>07 13:16|-'),
('after','AL0',09,'Present|09 09:17|09 16:43|416|0|0|0|0.92|0|09 09:17>09 16:43|-'),
('after','AL0',10,'Present|10 09:00|10 14:53|323|0|0|0|0.72|0|10 09:00>10 14:53|-'),
('after','AL0',11,'Present|11 08:41|11 17:26|495|45|0|0|1.00|0|11 08:41>11 17:26|-'),
('after','AL0',12,'Present|12 09:01|12 16:07|396|0|0|0|0.88|0|12 09:01>12 16:07|-'),
('after','AL0',13,'Present|13 11:15|13 19:21|456|6|0|0|1.00|0|13 11:15>13 19:21|-'),
('after','AL0',14,'Present|14 08:54|14 17:24|480|30|0|0|1.00|0|14 08:54>14 17:24|-'),
('after','AL0',16,'Present|16 13:38|16 21:01|413|0|0|0|0.92|0|16 13:38>16 21:01|-'),
('after','AL0',17,'Present|17 13:44|17 20:58|404|0|0|0|0.90|0|17 13:44>17 20:58|-'),
('after','AL0',18,'Present|18 13:41|18 21:07|416|0|0|0|0.92|0|18 13:41>18 21:07|-'),
('after','AL0',19,'Present|19 07:22|19 22:11|859|0|0|0|1.00|0|19 07:22>19 22:11|PunchCheck'),
('after','AL0',20,'Present|20 10:19|20 14:41|232|0|0|0|0.52|0|20 10:19>20 14:41|MissingPunch'),
('after','AL0',21,'Present|21 08:12|21 14:44|362|0|0|0|0.80|0|21 08:12>21 14:44|-'),
('after','AL0',23,'Present|23 15:45|24 00:16|481|31|0|0|1.00|0|23 15:45>24 00:16|-'),
('after','AL0',24,'Present|24 06:49|-|0|0|0|0|0.00|0|-|MissingPunch'),
('after','AL0',25,'Present|25 00:49|25 06:58|339|0|0|0|0.75|0|25 00:49>25 06:58|PunchCheck'),
('after','AL0',26,'Present|26 00:40|26 07:02|352|0|0|0|0.78|0|26 00:40>26 07:02|PunchCheck'),
('after','AL0',27,'Present|27 00:13|27 10:16|573|0|0|0|1.00|0|27 00:13>27 10:16|PunchCheck'),
('after','AL0',28,'Present|28 00:29|28 07:08|369|0|0|0|0.82|0|28 00:29>28 07:08|PunchCheck'),
('after','AL0',29,'Present|29 00:19|29 15:50|901|0|0|0|1.00|0|29 00:19>29 15:50|PunchCheck'),
('after','AL0',30,'Present|30 00:28|-|0|0|0|0|0.00|0|-|MissingPunch,PunchCheck'),
('after','UE0',09,'Present|09 14:56|09 23:04|458|8|0|0|1.00|0|09 14:56>09 23:04|-'),
('after','UE0',10,'Present|-|11 00:20|0|0|0|0|0.00|0|-|MissingPunch'),
('after','UE0',11,'Present|11 14:57|11 23:03|456|6|0|0|1.00|0|11 14:57>11 23:03|-'),
('after','UE0',12,'Present|12 14:58|12 23:02|454|4|0|0|1.00|0|12 14:58>12 23:02|-'),
('after','V6',09,'Present|09 21:56|10 06:04|458|8|0|0|1.00|0|09 21:56>10 06:04|-'),
('after','V6',10,'Present|-|11 06:05|0|0|0|0|0.00|0|-|MissingPunch'),
('after','V6',11,'Present|11 21:55|12 06:02|457|7|0|0|1.00|0|11 21:55>12 06:02|-'),
('after','V6',12,'Present|12 21:57|13 06:03|456|6|0|0|1.00|0|12 21:57>13 06:03|-'),
('after','CB',10,'Present|10 20:00|-|0|0|0|0|0.00|0|-|MissingPunch'),
('after','CB',11,'Present|11 04:30|11 12:30|450|0|0|0|1.00|0|11 04:30>11 12:30|-'),
('after','CB',12,'Present|12 04:28|12 12:31|453|3|0|0|1.00|0|12 04:28>12 12:31|-'),
('after','CM',09,'Present|09 08:00|09 16:00|450|0|0|0|1.00|0|09 08:00>09 16:00|-'),
('after','CM',10,'Present|10 08:01|10 16:02|451|1|0|0|1.00|0|10 08:01>10 16:02|-'),
('after','CM',11,'Present|11 07:58|11 16:00|452|2|0|0|1.00|0|11 07:58>11 16:00|-'),
('after','UE2',09,'Present|09 15:00|10 00:10|520|70|0|0|1.00|0|09 15:00>10 00:10|-'),
('after','UE2',10,'Present|-|11 00:30|0|0|0|0|0.00|0|-|MissingPunch'),
('after','UE2',11,'Present|11 15:02|12 00:20|528|78|0|0|1.00|0|11 15:02>12 00:20|-'),
('after','UE2',12,'Present|12 15:01|13 00:15|524|74|0|0|1.00|0|12 15:01>13 00:15|-'),
('after','DBL',10,'Present|10 07:00|10 23:00|930|0|0|0|1.00|0|10 07:00>10 23:00|PunchCheck'),
('after','DBL',11,'Present|11 08:00|11 16:00|450|0|0|0|1.00|0|11 08:00>11 16:00|-'),
('after','UM0',10,'Present|10 08:00|-|0|0|0|0|0.00|0|-|MissingPunch'),
('after','UM0',11,'Present|11 07:58|11 16:00|452|2|0|0|1.00|0|11 07:58>11 16:00|-'),
('after','UM0',12,'Present|12 08:01|12 16:02|451|1|0|0|1.00|0|12 08:01>12 16:02|-'),
('after','RP',10,'Present|10 08:00|10 16:00|450|0|0|0|1.00|0|10 08:00>10 16:00|-'),
('after','RP',11,'Present|11 08:00|11 16:01|451|1|0|0|1.00|0|11 08:00>11 16:01|-'),
('after','UNN',09,'Present|09 21:56|10 06:02|456|6|0|0|1.00|0|09 21:56>10 06:02|-'),
('after','UNN',10,'Present|10 21:57|11 06:01|454|4|0|0|1.00|0|10 21:57>11 06:01|-'),
('after','UNN',11,'Present|11 21:58|12 06:03|455|5|0|0|1.00|0|11 21:58>12 06:03|-')
;
CREATE TABLE #s131t_snap (Tag VARCHAR(20), Who VARCHAR(10), D INT, Line NVARCHAR(400), Wide NVARCHAR(800), PRIMARY KEY (Tag, Who, D));
CREATE TABLE #s131t_ctx (k VARCHAR(20) PRIMARY KEY, v INT);
GO

/* ---------------------------------------- helpers for this session only ---------------------------------------- */
IF OBJECT_ID('tempdb..#s131t_Settings') IS NOT NULL DROP PROCEDURE #s131t_Settings;
IF OBJECT_ID('tempdb..#s131t_Seed') IS NOT NULL DROP PROCEDURE #s131t_Seed;
IF OBJECT_ID('tempdb..#s131t_On') IS NOT NULL DROP PROCEDURE #s131t_On;
IF OBJECT_ID('tempdb..#s131t_Rederive') IS NOT NULL DROP PROCEDURE #s131t_Rederive;
IF OBJECT_ID('tempdb..#s131t_Capture') IS NOT NULL DROP PROCEDURE #s131t_Capture;
IF OBJECT_ID('tempdb..#s131t_Diff') IS NOT NULL DROP PROCEDURE #s131t_Diff;
IF OBJECT_ID('tempdb..#s131t_AddPerson') IS NOT NULL DROP PROCEDURE #s131t_AddPerson;
IF OBJECT_ID('tempdb..#s131t_AddPunch') IS NOT NULL DROP PROCEDURE #s131t_AddPunch;
GO
/* the settings the figures were measured with (inside the phase's transaction) */
CREATE PROCEDURE #s131t_Settings @AutoFrom NVARCHAR(10) = N'' AS
BEGIN
    SET NOCOUNT ON;
    MERGE core.SETTING t
    USING (VALUES ('PunchDirectionMode', N'Alternate', 'string'), ('PunchDebounceMinutes', N'1', 'int'), ('OvernightAttributionHours', N'4', 'int'),
                  ('AttendanceToleranceMinutes', N'10', 'int'), ('FullDayThreshold', N'1.00', 'decimal'), ('ExitLeaveBasis', N'Actual', 'string'),
                  ('PunchAutoFrom', @AutoFrom, 'date'), ('PunchAutoBefore', N'04:00', 'string'), ('PunchLongDayHours', N'4', 'int'),
                  ('PunchRepeatMinutes', N'10', 'int')) s (K, V, T)
    ON t.SettingKey = s.K
    WHEN MATCHED THEN UPDATE SET SettingValue = s.V
    WHEN NOT MATCHED THEN INSERT (SettingKey, SettingValue, DataType) VALUES (s.K, s.V, s.T);
END;
GO
/* the branches, shifts, terminals and people (all, or the codes named; '' = none), their punches, then the processor
   and the absences exactly as production processes them (with PunchAutoFrom as the phase set it - empty by default) */
CREATE PROCEDURE #s131t_Seed @Codes NVARCHAR(400) = NULL, @Process BIT = 1 AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @BR INT, @BU INT, @M INT, @E INT, @N INT, @EB INT, @DevR INT, @DevU INT, @DevK INT, @DevZ INT,
            @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId),
            @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId), @d DATE;
    DELETE FROM #s131t_ctx;
    UPDATE attendance.SHIFT SET IsActive = 0 WHERE IsActive = 1;
    INSERT INTO attendance.SHIFT ([Name], StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive) VALUES (N'QA3 PP Morning', '08:00', '16:00', NULL, 0, 30, 1);
    SET @M = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT ([Name], StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive) VALUES (N'QA3 PP Evening', '15:00', '23:00', NULL, 0, 30, 1);
    SET @E = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT ([Name], StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive) VALUES (N'QA3 PP Night', '22:00', '06:00', NULL, 1, 30, 1);
    SET @N = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT ([Name], StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive) VALUES (N'QA3 PP Evening 16-00', '16:00', '00:00', NULL, 1, 30, 1);
    SET @EB = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT_HOURS (ShiftId, EffectiveFrom, StartTime, EndTime, CrossesMidnight, BreakMinutes, GraceMinutes, Note)
    SELECT s.ShiftId, '2000-01-01', s.StartTime, s.EndTime, s.CrossesMidnight, s.BreakMinutes, s.GraceMinutes, N'QA3 PP'
    FROM attendance.SHIFT s WHERE s.ShiftId IN (@M, @E, @N, @EB) AND NOT EXISTS (SELECT 1 FROM attendance.SHIFT_HOURS h WHERE h.ShiftId = s.ShiftId);
    INSERT INTO hr.BRANCH ([Name], IsActive) VALUES (N'QA3 PP Rostered', 1); SET @BR = SCOPE_IDENTITY();
    INSERT INTO hr.BRANCH ([Name], IsActive) VALUES (N'QA3 PP Unrostered', 1); SET @BU = SCOPE_IDENTITY();
    INSERT INTO attendance.DEVICE (SerialNumber, BranchId, [Name], IsActive) VALUES (CONCAT('QA3-PP-R-', @BR), @BR, N'QA3 PP keys not measured', 1); SET @DevR = SCOPE_IDENTITY();
    INSERT INTO attendance.DEVICE (SerialNumber, BranchId, [Name], IsActive) VALUES (CONCAT('QA3-PP-U-', @BR), @BU, N'QA3 PP keys trusted', 1); SET @DevU = SCOPE_IDENTITY();
    INSERT INTO attendance.DEVICE (SerialNumber, BranchId, [Name], IsActive) VALUES (CONCAT('QA3-PP-K-', @BR), @BU, N'QA3 PP keys ignored', 1); SET @DevK = SCOPE_IDENTITY();
    INSERT INTO attendance.DEVICE (SerialNumber, BranchId, [Name], IsActive) VALUES (CONCAT('QA3-PP-Z-', @BR), @BU, N'QA3 PP always 0', 1); SET @DevZ = SCOPE_IDENTITY();
    INSERT INTO attendance.DEVICE_PUNCH_KEYS (DeviceId, KeyUse) VALUES (@DevU, 'Trust'), (@DevK, 'Ignore');
    INSERT INTO #s131t_ctx (k, v) VALUES ('brR', @BR), ('brU', @BU), ('shM', @M), ('shE', @E), ('shN', @N), ('shEB', @EB),
                                         ('devR', @DevR), ('devU', @DevU), ('devK', @DevK), ('devZ', @DevZ);
    INSERT INTO attendance.ROSTER_MONTH (BranchId, MonthDate, [Status], ApprovedAt) VALUES (@BR, '2026-11-01', 'Approved', SYSUTCDATETIME());

    DECLARE @who TABLE (Code VARCHAR(10) PRIMARY KEY);
    INSERT INTO @who (Code)
    SELECT p.Code FROM #s131t_people p
    WHERE (@Codes IS NULL AND p.Extra = 0) OR p.Code IN (SELECT LTRIM(RTRIM(value)) FROM STRING_SPLIT(ISNULL(@Codes, N''), ','));
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    SELECT CASE p.Br WHEN 'R' THEN @BR ELSE @BU END, @Dep, @Pos, N'QA3 PP ' + p.Code, '2025-01-01'
    FROM #s131t_people p JOIN @who w ON w.Code = p.Code;
    INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom)
    SELECT e.EmployeeId, e.BranchId, e.HireDate FROM hr.EMPLOYEE e JOIN @who w ON e.FullName = N'QA3 PP ' + w.Code;
    INSERT INTO attendance.EMPLOYEE_DEVICE (EmployeeId, DeviceId, EnrollPin)
    SELECT e.EmployeeId, CASE p.Dev WHEN 'R' THEN @DevR WHEN 'U' THEN @DevU WHEN 'K' THEN @DevK ELSE @DevZ END, p.Pin
    FROM #s131t_people p JOIN @who w ON w.Code = p.Code JOIN hr.EMPLOYEE e ON e.FullName = N'QA3 PP ' + p.Code;
    /* rostered 9-14 Nov; V3 rests on the 14th, V7 on the 10th */
    INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay)
    SELECT e.EmployeeId,
           CASE WHEN (d.D = '2026-11-14' AND p.Code = 'V3') OR (d.D = '2026-11-10' AND p.Code = 'V7') THEN NULL
                ELSE CASE p.Sh WHEN 'M' THEN @M WHEN 'E' THEN @E WHEN 'N' THEN @N ELSE @EB END END,
           d.D, CASE WHEN (d.D = '2026-11-14' AND p.Code = 'V3') OR (d.D = '2026-11-10' AND p.Code = 'V7') THEN 1 ELSE 0 END
    FROM #s131t_people p JOIN @who w ON w.Code = p.Code JOIN hr.EMPLOYEE e ON e.FullName = N'QA3 PP ' + p.Code
    CROSS JOIN (VALUES (CAST('2026-11-09' AS DATE)), ('2026-11-10'), ('2026-11-11'), ('2026-11-12'), ('2026-11-13'), ('2026-11-14')) d (D)
    WHERE p.Sh IS NOT NULL;
    UPDATE attendance.ROSTER_MONTH SET LastChangedUtc = NULL WHERE BranchId = @BR;
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed, CreatedUtc)
    SELECT ed.DeviceId, ed.EnrollPin, e.EmployeeId, x.T, x.K, 'Pull',
           CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT(ed.DeviceId, '|', ed.EnrollPin, '|', CONVERT(VARCHAR(30), x.T, 126), '|', x.K)), 2), 0, SYSUTCDATETIME()
    FROM #s131t_punch x JOIN @who w ON w.Code = x.Code
    JOIN hr.EMPLOYEE e ON e.FullName = N'QA3 PP ' + x.Code
    JOIN attendance.EMPLOYEE_DEVICE ed ON ed.EmployeeId = e.EmployeeId;
    IF @Process = 1
    BEGIN
        EXEC attendance.usp_Attendance_ProcessRawLogs @Quiet = 1;
        DECLARE @marked TABLE (AbsenteesMarked INT);
        SET @d = '2026-11-09';
        WHILE @d <= '2026-11-14'
        BEGIN
            INSERT INTO @marked EXEC attendance.usp_Attendance_MarkAbsentees @WorkDate = @d;
            SET @d = DATEADD(DAY, 1, @d);
        END
    END
END;
GO
/* switching on, as usp_PunchPlacement_AutoRange does it for each person (its three result sets are left out here):
   PunchAutoFrom, then the rule from the day before to the end of the span and every day of the span and the next
   re-derived */
CREATE PROCEDURE #s131t_On @From DATE = '2026-11-01', @To DATE = '2026-11-30', @Codes NVARCHAR(400) = NULL AS
BEGIN
    SET NOCOUNT ON;
    UPDATE core.SETTING SET SettingValue = CONVERT(NVARCHAR(10), @From, 23) WHERE SettingKey = 'PunchAutoFrom';
    DECLARE @e INT, @AF DATE = DATEADD(DAY, -1, @From), @RT DATE = DATEADD(DAY, 1, @To);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT EmployeeId FROM hr.EMPLOYEE
        WHERE FullName LIKE N'QA3 PP %' AND (@Codes IS NULL OR REPLACE(FullName, N'QA3 PP ', N'') IN (SELECT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@Codes, ',')))
        ORDER BY EmployeeId;
    OPEN c; FETCH NEXT FROM c INTO @e;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC attendance.usp_PunchPlacement_Auto @EmployeeId = @e, @From = @AF, @To = @To;
        EXEC attendance.usp_PunchPlacement_RederiveDays @EmployeeId = @e, @From = @From, @To = @RT;
        FETCH NEXT FROM c INTO @e;
    END
    CLOSE c; DEALLOCATE c;
END;
GO
/* every day of the span re-derived for the seeded people (or the codes named) */
CREATE PROCEDURE #s131t_Rederive @From DATE = '2026-11-01', @To DATE = '2026-11-30', @Codes NVARCHAR(400) = NULL AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @e INT;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT EmployeeId FROM hr.EMPLOYEE
        WHERE FullName LIKE N'QA3 PP %' AND (@Codes IS NULL OR REPLACE(FullName, N'QA3 PP ', N'') IN (SELECT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@Codes, ',')))
        ORDER BY EmployeeId;
    OPEN c; FETCH NEXT FROM c INTO @e;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC attendance.usp_PunchPlacement_RederiveDays @EmployeeId = @e, @From = @From, @To = @To;
        FETCH NEXT FROM c INTO @e;
    END
    CLOSE c; DEALLOCATE c;
END;
GO
/* the seeded people's records as lines (Line: what the design's tables show; Wide: every column a re-derive writes) */
CREATE PROCEDURE #s131t_Capture @Tag VARCHAR(20) AS
BEGIN
    SET NOCOUNT ON;
    DELETE FROM #s131t_snap WHERE Tag = @Tag;
    INSERT INTO #s131t_snap (Tag, Who, D, Line, Wide)
    SELECT @Tag, REPLACE(e.FullName, N'QA3 PP ', N''), DAY(a.WorkDate),
           CONCAT_WS(N'|', a.[Status], ISNULL(FORMAT(a.FirstInUtc, 'dd HH:mm', 'en-US'), '-'), ISNULL(FORMAT(a.LastOutUtc, 'dd HH:mm', 'en-US'), '-'),
                     ISNULL(CAST(a.WorkedMinutes AS VARCHAR(10)), '-'), ISNULL(CAST(a.OvertimeMinutes AS VARCHAR(10)), '-'),
                     ISNULL(CAST(a.LateMinutes AS VARCHAR(10)), '-'), ISNULL(CAST(a.EarlyExitMinutes AS VARCHAR(10)), '-'),
                     ISNULL(CAST(a.DayFraction AS VARCHAR(10)), '-'), CAST(ISNULL(a.IsManual, 0) AS VARCHAR(1)),
                     ISNULL((SELECT STRING_AGG(CONCAT(FORMAT(i.InTimeUtc, 'dd HH:mm', 'en-US'), '>', FORMAT(i.OutTimeUtc, 'dd HH:mm', 'en-US')), ' ')
                                    WITHIN GROUP (ORDER BY i.SeqNo)
                             FROM attendance.ATTENDANCE_INTERVAL i WHERE i.AttendanceId = a.AttendanceId), '-'),
                     ISNULL((SELECT STRING_AGG(an.[Type], ',') WITHIN GROUP (ORDER BY an.[Type])
                             FROM attendance.ATTENDANCE_ANOMALY an WHERE an.AttendanceId = a.AttendanceId), '-')),
           CONCAT_WS(N'|', a.ShiftAssignmentId, a.PunchPairs, a.GrossMinutes, a.GapMinutes, a.BreakApplied, a.StandardMinutes, a.IsFullDay,
                     a.ShortfallMinutes, a.LateDeductMinutes, a.EarlyDeductMinutes, a.CoveredMinutes, a.ExitActualMinutes, a.ExitApprovedMinutes,
                     a.ExitVarianceMinutes, a.ExitLeaveMinutes, a.HasAnomaly, a.[Source], a.DeviceId, a.BranchId, a.RelatedShiftId,
                     (SELECT STRING_AGG(CONCAT(i.[Minutes], '/', i.GapAfterMins), ' ') WITHIN GROUP (ORDER BY i.SeqNo)
                      FROM attendance.ATTENDANCE_INTERVAL i WHERE i.AttendanceId = a.AttendanceId),
                     (SELECT STRING_AGG(CONCAT(an.[Type], ':', an.[Minutes], ':', ISNULL(an.Decision, '-'), ':', FORMAT(an.PunchInUtc, 'dd HH:mm', 'en-US'), ':',
                                               FORMAT(an.PunchOutUtc, 'dd HH:mm', 'en-US')), ',') WITHIN GROUP (ORDER BY an.[Type])
                      FROM attendance.ATTENDANCE_ANOMALY an WHERE an.AttendanceId = a.AttendanceId))
    FROM attendance.ATTENDANCE_RECORD a
    JOIN hr.EMPLOYEE e ON e.EmployeeId = a.EmployeeId
    WHERE e.FullName LIKE N'QA3 PP %';
END;
GO
/* a phase's own person (after #s131t_Seed): branch R or U, terminal R (keys not measured), U (trusted), K (ignored) or Z
   (always 0), hired 2025-01-01, no roster row (the phase adds its own) */
CREATE PROCEDURE #s131t_AddPerson @Code VARCHAR(10), @Br CHAR(1), @Dev CHAR(1), @Pin VARCHAR(10) AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @B INT = (SELECT v FROM #s131t_ctx WHERE k = CASE @Br WHEN 'R' THEN 'brR' ELSE 'brU' END),
            @D INT = (SELECT v FROM #s131t_ctx WHERE k = 'dev' + @Dev), @E INT,
            @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId),
            @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 PP ' + @Code, '2025-01-01');
    SET @E = SCOPE_IDENTITY();
    INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom) VALUES (@E, @B, '2025-01-01');
    INSERT INTO attendance.EMPLOYEE_DEVICE (EmployeeId, DeviceId, EnrollPin) VALUES (@E, @D, @Pin);
END;
GO
/* one raw punch of a phase's own person, unprocessed, as a pull inserts it */
CREATE PROCEDURE #s131t_AddPunch @Code VARCHAR(10), @T DATETIME2, @K SMALLINT = 0 AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed, CreatedUtc)
    SELECT ed.DeviceId, ed.EnrollPin, e.EmployeeId, @T, @K, 'Pull',
           CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT(ed.DeviceId, '|', ed.EnrollPin, '|', CONVERT(VARCHAR(30), @T, 126), '|', @K)), 2), 0, SYSUTCDATETIME()
    FROM hr.EMPLOYEE e JOIN attendance.EMPLOYEE_DEVICE ed ON ed.EmployeeId = e.EmployeeId
    WHERE e.FullName = N'QA3 PP ' + @Code;
END;
GO
/* the differences between a snapshot and the expected lines (or another snapshot) of the people named (NULL = every
   person the expected side has); the first ten are printed */
CREATE PROCEDURE #s131t_Diff @Got VARCHAR(20), @Exp VARCHAR(20), @Codes NVARCHAR(400) = NULL, @FromSnap BIT = 0, @Wide BIT = 0, @Diffs INT OUTPUT AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @g TABLE (Who VARCHAR(10), D INT, Line NVARCHAR(800));
    DECLARE @x TABLE (Who VARCHAR(10), D INT, Line NVARCHAR(800));
    INSERT INTO @g SELECT Who, D, CASE WHEN @Wide = 1 THEN Wide ELSE Line END FROM #s131t_snap WHERE Tag = @Got;
    IF @FromSnap = 1 INSERT INTO @x SELECT Who, D, CASE WHEN @Wide = 1 THEN Wide ELSE Line END FROM #s131t_snap WHERE Tag = @Exp;
    ELSE INSERT INTO @x SELECT Who, D, Line FROM #s131t_expect WHERE Tag = @Exp;
    IF @Codes IS NOT NULL
    BEGIN
        DELETE FROM @g WHERE Who NOT IN (SELECT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@Codes, ','));
        DELETE FROM @x WHERE Who NOT IN (SELECT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@Codes, ','));
    END
    ELSE DELETE FROM @g WHERE Who NOT IN (SELECT Who FROM @x);
    DECLARE @d TABLE (Side CHAR(1), Who VARCHAR(10), D INT, Line NVARCHAR(800));
    INSERT INTO @d SELECT '-', * FROM (SELECT Who, D, Line FROM @x EXCEPT SELECT Who, D, Line FROM @g) a;
    INSERT INTO @d SELECT '+', * FROM (SELECT Who, D, Line FROM @g EXCEPT SELECT Who, D, Line FROM @x) b;
    SET @Diffs = (SELECT COUNT(*) FROM @d);
    DECLARE @m NVARCHAR(1000);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT TOP (10) CONCAT(N'   ', Side, N' ', Who, N' ', D, N': ', Line) FROM @d ORDER BY Who, D, Side;
    OPEN c; FETCH NEXT FROM c INTO @m;
    WHILE @@FETCH_STATUS = 0 BEGIN PRINT @m; FETCH NEXT FROM c INTO @m; END
    CLOSE c; DEALLOCATE c;
END;
GO

/* ======================================== inert: switched off, nothing moves ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT, @n2 INT, @w0 INT, @w1 INT;
EXEC #s131t_Settings;
EXEC #s131t_Seed;
EXEC #s131t_Capture 'seed';
SET @n = (SELECT COUNT(*) FROM #s131t_snap WHERE Tag = 'seed');
EXEC #s131t_Diff 'seed', 'classic', @Diffs = @n2 OUTPUT;
IF @n <> 144 OR @n2 <> 0
    BEGIN SET @fails += 1; RAISERROR('14 inert: with PunchAutoFrom empty the processor did not make the old rule''s 144 days (%d days, %d lines differ).', 16, 1, @n, @n2); END
IF EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp JOIN hr.EMPLOYEE e ON e.EmployeeId = pp.EmployeeId WHERE e.FullName LIKE N'QA3 PP %')
   OR EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT_LOG l JOIN hr.EMPLOYEE e ON e.EmployeeId = l.EmployeeId WHERE e.FullName LIKE N'QA3 PP %')
   OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY an JOIN hr.EMPLOYEE e ON e.EmployeeId = an.EmployeeId WHERE e.FullName LIKE N'QA3 PP %' AND an.[Type] = 'PunchCheck')
    BEGIN SET @fails += 1; RAISERROR('14 inert: switched off, a placement, a log row or a punch check was written.', 16, 1); END
/* re-deriving all of November: every column of every day, interval and anomaly as before */
EXEC #s131t_Rederive;
EXEC #s131t_Capture 'rederived';
EXEC #s131t_Diff 'rederived', 'seed', @FromSnap = 1, @Wide = 1, @Diffs = @n OUTPUT;
EXEC #s131t_Diff 'rederived', 'classic', @Diffs = @n2 OUTPUT;
IF @n <> 0 OR @n2 <> 0
    BEGIN SET @fails += 1; RAISERROR('14 inert: re-deriving November with the switch empty changed %d day(s) (%d against the old rule).', 16, 1, @n, @n2); END
/* the API's processor and the re-process of a span (switched off: the old processor and script 76's day, nothing else) */
EXEC attendance.usp_Attendance_ProcessPunches @Quiet = 1;
EXEC attendance.usp_Attendance_ReprocessDays @From = '2026-11-09', @To = '2026-11-13', @Quiet = 1;
EXEC #s131t_Capture 'reprocessed';
EXEC #s131t_Diff 'reprocessed', 'classic', @Diffs = @n OUTPUT;
IF @n <> 0 OR EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp JOIN hr.EMPLOYEE e ON e.EmployeeId = pp.EmployeeId WHERE e.FullName LIKE N'QA3 PP %')
    BEGIN SET @fails += 1; RAISERROR('14 inert: the processor or the re-process of 9-13 Nov changed %d day(s) with the switch empty.', 16, 1, @n); END
/* with nothing placed and the switch empty the day's punches read exactly as before: (Seq - 1) % 2, the first press kept */
IF EXISTS (SELECT 1 FROM hr.EMPLOYEE e
           CROSS APPLY (VALUES (CAST('2026-11-10' AS DATE)), ('2026-11-11'), ('2026-11-24')) d (D)
           CROSS APPLY attendance.fn_DayPunchRoles(e.EmployeeId, d.D) k
           WHERE e.FullName LIKE N'QA3 PP %' AND (k.EffType <> (k.Seq - 1) % 2 OR k.Forced IS NOT NULL))
    BEGIN SET @fails += 1; RAISERROR('14 inert: switched off, attendance.fn_DayPunchRoles forced a role or broke the alternation.', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_inert';
GO

/* ======================================== switch_off: on for November, then off again ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT, @n2 INT;
DECLARE @placed TABLE (Who VARCHAR(10), Punch VARCHAR(8), WD VARCHAR(2), [Role] VARCHAR(4), Code VARCHAR(2));
DECLARE @checks TABLE (Who VARCHAR(10), D INT, Held INT, Reasons VARCHAR(60), Sugg VARCHAR(8));
INSERT INTO @placed (Who, Punch, WD, [Role], Code) VALUES
('EA0','11 00:40','10','OUT','B'),
('EV1','11 00:40','10','OUT','A'),
('V7','11 06:05','10','OUT','B'),
('ALI','24 00:16','23','OUT','T1'),
('ALI','25 00:49','24','OUT','T1'),
('ALI','26 00:40','25','OUT','T1'),
('ALI','27 00:13','26','OUT','T1'),
('ALI','28 00:29','27','OUT','T1'),
('ALI','29 00:19','28','OUT','T1'),
('ALI','30 00:28','29','OUT','T1'),
('ALK','24 00:16','23','OUT','A'),
('AL0','24 00:16','23','OUT','A'),
('UE0','11 00:20','10','OUT','B'),
('V6','10 06:04','09','OUT','A'),
('V6','11 06:05','10','OUT','B'),
('V6','12 06:02','11','OUT','A'),
('V6','13 06:03','12','OUT','A'),
('UE2','10 00:10','09','OUT','A'),
('UE2','11 00:30','10','OUT','B'),
('UE2','12 00:20','11','OUT','A'),
('UE2','13 00:15','12','OUT','A'),
('RP','10 08:03','10','SKIP','R'),
('UNN','10 06:02','09','OUT','A'),
('UNN','11 06:01','10','OUT','A'),
('UNN','12 06:03','11','OUT','A')
;
INSERT INTO @checks (Who, D, Held, Reasons, Sugg) VALUES
('V3',11,355,'LongDay',NULL),
('V3',12,357,'LongDay',NULL),
('ALI',19,409,'LongDay',NULL),
('ALI',24,600,'LongDay',NULL),
('ALI',25,582,'LongDay',NULL),
('ALI',26,551,'LongDay',NULL),
('ALI',27,373,'LongDay',NULL),
('ALI',28,551,'LongDay',NULL),
('ALK',19,409,'LongDay',NULL),
('ALK',25,0,'DayBefore','25 00:49'),
('ALK',26,0,'DayBefore','26 00:40'),
('ALK',27,123,'DayBefore','27 00:13'),
('ALK',28,0,'DayBefore','28 00:29'),
('ALK',29,451,'LongDay,DayBefore','29 00:19'),
('ALK',30,0,'DayBefore','30 00:28'),
('AL0',19,409,'LongDay',NULL),
('AL0',25,0,'DayBefore','25 00:49'),
('AL0',26,0,'DayBefore','26 00:40'),
('AL0',27,123,'DayBefore','27 00:13'),
('AL0',28,0,'DayBefore','28 00:29'),
('AL0',29,451,'LongDay,DayBefore','29 00:19'),
('AL0',30,0,'DayBefore','30 00:28'),
('DBL',10,480,'LongDay',NULL)
;
EXEC #s131t_Settings;
EXEC #s131t_Seed;
EXEC #s131t_On;
EXEC #s131t_Capture 'on';
EXEC #s131t_Diff 'on', 'after', @Diffs = @n OUTPUT;
SET @n2 = (SELECT COUNT(*) FROM #s131t_snap WHERE Tag = 'on');
IF @n <> 0 OR @n2 <> 141
    BEGIN SET @fails += 1; RAISERROR('14 switch_off: switched on from 1 Nov, %d line(s) differ from the design''s days (%d days).', 16, 1, @n, @n2); END
/* the 25 automatic placements, each with its rule, and the 23 punch checks: the overtime each holds (the anomaly's
   minutes too), its reasons, the punch it suggests */
DECLARE @gotP TABLE (Who VARCHAR(10), Punch VARCHAR(8), WD VARCHAR(2), [Role] VARCHAR(4), Code VARCHAR(2));
DECLARE @gotC TABLE (Who VARCHAR(10), D INT, Held INT, Reasons VARCHAR(60), Sugg VARCHAR(8));
INSERT INTO @gotP
SELECT REPLACE(e.FullName, N'QA3 PP ', N''), FORMAT(pp.PunchTimeUtc, 'dd HH:mm', 'en-US'), FORMAT(pp.WorkDate, 'dd', 'en-US'),
       pp.[Role], CASE WHEN pp.[Source] = 'Auto' THEN LEFT(pp.Reason, CHARINDEX(':', pp.Reason) - 1) ELSE 'HR' END
FROM attendance.PUNCH_PLACEMENT pp JOIN hr.EMPLOYEE e ON e.EmployeeId = pp.EmployeeId
WHERE e.FullName LIKE N'QA3 PP %';
INSERT INTO @gotC
SELECT REPLACE(e.FullName, N'QA3 PP ', N''), DAY(an.WorkDate), CASE WHEN an.[Minutes] = pc.HeldMinutes AND an.Decision IS NULL THEN pc.HeldMinutes ELSE -1 END,
       pc.Reasons, FORMAT(pc.SuggestPunchUtc, 'dd HH:mm', 'en-US')
FROM attendance.ATTENDANCE_ANOMALY an
LEFT JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
JOIN hr.EMPLOYEE e ON e.EmployeeId = an.EmployeeId
WHERE e.FullName LIKE N'QA3 PP %' AND an.[Type] = 'PunchCheck';
SET @n = (SELECT COUNT(*) FROM (SELECT * FROM @gotP EXCEPT SELECT * FROM @placed) a) + (SELECT COUNT(*) FROM (SELECT * FROM @placed EXCEPT SELECT * FROM @gotP) b);
SET @n2 = (SELECT COUNT(*) FROM (SELECT * FROM @gotC EXCEPT SELECT * FROM @checks) a) + (SELECT COUNT(*) FROM (SELECT * FROM @checks EXCEPT SELECT * FROM @gotC) b);
IF @n <> 0 OR (SELECT COUNT(*) FROM @gotP) <> 25
    BEGIN SET @fails += 1; RAISERROR('14 switch_off: the automatic placements are not the design''s 25 (%d differ).', 16, 1, @n); END
IF @n2 <> 0 OR (SELECT COUNT(*) FROM @gotC) <> 23
    BEGIN SET @fails += 1; RAISERROR('14 switch_off: the punch checks are not the design''s 23 (%d differ).', 16, 1, @n2); END
/* every placement was logged under its rule, nothing by a person */
IF EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp JOIN hr.EMPLOYEE e ON e.EmployeeId = pp.EmployeeId
           WHERE e.FullName LIKE N'QA3 PP %'
             AND NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT_LOG l WHERE l.EmployeeId = pp.EmployeeId AND l.PunchTimeUtc = pp.PunchTimeUtc
                               AND l.[Action] = 'Placed' AND l.[Source] = 'Auto' AND l.NewWorkDate = pp.WorkDate AND l.ByUserId IS NULL))
    BEGIN SET @fails += 1; RAISERROR('14 switch_off: an automatic placement has no log row of its own.', 16, 1); END
/* a second run over the month changes nothing and logs nothing */
SET @n = (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT_LOG);
EXEC #s131t_On;
EXEC #s131t_Capture 'on2';
EXEC #s131t_Diff 'on2', 'on', @FromSnap = 1, @Wide = 1, @Diffs = @n2 OUTPUT;
IF @n2 <> 0 OR (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT_LOG) <> @n
    BEGIN SET @fails += 1; RAISERROR('14 switch_off: the rule run again over the month changed %d day(s) or logged again.', 16, 1, @n2); END

/* off: PunchAutoFrom empty, the automatic rows removed, their days re-derived */
UPDATE core.SETTING SET SettingValue = N'' WHERE SettingKey = 'PunchAutoFrom';
EXEC attendance.usp_PunchPlacement_RemoveAuto @Quiet = 1;
EXEC #s131t_Capture 'off';
EXEC #s131t_Diff 'off', 'classic', @Diffs = @n OUTPUT;
SET @n2 = (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT pp JOIN hr.EMPLOYEE e ON e.EmployeeId = pp.EmployeeId WHERE e.FullName LIKE N'QA3 PP %');
IF @n <> 0 OR @n2 <> 0
    BEGIN SET @fails += 1; RAISERROR('14 switch_off: switched off again, %d line(s) differ from the old rule and %d placement(s) are left.', 16, 1, @n, @n2); END
IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY an JOIN hr.EMPLOYEE e ON e.EmployeeId = an.EmployeeId WHERE e.FullName LIKE N'QA3 PP %' AND an.[Type] = 'PunchCheck')
   OR (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT_LOG l JOIN hr.EMPLOYEE e ON e.EmployeeId = l.EmployeeId
       WHERE e.FullName LIKE N'QA3 PP %' AND l.[Action] = 'Removed' AND l.Reason = N'The automatic rule was switched off.') <> 25
    BEGIN SET @fails += 1; RAISERROR('14 switch_off: a punch check is left, or the 25 removals were not logged.', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_switch_off';
GO

/* ======================================== month_dry_run: the month read before switching on ======================================== */
/* (usp_PunchPlacement_AutoRange answers three result sets: they are printed below) */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT;
EXEC #s131t_Settings;
EXEC #s131t_Seed 'EA0';
DECLARE @EA0 INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP EA0');
EXEC #s131t_Capture 'before';
EXEC attendance.usp_PunchPlacement_AutoRange @From = '2026-11-01', @To = '2026-11-30', @EmployeeId = @EA0, @DryRun = 1;
EXEC #s131t_Capture 'after';
EXEC #s131t_Diff 'after', 'before', @FromSnap = 1, @Wide = 1, @Diffs = @n OUTPUT;
IF @n <> 0 OR EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @EA0)
   OR EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT_LOG WHERE EmployeeId = @EA0)
    BEGIN SET @fails += 1; RAISERROR('14 month_dry_run: the dry run wrote something (%d day(s) changed, or a placement or log row).', 16, 1, @n); END
IF attendance.fn_PunchAutoFrom() IS NOT NULL OR (SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchAutoFrom') <> N''
   OR SESSION_CONTEXT(N'mokaco.s131.tran') IS NOT NULL OR SESSION_CONTEXT(N'mokaco.s131.from') IS NOT NULL
    BEGIN SET @fails += 1; RAISERROR('14 month_dry_run: after the dry run the rule reads as switched on (its "as if" date was left behind).', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_month_dry_run';
GO

/* ======================================== owner_rostered (EA0): the owner's case ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT, @an BIGINT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
DECLARE @r TABLE (c1 BIGINT, c2 BIGINT, c3 INT, c4 DATE, c5 VARCHAR(20), c6 INT, c7 VARCHAR(10), c8 INT, c9 DATETIME2, c10 NVARCHAR(300),
                  c11 DATETIME2, c12 DATETIME2, c13 INT, c14 INT, c15 INT, c16 DECIMAL(5,2), c17 BIT, c18 INT, c19 INT, c20 INT, c21 INT, c22 BIT, c23 BIT, c24 VARCHAR(20));
EXEC #s131t_Settings;
EXEC #s131t_Seed 'EA0';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP EA0');
/* before: 10 Nov a silent 'Absent' (a day deducted), 11 Nov a 14-hour pair from 00:40 */
IF NOT EXISTS (SELECT 1 FROM payroll.fn_ShortDays('2026-11-10', '2026-11-10') WHERE EmployeeId = @E AND MissingDays > 0)
    BEGIN SET @fails += 1; RAISERROR('14 owner_rostered: switched off, 10 Nov should be the silent absence the old rule deducts.', 16, 1); END
EXEC #s131t_On @Codes = 'EA0';
IF (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E) <> 1
   OR NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-11 00:40' AND WorkDate = '2026-11-10'
                    AND [Role] = 'OUT' AND [Source] = 'Auto' AND Reason LIKE N'B: 10 Nov has no punch%')
    BEGIN SET @fails += 1; RAISERROR('14 owner_rostered: 00:40 on 11 Nov is not placed (rule B) as the time out of 10 Nov, alone.', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND [Status] = 'Present' AND FirstInUtc IS NULL
                 AND LastOutUtc = '2026-11-11 00:40' AND WorkedMinutes = 450 AND OvertimeMinutes = 0 AND DayFraction = 1.00 AND HasAnomaly = 1)
   OR (SELECT STRING_AGG(CONCAT([Type], ':', ISNULL(Decision, '-')), ',') FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = '2026-11-10') <> 'MissingPunch:-'
    BEGIN SET @fails += 1; RAISERROR('14 owner_rostered: 10 Nov is not "Present, time out 00:40 the next morning, time in missing" (450, no overtime, the missing punch only).', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-11' AND FirstInUtc = '2026-11-11 14:55'
                 AND LastOutUtc = '2026-11-11 23:05' AND WorkedMinutes = 450 AND OvertimeMinutes = 5 AND HasAnomaly = 0)
   OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = '2026-11-11')
    BEGIN SET @fails += 1; RAISERROR('14 owner_rostered: 11 Nov is not the clean 14:55-23:05 (450, overtime 5).', 16, 1); END
IF EXISTS (SELECT 1 FROM payroll.fn_ShortDays('2026-11-10', '2026-11-10') WHERE EmployeeId = @E AND MissingDays > 0)
    BEGIN SET @fails += 1; RAISERROR('14 owner_rostered: 10 Nov is still deducted as a short day.', 16, 1); END
EXEC #s131t_Capture 'on';
EXEC #s131t_Diff 'on', 'after', 'EA0', @Diffs = @n OUTPUT;
IF @n <> 0 BEGIN SET @fails += 1; RAISERROR('14 owner_rostered: %d day(s) differ from the design.', 16, 1, @n); END
/* "Enter the time in 15:00" (the missing punch's existing Correct; it captures the manual writer itself, so its row is printed) */
SET @an = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND [Type] = 'MissingPunch');
EXEC attendance.usp_Anomaly_Decide @AnomalyId = @an, @Decision = 'Correct', @CorrectedTimeUtc = '2026-11-10 15:00', @DecidedByUserId = @Hr;
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND IsManual = 1 AND FirstInUtc = '2026-11-10 15:00'
                 AND LastOutUtc = '2026-11-11 00:40' AND WorkedMinutes = 450 AND OvertimeMinutes = 100 AND HasAnomaly = 0)
    BEGIN SET @fails += 1; RAISERROR('14 owner_rostered: entering the time in 15:00 does not make 10 Nov 15:00-00:40 (450, overtime 100).', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_owner_rostered';
GO

/* ======================================== owner_timeline: the owner's punches arriving one at a time ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @s INT = 1, @m NVARCHAR(400);
DECLARE @marked TABLE (AbsenteesMarked INT);
DECLARE @steps TABLE (Step INT, T DATETIME2, K SMALLINT);
INSERT INTO @steps VALUES (1, '2026-11-09 14:56', 0), (1, '2026-11-09 23:04', 1), (2, '2026-11-11 00:40', 0), (3, '2026-11-11 14:55', 0), (4, '2026-11-11 23:05', 1);
EXEC #s131t_Settings @AutoFrom = N'2026-11-01';
EXEC #s131t_Seed '';
DECLARE @BR INT = (SELECT v FROM #s131t_ctx WHERE k = 'brR'), @Ev INT = (SELECT v FROM #s131t_ctx WHERE k = 'shE'), @Dev INT = (SELECT v FROM #s131t_ctx WHERE k = 'devR');
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
VALUES (@BR, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId), (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId), N'QA3 PP EAT', '2025-01-01');
DECLARE @E INT = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom) VALUES (@E, @BR, '2025-01-01');
INSERT INTO attendance.EMPLOYEE_DEVICE (EmployeeId, DeviceId, EnrollPin) VALUES (@E, @Dev, '930');
INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay)
SELECT @E, @Ev, d.D, 0 FROM (VALUES (CAST('2026-11-09' AS DATE)), ('2026-11-10'), ('2026-11-11'), ('2026-11-12')) d (D);
WHILE @s <= 4
BEGIN
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed, CreatedUtc)
    SELECT @Dev, '930', @E, T, K, 'Push', CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT('QA3 PP EAT|', CONVERT(VARCHAR(30), T, 126), '|', K)), 2), 0, SYSUTCDATETIME()
    FROM @steps WHERE Step = @s;
    EXEC attendance.usp_Attendance_ProcessPunches @Quiet = 1;
    IF @s = 2 INSERT INTO @marked EXEC attendance.usp_Attendance_MarkAbsentees @WorkDate = '2026-11-10';
    IF @s >= 2 AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND [Status] = 'Present'
                                 AND FirstInUtc IS NULL AND LastOutUtc = '2026-11-11 00:40' AND HasAnomaly = 1)
    BEGIN SET @fails += 1; RAISERROR('14 owner_timeline: after step %d, 10 Nov is not "time out 00:40 the next morning, time in missing" (never Absent).', 16, 1, @s); END
    /* (11 Nov is in the past here: a rostered day with no punch left is Absent until its punches come; on the day itself it
       would have no record) */
    IF @s = 2 AND EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-11'
                            AND (FirstInUtc IS NOT NULL OR LastOutUtc IS NOT NULL OR [Status] <> 'Absent'))
    BEGIN SET @fails += 1; RAISERROR('14 owner_timeline: with 00:40 alone, 11 Nov should hold no punch.', 16, 1); END
    IF @s = 3 AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-11' AND FirstInUtc = '2026-11-11 14:55'
                                AND LastOutUtc IS NULL AND HasAnomaly = 1)
    BEGIN SET @fails += 1; RAISERROR('14 owner_timeline: after 14:55, 11 Nov is not a lone IN (it must never show the 14-hour pair).', 16, 1); END
    IF @s = 4 AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-11' AND FirstInUtc = '2026-11-11 14:55'
                                AND LastOutUtc = '2026-11-11 23:05' AND WorkedMinutes = 450 AND OvertimeMinutes = 5 AND HasAnomaly = 0)
    BEGIN SET @fails += 1; RAISERROR('14 owner_timeline: after 23:05, 11 Nov is not 450 / 5.', 16, 1); END
    IF EXISTS (SELECT 1 FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @E AND IsProcessed = 0)
    BEGIN SET @fails += 1; RAISERROR('14 owner_timeline: after step %d a punch is left unprocessed.', 16, 1, @s); END
    SET @s += 1;
END
IF NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-11 00:40' AND WorkDate = '2026-11-10' AND [Source] = 'Auto')
    BEGIN SET @fails += 1; RAISERROR('14 owner_timeline: the processor did not keep 00:40 on 10 Nov.', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_owner_timeline';
GO

/* ======================================== owner_key1: the same with 00:40 stored as check-out ======================================== */
/* EK1: on terminal R (keys not measured: the key changes nothing, rule B); EKU: on terminal U (trusted: rule T2) */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT;
EXEC #s131t_Settings;
EXEC #s131t_Seed 'EK1,EKU';
EXEC #s131t_On @Codes = 'EK1,EKU';
EXEC #s131t_Capture 'on';
SET @n = (SELECT COUNT(*) FROM (SELECT Who, D, Line FROM #s131t_snap WHERE Tag = 'on' AND Who IN ('EK1', 'EKU')
                                EXCEPT SELECT w.Who, x.D, x.Line FROM #s131t_expect x CROSS JOIN (VALUES ('EK1'), ('EKU')) w (Who) WHERE x.Tag = 'after' AND x.Who = 'EA0') a)
       + (SELECT COUNT(*) FROM (SELECT w.Who, x.D, x.Line FROM #s131t_expect x CROSS JOIN (VALUES ('EK1'), ('EKU')) w (Who) WHERE x.Tag = 'after' AND x.Who = 'EA0'
                                EXCEPT SELECT Who, D, Line FROM #s131t_snap WHERE Tag = 'on' AND Who IN ('EK1', 'EKU')) b);
IF @n <> 0 BEGIN SET @fails += 1; RAISERROR('14 owner_key1: with 00:40 stored as check-out, %d day(s) differ from the owner''s case.', 16, 1, @n); END
IF NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp JOIN hr.EMPLOYEE e ON e.EmployeeId = pp.EmployeeId
               WHERE e.FullName = N'QA3 PP EK1' AND pp.PunchTimeUtc = '2026-11-11 00:40' AND pp.WorkDate = '2026-11-10' AND pp.Reason LIKE N'B:%')
   OR NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp JOIN hr.EMPLOYEE e ON e.EmployeeId = pp.EmployeeId
                  WHERE e.FullName = N'QA3 PP EKU' AND pp.PunchTimeUtc = '2026-11-11 00:40' AND pp.WorkDate = '2026-11-10'
                    AND pp.Reason LIKE N'T2: A check-out key in the small hours; 10 Nov has no punch.%')
    BEGIN SET @fails += 1; RAISERROR('14 owner_key1: the untrusted key should give rule B, the trusted one rule T2.', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_owner_key1';
GO

/* ======================================== owner_unrostered (UE0), evening_outs_after_midnight (UE2), stayed_late (EV1) ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT;
EXEC #s131t_Settings;
EXEC #s131t_Seed 'UE0,UE2,EV1';
EXEC #s131t_On @Codes = 'UE0,UE2,EV1';
EXEC #s131t_Capture 'on';
DECLARE @UE0 INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP UE0');
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @UE0 AND WorkDate = '2026-11-10' AND FirstInUtc IS NULL
                 AND LastOutUtc = '2026-11-11 00:20' AND WorkedMinutes = 0 AND OvertimeMinutes = 0 AND HasAnomaly = 1)
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @UE0 AND WorkDate = '2026-11-11' AND FirstInUtc = '2026-11-11 14:57'
                    AND LastOutUtc = '2026-11-11 23:03' AND WorkedMinutes = 456 AND OvertimeMinutes = 6)
   OR NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @UE0 AND PunchTimeUtc = '2026-11-11 00:20' AND WorkDate = '2026-11-10' AND Reason LIKE N'B:%')
    BEGIN SET @fails += 1; RAISERROR('14 owner_unrostered: UE0 is not "10 Nov out 00:20, nothing paid; 11 Nov 14:57-23:03 456 / 6".', 16, 1); END
EXEC #s131t_Diff 'on', 'after', 'UE0', @Diffs = @n OUTPUT;
IF @n <> 0 BEGIN SET @fails += 1; RAISERROR('14 owner_unrostered: %d day(s) of UE0 differ from the design.', 16, 1, @n); END
IF @fails = 0 PRINT 'ok 14_punch_placement_owner_unrostered';
SET @n = 0;
EXEC #s131t_Diff 'on', 'after', 'UE2', @Diffs = @n OUTPUT;
IF @n <> 0
   OR (SELECT STRING_AGG(CONCAT(FORMAT(pp.PunchTimeUtc, 'dd HH:mm', 'en-US'), '>', DAY(pp.WorkDate), ':', LEFT(pp.Reason, 1)), ' ') WITHIN GROUP (ORDER BY pp.PunchTimeUtc)
       FROM attendance.PUNCH_PLACEMENT pp JOIN hr.EMPLOYEE e ON e.EmployeeId = pp.EmployeeId WHERE e.FullName = N'QA3 PP UE2')
      <> '10 00:10>9:A 11 00:30>10:B 12 00:20>11:A 13 00:15>12:A'
    BEGIN SET @fails += 1; RAISERROR('14 evening_outs_after_midnight: UE2 is not 520 / 70, out only, 528 / 78, 524 / 74 with rules A, B, A, A (%d day(s) differ).', 16, 1, @n); END
ELSE PRINT 'ok 14_punch_placement_evening_outs_after_midnight';
SET @n = 0;
EXEC #s131t_Diff 'on', 'after', 'EV1', @Diffs = @n OUTPUT;
IF @n <> 0
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a JOIN hr.EMPLOYEE e ON e.EmployeeId = a.EmployeeId
                  WHERE e.FullName = N'QA3 PP EV1' AND a.WorkDate = '2026-11-10' AND a.FirstInUtc = '2026-11-10 14:57' AND a.LastOutUtc = '2026-11-11 00:40'
                    AND a.WorkedMinutes = 450 AND a.OvertimeMinutes = 100)
   OR NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp JOIN hr.EMPLOYEE e ON e.EmployeeId = pp.EmployeeId
                  WHERE e.FullName = N'QA3 PP EV1' AND pp.PunchTimeUtc = '2026-11-11 00:40' AND pp.Reason LIKE N'A: 10 Nov ends on an IN at 14:57 with no out (583 min before).')
    BEGIN SET @fails += 1; RAISERROR('14 stayed_late: EV1 is not 10 Nov 14:57 -> 11 00:40 450 / 100 by rule A, 11 Nov 450 / 5 (%d day(s) differ).', 16, 1, @n); END
ELSE PRINT 'ok 14_punch_placement_stayed_late';
ROLLBACK;
GO

/* ======================================== evening_to_midnight (EB0), night_forgot_in (M0): a lone punch near the shift's end ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT, @an BIGINT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
DECLARE @r TABLE (c1 BIGINT, c2 BIGINT, c3 INT, c4 DATE, c5 VARCHAR(20), c6 INT, c7 VARCHAR(10), c8 INT, c9 DATETIME2, c10 NVARCHAR(300),
                  c11 DATETIME2, c12 DATETIME2, c13 INT, c14 INT, c15 INT, c16 DECIMAL(5,2), c17 BIT, c18 INT, c19 INT, c20 INT, c21 INT, c22 BIT, c23 BIT, c24 VARCHAR(20));
EXEC #s131t_Settings;
EXEC #s131t_Seed 'EB0,M0';
EXEC #s131t_On @Codes = 'EB0,M0';
EXEC #s131t_Capture 'on';
DECLARE @EB0 INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP EB0'), @M0 INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP M0');
/* the shift's own attribution already gives these punches to the 10th: nothing is placed; the lone punch is read as the OUT */
IF EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId IN (@EB0, @M0))
   OR NOT EXISTS (SELECT 1 FROM attendance.fn_DayPunchRoles(@EB0, '2026-11-10') WHERE PunchTimeUtc = '2026-11-11 00:20' AND EffType = 1 AND Forced = 'Lone')
   OR (SELECT COUNT(*) FROM attendance.fn_DayPunchRoles(@EB0, '2026-11-10')) <> 1
    BEGIN SET @fails += 1; RAISERROR('14 evening_to_midnight: 00:20 should be read as the 10th''s OUT (a lone punch near the shift''s end), with nothing placed.', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @EB0 AND WorkDate = '2026-11-10' AND [Status] = 'Present' AND FirstInUtc IS NULL
                 AND LastOutUtc = '2026-11-11 00:20' AND WorkedMinutes = 450 AND OvertimeMinutes = 0 AND LateMinutes = 0)
   OR (SELECT STRING_AGG([Type], ',') FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @EB0 AND WorkDate = '2026-11-10') <> 'MissingPunch'
    BEGIN SET @fails += 1; RAISERROR('14 evening_to_midnight: 10 Nov is not "out 00:20, 450 while waiting, no overtime, the missing punch only (no late 500)".', 16, 1); END
EXEC #s131t_Diff 'on', 'after', 'EB0', @Diffs = @n OUTPUT;
IF @n <> 0 BEGIN SET @fails += 1; RAISERROR('14 evening_to_midnight: %d day(s) of EB0 differ from the design.', 16, 1, @n); END
SET @an = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @EB0 AND WorkDate = '2026-11-10' AND [Type] = 'MissingPunch');
EXEC attendance.usp_Anomaly_Decide @AnomalyId = @an, @Decision = 'Correct', @CorrectedTimeUtc = '2026-11-10 16:00', @DecidedByUserId = @Hr;
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @EB0 AND WorkDate = '2026-11-10' AND FirstInUtc = '2026-11-10 16:00'
                 AND LastOutUtc = '2026-11-11 00:20' AND WorkedMinutes = 450 AND OvertimeMinutes = 20)
    BEGIN SET @fails += 1; RAISERROR('14 evening_to_midnight: entering the time in 16:00 does not make 10 Nov 450 / 20.', 16, 1); END
IF @fails = 0 PRINT 'ok 14_punch_placement_evening_to_midnight';
SET @fails = 0;
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @M0 AND WorkDate = '2026-11-10' AND [Status] = 'Present' AND FirstInUtc IS NULL
                 AND LastOutUtc = '2026-11-11 06:05' AND OvertimeMinutes = 0 AND LateMinutes = 0)
   OR (SELECT STRING_AGG([Type], ',') FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @M0 AND WorkDate = '2026-11-10') <> 'MissingPunch'
    BEGIN SET @fails += 1; RAISERROR('14 night_forgot_in: 10 Nov is not "out 06:05, the missing punch only (no late 485)".', 16, 1); END
EXEC #s131t_Diff 'on', 'after', 'M0', @Diffs = @n OUTPUT;
IF @n <> 0 BEGIN SET @fails += 1; RAISERROR('14 night_forgot_in: %d day(s) of M0 differ from the design.', 16, 1, @n); END
SET @an = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @M0 AND WorkDate = '2026-11-10' AND [Type] = 'MissingPunch');
DELETE FROM @r;
EXEC attendance.usp_Anomaly_Decide @AnomalyId = @an, @Decision = 'Correct', @CorrectedTimeUtc = '2026-11-10 22:00', @DecidedByUserId = @Hr;
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @M0 AND WorkDate = '2026-11-10' AND FirstInUtc = '2026-11-10 22:00'
                 AND LastOutUtc = '2026-11-11 06:05' AND WorkedMinutes = 450 AND OvertimeMinutes = 5)
    BEGIN SET @fails += 1; RAISERROR('14 night_forgot_in: entering the time in 22:00 does not make 10 Nov 450 / 5.', 16, 1); END
IF @fails = 0 PRINT 'ok 14_punch_placement_night_forgot_in';
ROLLBACK;
GO

/* ======================================== night_controls (CN), controls (CM, CB, UM0): nothing moves ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT, @n2 INT;
EXEC #s131t_Settings;
EXEC #s131t_Seed 'CN,CM,CB,UM0';
EXEC #s131t_Capture 'off';
EXEC #s131t_On @Codes = 'CN,CM,CB,UM0';
EXEC #s131t_Capture 'on';
EXEC #s131t_Diff 'on', 'off', @FromSnap = 1, @Wide = 1, @Diffs = @n OUTPUT;
EXEC #s131t_Diff 'on', 'classic', 'CN,CM,CB,UM0', @Diffs = @n2 OUTPUT;
IF @n <> 0 OR @n2 <> 0
   OR EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp JOIN hr.EMPLOYEE e ON e.EmployeeId = pp.EmployeeId WHERE e.FullName LIKE N'QA3 PP %')
   OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY an JOIN hr.EMPLOYEE e ON e.EmployeeId = an.EmployeeId WHERE e.FullName LIKE N'QA3 PP %' AND an.[Type] = 'PunchCheck')
    BEGIN SET @fails += 1; RAISERROR('14 controls: switched on, the controls moved (%d / %d day(s) differ, or a placement or check appeared).', 16, 1, @n, @n2); END
/* the early starter's 04:30 is not the small hours (cutoff 04:00); UM0's 07:58 is not either */
IF attendance.fn_PunchCutoff('2026-11-11') <> '04:00'
    BEGIN SET @fails += 1; RAISERROR('14 controls: the cutoff on 11 Nov is not 04:00.', 16, 1); END
IF @fails = 0 BEGIN PRINT 'ok 14_punch_placement_night_controls'; PRINT 'ok 14_punch_placement_controls'; END
ROLLBACK;
GO

/* ======================================== rest_day_worked (V7), unrostered_nights (V6, UNN) ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT;
EXEC #s131t_Settings;
EXEC #s131t_Seed 'V7,V6,UNN';
EXEC #s131t_On @Codes = 'V7,V6,UNN';
EXEC #s131t_Capture 'on';
DECLARE @V7 INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP V7');
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @V7 AND WorkDate = '2026-11-10' AND [Status] = 'RestDay' AND FirstInUtc IS NULL
                 AND LastOutUtc = '2026-11-11 06:05' AND HasAnomaly = 1)
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @V7 AND WorkDate = '2026-11-11' AND FirstInUtc = '2026-11-11 21:55'
                    AND LastOutUtc = '2026-11-12 06:02' AND WorkedMinutes = 450 AND OvertimeMinutes = 2)
   OR NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @V7 AND PunchTimeUtc = '2026-11-11 06:05' AND WorkDate = '2026-11-10' AND Reason LIKE N'B:%')
    BEGIN SET @fails += 1; RAISERROR('14 rest_day_worked: V7 is not "10 Nov rest day with out 06:05, missing IN; 11 Nov 21:55-06:02 450 / 2" (rule B).', 16, 1); END
EXEC #s131t_Diff 'on', 'after', 'V7', @Diffs = @n OUTPUT;
IF @n <> 0 BEGIN SET @fails += 1; RAISERROR('14 rest_day_worked: %d day(s) of V7 differ from the design.', 16, 1, @n); END
IF @fails = 0 PRINT 'ok 14_punch_placement_rest_day_worked';
SET @fails = 0;
EXEC #s131t_Diff 'on', 'after', 'V6,UNN', @Diffs = @n OUTPUT;
IF @n <> 0
   OR (SELECT STRING_AGG(CONCAT(REPLACE(e.FullName, N'QA3 PP ', N''), ' ', FORMAT(pp.PunchTimeUtc, 'dd', 'en-US'), '>', DAY(pp.WorkDate), ':', LEFT(pp.Reason, 1)), ' ')
              WITHIN GROUP (ORDER BY e.FullName, pp.PunchTimeUtc)
       FROM attendance.PUNCH_PLACEMENT pp JOIN hr.EMPLOYEE e ON e.EmployeeId = pp.EmployeeId WHERE e.FullName IN (N'QA3 PP V6', N'QA3 PP UNN'))
      <> 'UNN 10>9:A UNN 11>10:A UNN 12>11:A V6 10>9:A V6 11>10:B V6 12>11:A V6 13>12:A'
    BEGIN SET @fails += 1; RAISERROR('14 unrostered_nights: V6 / UNN are not the design''s nights (%d day(s) differ, or other rules placed them).', 16, 1, @n); END
IF @fails = 0 PRINT 'ok 14_punch_placement_unrostered_nights';
ROLLBACK;
GO

/* ======================================== wrong_roster (V3): the roster says Morning, the person works nights ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT, @raw BIGINT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
EXEC #s131t_Settings;
EXEC #s131t_Seed 'V3';
EXEC #s131t_On @Codes = 'V3';
EXEC #s131t_Capture 'on';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP V3');
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a JOIN attendance.ATTENDANCE_ANOMALY an ON an.AttendanceId = a.AttendanceId AND an.[Type] = 'PunchCheck'
               JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
               WHERE a.EmployeeId = @E AND a.WorkDate = '2026-11-11' AND a.OvertimeMinutes = 0 AND pc.Reasons = 'LongDay' AND pc.HeldMinutes = 355 AND an.Decision IS NULL)
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a JOIN attendance.ATTENDANCE_ANOMALY an ON an.AttendanceId = a.AttendanceId AND an.[Type] = 'PunchCheck'
                  JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
                  WHERE a.EmployeeId = @E AND a.WorkDate = '2026-11-12' AND a.OvertimeMinutes = 0 AND pc.Reasons = 'LongDay' AND pc.HeldMinutes = 357)
    BEGIN SET @fails += 1; RAISERROR('14 wrong_roster: 11 and 12 Nov are not long days with their overtime (355, 357) held.', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM #s131t_snap s JOIN #s131t_expect x ON x.Tag = 'classic' AND x.Who = s.Who AND x.D = s.D AND x.Line = s.Line
               WHERE s.Tag = 'on' AND s.Who = 'V3' AND s.D = 9)
    BEGIN SET @fails += 1; RAISERROR('14 wrong_roster: 9 Nov changed (it keeps late 836 and the missing punch).', 16, 1); END
EXEC #s131t_Diff 'on', 'after', 'V3', @Diffs = @n OUTPUT;
IF @n <> 0 BEGIN SET @fails += 1; RAISERROR('14 wrong_roster: %d day(s) of V3 differ from the design.', 16, 1, @n); END
/* HR makes 06:05 on 11 Nov the time out of 10 Nov: a held long day; the Morning roster of the 12th keeps 06:02 there (G2) */
SET @raw = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-11 06:05');
EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @E, @RawLogId = @raw, @WorkDate = '2026-11-10', @Role = 'OUT',
     @Note = N'QA3 06:05 is the time out of 10 Nov';
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a JOIN attendance.ATTENDANCE_ANOMALY an ON an.AttendanceId = a.AttendanceId AND an.[Type] = 'PunchCheck'
               JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
               WHERE a.EmployeeId = @E AND a.WorkDate = '2026-11-10' AND a.FirstInUtc = '2026-11-10 06:04' AND a.LastOutUtc = '2026-11-11 06:05'
                 AND a.OvertimeMinutes = 0 AND CHARINDEX('LongDay', pc.Reasons) > 0 AND pc.HeldMinutes = 845)
    BEGIN SET @fails += 1; RAISERROR('14 wrong_roster: after the placement 10 Nov is not 06:04 -> 06:05 the next day, a long day holding 845.', 16, 1); END
IF attendance.fn_AttributedWorkDate(@E, '2026-11-12 06:02') <> '2026-11-12'
   OR EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-12 06:02')
    BEGIN SET @fails += 1; RAISERROR('14 wrong_roster: 06:02 on 12 Nov left the 12th (its Morning roster keeps it).', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-11 06:05' AND WorkDate = '2026-11-10'
                 AND [Role] = 'OUT' AND [Source] = 'HR' AND CreatedByUserId = @Hr AND Reason = N'QA3 06:05 is the time out of 10 Nov')
   OR NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT_LOG WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-11 06:05' AND [Action] = 'Placed'
                    AND [Source] = 'HR' AND ByUserId = @Hr AND NewWorkDate = '2026-11-10' AND NewRole = 'OUT' AND RunId IS NOT NULL)
    BEGIN SET @fails += 1; RAISERROR('14 wrong_roster: HR''s placement is not stored and logged as HR''s, with the note and who.', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_wrong_roster';
GO

/* ======================================== double_shift (DBL): a real double 07:00-23:00, unrostered ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT, @an BIGINT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
DECLARE @r TABLE (c1 BIGINT, c2 BIGINT, c3 INT, c4 DATE, c5 VARCHAR(20), c6 INT, c7 VARCHAR(10), c8 INT, c9 DATETIME2, c10 NVARCHAR(300),
                  c11 DATETIME2, c12 DATETIME2, c13 INT, c14 INT, c15 INT, c16 DECIMAL(5,2), c17 BIT, c18 INT, c19 INT, c20 INT, c21 INT, c22 BIT, c23 BIT, c24 VARCHAR(20));
EXEC #s131t_Settings;
EXEC #s131t_Seed 'DBL';
EXEC #s131t_On @Codes = 'DBL';
EXEC #s131t_Capture 'on';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP DBL');
SET @an = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND [Type] = 'PunchCheck');
IF EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E)
    BEGIN SET @fails += 1; RAISERROR('14 double_shift: a placement was made (without night evidence the 07:00-23:00 day must stay one day).', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = @an
               WHERE a.EmployeeId = @E AND a.WorkDate = '2026-11-10' AND a.WorkedMinutes = 930 AND a.OvertimeMinutes = 0
                 AND pc.Reasons = 'LongDay' AND pc.HeldMinutes = 480)
    BEGIN SET @fails += 1; RAISERROR('14 double_shift: 10 Nov is not 930 worked with its 480 overtime held by a long-day check.', 16, 1); END
EXEC #s131t_Diff 'on', 'after', 'DBL', @Diffs = @n OUTPUT;
IF @n <> 0 BEGIN SET @fails += 1; RAISERROR('14 double_shift: %d day(s) of DBL differ from the design.', 16, 1, @n); END
SAVE TRAN s131t_dbl;
/* "It was worked: count the overtime" */
INSERT INTO @r EXEC attendance.usp_PunchCheck_Decide @CallerUserId = @Hr, @AnomalyId = @an, @Decision = 'Worked', @Note = N'QA3 worked';
IF NOT EXISTS (SELECT 1 FROM @r WHERE c1 = @an AND c5 = 'PunchCheck' AND c7 = 'Excused' AND c6 = 480)
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND OvertimeMinutes = 480)
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId = @an AND Decision = 'Excused' AND DecidedByUserId = @Hr AND Note = N'QA3 worked')
    BEGIN SET @fails += 1; RAISERROR('14 double_shift: "It was worked" does not count the 480 overtime (Excused, its row answered).', 16, 1); END
ROLLBACK TRAN s131t_dbl;
SAVE TRAN s131t_dbl;             -- (a savepoint is gone once rolled back to)
DELETE FROM @r;
/* "Count the shift only" */
INSERT INTO @r EXEC attendance.usp_PunchCheck_Decide @CallerUserId = @Hr, @AnomalyId = @an, @Decision = 'ShiftOnly';
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND OvertimeMinutes = 0 AND WorkedMinutes = 930)
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId = @an AND Decision = 'Deducted')
    BEGIN SET @fails += 1; RAISERROR('14 double_shift: "Count the shift only" does not keep the overtime at 0 (Deducted).', 16, 1); END
ROLLBACK TRAN s131t_dbl;
DELETE FROM @r;
/* the generic decide path: Excuse = It was worked */
INSERT INTO @r EXEC attendance.usp_Anomaly_Decide @AnomalyId = @an, @Decision = 'Excuse', @DecidedByUserId = @Hr;
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND OvertimeMinutes = 480)
    BEGIN SET @fails += 1; RAISERROR('14 double_shift: the generic Excuse does not release the held overtime.', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_double_shift';
GO

/* ======================================== repeat_press (RP): 08:00, 08:03, 16:00 ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT;
EXEC #s131t_Settings;
EXEC #s131t_Seed 'RP';
EXEC #s131t_On @Codes = 'RP';
EXEC #s131t_Capture 'on';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP RP');
IF NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-10 08:03' AND WorkDate = '2026-11-10'
                 AND [Role] = 'SKIP' AND [Source] = 'Auto' AND Reason = N'R: Pressed again 3 min after 08:00; not counted.')
   OR (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E) <> 1
   OR (SELECT COUNT(*) FROM attendance.fn_DayPunchRoles(@E, '2026-11-10')) <> 2
    BEGIN SET @fails += 1; RAISERROR('14 repeat_press: 08:03 is not set aside alone (rule R).', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND FirstInUtc = '2026-11-10 08:00'
                 AND LastOutUtc = '2026-11-10 16:00' AND WorkedMinutes = 450 AND OvertimeMinutes = 0 AND HasAnomaly = 0)
   OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = '2026-11-10')
    BEGIN SET @fails += 1; RAISERROR('14 repeat_press: 10 Nov is not 08:00-16:00 450 / 0 with no anomaly.', 16, 1); END
EXEC #s131t_Diff 'on', 'after', 'RP', @Diffs = @n OUTPUT;
IF @n <> 0 BEGIN SET @fails += 1; RAISERROR('14 repeat_press: %d day(s) of RP differ from the design.', 16, 1, @n); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_repeat_press';
GO

/* ======================================== ali_trusted (ALI): an evening employee's November, his terminal's keys trusted ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT;
EXEC #s131t_Settings;
EXEC #s131t_Seed 'ALI';
EXEC #s131t_On @Codes = 'ALI';
EXEC #s131t_Capture 'on';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP ALI');
EXEC #s131t_Diff 'on', 'after', 'ALI', @Diffs = @n OUTPUT;
IF @n <> 0 BEGIN SET @fails += 1; RAISERROR('14 ali_trusted: %d day(s) differ from the design''s table (section 4).', 16, 1, @n); END
IF (SELECT STRING_AGG(CONCAT(FORMAT(PunchTimeUtc, 'dd HH:mm', 'en-US'), '>', DAY(WorkDate), ':', LEFT(Reason, CHARINDEX(':', Reason) - 1)), ' ')
           WITHIN GROUP (ORDER BY PunchTimeUtc) FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E)
   <> '24 00:16>23:T1 25 00:49>24:T1 26 00:40>25:T1 27 00:13>26:T1 28 00:29>27:T1 29 00:19>28:T1 30 00:28>29:T1'
    BEGIN SET @fails += 1; RAISERROR('14 ali_trusted: the placements are not the seven check-out keys (rule T1).', 16, 1); END
/* the held overtime of the six long days: worked 859 / 1050 / 1032 / 1001 / 823 / 1001, held 409 / 600 / 582 / 551 / 373 / 551 */
SET @n = (SELECT COUNT(*) FROM attendance.ATTENDANCE_RECORD a
          JOIN attendance.ATTENDANCE_ANOMALY an ON an.AttendanceId = a.AttendanceId AND an.[Type] = 'PunchCheck' AND an.Decision IS NULL
          JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId AND pc.Reasons = 'LongDay'
          JOIN (VALUES (19, 859, 409), (24, 1050, 600), (25, 1032, 582), (26, 1001, 551), (27, 823, 373), (28, 1001, 551)) v (D, W, H)
            ON DAY(a.WorkDate) = v.D AND a.WorkedMinutes = v.W AND pc.HeldMinutes = v.H AND an.[Minutes] = v.H AND a.OvertimeMinutes = 0
          WHERE a.EmployeeId = @E);
IF @n <> 6 OR (SELECT COUNT(*) FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND [Type] = 'PunchCheck') <> 6
    BEGIN SET @fails += 1; RAISERROR('14 ali_trusted: the six long days (19th, 24th-28th) do not hold their overtime as designed (%d of 6).', 16, 1, @n); END
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-23' AND FirstInUtc = '2026-11-23 15:45'
                 AND LastOutUtc = '2026-11-24 00:16' AND WorkedMinutes = 481 AND OvertimeMinutes = 31 AND HasAnomaly = 0)
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-29' AND FirstInUtc = '2026-11-29 15:50'
                    AND LastOutUtc = '2026-11-30 00:28' AND WorkedMinutes = 488 AND OvertimeMinutes = 38 AND HasAnomaly = 0)
   OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-30')
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-20' AND FirstInUtc = '2026-11-20 10:19'
                    AND LastOutUtc = '2026-11-20 14:41' AND WorkedMinutes = 232 AND HasAnomaly = 1)
    BEGIN SET @fails += 1; RAISERROR('14 ali_trusted: the 23rd (481 / 31), the 29th (488 / 38), the 30th (no record) or the 20th (232 + missing) is wrong.', 16, 1); END
/* the 20th: 18:34 is a time out with no time in before it (a check-out key) */
IF NOT EXISTS (SELECT 1 FROM attendance.fn_DayPunchRoles(@E, '2026-11-20') WHERE PunchTimeUtc = '2026-11-20 18:34' AND EffType = 1 AND Forced = 'Key')
    BEGIN SET @fails += 1; RAISERROR('14 ali_trusted: 18:34 on the 20th is not read as an OUT by its check-out key.', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_ali_trusted';
GO

/* ======================================== ali_untrusted (ALK keys ignored, AL0 always 0) ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT, @raw BIGINT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
EXEC #s131t_Settings;
EXEC #s131t_Seed 'ALK,AL0';
EXEC #s131t_On @Codes = 'ALK,AL0';
EXEC #s131t_Capture 'on';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP ALK');
EXEC #s131t_Diff 'on', 'after', 'ALK,AL0', @Diffs = @n OUTPUT;
IF @n <> 0 BEGIN SET @fails += 1; RAISERROR('14 ali_untrusted: %d day(s) differ from the design.', 16, 1, @n); END
IF (SELECT STRING_AGG(CONCAT(REPLACE(e.FullName, N'QA3 PP ', N''), ' ', FORMAT(pp.PunchTimeUtc, 'dd HH:mm', 'en-US'), '>', DAY(pp.WorkDate), ':', LEFT(pp.Reason, 1)), ' ')
           WITHIN GROUP (ORDER BY e.FullName)
    FROM attendance.PUNCH_PLACEMENT pp JOIN hr.EMPLOYEE e ON e.EmployeeId = pp.EmployeeId WHERE e.FullName IN (N'QA3 PP ALK', N'QA3 PP AL0'))
   <> 'AL0 24 00:16>23:A ALK 24 00:16>23:A'
    BEGIN SET @fails += 1; RAISERROR('14 ali_untrusted: without trusted keys only the 23rd''s out should be placed (rule A).', 16, 1); END
/* the 25th-30th each ask whether their small-hours punch is the day before's out: the 27th holds 123, the 29th 451 (long day too) */
SET @n = (SELECT COUNT(*) FROM attendance.ATTENDANCE_ANOMALY an JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
          JOIN (VALUES (25, 'DayBefore', 0), (26, 'DayBefore', 0), (27, 'DayBefore', 123), (28, 'DayBefore', 0), (29, 'LongDay,DayBefore', 451), (30, 'DayBefore', 0)) v (D, R, H)
            ON DAY(an.WorkDate) = v.D AND pc.Reasons = v.R AND pc.HeldMinutes = v.H
          WHERE an.EmployeeId = @E AND pc.SuggestWorkDate = DATEADD(DAY, -1, an.WorkDate) AND CAST(pc.SuggestPunchUtc AS DATE) = an.WorkDate);
IF @n <> 6 BEGIN SET @fails += 1; RAISERROR('14 ali_untrusted: the 25th-30th do not each carry the "day before" check as designed (%d of 6).', 16, 1, @n); END
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-24' AND FirstInUtc = '2026-11-24 06:49' AND LastOutUtc IS NULL)
    BEGIN SET @fails += 1; RAISERROR('14 ali_untrusted: the 24th is not a lone IN.', 16, 1); END
/* one HR placement on the 25th with "the same for the following days": six punches, HR's, and the month as with trusted keys */
SET @raw = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-25 00:49');
EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @E, @RawLogId = @raw, @WorkDate = '2026-11-24', @Role = 'OUT',
     @Note = N'QA3 the time out of the day before', @ApplyToFollowing = 1;
IF (SELECT STRING_AGG(FORMAT(PunchTimeUtc, 'dd HH:mm', 'en-US'), ' ') WITHIN GROUP (ORDER BY PunchTimeUtc) FROM attendance.PUNCH_PLACEMENT
    WHERE EmployeeId = @E AND [Source] = 'HR' AND [Role] = 'OUT' AND WorkDate = DATEADD(DAY, -1, CAST(PunchTimeUtc AS DATE)) AND Reason = N'QA3 the time out of the day before')
   <> '25 00:49 26 00:40 27 00:13 28 00:29 29 00:19 30 00:28'
    BEGIN SET @fails += 1; RAISERROR('14 ali_untrusted: "the same for the following days" did not place the six punches (25th-30th) as HR''s.', 16, 1); END
EXEC #s131t_Capture 'placed';
SET @n = (SELECT COUNT(*) FROM (SELECT D, Line FROM #s131t_snap WHERE Tag = 'placed' AND Who = 'ALK' AND D BETWEEN 23 AND 30
                                EXCEPT SELECT D, Line FROM #s131t_expect WHERE Tag = 'after' AND Who = 'ALI' AND D BETWEEN 23 AND 30) a)
       + (SELECT COUNT(*) FROM (SELECT D, Line FROM #s131t_expect WHERE Tag = 'after' AND Who = 'ALI' AND D BETWEEN 23 AND 30
                                EXCEPT SELECT D, Line FROM #s131t_snap WHERE Tag = 'placed' AND Who = 'ALK' AND D BETWEEN 23 AND 30) b);
IF @n <> 0 BEGIN SET @fails += 1; RAISERROR('14 ali_untrusted: after the placement the 23rd-30th differ from the trusted result (%d line(s)).', 16, 1, @n); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_ali_untrusted';
GO

/* ======================================== ali_manual_23rd: the 23rd closed by hand at 23:59 (as live), then given back ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @n INT, @att BIGINT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
EXEC #s131t_Settings;
EXEC #s131t_Seed 'ALI';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP ALI');
EXEC attendance.usp_Attendance_ManualUpsert @EmployeeId = @E, @WorkDate = '2026-11-23', @FirstInUtc = '2026-11-23 15:45', @LastOutUtc = '2026-11-23 23:59',
     @HrNote = N'QA3 closed at 23:59', @Quiet = 1;
EXEC #s131t_On @Codes = 'ALI';
SET @att = (SELECT AttendanceId FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-23');
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE AttendanceId = @att AND IsManual = 1 AND WorkedMinutes = 464 AND OvertimeMinutes = 14)
    BEGIN SET @fails += 1; RAISERROR('14 ali_manual_23rd: the manual 23rd is not 464 / 14 (the rule must leave it alone).', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-24' AND FirstInUtc = '2026-11-24 06:49'
                 AND LastOutUtc = '2026-11-25 00:49' AND OvertimeMinutes = 0 AND HasAnomaly = 1)
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY an JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
                  WHERE an.EmployeeId = @E AND an.WorkDate = '2026-11-24' AND pc.Reasons = 'LongDay,DayBefore' AND an.Decision IS NULL)
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = '2026-11-24' AND [Type] = 'MissingPunch')
   OR attendance.fn_AttributedWorkDate(@E, '2026-11-24 00:16') <> '2026-11-24'
    BEGIN SET @fails += 1; RAISERROR('14 ali_manual_23rd: the 24th is not "lone out 00:16, 06:49 -> 00:49, missing punch, check long day + day before".', 16, 1); END
/* give it back to the machine (five result sets printed) */
EXEC attendance.usp_Attendance_GiveBackDay @CallerUserId = @Hr, @AttendanceId = @att, @Note = N'QA3 give back';
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE AttendanceId = @att AND IsManual = 0 AND FirstInUtc = '2026-11-23 15:45'
                 AND LastOutUtc = '2026-11-24 00:16' AND WorkedMinutes = 481 AND OvertimeMinutes = 31)
    BEGIN SET @fails += 1; RAISERROR('14 ali_manual_23rd: given back, the 23rd is not 15:45 -> 00:16 the next day (481 / 31).', 16, 1); END
IF (SELECT COUNT(*) FROM attendance.MANUAL_DAY_RELEASE WHERE AttendanceId = @att AND EmployeeId = @E AND WorkDate = '2026-11-23' AND WorkedMinutes = 464
      AND OvertimeMinutes = 14 AND LastOutUtc = '2026-11-23 23:59' AND HrNote = N'QA3 closed at 23:59' AND ByUserId = @Hr AND Note = N'QA3 give back') <> 1
    BEGIN SET @fails += 1; RAISERROR('14 ali_manual_23rd: the manual figures were not kept in one MANUAL_DAY_RELEASE row.', 16, 1); END
EXEC #s131t_Capture 'given';
EXEC #s131t_Diff 'given', 'after', 'ALI', @Diffs = @n OUTPUT;
IF @n <> 0 BEGIN SET @fails += 1; RAISERROR('14 ali_manual_23rd: given back, %d day(s) differ from the trusted month.', 16, 1, @n); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_ali_manual_23rd';
GO

/* ======================================== punch_check_decisions: the check's own words, and who answers it ======================================== */
/* DBL holds a long day; OFS (rostered Morning 08-16) worked 16:30-23:30 on the 10th: "worked another shift" */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @msg NVARCHAR(2048), @an BIGINT, @anO BIGINT, @att BIGINT, @cid INT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
DECLARE @r TABLE (c1 BIGINT, c2 BIGINT, c3 INT, c4 DATE, c5 VARCHAR(20), c6 INT, c7 VARCHAR(10), c8 INT, c9 DATETIME2, c10 NVARCHAR(300),
                  c11 DATETIME2, c12 DATETIME2, c13 INT, c14 INT, c15 INT, c16 DECIMAL(5,2), c17 BIT, c18 INT, c19 INT, c20 INT, c21 INT, c22 BIT, c23 BIT, c24 VARCHAR(20));
DECLARE @all TABLE (Decided INT, Skipped INT, DaysRecomputed INT);
DECLARE @c TABLE (CorrectionId INT);
DECLARE @adj TABLE (AttendanceId BIGINT, WorkedMinutes INT, StandardMinutes INT, DayFraction DECIMAL(5,2), IsFullDay BIT, ShortfallMinutes INT,
                    OvertimeMinutes INT, [Status] VARCHAR(20), HrNote NVARCHAR(300));
EXEC #s131t_Settings;
EXEC #s131t_Seed 'DBL,OFS';
EXEC #s131t_On @Codes = 'DBL,OFS';
DECLARE @DBL INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP DBL'), @OFS INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP OFS'),
        @BU INT = (SELECT v FROM #s131t_ctx WHERE k = 'brU');
SET @an = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @DBL AND WorkDate = '2026-11-10' AND [Type] = 'PunchCheck');
SET @anO = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @OFS AND WorkDate = '2026-11-10' AND [Type] = 'PunchCheck');
SET @att = (SELECT AttendanceId FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @DBL AND WorkDate = '2026-11-10');
IF @anO IS NULL OR NOT EXISTS (SELECT 1 FROM attendance.PUNCH_CHECK WHERE AnomalyId = @anO AND Reasons = 'OffShift')
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @OFS AND WorkDate = '2026-11-10' AND OvertimeMinutes = 0)
    BEGIN SET @fails += 1; RAISERROR('14 punch_check_decisions: 16:30-23:30 on a Morning roster day is not an "off shift" check with its overtime held.', 16, 1); END
/* "Keep the roster" (ShiftOnly) is the only decision of an off-shift check */
SAVE TRAN s131t_pcd;
INSERT INTO @r EXEC attendance.usp_PunchCheck_Decide @CallerUserId = @Hr, @AnomalyId = @anO, @Decision = 'ShiftOnly';
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId = @anO AND Decision = 'Deducted')
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @OFS AND WorkDate = '2026-11-10' AND OvertimeMinutes = 0)
    BEGIN SET @fails += 1; RAISERROR('14 punch_check_decisions: "Keep the roster" did not decide the off-shift check (Deducted, overtime 0).', 16, 1); END
ROLLBACK TRAN s131t_pcd; SAVE TRAN s131t_pcd;
/* Excuse all leaves punch checks to be decided one by one */
INSERT INTO @all EXEC attendance.usp_Anomaly_DecideAll @PeriodYearMonth = '2026-11', @Decision = 'Excuse', @BranchId = @BU, @Note = N'QA3 all', @DecidedByUserId = @Hr;
IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId = @an AND Decision IS NOT NULL)
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE AttendanceId = @att AND OvertimeMinutes = 0)
    BEGIN SET @fails += 1; RAISERROR('14 punch_check_decisions: decide-all decided a punch check.', 16, 1); END
ROLLBACK TRAN s131t_pcd; SAVE TRAN s131t_pcd;
/* the day entered by hand answers the check */
EXEC attendance.usp_Attendance_ManualUpsert @EmployeeId = @DBL, @WorkDate = '2026-11-10', @FirstInUtc = '2026-11-10 07:00', @LastOutUtc = '2026-11-10 23:00', @Quiet = 1;
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId = @an AND Decision = 'Corrected' AND Note = N'The day was entered by hand.')
    BEGIN SET @fails += 1; RAISERROR('14 punch_check_decisions: a manual entry did not answer the check ("The day was entered by hand.").', 16, 1); END
ROLLBACK TRAN s131t_pcd; SAVE TRAN s131t_pcd;
/* ... so does an approved correction */
INSERT INTO @c EXEC attendance.usp_Correction_Create @AttendanceId = @att, @RequestedBy = @Hr, @NewLastOutUtc = '2026-11-10 22:00', @Reason = N'QA3 left at 22:00';
SET @cid = (SELECT CorrectionId FROM @c);
EXEC attendance.usp_Correction_Approve @CorrectionId = @cid, @ApprovedBy = @Hr;      -- itself captures the manual writer
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId = @an AND Decision = 'Corrected' AND Note = N'The day was entered by hand.')
    BEGIN SET @fails += 1; RAISERROR('14 punch_check_decisions: an approved correction did not answer the check.', 16, 1); END
ROLLBACK TRAN s131t_pcd; SAVE TRAN s131t_pcd;
/* ... and Adjust day (its own note) */
INSERT INTO @adj EXEC attendance.usp_Attendance_HrAdjustDay @AttendanceId = @att, @WorkedMinutes = 900, @HrNote = N'QA3 adjusted', @ModifiedBy = @Hr;
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId = @an AND Decision = 'Corrected')
    BEGIN SET @fails += 1; RAISERROR('14 punch_check_decisions: Adjust day did not answer the check.', 16, 1); END
/* a check answered by the manual day is not decided again */
SET @msg = NULL;
BEGIN TRY INSERT INTO @r EXEC attendance.usp_PunchCheck_Decide @CallerUserId = @Hr, @AnomalyId = @an, @Decision = 'Worked'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> N'This check was answered when the day was entered by hand.'
    BEGIN SET @fails += 1; RAISERROR('14 punch_check_decisions: a check answered by the manual day was decided again (%s).', 16, 1, @msg); END
ROLLBACK TRAN s131t_pcd;
/* the refusals: Correct on a check, Excuse / Worked on an off-shift check */
SET @msg = NULL;
BEGIN TRY INSERT INTO @r EXEC attendance.usp_Anomaly_Decide @AnomalyId = @an, @Decision = 'Correct', @CorrectedTimeUtc = '2026-11-10 22:00', @DecidedByUserId = @Hr;
END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> N'A punch check is decided with its own buttons: count the overtime, count the shift only, or change how a punch is read.'
    BEGIN SET @fails += 1; RAISERROR('14 punch_check_decisions: Correct on a punch check was not refused with its sentence (%s).', 16, 1, @msg); END
SET @msg = NULL;
BEGIN TRY INSERT INTO @r EXEC attendance.usp_Anomaly_Decide @AnomalyId = @anO, @Decision = 'Excuse', @DecidedByUserId = @Hr; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> N'A day worked outside its rostered shift cannot be excused: keep the roster, enter the day by hand or change the roster.'
    BEGIN SET @fails += 1; RAISERROR('14 punch_check_decisions: Excuse on an off-shift check was not refused (%s).', 16, 1, @msg); END
SET @msg = NULL;
BEGIN TRY INSERT INTO @r EXEC attendance.usp_PunchCheck_Decide @CallerUserId = @Hr, @AnomalyId = @anO, @Decision = 'Worked'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> N'A day worked outside its rostered shift cannot be excused: keep the roster, enter the day by hand or change the roster.'
    BEGIN SET @fails += 1; RAISERROR('14 punch_check_decisions: "It was worked" on an off-shift check was not refused (%s).', 16, 1, @msg); END
IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId IN (@an, @anO) AND Decision IS NOT NULL)
    BEGIN SET @fails += 1; RAISERROR('14 punch_check_decisions: a refused decision left a decision behind.', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_punch_check_decisions';
GO

/* ======================================== decision_withdrawn: the punches change after "It was worked" ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @an BIGINT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
DECLARE @r TABLE (c1 BIGINT, c2 BIGINT, c3 INT, c4 DATE, c5 VARCHAR(20), c6 INT, c7 VARCHAR(10), c8 INT, c9 DATETIME2, c10 NVARCHAR(300),
                  c11 DATETIME2, c12 DATETIME2, c13 INT, c14 INT, c15 INT, c16 DECIMAL(5,2), c17 BIT, c18 INT, c19 INT, c20 INT, c21 INT, c22 BIT, c23 BIT, c24 VARCHAR(20));
EXEC #s131t_Settings;
EXEC #s131t_Seed 'DBL';
EXEC #s131t_On @Codes = 'DBL';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP DBL'), @Dev INT = (SELECT v FROM #s131t_ctx WHERE k = 'devK');
SET @an = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND [Type] = 'PunchCheck');
INSERT INTO @r EXEC attendance.usp_PunchCheck_Decide @CallerUserId = @Hr, @AnomalyId = @an, @Decision = 'Worked', @Note = N'QA3 worked';
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND OvertimeMinutes = 480)
    BEGIN SET @fails += 1; RAISERROR('14 decision_withdrawn: "It was worked" did not count the 480 overtime.', 16, 1); END
/* back for ten minutes after the double (23:20 in, 23:30 out): the last out moved, so the decision is withdrawn with the
   note and the overtime held again (a decision answers the day's first in and last out) */
INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed, CreatedUtc)
VALUES (@Dev, '914', @E, '2026-11-10 23:20', 0, 'Push', CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', 'QA3 PP DBL|2026-11-10 23:20'), 2), 0, SYSUTCDATETIME()),
       (@Dev, '914', @E, '2026-11-10 23:30', 1, 'Push', CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', 'QA3 PP DBL|2026-11-10 23:30'), 2), 0, SYSUTCDATETIME());
EXEC attendance.usp_Attendance_ProcessPunches @Quiet = 1;
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId = @an AND Decision IS NULL AND DecidedByUserId IS NULL
                 AND Note = N'The punches changed after this was decided (was Excused) ' + NCHAR(8212) + N' decide again. Earlier note: QA3 worked')
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND FirstInUtc = '2026-11-10 07:00'
                    AND LastOutUtc = '2026-11-10 23:30' AND OvertimeMinutes = 0)
   OR NOT EXISTS (SELECT 1 FROM attendance.PUNCH_CHECK WHERE AnomalyId = @an AND Reasons = 'LongDay')
    BEGIN SET @fails += 1; RAISERROR('14 decision_withdrawn: a new last out did not withdraw the decision with its note and hold the overtime again.', 16, 1); END
/* decided again: the overtime counts again */
DELETE FROM @r;
INSERT INTO @r EXEC attendance.usp_PunchCheck_Decide @CallerUserId = @Hr, @AnomalyId = @an, @Decision = 'Worked';
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND OvertimeMinutes > 0)
    BEGIN SET @fails += 1; RAISERROR('14 decision_withdrawn: deciding the check again did not release the overtime.', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_decision_withdrawn';
GO

/* ======================================== holiday_cap: a held long day on a public holiday ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @an BIGINT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
DECLARE @r TABLE (c1 BIGINT, c2 BIGINT, c3 INT, c4 DATE, c5 VARCHAR(20), c6 INT, c7 VARCHAR(10), c8 INT, c9 DATETIME2, c10 NVARCHAR(300),
                  c11 DATETIME2, c12 DATETIME2, c13 INT, c14 INT, c15 INT, c16 DECIMAL(5,2), c17 BIT, c18 INT, c19 INT, c20 INT, c21 INT, c22 BIT, c23 BIT, c24 VARCHAR(20));
EXEC #s131t_Settings;
EXEC #s131t_Seed 'DBL', @Process = 0;
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP DBL'), @BU INT = (SELECT v FROM #s131t_ctx WHERE k = 'brU');
INSERT INTO core.HOLIDAY (HolidayDate, [Name], IsPaid, BranchId) VALUES ('2026-11-10', N'QA3 PP holiday', 1, @BU);
EXEC attendance.usp_Attendance_ProcessRawLogs @Quiet = 1;
EXEC #s131t_On @Codes = 'DBL';
SET @an = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND [Type] = 'PunchCheck');
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = @an
               WHERE a.EmployeeId = @E AND a.WorkDate = '2026-11-10' AND a.[Status] = 'Holiday' AND a.WorkedMinutes = 450 AND a.OvertimeMinutes = 0
                 AND pc.HeldMinutes = 480 AND pc.Reasons = 'LongDay')
    BEGIN SET @fails += 1; RAISERROR('14 holiday_cap: while the check waits, the holiday''s worked minutes are not capped at the standard (450, 480 held).', 16, 1); END
SAVE TRAN s131t_hol;
INSERT INTO @r EXEC attendance.usp_PunchCheck_Decide @CallerUserId = @Hr, @AnomalyId = @an, @Decision = 'ShiftOnly';
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND WorkedMinutes = 450)
    BEGIN SET @fails += 1; RAISERROR('14 holiday_cap: "Count the shift only" on a holiday does not keep the worked minutes at the standard.', 16, 1); END
ROLLBACK TRAN s131t_hol;
DELETE FROM @r;
INSERT INTO @r EXEC attendance.usp_PunchCheck_Decide @CallerUserId = @Hr, @AnomalyId = @an, @Decision = 'Worked';
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND WorkedMinutes = 930 AND [Status] = 'Holiday')
    BEGIN SET @fails += 1; RAISERROR('14 holiday_cap: "It was worked" on a holiday does not count the 930 worked minutes.', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_holiday_cap';
GO

/* ======================================== readiness: an undecided check holds payroll back through the three copies ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @an BIGINT, @run INT, @a0 INT, @b0 INT, @c0 INT, @a1 INT, @b1 INT, @c1 INT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
DECLARE @r TABLE (c1 BIGINT, c2 BIGINT, c3 INT, c4 DATE, c5 VARCHAR(20), c6 INT, c7 VARCHAR(10), c8 INT, c9 DATETIME2, c10 NVARCHAR(300),
                  c11 DATETIME2, c12 DATETIME2, c13 INT, c14 INT, c15 INT, c16 DECIMAL(5,2), c17 BIT, c18 INT, c19 INT, c20 INT, c21 INT, c22 BIT, c23 BIT, c24 VARCHAR(20));
EXEC #s131t_Settings;
EXEC #s131t_Seed 'DBL';
EXEC #s131t_On @Codes = 'DBL';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP DBL');
INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom)
VALUES (@E, (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC'), 1000, 'USD', '2025-01-01');
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, PrimaryCurrency, CreatedByUserId, RunType, [Status])
VALUES ('2026-11', '2026-11-01', '2026-11-30', 'USD', @Hr, 'Primary', 'Draft');
SET @run = SCOPE_IDENTITY();
SET @an = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND [Type] = 'PunchCheck');
SELECT @a0 = UndecidedAnomalies FROM attendance.fn_PayrollReadiness('2026-11', '2026-12-01');
SELECT @b0 = UndecidedAnomalies FROM attendance.fn_PayrollReadinessForRun(@run, '2026-12-01');
SELECT @c0 = UndecidedAnomalies FROM attendance.fn_PayrollReadinessByPerson(@run, '2026-12-01') WHERE EmployeeId = @E;
INSERT INTO @r EXEC attendance.usp_PunchCheck_Decide @CallerUserId = @Hr, @AnomalyId = @an, @Decision = 'Worked';
SELECT @a1 = UndecidedAnomalies FROM attendance.fn_PayrollReadiness('2026-11', '2026-12-01');
SELECT @b1 = UndecidedAnomalies FROM attendance.fn_PayrollReadinessForRun(@run, '2026-12-01');
SELECT @c1 = UndecidedAnomalies FROM attendance.fn_PayrollReadinessByPerson(@run, '2026-12-01') WHERE EmployeeId = @E;
IF @c0 IS NULL OR @c0 <> 1 OR @c1 <> 0 OR @a0 - @a1 <> 1 OR @b0 - @b1 <> 1
    BEGIN SET @fails += 1;
          RAISERROR('14 readiness: an undecided punch check is not counted once by the three readiness copies (person %d -> %d, period %d -> %d, run %d -> %d).',
                    16, 1, @c0, @c1, @a0, @a1, @b0, @b1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_readiness';
GO

/* ======================================== neighbours: the day a punch leaves is re-derived; a day left with nothing is removed ======================================== */
/* NB1 (unrostered, switched off): 15:00 on the 10th, 00:20 on the 11th; HR makes 00:20 the 10th's time out */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @raw BIGINT, @att11 BIGINT, @k INT = 1, @kept BIT, @what NVARCHAR(100),
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
EXEC #s131t_Settings;
EXEC #s131t_Seed 'NB1';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP NB1');
SET @raw = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-11 00:20');
SET @att11 = (SELECT AttendanceId FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-11');
IF @att11 IS NULL OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND LastOutUtc IS NULL)
    BEGIN SET @fails += 1; RAISERROR('14 neighbours: before the placement the 10th should be a lone IN and the 11th a lone 00:20.', 16, 1); END
/* the variants first, on the internal re-derive of one day: a record left with no punch stays when it is manual, has a
   correction request, a decided anomaly, or is paid */
WHILE @k <= 5
BEGIN
    SAVE TRAN s131t_nb;
    SET @what = CASE @k WHEN 1 THEN N'with nothing to keep it' WHEN 2 THEN N'manual' WHEN 3 THEN N'with a correction request'
                        WHEN 4 THEN N'with a decided anomaly' ELSE N'paid' END;
    IF @k = 2 UPDATE attendance.ATTENDANCE_RECORD SET IsManual = 1 WHERE AttendanceId = @att11;
    IF @k = 3 INSERT INTO attendance.ATTENDANCE_CORRECTION (AttendanceId, RequestedBy, NewLastOutUtc, Reason, ApprovalStatus)
              VALUES (@att11, @Hr, '2026-11-11 08:00', N'QA3 PP pending', 'Pending');
    IF @k = 4 UPDATE attendance.ATTENDANCE_ANOMALY SET Decision = 'Deducted', DecidedAt = SYSUTCDATETIME() WHERE AttendanceId = @att11;
    IF @k = 5
    BEGIN
        INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, PrimaryCurrency, CreatedByUserId, RunType, [Status])
        VALUES ('2026-11', '2026-11-01', '2026-11-30', 'USD', @Hr, 'Primary', 'Approved');
        INSERT INTO payroll.PAYSLIP (PayrollRunId, EmployeeId, EmployeeName) VALUES (SCOPE_IDENTITY(), @E, N'QA3 PP NB1');
    END
    INSERT INTO attendance.PUNCH_PLACEMENT (EmployeeId, PunchTimeUtc, RawLogId, WorkDate, [Role], Reason, CreatedByUserId)
    VALUES (@E, '2026-11-11 00:20', @raw, '2026-11-10', 'OUT', N'QA3 PP', @Hr);
    EXEC attendance.usp_PunchPlacement_RederiveDay @EmployeeId = @E, @WorkDate = '2026-11-11';
    SET @kept = CASE WHEN EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE AttendanceId = @att11) THEN 1 ELSE 0 END;
    IF (@k = 1 AND @kept = 1) OR (@k > 1 AND @kept = 0)
    BEGIN SET @fails += 1; SET @what = CONCAT(@what, CASE WHEN @kept = 1 THEN N', was kept' ELSE N', was removed' END);
          RAISERROR('14 neighbours: a day left with no punch, %s.', 16, 1, @what); END
    ROLLBACK TRAN s131t_nb;
    SET @k += 1;
END
/* the placement itself re-derives the 11th in the same call: its record goes (five result sets printed) */
EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @E, @RawLogId = @raw, @WorkDate = '2026-11-10', @Role = 'OUT';
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND FirstInUtc = '2026-11-10 15:00'
                 AND LastOutUtc = '2026-11-11 00:20' AND HasAnomaly = 0)
   OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-11')
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-12' AND FirstInUtc = '2026-11-12 09:00'
                    AND LastOutUtc = '2026-11-12 17:00')
    BEGIN SET @fails += 1; RAISERROR('14 neighbours: one placement did not make the 10th 15:00-00:20, remove the emptied 11th and leave the 12th.', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_neighbours';
GO

/* ======================================== paid_boundary (trap 43): October is paid ======================================== */
/* PB: 15:00 on Sat 31 Oct, then 00:40, 15:00 and 23:00 on 1 Nov; the rule is on from 1 Oct */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @msg NVARCHAR(2048), @raw BIGINT, @raw31 BIGINT, @line31 NVARCHAR(400),
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
EXEC #s131t_Settings;
EXEC #s131t_Seed 'PB';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP PB');
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, PrimaryCurrency, CreatedByUserId, RunType, [Status])
VALUES ('2026-10', '2026-10-01', '2026-10-31', 'USD', @Hr, 'Primary', 'Approved');
INSERT INTO payroll.PAYSLIP (PayrollRunId, EmployeeId, EmployeeName) VALUES (SCOPE_IDENTITY(), @E, N'QA3 PP PB');
EXEC #s131t_Capture 'paid';
SET @line31 = (SELECT Line FROM #s131t_snap WHERE Tag = 'paid' AND Who = 'PB' AND D = 31);
EXEC #s131t_On @From = '2026-10-01', @To = '2026-11-30', @Codes = 'PB';
/* rule A would place 00:40 on the 31st (an open IN at 15:00): the paid day is never touched */
IF EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E)
    BEGIN SET @fails += 1; RAISERROR('14 paid_boundary: the rule moved a punch onto the paid 31 Oct.', 16, 1); END
/* HR may place it there: the 31st keeps its paid figures, 1 Nov stops counting it (five result sets printed) */
SET @raw = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-01 00:40');
EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @E, @RawLogId = @raw, @WorkDate = '2026-10-31', @Role = 'OUT';
EXEC #s131t_Capture 'placed';
IF NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-01 00:40' AND WorkDate = '2026-10-31' AND [Source] = 'HR')
   OR ISNULL((SELECT Line FROM #s131t_snap WHERE Tag = 'placed' AND Who = 'PB' AND D = 31 AND Line = @line31), N'') = N''
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a JOIN hr.EMPLOYEE e ON e.EmployeeId = a.EmployeeId
                  WHERE a.EmployeeId = @E AND a.WorkDate = '2026-11-01' AND a.FirstInUtc = '2026-11-01 15:00' AND a.LastOutUtc = '2026-11-01 23:00')
    BEGIN SET @fails += 1; RAISERROR('14 paid_boundary: placing 00:40 on the paid 31st did not keep its figures and take it off 1 Nov.', 16, 1); END
/* the refusals: a punch is never taken off a paid day */
SET @raw31 = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @E AND PunchTimeUtc = '2026-10-31 15:00');
SET @msg = NULL;
BEGIN TRY EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @E, @RawLogId = @raw31, @WorkDate = '2026-10-31', @Role = 'IN';
END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> N'Sat 31 Oct is paid: a punch cannot be taken off a paid day. Raise a payroll adjustment instead.'
    BEGIN SET @fails += 1; RAISERROR('14 paid_boundary: changing a punch of the paid 31st was not refused (%s).', 16, 1, @msg); END
SET @msg = NULL;
BEGIN TRY EXEC attendance.usp_PunchPlacement_TakeBack @CallerUserId = @Hr, @EmployeeId = @E, @RawLogId = @raw; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> N'Sat 31 Oct is paid: a punch cannot be taken off a paid day. Raise a payroll adjustment instead.'
    BEGIN SET @fails += 1; RAISERROR('14 paid_boundary: taking back the punch placed on the paid 31st was not refused (%s).', 16, 1, @msg); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_paid_boundary';
GO

/* ======================================== placed_then_manual (trap 43): a placement kept once its day is entered by hand ========================================
   EA0: the rule places 11 Nov 00:40 on 10 Nov, then HR enters the time in (10 Nov manual 15:00 -> 00:40). Every later
   run of the rule - a new punch of 11 Nov through the processor, the nightly re-process of the last days, a month's run,
   the switch-off - leaves that placement alone: taking it away would count 00:40 twice (10 Nov's manual out and 11 Nov's
   first IN). */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @an BIGINT, @dd INT, @ld INT, @n INT, @step NVARCHAR(40),
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
EXEC #s131t_Settings;
EXEC #s131t_Seed 'EA0';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP EA0');
EXEC #s131t_On @Codes = 'EA0';
SET @an = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND [Type] = 'MissingPunch');
EXEC attendance.usp_Anomaly_Decide @AnomalyId = @an, @Decision = 'Correct', @CorrectedTimeUtc = '2026-11-10 15:00', @DecidedByUserId = @Hr;
DECLARE @k INT = 1;
WHILE @k <= 4
BEGIN
    IF @k = 1
    BEGIN
        SET @step = N'a new punch of 11 Nov';
        INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed, CreatedUtc)
        SELECT ed.DeviceId, ed.EnrollPin, @E, '2026-11-11 18:00', 0, 'Pull', 'QA3 PP EA0 18:00', 0, SYSUTCDATETIME()
        FROM attendance.EMPLOYEE_DEVICE ed WHERE ed.EmployeeId = @E;
        EXEC attendance.usp_Attendance_ProcessPunches @Quiet = 1, @DaysOut = @dd OUTPUT, @LateDaysOut = @ld OUTPUT;
    END
    IF @k = 2
    BEGIN
        SET @step = N'the nightly re-process';
        EXEC attendance.usp_Attendance_ReprocessDays @From = '2026-11-09', @To = '2026-11-11', @Quiet = 1, @DaysOut = @n OUTPUT;
    END
    IF @k = 3
    BEGIN
        SET @step = N'a month''s run';
        EXEC #s131t_On @Codes = 'EA0';
    END
    IF @k = 4
    BEGIN
        SET @step = N'the switch-off';
        UPDATE core.SETTING SET SettingValue = N'' WHERE SettingKey = 'PunchAutoFrom';
        EXEC attendance.usp_PunchPlacement_RemoveAuto @From = '2026-11-01', @To = '2026-11-30', @Quiet = 1;
    END
    IF NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-11 00:40' AND WorkDate = '2026-11-10'
                     AND [Role] = 'OUT' AND [Source] = 'Auto')
       OR attendance.fn_AttributedWorkDate(@E, '2026-11-11 00:40') <> '2026-11-10'
       OR EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT_LOG WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-11 00:40' AND [Action] = 'Removed')
        BEGIN SET @fails += 1; RAISERROR('14 placed_then_manual: after %s, the placement of 00:40 on the manual 10 Nov is gone.', 16, 1, @step); END
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND IsManual = 1
                     AND FirstInUtc = '2026-11-10 15:00' AND LastOutUtc = '2026-11-11 00:40' AND WorkedMinutes = 450 AND OvertimeMinutes = 100)
       OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-11' AND FirstInUtc = '2026-11-11 14:55')
       OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_INTERVAL i JOIN attendance.ATTENDANCE_RECORD a ON a.AttendanceId = i.AttendanceId
                  WHERE a.EmployeeId = @E AND a.WorkDate = '2026-11-11' AND '2026-11-11 00:40' IN (i.InTimeUtc, i.OutTimeUtc))
        BEGIN SET @fails += 1; RAISERROR('14 placed_then_manual: after %s, 00:40 counts on 11 Nov too (or 10 Nov lost its manual figures).', 16, 1, @step); END
    SET @k += 1;
END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_placed_then_manual';
GO

/* ======================================== placed_then_paid (trap 43): a placement kept once its day is paid ========================================
   PB: the rule (on from 1 Oct) places 1 Nov 00:40 on Sat 31 Oct (rule A: an open IN at 15:00), then October is paid.
   The processor (a new punch of 1 Nov), the re-process of 31 Oct - 1 Nov, November's run and the switch-off leave it
   on the paid day: 00:40 never counts on 1 Nov as well. */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @dd INT, @ld INT, @n INT, @step NVARCHAR(40),
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
EXEC #s131t_Settings;
EXEC #s131t_Seed 'PB';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP PB');
EXEC #s131t_On @From = '2026-10-01', @To = '2026-11-30', @Codes = 'PB';
IF NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-01 00:40' AND WorkDate = '2026-10-31'
                 AND [Role] = 'OUT' AND [Source] = 'Auto' AND Reason LIKE N'A: %')
    BEGIN SET @fails += 1; RAISERROR('14 placed_then_paid: the rule did not place 1 Nov 00:40 on 31 Oct (rule A) before October was paid.', 16, 1); END
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, PrimaryCurrency, CreatedByUserId, RunType, [Status])
VALUES ('2026-10', '2026-10-01', '2026-10-31', 'USD', @Hr, 'Primary', 'Approved');
INSERT INTO payroll.PAYSLIP (PayrollRunId, EmployeeId, EmployeeName) VALUES (SCOPE_IDENTITY(), @E, N'QA3 PP PB');
DECLARE @k INT = 1;
WHILE @k <= 4
BEGIN
    IF @k = 1
    BEGIN
        SET @step = N'a new punch of 1 Nov';
        INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed, CreatedUtc)
        SELECT ed.DeviceId, ed.EnrollPin, @E, '2026-11-01 18:00', 0, 'Pull', 'QA3 PP PB 18:00', 0, SYSUTCDATETIME()
        FROM attendance.EMPLOYEE_DEVICE ed WHERE ed.EmployeeId = @E;
        EXEC attendance.usp_Attendance_ProcessPunches @Quiet = 1, @DaysOut = @dd OUTPUT, @LateDaysOut = @ld OUTPUT;
    END
    IF @k = 2
    BEGIN
        SET @step = N'the re-process of 31 Oct - 1 Nov';
        EXEC attendance.usp_Attendance_ReprocessDays @From = '2026-10-31', @To = '2026-11-01', @Quiet = 1, @DaysOut = @n OUTPUT;
    END
    IF @k = 3
    BEGIN
        SET @step = N'November''s run';
        EXEC #s131t_On @From = '2026-11-01', @To = '2026-11-30', @Codes = 'PB';
    END
    IF @k = 4
    BEGIN
        SET @step = N'the switch-off';
        UPDATE core.SETTING SET SettingValue = N'' WHERE SettingKey = 'PunchAutoFrom';
        EXEC attendance.usp_PunchPlacement_RemoveAuto @Quiet = 1;
    END
    IF NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-01 00:40' AND WorkDate = '2026-10-31' AND [Source] = 'Auto')
       OR attendance.fn_AttributedWorkDate(@E, '2026-11-01 00:40') <> '2026-10-31'
       OR EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT_LOG WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-01 00:40' AND [Action] = 'Removed')
       OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-01' AND FirstInUtc = '2026-11-01 00:40')
        BEGIN SET @fails += 1; RAISERROR('14 placed_then_paid: after %s, 00:40 was taken off the paid 31 Oct.', 16, 1, @step); END
    SET @k += 1;
END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_placed_then_paid';
GO

/* ======================================== keys_measure: which terminals' check-out keys count ======================================== */
/* the last 25 days (before today, Beirut): KG presses check-in and check-out right, KZ always sends 0, KS (a clock-switched
   terminal) marks the evening arrivals as check-out */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @msg NVARCHAR(2048), @KG INT, @KZ INT, @KS INT, @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE),
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
DECLARE @set TABLE (DeviceId INT, SerialNumber VARCHAR(60), DeviceName NVARCHAR(100), BranchId INT, KeyUse VARCHAR(6), CleanDays INT, OutOnLastPct DECIMAL(5,2),
                    OutOnFirstPct DECIMAL(5,2), Trusted BIT, Followed BIT, MeasuredUtc DATETIME2, SetBy NVARCHAR(150), SetUtc DATETIME2);
EXEC #s131t_Settings;
EXEC #s131t_Seed '';
DECLARE @BU INT = (SELECT v FROM #s131t_ctx WHERE k = 'brU');
INSERT INTO attendance.DEVICE (SerialNumber, BranchId, [Name], IsActive) VALUES (CONCAT('QA3-PP-KG-', @BU), @BU, N'QA3 PP keys good', 1); SET @KG = SCOPE_IDENTITY();
INSERT INTO attendance.DEVICE (SerialNumber, BranchId, [Name], IsActive) VALUES (CONCAT('QA3-PP-KZ-', @BU), @BU, N'QA3 PP keys zero', 1); SET @KZ = SCOPE_IDENTITY();
INSERT INTO attendance.DEVICE (SerialNumber, BranchId, [Name], IsActive) VALUES (CONCAT('QA3-PP-KS-', @BU), @BU, N'QA3 PP keys switched', 1); SET @KS = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
SELECT @BU, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId), (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId), v.N, '2025-01-01'
FROM (VALUES (N'QA3 PP KG'), (N'QA3 PP KZ'), (N'QA3 PP KS')) v (N);
INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed, CreatedUtc)
SELECT d.Dev, 'QA3K', e.EmployeeId, DATEADD(MINUTE, x.M, CAST(DATEADD(DAY, -n.n, @Today) AS DATETIME2)), x.K, 'Pull',
       CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT('QA3 PP keys|', d.Dev, '|', n.n, '|', x.M)), 2), 1, SYSUTCDATETIME()
FROM (VALUES (N'QA3 PP KG', @KG), (N'QA3 PP KZ', @KZ), (N'QA3 PP KS', @KS)) d (N, Dev)
JOIN hr.EMPLOYEE e ON e.FullName = d.N
CROSS JOIN (SELECT TOP (25) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n FROM sys.all_objects) n
CROSS APPLY (VALUES (CASE WHEN d.Dev = @KS THEN 900 ELSE 480 END, CASE WHEN d.Dev = @KS THEN 1 ELSE 0 END),
                    (CASE WHEN d.Dev = @KS THEN 1380 ELSE 960 END, CASE WHEN d.Dev = @KZ THEN 0 ELSE 1 END)) x (M, K);
EXEC attendance.usp_DevicePunchKeys_Measure @Quiet = 1;
IF NOT EXISTS (SELECT 1 FROM attendance.DEVICE_PUNCH_KEYS WHERE DeviceId = @KG AND KeyUse = 'Auto' AND CleanDays = 25 AND OutOnLastPct = 100 AND OutOnFirstPct = 0
                 AND Trusted = 1 AND MeasuredUtc IS NOT NULL)
   OR attendance.fn_DeviceOutKeyTrusted(@KG) <> 1
    BEGIN SET @fails += 1; RAISERROR('14 keys_measure: a terminal with 25 clean days and its check-out key on every time out is not trusted.', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM attendance.DEVICE_PUNCH_KEYS WHERE DeviceId = @KZ AND CleanDays = 25 AND OutOnLastPct = 0 AND Trusted = 0)
   OR attendance.fn_DeviceOutKeyTrusted(@KZ) <> 0
    BEGIN SET @fails += 1; RAISERROR('14 keys_measure: a terminal that always sends 0 is trusted.', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM attendance.DEVICE_PUNCH_KEYS WHERE DeviceId = @KS AND CleanDays = 25 AND OutOnFirstPct > 5 AND Trusted = 0)
    BEGIN SET @fails += 1; RAISERROR('14 keys_measure: a terminal marking arrivals as check-out is trusted.', 16, 1); END
/* the owner's overrides: Ignore beats the measure, Trust follows a terminal that measured badly; the measure keeps them */
INSERT INTO @set EXEC attendance.usp_DevicePunchKeys_Set @CallerUserId = @Hr, @DeviceId = @KG, @KeyUse = 'Ignore';
INSERT INTO @set EXEC attendance.usp_DevicePunchKeys_Set @CallerUserId = @Hr, @DeviceId = @KZ, @KeyUse = 'Trust';
EXEC attendance.usp_DevicePunchKeys_Measure @DeviceId = @KG, @Quiet = 1;
IF NOT EXISTS (SELECT 1 FROM @set WHERE DeviceId = @KG AND KeyUse = 'Ignore' AND Trusted = 1 AND Followed = 0 AND SetUtc IS NOT NULL)
   OR attendance.fn_DeviceOutKeyTrusted(@KG) <> 0 OR attendance.fn_DeviceOutKeyTrusted(@KZ) <> 1
   OR NOT EXISTS (SELECT 1 FROM attendance.DEVICE_PUNCH_KEYS WHERE DeviceId = @KG AND KeyUse = 'Ignore' AND Trusted = 1 AND SetByUserId = @Hr)
    BEGIN SET @fails += 1; RAISERROR('14 keys_measure: "Ignore the keys" does not beat a trusted measure, or "Follow" does not follow (or a measure reset them).', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_keys_measure';
GO

/* ======================================== correction_next_morning: a time out the next morning ======================================== */
/* EA0 switched off: 00:40 on 11 Nov is still counted on the 11th */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @msg NVARCHAR(2048), @att BIGINT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
DECLARE @c TABLE (CorrectionId INT);
DECLARE @rep TABLE (ReportId INT);
DECLARE @refused NVARCHAR(400) = N'00:40 on 11 Nov is counted on 11 Nov: make that punch the time out of 10 Nov instead (Daily attendance, the day, Punches).';
EXEC #s131t_Settings;
EXEC #s131t_Seed 'EA0';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP EA0');
SET @att = (SELECT AttendanceId FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10');
SAVE TRAN s131t_cnm;
INSERT INTO @c EXEC attendance.usp_Correction_Create @AttendanceId = @att, @RequestedBy = @Hr, @NewFirstInUtc = '2026-11-10 15:00', @NewLastOutUtc = '2026-11-11 00:30',
     @Reason = N'QA3 out after midnight';
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_CORRECTION c JOIN @c x ON x.CorrectionId = c.CorrectionId WHERE c.NewLastOutUtc = '2026-11-11 00:30')
    BEGIN SET @fails += 1; RAISERROR('14 correction_next_morning: a correction with the time out 00:30 the next morning was not accepted.', 16, 1); END
ROLLBACK TRAN s131t_cnm;
INSERT INTO @rep EXEC attendance.usp_DayReport_Create @EmployeeId = @E, @WorkDate = '2026-11-10', @ClaimedIn = '2026-11-10 15:00', @ClaimedOut = '2026-11-11 00:30',
     @Message = N'QA3 I left at 00:30', @CallerUserId = @Hr;
IF NOT EXISTS (SELECT 1 FROM attendance.DAY_REPORT r JOIN @rep x ON x.ReportId = r.ReportId WHERE r.ClaimedOut = '2026-11-11 00:30')
    BEGIN SET @fails += 1; RAISERROR('14 correction_next_morning: a day report with the time out 00:30 the next morning was not accepted.', 16, 1); END
DELETE FROM attendance.DAY_REPORT WHERE ReportId IN (SELECT ReportId FROM @rep);
/* the refusals: 00:40 itself is counted on the 11th; an IN on the 11th */
SET @msg = NULL;
BEGIN TRY INSERT INTO @c EXEC attendance.usp_Correction_Create @AttendanceId = @att, @RequestedBy = @Hr, @NewFirstInUtc = '2026-11-10 15:00',
           @NewLastOutUtc = '2026-11-11 00:40', @Reason = N'QA3 out after midnight'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> @refused
    BEGIN SET @fails += 1; RAISERROR('14 correction_next_morning: a correction out at the punch the 11th counts was not refused with its sentence (%s).', 16, 1, @msg); END
/* the employee's own report with that time goes to HR as it is (its sentence would send them to a page they do not
   have): HR places 00:40 on the 10th before accepting it, the correction above refusing the time until then */
SET @msg = NULL;
DELETE FROM @rep;
BEGIN TRY INSERT INTO @rep EXEC attendance.usp_DayReport_Create @EmployeeId = @E, @WorkDate = '2026-11-10', @ClaimedIn = '2026-11-10 15:00',
           @ClaimedOut = '2026-11-11 00:40', @Message = N'QA3 I left at 00:40', @CallerUserId = @Hr; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF @msg IS NOT NULL OR NOT EXISTS (SELECT 1 FROM attendance.DAY_REPORT r JOIN @rep x ON x.ReportId = r.ReportId WHERE r.ClaimedOut = '2026-11-11 00:40')
    BEGIN SET @fails += 1; RAISERROR('14 correction_next_morning: a day report out at the punch the 11th counts was not sent to HR as it is (%s).', 16, 1, @msg); END
DELETE FROM attendance.DAY_REPORT WHERE ReportId IN (SELECT ReportId FROM @rep);
SET @msg = NULL;
BEGIN TRY INSERT INTO @c EXEC attendance.usp_Correction_Create @AttendanceId = @att, @RequestedBy = @Hr, @NewFirstInUtc = '2026-11-11 00:10',
           @NewLastOutUtc = '2026-11-11 08:00', @Reason = N'QA3 in on the next day'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF @msg IS NULL OR @msg NOT LIKE N'The new in time must be %'
    BEGIN SET @fails += 1; RAISERROR('14 correction_next_morning: a correction with the time in on the next day was accepted (%s).', 16, 1, @msg); END
SET @msg = NULL;
BEGIN TRY INSERT INTO @rep EXEC attendance.usp_DayReport_Create @EmployeeId = @E, @WorkDate = '2026-11-10', @ClaimedIn = '2026-11-11 00:10',
           @ClaimedOut = '2026-11-11 08:00', @Message = N'QA3 in on the next day', @CallerUserId = @Hr; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF @msg IS NULL OR @msg NOT LIKE N'%must be %'
    BEGIN SET @fails += 1; RAISERROR('14 correction_next_morning: a day report with the time in on the next day was accepted (%s).', 16, 1, @msg); END
IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_CORRECTION WHERE AttendanceId = @att) OR EXISTS (SELECT 1 FROM attendance.DAY_REPORT WHERE EmployeeId = @E)
    BEGIN SET @fails += 1; RAISERROR('14 correction_next_morning: a refused request left a row behind.', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_correction_next_morning';
GO

/* ======================================== rebuild_agrees: the roster rebuild's plan follows the placements ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
EXEC #s131t_Settings;
EXEC #s131t_Seed 'ALI,RP';
EXEC #s131t_On @Codes = 'ALI,RP';
DECLARE @BU INT = (SELECT v FROM #s131t_ctx WHERE k = 'brU'), @ALI INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP ALI'),
        @RP INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP RP');
IF OBJECT_ID('tempdb..#s131t_plan') IS NOT NULL DROP TABLE #s131t_plan;
SELECT * INTO #s131t_plan FROM attendance.fn_RosterRebuild_Plan('2026-11-01', @BU, @Hr);
IF NOT EXISTS (SELECT 1 FROM #s131t_plan WHERE EmployeeId = @ALI AND WorkDate = '2026-11-23' AND PunchCount = 2 AND FirstPunch = '2026-11-23 15:45' AND LastPunch = '2026-11-24 00:16')
   OR NOT EXISTS (SELECT 1 FROM #s131t_plan WHERE EmployeeId = @ALI AND WorkDate = '2026-11-24' AND FirstPunch = '2026-11-24 06:49' AND LastPunch = '2026-11-25 00:49')
   OR EXISTS (SELECT 1 FROM #s131t_plan WHERE EmployeeId = @ALI AND WorkDate = '2026-11-30' AND PunchCount > 0)
    BEGIN SET @fails += 1; RAISERROR('14 rebuild_agrees: the plan does not give Ali''s placed punches to the days they were placed on.', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM #s131t_plan WHERE EmployeeId = @RP AND WorkDate = '2026-11-10' AND PunchCount = 2 AND FirstPunch = '2026-11-10 08:00' AND LastPunch = '2026-11-10 16:00')
    BEGIN SET @fails += 1; RAISERROR('14 rebuild_agrees: the plan counts the punch set aside (RP''s 08:03).', 16, 1); END
IF EXISTS (SELECT 1 FROM attendance.fn_RosterRebuild_AttributionGaps('2026-11-01', @BU) WHERE EmployeeId IN (@ALI, @RP))
    BEGIN SET @fails += 1; RAISERROR('14 rebuild_agrees: the plan and the attribution disagree on a day (DaysToCheck would not be 0).', 16, 1); END
DROP TABLE #s131t_plan;
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_rebuild_agrees';
GO

/* ======================================== day_before_of_a_run: a month's run moves the 1st's first punch to the 31st ========================================
   AR (rostered Evening 15-23 on Sat 31 Oct, Morning on Sun 1 Nov): 31 Oct 15:00, 1 Nov 00:50 (stored as check-in), 07:58,
   16:03. usp_PunchPlacement_AutoRange for November (what the API runs after a roster change of November) looks at the
   1st's first punch as the 31st's out: the 31st is worked out again with it, both ways - the punch on one day, never on
   none or two. */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0;
EXEC #s131t_Settings;
EXEC #s131t_Seed '';
EXEC #s131t_AddPerson 'AR', 'R', 'R', '941';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP AR'), @BR INT = (SELECT v FROM #s131t_ctx WHERE k = 'brR');
INSERT INTO attendance.ROSTER_MONTH (BranchId, MonthDate, [Status], ApprovedAt) VALUES (@BR, '2026-10-01', 'Approved', SYSUTCDATETIME());
INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay)
VALUES (@E, (SELECT v FROM #s131t_ctx WHERE k = 'shE'), '2026-10-31', 0), (@E, (SELECT v FROM #s131t_ctx WHERE k = 'shM'), '2026-11-01', 0);
EXEC #s131t_AddPunch 'AR', '2026-10-31 15:00', 0;
EXEC #s131t_AddPunch 'AR', '2026-11-01 00:50', 0;
EXEC #s131t_AddPunch 'AR', '2026-11-01 07:58', 0;
EXEC #s131t_AddPunch 'AR', '2026-11-01 16:03', 1;
SAVE TRAN s131t_dbr;
/* processed while the rule is off, then the rule on from 1 Oct and November's run: the 31st gets 00:50 as its out */
EXEC attendance.usp_Attendance_ProcessPunches @Quiet = 1;
UPDATE core.SETTING SET SettingValue = N'2026-10-01' WHERE SettingKey = 'PunchAutoFrom';
EXEC attendance.usp_PunchPlacement_AutoRange @From = '2026-11-01', @To = '2026-11-30', @EmployeeId = @E;
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-10-31' AND FirstInUtc = '2026-10-31 15:00'
                 AND LastOutUtc = '2026-11-01 00:50' AND WorkedMinutes = 450 AND OvertimeMinutes = 110 AND HasAnomaly = 0)
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-01' AND FirstInUtc = '2026-11-01 07:58'
                    AND LastOutUtc = '2026-11-01 16:03' AND WorkedMinutes = 450)
    BEGIN SET @fails += 1; RAISERROR('14 day_before_of_a_run: after November''s run 00:50 is the 31st''s out, yet the 31st was not worked out again (15:00 -> 00:50, 450, 110).', 16, 1); END
ROLLBACK TRAN s131t_dbr;
/* the rule on from 1 Oct when processed (00:50 on the 31st), then moved to 1 Nov and November's run: 00:50 back on the 1st only */
UPDATE core.SETTING SET SettingValue = N'2026-10-01' WHERE SettingKey = 'PunchAutoFrom';
EXEC attendance.usp_Attendance_ProcessPunches @Quiet = 1;
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-10-31' AND LastOutUtc = '2026-11-01 00:50')
    BEGIN SET @fails += 1; RAISERROR('14 day_before_of_a_run: with the rule on from 1 Oct the processor did not make 00:50 the 31st''s out.', 16, 1); END
UPDATE core.SETTING SET SettingValue = N'2026-11-01' WHERE SettingKey = 'PunchAutoFrom';
EXEC attendance.usp_PunchPlacement_AutoRange @From = '2026-11-01', @To = '2026-11-30', @EmployeeId = @E;
IF EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E)
   OR NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT_LOG WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-01 00:50' AND [Action] = 'Removed' AND [Source] = 'Auto')
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-10-31' AND FirstInUtc = '2026-10-31 15:00'
                    AND LastOutUtc IS NULL AND WorkedMinutes = 0 AND OvertimeMinutes = 0 AND HasAnomaly = 1)
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-01' AND FirstInUtc = '2026-11-01 00:50')
    BEGIN SET @fails += 1; RAISERROR('14 day_before_of_a_run: the rule''s row taken away by November''s run left 00:50 on the 31st too (counted twice).', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_day_before_of_a_run';
GO

/* ======================================== take_back_refusals: the day it counts on now and the day it would go back to ========================================
   Take back is refused like a placement when the day the punch counts on now was entered by hand (EA0: the rule put
   00:40 on 10 Nov, then HR entered the 10th's time in) - its manual figures hold 00:40, and the 11th would count it
   again - and when the day it would go back to was entered by hand or is paid; nothing is written, the lock is free. */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @msg NVARCHAR(2048), @an BIGINT, @raw BIGINT, @logs INT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
DECLARE @r TABLE (c1 BIGINT);
EXEC #s131t_Settings;
EXEC #s131t_Seed 'EA0';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP EA0');
SET @raw = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-11 00:40');
SAVE TRAN s131t_tb;
/* (1) the rule's row on a day since entered by hand */
EXEC #s131t_On @Codes = 'EA0';
SET @an = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND [Type] = 'MissingPunch');
EXEC attendance.usp_Anomaly_Decide @AnomalyId = @an, @Decision = 'Correct', @CorrectedTimeUtc = '2026-11-10 15:00', @DecidedByUserId = @Hr;
SET @logs = (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT_LOG WHERE EmployeeId = @E);
SET @msg = NULL;
BEGIN TRY EXEC attendance.usp_PunchPlacement_TakeBack @CallerUserId = @Hr, @EmployeeId = @E, @RawLogId = @raw, @DryRun = 1; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> N'Tue 10 Nov was entered by hand. Give it back to the machine first.'
   OR NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-11 00:40' AND WorkDate = '2026-11-10')
   OR (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT_LOG WHERE EmployeeId = @E) <> @logs
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-11' AND FirstInUtc = '2026-11-11 14:55')
    BEGIN SET @fails += 1; RAISERROR('14 take_back_refusals: taking 00:40 off the manual 10 Nov was not refused, or wrote something (%s).', 16, 1, @msg); END
ROLLBACK TRAN s131t_tb;
/* (2) HR made 00:40 the 10th's out, then the 11th - where it would go back - was entered by hand */
EXEC attendance.usp_Attendance_ProcessPunches @Quiet = 1;
EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @E, @RawLogId = @raw, @WorkDate = '2026-11-10', @Role = 'OUT';
EXEC attendance.usp_Attendance_ManualUpsert @EmployeeId = @E, @WorkDate = '2026-11-11', @FirstInUtc = '2026-11-11 14:55', @LastOutUtc = '2026-11-11 23:05', @Quiet = 1;
SET @logs = (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT_LOG WHERE EmployeeId = @E);
SET @msg = NULL;
BEGIN TRY EXEC attendance.usp_PunchPlacement_TakeBack @CallerUserId = @Hr, @EmployeeId = @E, @RawLogId = @raw; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> N'Wed 11 Nov was entered by hand. Give it back to the machine first.'
   OR NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-11 00:40' AND WorkDate = '2026-11-10')
   OR (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT_LOG WHERE EmployeeId = @E) <> @logs
   OR APPLOCK_MODE('public', N'attendance.usp_Attendance_ProcessRawLogs', 'Session') <> 'NoLock'
    BEGIN SET @fails += 1; RAISERROR('14 take_back_refusals: sending 00:40 back to the manual 11 Nov was not refused (or kept the lock) (%s).', 16, 1, @msg); END
/* (3) the day it would go back to is paid (November paid, October open): AR's 00:50 on 31 Oct */
EXEC #s131t_AddPerson 'AR', 'R', 'R', '941';
DECLARE @A INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP AR'), @BR INT = (SELECT v FROM #s131t_ctx WHERE k = 'brR');
INSERT INTO attendance.ROSTER_MONTH (BranchId, MonthDate, [Status], ApprovedAt) VALUES (@BR, '2026-10-01', 'Approved', SYSUTCDATETIME());
INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay)
VALUES (@A, (SELECT v FROM #s131t_ctx WHERE k = 'shE'), '2026-10-31', 0), (@A, (SELECT v FROM #s131t_ctx WHERE k = 'shM'), '2026-11-01', 0);
EXEC #s131t_AddPunch 'AR', '2026-10-31 15:00', 0;
EXEC #s131t_AddPunch 'AR', '2026-11-01 00:50', 0;
EXEC #s131t_AddPunch 'AR', '2026-11-01 07:58', 0;
EXEC #s131t_AddPunch 'AR', '2026-11-01 16:03', 1;
UPDATE core.SETTING SET SettingValue = N'2026-10-01' WHERE SettingKey = 'PunchAutoFrom';
EXEC attendance.usp_Attendance_ProcessPunches @Quiet = 1;
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, PrimaryCurrency, CreatedByUserId, RunType, [Status])
VALUES ('2026-11', '2026-11-01', '2026-11-30', 'USD', @Hr, 'Primary', 'Approved');
INSERT INTO payroll.PAYSLIP (PayrollRunId, EmployeeId, EmployeeName) VALUES (SCOPE_IDENTITY(), @A, N'QA3 PP AR');
SET @raw = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @A AND PunchTimeUtc = '2026-11-01 00:50');
SET @msg = NULL;
BEGIN TRY EXEC attendance.usp_PunchPlacement_TakeBack @CallerUserId = @Hr, @EmployeeId = @A, @RawLogId = @raw; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> N'Sun 1 Nov is paid: a punch cannot be put back on a paid day. Raise a payroll adjustment instead.'
   OR NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @A AND PunchTimeUtc = '2026-11-01 00:50' AND WorkDate = '2026-10-31')
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @A AND WorkDate = '2026-10-31' AND LastOutUtc = '2026-11-01 00:50' AND WorkedMinutes = 450)
   OR APPLOCK_MODE('public', N'attendance.usp_Attendance_ProcessRawLogs', 'Session') <> 'NoLock'
    BEGIN SET @fails += 1; RAISERROR('14 take_back_refusals: sending 00:50 back to the paid 1 Nov was not refused (or changed the 31st) (%s).', 16, 1, @msg); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_take_back_refusals';
GO

/* ======================================== branch_scope_each_day: a branch manager changes only days of the branch they manage ========================================
   ALK moves from the unrostered branch to the rostered one on 25 Nov; MGR manages the rostered branch only. A placement
   or a take-back is refused when any day it writes is the other branch's (the day the punch joins, a day given back with
   it, the day a take-back leaves); "the same for the following days" stops at the first day of the other branch. */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @msg NVARCHAR(2048), @raw BIGINT, @n INT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
DECLARE @scope NVARCHAR(200) = N'You can only change the punches of the branches you manage.';
EXEC #s131t_Settings;
EXEC #s131t_Seed 'ALK';
EXEC #s131t_AddPerson 'MGR', 'R', 'R', '942';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP ALK'), @BR INT = (SELECT v FROM #s131t_ctx WHERE k = 'brR'),
        @BU INT = (SELECT v FROM #s131t_ctx WHERE k = 'brU');
INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.pp.manager', N'x', 1);
DECLARE @Mgr INT = (SELECT UserId FROM security.[USER] WHERE Username = N'qa3.pp.manager');
UPDATE hr.EMPLOYEE SET UserId = @Mgr WHERE FullName = N'QA3 PP MGR';
UPDATE hr.BRANCH SET ManagerEmployeeId = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP MGR') WHERE BranchId = @BR;
SAVE TRAN s131t_sc;
INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom) VALUES (@E, @BR, '2026-11-25');
IF attendance.fn_PunchCallerMay(@Mgr, @E, '2026-11-25') <> 1 OR attendance.fn_PunchCallerMay(@Mgr, @E, '2026-11-24') <> 0
    BEGIN SET @fails += 1; RAISERROR('14 branch_scope_each_day: the manager should manage ALK on the 25th and not on the 24th.', 16, 1); END
SET @raw = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-25 00:49');
/* the 25th's 00:49 made the time out of the 24th (the other branch's), with and without giving the 24th back */
SET @msg = NULL;
BEGIN TRY EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Mgr, @EmployeeId = @E, @RawLogId = @raw, @WorkDate = '2026-11-24', @Role = 'OUT', @DryRun = 1;
END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> @scope
    BEGIN SET @fails += 1; RAISERROR('14 branch_scope_each_day: the manager placed a punch on the other branch''s 24th (%s).', 16, 1, @msg); END
EXEC attendance.usp_Attendance_ManualUpsert @EmployeeId = @E, @WorkDate = '2026-11-24', @FirstInUtc = '2026-11-24 06:49', @LastOutUtc = '2026-11-24 23:59', @Quiet = 1;
SET @msg = NULL;
BEGIN TRY EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Mgr, @EmployeeId = @E, @RawLogId = @raw, @WorkDate = '2026-11-24', @Role = 'OUT',
                @GiveBackManualDay = 1; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> @scope OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-24' AND IsManual = 1)
   OR EXISTS (SELECT 1 FROM attendance.MANUAL_DAY_RELEASE WHERE EmployeeId = @E)
    BEGIN SET @fails += 1; RAISERROR('14 branch_scope_each_day: the manager gave the other branch''s 24th back to the machine (%s).', 16, 1, @msg); END
/* HR placed it there; the manager may not take it back off the 24th either */
SET @n = (SELECT AttendanceId FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-24');
EXEC attendance.usp_Attendance_GiveBackDay @CallerUserId = @Hr, @AttendanceId = @n;
EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @E, @RawLogId = @raw, @WorkDate = '2026-11-24', @Role = 'OUT';
SET @msg = NULL;
BEGIN TRY EXEC attendance.usp_PunchPlacement_TakeBack @CallerUserId = @Mgr, @EmployeeId = @E, @RawLogId = @raw; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> @scope OR NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-25 00:49')
    BEGIN SET @fails += 1; RAISERROR('14 branch_scope_each_day: the manager took a punch back off the other branch''s 24th (%s).', 16, 1, @msg); END
ROLLBACK TRAN s131t_sc;
/* ALK in the rostered branch from 1 Nov and in the other one again from 27 Nov: the following days stop at the 26th */
INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom) VALUES (@E, @BR, '2026-11-01'), (@E, @BU, '2026-11-27');
EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Mgr, @EmployeeId = @E, @RawLogId = @raw, @WorkDate = '2026-11-24', @Role = 'OUT', @ApplyToFollowing = 1;
SET @n = (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND [Source] = 'HR');
IF @n <> 2 OR NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-26 00:40' AND WorkDate = '2026-11-25')
   OR EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E AND PunchTimeUtc >= '2026-11-27')
    BEGIN SET @fails += 1; RAISERROR('14 branch_scope_each_day: the following days did not stop before the other branch''s 27th (%d placed).', 16, 1, @n); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_branch_scope_each_day';
GO

/* ======================================== following_only_the_pattern: "the same for the following days" ========================================
   Offered only where the next days can be checked to be the same case: the time out of the day before (ALK: in
   ali_untrusted), and "keep it on its day" for a first punch a DayBefore check asks about (ALK's 25th-30th here). Setting
   a punch aside (RP's 16:00) or reading one as an IN matches nothing: each next day's genuine punch stays. */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @raw BIGINT, @n INT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
EXEC #s131t_Settings;
EXEC #s131t_Seed 'RP,ALK';
DECLARE @RP INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP RP'), @ALK INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP ALK');
SET @raw = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @RP AND PunchTimeUtc = '2026-11-10 16:00');
EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @RP, @RawLogId = @raw, @WorkDate = '2026-11-10', @Role = 'SKIP', @ApplyToFollowing = 1;
SET @raw = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @RP AND PunchTimeUtc = '2026-11-10 08:00');
EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @RP, @RawLogId = @raw, @WorkDate = '2026-11-10', @Role = 'IN', @ApplyToFollowing = 1;
IF (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @RP) <> 2
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @RP AND WorkDate = '2026-11-11' AND FirstInUtc = '2026-11-11 08:00'
                    AND LastOutUtc = '2026-11-11 16:01' AND WorkedMinutes = 451 AND HasAnomaly = 0)
    BEGIN SET @fails += 1; RAISERROR('14 following_only_the_pattern: setting aside or reading a punch as an IN took the 11th''s genuine punch too.', 16, 1); END
/* ALK with the rule on: the 25th's 00:49 kept on the 25th, and the same for the following days (26th-30th, each with its check) */
EXEC #s131t_On @Codes = 'ALK';
SET @raw = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @ALK AND PunchTimeUtc = '2026-11-25 00:49');
EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @ALK, @RawLogId = @raw, @WorkDate = '2026-11-25', @Role = NULL, @ApplyToFollowing = 1;
IF (SELECT STRING_AGG(FORMAT(PunchTimeUtc, 'dd HH:mm', 'en-US'), ' ') WITHIN GROUP (ORDER BY PunchTimeUtc) FROM attendance.PUNCH_PLACEMENT
    WHERE EmployeeId = @ALK AND [Source] = 'HR' AND [Role] IS NULL AND WorkDate = CAST(PunchTimeUtc AS DATE))
   <> '25 00:49 26 00:40 27 00:13 28 00:29 29 00:19 30 00:28'
    BEGIN SET @fails += 1; RAISERROR('14 following_only_the_pattern: "keep it on its day" for the 25th did not keep the 26th-30th the same way.', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_following_only_the_pattern';
GO

/* ======================================== inverted_day: an OUT before the day's only IN ========================================
   KT on a terminal whose check-out keys are trusted, rostered Morning on 10 Nov: 08:04 pressed with check-out at
   arrival, 16:02 with no key. Neither in the small hours nor near a night's end (06:00 + 120 minutes), the key cannot be
   the 9th's out, so the day reads as it comes (08:04 -> 16:02). A placement that leaves an OUT before the only IN (HR
   reads 08:04 as an OUT) measures nothing: no late, no early, a missing punch to fix - never eight hours late and eight
   hours early. */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @raw BIGINT,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
EXEC #s131t_Settings @AutoFrom = N'2026-11-01';
EXEC #s131t_Seed '';
EXEC #s131t_AddPerson 'KT', 'R', 'U', '943';
DECLARE @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP KT');
INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@E, (SELECT v FROM #s131t_ctx WHERE k = 'shM'), '2026-11-10', 0);
EXEC #s131t_AddPunch 'KT', '2026-11-10 08:04', 1;
EXEC #s131t_AddPunch 'KT', '2026-11-10 16:02', 0;
EXEC attendance.usp_Attendance_ProcessPunches @Quiet = 1;
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND FirstInUtc = '2026-11-10 08:04'
                 AND LastOutUtc = '2026-11-10 16:02' AND WorkedMinutes = 446 AND LateMinutes = 0 AND EarlyExitMinutes = 0 AND HasAnomaly = 0)
   OR EXISTS (SELECT 1 FROM attendance.fn_DayPunchRoles(@E, '2026-11-10') WHERE Forced IS NOT NULL)
   OR EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @E)
    BEGIN SET @fails += 1; RAISERROR('14 inverted_day: a trusted check-out key pressed at arrival turned the day around.', 16, 1); END
SET @raw = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @E AND PunchTimeUtc = '2026-11-10 08:04');
EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @E, @RawLogId = @raw, @WorkDate = '2026-11-10', @Role = 'OUT';
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = '2026-11-10' AND FirstInUtc = '2026-11-10 16:02'
                 AND LastOutUtc = '2026-11-10 08:04' AND WorkedMinutes = 0 AND LateMinutes = 0 AND EarlyExitMinutes = 0 AND OvertimeMinutes = 0
                 AND DayFraction = 0 AND CoveredMinutes = 0 AND HasAnomaly = 1 AND [Status] = 'Present')
   OR (SELECT STRING_AGG([Type], ',') FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = '2026-11-10') <> 'MissingPunch'
    BEGIN SET @fails += 1; RAISERROR('14 inverted_day: an OUT before the only IN measured lateness or an early departure (it is a missing punch only).', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_inverted_day';
GO

/* ======================================== long_day_with_request: an approved overtime request widens the long day by its minutes ========================================
   ALI's 24th (06:49 -> 25 00:49, 1050 worked, 600 measured overtime): with 240 approved it is still held (the pair is
   1080, more than 480 + 240 + 240); with 400 approved it is not (480 + 240 + 400). On a public holiday a request widens
   nothing: DBL's real double (07:00-23:00) with 600 approved stays held at the standard. */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @ri INT,
        @u INT = (SELECT TOP 1 UserId FROM security.[USER] ORDER BY UserId),
        @Type INT = (SELECT TOP 1 RequestTypeId FROM workflow.REQUEST_TYPE WHERE Code = 'OVERTIME'),
        @Def INT;
SET @Def = (SELECT TOP 1 WorkflowDefinitionId FROM workflow.WORKFLOW_DEFINITION WHERE RequestTypeId = @Type ORDER BY WorkflowDefinitionId);
EXEC #s131t_Settings;
EXEC #s131t_Seed 'ALI,DBL', @Process = 0;
DECLARE @ALI INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP ALI'), @DBL INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP DBL'),
        @BU INT = (SELECT v FROM #s131t_ctx WHERE k = 'brU');
INSERT INTO core.HOLIDAY (HolidayDate, [Name], IsPaid, BranchId) VALUES ('2026-11-10', N'QA3 PP holiday', 1, @BU);
INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title, SubmittedAt, ClosedAt, ClosedReason)
VALUES (@Type, @Def, @ALI, @u, 'Approved', N'QA3 PP overtime', '2026-11-20', '2026-11-21', N'Approved');
SET @ri = SCOPE_IDENTITY();
INSERT INTO workflow.OVERTIME_REQUEST (RequestInstanceId, EmployeeId, WorkDate, RequestedMinutes, ApprovedMinutes, RateMultiplier, Reason)
VALUES (@ri, @ALI, '2026-11-24', 240, 240, 1.50, N'QA3 PP');
INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title, SubmittedAt, ClosedAt, ClosedReason)
VALUES (@Type, @Def, @DBL, @u, 'Approved', N'QA3 PP overtime', '2026-11-05', '2026-11-06', N'Approved');
INSERT INTO workflow.OVERTIME_REQUEST (RequestInstanceId, EmployeeId, WorkDate, RequestedMinutes, ApprovedMinutes, RateMultiplier, Reason)
VALUES (SCOPE_IDENTITY(), @DBL, '2026-11-10', 600, 600, 1.50, N'QA3 PP');
EXEC attendance.usp_Attendance_ProcessRawLogs @Quiet = 1;
EXEC #s131t_On @Codes = 'ALI,DBL';
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a JOIN attendance.ATTENDANCE_ANOMALY an ON an.AttendanceId = a.AttendanceId AND an.[Type] = 'PunchCheck'
               JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
               WHERE a.EmployeeId = @ALI AND a.WorkDate = '2026-11-24' AND a.LastOutUtc = '2026-11-25 00:49' AND a.OvertimeMinutes = 0
                 AND CHARINDEX('LongDay', pc.Reasons) > 0 AND pc.HeldMinutes = 600)
    BEGIN SET @fails += 1; RAISERROR('14 long_day_with_request: 240 approved minutes silenced the check of a pair 6 hours longer than the shift and the request.', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a JOIN attendance.ATTENDANCE_ANOMALY an ON an.AttendanceId = a.AttendanceId AND an.[Type] = 'PunchCheck'
               JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
               WHERE a.EmployeeId = @DBL AND a.WorkDate = '2026-11-10' AND a.[Status] = 'Holiday' AND a.WorkedMinutes = 450 AND pc.Reasons = 'LongDay')
    BEGIN SET @fails += 1; RAISERROR('14 long_day_with_request: on a public holiday an approved request lifted the long-day check (the premium follows the worked minutes).', 16, 1); END
UPDATE workflow.OVERTIME_REQUEST SET ApprovedMinutes = 400, RequestedMinutes = 400 WHERE RequestInstanceId = @ri;
EXEC #s131t_Rederive @From = '2026-11-24', @To = '2026-11-24', @Codes = 'ALI';
IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a JOIN attendance.ATTENDANCE_ANOMALY an ON an.AttendanceId = a.AttendanceId AND an.[Type] = 'PunchCheck'
           JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
           WHERE a.EmployeeId = @ALI AND a.WorkDate = '2026-11-24' AND CHARINDEX('LongDay', pc.Reasons) > 0)
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @ALI AND WorkDate = '2026-11-24' AND OvertimeMinutes = 600)
    BEGIN SET @fails += 1; RAISERROR('14 long_day_with_request: a request covering the stretch (400) still held the long day.', 16, 1); END
ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_long_day_with_request';
GO

/* ======================================== concurrency: the single-session half ======================================== */
/* every procedure that changes placements or days takes the processor's own application lock (15 s) before it writes, and
   an HR action refuses while it is not free (the two-session check is manual, at the end of this file); the ones that
   work through many people or days (a month's run, the re-process of a span, the switch-off) take it again for each
   person or day, so a placement or a terminal's push waits for one step at most */
DECLARE @missing NVARCHAR(2000) = (
    SELECT STRING_AGG(o.name, N', ')
    FROM sys.objects o JOIN sys.sql_modules m ON m.object_id = o.object_id
    WHERE o.[schema_id] = SCHEMA_ID('attendance')
      AND o.name IN ('usp_PunchPlacement_Place', 'usp_PunchPlacement_TakeBack', 'usp_Attendance_GiveBackDay', 'usp_PunchCheck_Decide',
                     'usp_PunchPlacement_AutoRange', 'usp_PunchPlacement_RemoveAuto', 'usp_Attendance_ProcessPunches', 'usp_Attendance_ReprocessDays')
      AND (m.[definition] NOT LIKE N'%sp_getapplock @Resource = N''attendance.usp_Attendance_ProcessRawLogs''%@LockOwner = ''Session'', @LockTimeout = 15000%'
           OR CHARINDEX(N'BEGIN TRAN', m.[definition]) BETWEEN 1 AND CHARINDEX(N'sp_getapplock', m.[definition])
           OR (o.name <> 'usp_Attendance_ProcessPunches' AND m.[definition] NOT LIKE N'%Attendance is being processed; try again in a moment.%')));
IF @missing IS NOT NULL OR (SELECT COUNT(*) FROM sys.objects WHERE [schema_id] = SCHEMA_ID('attendance')
                            AND name IN ('usp_PunchPlacement_Place', 'usp_PunchPlacement_TakeBack', 'usp_Attendance_GiveBackDay', 'usp_PunchCheck_Decide',
                                         'usp_PunchPlacement_AutoRange', 'usp_PunchPlacement_RemoveAuto', 'usp_Attendance_ProcessPunches',
                                         'usp_Attendance_ReprocessDays')) <> 8
    RAISERROR(N'14 concurrency: these do not take the processor''s lock before writing (or do not refuse while it is held): %s', 16, 1, @missing);
ELSE IF EXISTS (SELECT 1 FROM sys.objects o JOIN sys.sql_modules m ON m.object_id = o.object_id
                WHERE o.[schema_id] = SCHEMA_ID('attendance')
                  AND o.name IN ('usp_PunchPlacement_AutoRange', 'usp_Attendance_ReprocessDays', 'usp_PunchPlacement_RemoveAuto')
                  AND m.[definition] NOT LIKE N'%IF @lock IS NULL%sp_getapplock%sp_releaseapplock%SET @lock = NULL%')
    RAISERROR(N'14 concurrency: a month''s run, the re-process of a span or the switch-off holds the processor''s lock for its whole length.', 16, 1);
ELSE PRINT 'ok 14_punch_placement_concurrency';
GO

/* ======================================== refusals (last): each one checked before anything is written ======================================== */
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
DECLARE @fails INT = 0, @msg NVARCHAR(2048), @want NVARCHAR(2048), @k INT = 0,
        @Hr INT = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE u.IsActive = 1 AND security.fn_UserHasFullAccess(u.UserId) = 1 ORDER BY u.UserId);
DECLARE @got TABLE (K INT PRIMARY KEY, What NVARCHAR(200), Want NVARCHAR(2048), Got NVARCHAR(2048));
DECLARE @r TABLE (c1 BIGINT, c2 BIGINT, c3 INT, c4 DATE, c5 VARCHAR(20), c6 INT, c7 VARCHAR(10), c8 INT, c9 DATETIME2, c10 NVARCHAR(300),
                  c11 DATETIME2, c12 DATETIME2, c13 INT, c14 INT, c15 INT, c16 DECIMAL(5,2), c17 BIT, c18 INT, c19 INT, c20 INT, c21 INT, c22 BIT, c23 BIT, c24 VARCHAR(20));
DECLARE @set TABLE (DeviceId INT, SerialNumber VARCHAR(60), DeviceName NVARCHAR(100), BranchId INT, KeyUse VARCHAR(6), CleanDays INT, OutOnLastPct DECIMAL(5,2),
                    OutOnFirstPct DECIMAL(5,2), Trusted BIT, Followed BIT, MeasuredUtc DATETIME2, SetBy NVARCHAR(150), SetUtc DATETIME2);
DECLARE @x TABLE (c1 INT);
EXEC #s131t_Settings;
EXEC #s131t_Seed 'EA0,ALI,DBL,PB';
EXEC #s131t_On @Codes = 'DBL';
DECLARE @EA0 INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP EA0'), @ALI INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP ALI'),
        @DBL INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP DBL'), @PB INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 PP PB');
DECLARE @raw0040 BIGINT = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @EA0 AND PunchTimeUtc = '2026-11-11 00:40'),
        @rawAli BIGINT = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @ALI AND PunchTimeUtc = '2026-11-24 00:16'),
        @rawPB BIGINT = (SELECT RawLogId FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @PB AND PunchTimeUtc = '2026-11-01 00:40'),
        @check BIGINT = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @DBL AND [Type] = 'PunchCheck'),
        @missing BIGINT = (SELECT TOP 1 AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @EA0 AND [Type] = 'MissingPunch'),
        @att11 BIGINT = (SELECT AttendanceId FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @EA0 AND WorkDate = '2026-11-11');
/* somebody who manages no branch and does not see every branch */
INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.pp.outsider', N'x', 1);
DECLARE @Out INT = (SELECT UserId FROM security.[USER] WHERE Username = N'qa3.pp.outsider');
/* the days entered by hand (before October is paid): EA0's 10th (with a correction request waiting), Ali's 24th, PB's 31 Oct */
EXEC attendance.usp_Attendance_ManualUpsert @EmployeeId = @EA0, @WorkDate = '2026-11-10', @FirstInUtc = '2026-11-10 15:00', @LastOutUtc = '2026-11-10 23:00', @Quiet = 1;
EXEC attendance.usp_Attendance_ManualUpsert @EmployeeId = @ALI, @WorkDate = '2026-11-24', @FirstInUtc = '2026-11-24 06:49', @LastOutUtc = '2026-11-24 23:59', @Quiet = 1;
EXEC attendance.usp_Attendance_ManualUpsert @EmployeeId = @PB, @WorkDate = '2026-10-31', @FirstInUtc = '2026-10-31 15:00', @LastOutUtc = '2026-10-31 23:59', @Quiet = 1;
DECLARE @att10 BIGINT = (SELECT AttendanceId FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @EA0 AND WorkDate = '2026-11-10'),
        @att31 BIGINT = (SELECT AttendanceId FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @PB AND WorkDate = '2026-10-31');
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, PrimaryCurrency, CreatedByUserId, RunType, [Status])
VALUES ('2026-10', '2026-10-01', '2026-10-31', 'USD', @Hr, 'Primary', 'Approved');
INSERT INTO payroll.PAYSLIP (PayrollRunId, EmployeeId, EmployeeName) VALUES (SCOPE_IDENTITY(), @PB, N'QA3 PP PB');
DECLARE @logBefore INT = (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT_LOG), @placedBefore INT = (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT);

/* placing a punch */
SET @k += 1; SET @msg = NULL; SET @want = N'Role must be IN, OUT, SKIP or empty.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @EA0, @RawLogId = @raw0040, @WorkDate = '2026-11-10', @Role = 'XX'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'Place: an unknown role', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'Employee not found.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = -1, @RawLogId = @raw0040, @WorkDate = '2026-11-10', @Role = 'OUT'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'Place: an unknown person', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'This punch is not this person''s.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @EA0, @RawLogId = @rawAli, @WorkDate = '2026-11-23', @Role = 'OUT'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'Place: another person''s punch', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'This punch can count only on its own day or the day before.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @EA0, @RawLogId = @raw0040, @WorkDate = '2026-11-09', @Role = 'OUT'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'Place: two days before', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'You can only change the punches of the branches you manage.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Out, @EmployeeId = @EA0, @RawLogId = @raw0040, @WorkDate = '2026-11-11', @Role = 'IN'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'Place: a caller outside the branch', @want, @msg);
SET @k += 1; SET @msg = NULL;
SET @want = N'Tue 10 Nov was entered by hand. Give it back to the machine first ' + NCHAR(8212) + N' or choose ''Give 10 Nov back and make 00:40 its time out''.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @EA0, @RawLogId = @raw0040, @WorkDate = '2026-11-10', @Role = 'OUT'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'Place: the time out of a manual day', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'Tue 10 Nov was entered by hand. Give it back to the machine first.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @EA0, @RawLogId = @raw0040, @WorkDate = '2026-11-10', @Role = NULL; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'Place: kept on a manual day', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'Tue 24 Nov was entered by hand. Give it back to the machine first.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @ALI, @RawLogId = @rawAli, @WorkDate = '2026-11-23', @Role = 'OUT'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'Place: off a manual day', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'Sat 31 Oct is paid: it cannot be given back to the machine. Raise a payroll adjustment instead.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @PB, @RawLogId = @rawPB, @WorkDate = '2026-10-31', @Role = 'OUT', @GiveBackManualDay = 1;
END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'Place: give back a paid manual day', @want, @msg);
INSERT INTO attendance.ATTENDANCE_CORRECTION (AttendanceId, RequestedBy, NewLastOutUtc, Reason, ApprovalStatus) VALUES (@att10, @Hr, '2026-11-10 22:00', N'QA3 PP pending', 'Pending');
SET @k += 1; SET @msg = NULL; SET @want = N'A correction request for this day is waiting: decide it first.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_Place @CallerUserId = @Hr, @EmployeeId = @EA0, @RawLogId = @raw0040, @WorkDate = '2026-11-10', @Role = 'OUT', @GiveBackManualDay = 1;
END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'Place: give back a day with a correction waiting', @want, @msg);
/* taking a placement back */
SET @k += 1; SET @msg = NULL; SET @want = N'This punch has no placement to take back.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_TakeBack @CallerUserId = @Hr, @EmployeeId = @EA0, @RawLogId = @raw0040; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'TakeBack: nothing placed', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'This punch is not this person''s.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_TakeBack @CallerUserId = @Hr, @EmployeeId = @EA0, @RawLogId = @rawAli; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'TakeBack: another person''s punch', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'You can only change the punches of the branches you manage.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_TakeBack @CallerUserId = @Out, @EmployeeId = @EA0, @RawLogId = @raw0040; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'TakeBack: a caller outside the branch', @want, @msg);
/* giving a manual day back */
SET @k += 1; SET @msg = NULL; SET @want = N'A correction request for this day is waiting: decide it first.';
BEGIN TRY EXEC attendance.usp_Attendance_GiveBackDay @CallerUserId = @Hr, @AttendanceId = @att10; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'GiveBackDay: a correction waiting', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'Sat 31 Oct is paid: it cannot be given back to the machine. Raise a payroll adjustment instead.';
BEGIN TRY EXEC attendance.usp_Attendance_GiveBackDay @CallerUserId = @Hr, @AttendanceId = @att31; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'GiveBackDay: a paid day', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'This day was not entered by hand: the machine already reads its punches.';
BEGIN TRY EXEC attendance.usp_Attendance_GiveBackDay @CallerUserId = @Hr, @AttendanceId = @att11; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'GiveBackDay: a day the machine reads', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'Attendance record not found.';
BEGIN TRY EXEC attendance.usp_Attendance_GiveBackDay @CallerUserId = @Hr, @AttendanceId = -1; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'GiveBackDay: no such day', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'You can only change the punches of the branches you manage.';
BEGIN TRY EXEC attendance.usp_Attendance_GiveBackDay @CallerUserId = @Out, @AttendanceId = @att10; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'GiveBackDay: a caller outside the branch', @want, @msg);
/* deciding a punch check */
SET @k += 1; SET @msg = NULL; SET @want = N'Decision must be Worked or ShiftOnly.';
BEGIN TRY INSERT INTO @r EXEC attendance.usp_PunchCheck_Decide @CallerUserId = @Hr, @AnomalyId = @check, @Decision = 'Excused'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'Decide: an unknown decision', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'Punch check not found.';
BEGIN TRY INSERT INTO @r EXEC attendance.usp_PunchCheck_Decide @CallerUserId = @Hr, @AnomalyId = @missing, @Decision = 'Worked'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'Decide: a missing punch is not a check', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'You can only change the punches of the branches you manage.';
BEGIN TRY INSERT INTO @r EXEC attendance.usp_PunchCheck_Decide @CallerUserId = @Out, @AnomalyId = @check, @Decision = 'Worked'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'Decide: a caller outside the branch', @want, @msg);
/* reading */
SET @k += 1; SET @msg = NULL; SET @want = N'You can only see the punches of the branches you manage.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_GetDay @EmployeeId = @EA0, @WorkDate = '2026-11-10', @CallerUserId = @Out; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'GetDay: a caller outside the branch', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'Employee not found.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_GetDay @EmployeeId = -1, @WorkDate = '2026-11-10'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'GetDay: an unknown person', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'You can only see the punches of the branches you manage.';
BEGIN TRY EXEC attendance.usp_PunchPlacement_GetLog @CallerUserId = @Out, @EmployeeId = @EA0, @From = '2026-11-01', @To = '2026-11-30'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'GetLog: a caller outside the branch', @want, @msg);
SET @want = N'Choose the first and the last day of the period (the last on or after the first).';
SET @k += 1; SET @msg = NULL;
BEGIN TRY EXEC attendance.usp_PunchPlacement_GetLog @CallerUserId = @Hr, @EmployeeId = @EA0, @From = '2026-11-30', @To = '2026-11-01'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'GetLog: the period backwards', @want, @msg);
SET @k += 1; SET @msg = NULL;
BEGIN TRY EXEC attendance.usp_PunchCheck_GetList @CallerUserId = @Hr, @From = '2026-11-30', @To = '2026-11-01'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'PunchCheck_GetList: the period backwards', @want, @msg);
SET @k += 1; SET @msg = NULL;
BEGIN TRY EXEC attendance.usp_PunchPlacement_AutoRange @From = '2026-11-30', @To = NULL, @DryRun = 1; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'AutoRange: no last day', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'WorkDate is required.';
BEGIN TRY EXEC attendance.usp_Attendance_ReprocessDays @Quiet = 1; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'ReprocessDays: no day', @want, @msg);
/* terminal keys */
SET @k += 1; SET @msg = NULL; SET @want = N'Key use must be Auto, Trust or Ignore.';
BEGIN TRY INSERT INTO @set EXEC attendance.usp_DevicePunchKeys_Set @CallerUserId = @Hr, @DeviceId = -1, @KeyUse = 'Always'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'DevicePunchKeys_Set: an unknown use', @want, @msg);
SET @k += 1; SET @msg = NULL; SET @want = N'Device not found.';
BEGIN TRY INSERT INTO @set EXEC attendance.usp_DevicePunchKeys_Set @CallerUserId = @Hr, @DeviceId = -1, @KeyUse = 'Trust'; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
INSERT INTO @got VALUES (@k, N'DevicePunchKeys_Set: an unknown terminal', @want, @msg);

DECLARE @bad NVARCHAR(400);
DECLARE b CURSOR LOCAL FAST_FORWARD FOR SELECT CONCAT(What, N': got ', ISNULL(Got, N'(accepted)')) FROM @got WHERE Got IS NULL OR Got <> Want ORDER BY K;
OPEN b; FETCH NEXT FROM b INTO @bad;
WHILE @@FETCH_STATUS = 0 BEGIN SET @fails += 1; RAISERROR('14 refusals: %s', 16, 1, @bad); FETCH NEXT FROM b INTO @bad; END
CLOSE b; DEALLOCATE b;
IF XACT_STATE() <> 1
   OR (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT_LOG) <> @logBefore OR (SELECT COUNT(*) FROM attendance.PUNCH_PLACEMENT) <> @placedBefore
   OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE AttendanceId IN (@att10, @att31) AND IsManual = 0)
   OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId = @check AND Decision IS NOT NULL)
   OR EXISTS (SELECT 1 FROM attendance.MANUAL_DAY_RELEASE WHERE EmployeeId IN (@EA0, @ALI, @PB))
    BEGIN SET @fails += 1; RAISERROR('14 refusals: a refusal wrote something, or left the transaction unusable.', 16, 1); END
/* the two records kept for good refuse a change (last, each in a transaction of its own: a trigger's error dooms it) */
INSERT INTO attendance.PUNCH_PLACEMENT_LOG (EmployeeId, PunchTimeUtc, RawLogId, [Action], OldWorkDate, NewWorkDate, OldRole, NewRole, Reason, RunId, ByUserId)
VALUES (@EA0, '2026-11-11 00:40', @raw0040, 'Placed', NULL, '2026-11-10', NULL, 'OUT', N'QA3 PP', NULL, @Hr);
SET @msg = NULL;
BEGIN TRY UPDATE attendance.PUNCH_PLACEMENT_LOG SET Reason = N'QA3 PP changed' WHERE EmployeeId = @EA0; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> N'The record of punch placements is kept for good: its rows are never changed or deleted.'
    BEGIN SET @fails += 1; RAISERROR('14 refusals: a row of the placement log could be changed (%s).', 16, 1, @msg); END
IF @@TRANCOUNT > 0 ROLLBACK;
BEGIN TRAN;
INSERT INTO attendance.MANUAL_DAY_RELEASE (AttendanceId, EmployeeId, WorkDate, WorkedMinutes, Note) VALUES (-1, -1, '2026-11-10', 450, N'QA3 PP');
SET @msg = NULL;
BEGIN TRY DELETE FROM attendance.MANUAL_DAY_RELEASE WHERE EmployeeId = -1; END TRY BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@msg, N'') <> N'The record of days given back to the machine is kept for good: its rows are never changed or deleted.'
    BEGIN SET @fails += 1; RAISERROR('14 refusals: a row of the days given back could be deleted (%s).', 16, 1, @msg); END
IF @@TRANCOUNT > 0 ROLLBACK;
IF @fails = 0 PRINT 'ok 14_punch_placement_refusals';
GO

/* ======================================== idempotence: every block of 131 is in place exactly once ======================================== */
/* (run after 131 was applied twice: a second run inserts nothing; 125's two blocks of usp_Anomaly_Decide are kept, trap 34;
   the day rule no longer carries 117's phrase, so a re-run of 124 stops at its guard instead of putting its body back, trap 49) */
DECLARE @bad NVARCHAR(2000) = NULL;
SELECT @bad = STRING_AGG(CONCAT(x.Obj, N' "', x.Marker, N'" ', x.N, N' time(s)'), N'; ')
FROM (SELECT v.Obj, v.Marker, v.Want,
             (DATALENGTH(ISNULL(OBJECT_DEFINITION(OBJECT_ID(v.Obj)), N'')) - DATALENGTH(REPLACE(ISNULL(OBJECT_DEFINITION(OBJECT_ID(v.Obj)), N''), v.Marker, N'')))
             / DATALENGTH(v.Marker) AS N
      FROM (VALUES (N'attendance.fn_AttributedWorkDate', N'script 131 (punch placement)', 1),
                   (N'attendance.usp_Anomaly_Decide', N'script 131 (punch check)', 1),
                   (N'attendance.usp_Anomaly_Decide', N'script 125 (late arrival on a lone punch)', 1),
                   (N'attendance.usp_Anomaly_Decide', N'script 125 (lone punch)', 1),
                   (N'attendance.usp_Correction_Create', N'script 131 (out the next morning)', 1),
                   (N'attendance.usp_DayReport_Create', N'script 131 (report: out the next morning)', 1),
                   (N'attendance.usp_DayReport_Create', N'script 131 (out the next morning)', 0),   -- the earlier block, replaced
                   (N'attendance.fn_RosterRebuild_Plan', N'script 131 (punch placement)', 1),
                   (N'attendance.fn_RosterRebuild_AttributionGaps', N'script 131 (punch placement)', 1),
                   (N'attendance.usp_Attendance_ComputeDay', N'IN FORCE ON THAT DAY', 0)) v (Obj, Marker, Want)) x
WHERE x.N <> x.Want;
IF @bad IS NOT NULL
   OR CHARINDEX(N'script 131', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_Attendance_ComputeDay')), N'')) = 0
   OR CHARINDEX(N'script 131', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_Attendance_SyncAnomalies')), N'')) = 0
   OR CHARINDEX(N'IsExempt', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_Attendance_ComputeDay')), N'')) = 0
   OR CHARINDEX(N'TerminationDate', ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_Attendance_ComputeDay')), N'')) = 0
   OR NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_AttAnomaly_Type' AND parent_object_id = OBJECT_ID('attendance.ATTENDANCE_ANOMALY')
                    AND definition LIKE N'%''PunchCheck''%')
   OR (SELECT COUNT(*) FROM core.SETTING WHERE SettingKey IN ('PunchAutoFrom', 'PunchAutoBefore', 'PunchLongDayHours', 'PunchRepeatMinutes')) <> 4
   OR OBJECT_ID('attendance.tr_PunchPlacementLog_KeepForever') IS NULL OR OBJECT_ID('attendance.tr_ManualDayRelease_KeepForever') IS NULL
   OR OBJECTPROPERTY(OBJECT_ID('attendance.fn_DayPunchRoles'), 'IsTableFunction') <> 1 OR OBJECTPROPERTY(OBJECT_ID('attendance.fn_DayPunchRoles'), 'IsInlineFunction') <> 0
BEGIN
    SET @bad = ISNULL(@bad, N'(the day rule, the anomaly rows, the constraint, the settings, the triggers or fn_DayPunchRoles)');
    RAISERROR(N'14 idempotence: script 131 is not in place exactly once: %s', 16, 1, @bad);
END
ELSE PRINT 'ok 14_punch_placement_idempotence';
GO

/* MANUAL TWO-SESSION CHECK (concurrency; run on a stand-in, never on live data). Two sqlcmd sessions:
     session A:  BEGIN TRAN; EXEC sp_getapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockMode = 'Exclusive',
                 @LockOwner = 'Session', @LockTimeout = 0;   -- then wait 30 s before ROLLBACK and sp_releaseapplock
     session B (started while A waits):  EXEC attendance.usp_PunchPlacement_Place @CallerUserId = <owner>, @EmployeeId = <E>,
                 @RawLogId = <a punch>, @WorkDate = <its day>, @Role = 'OUT';
   B waits 15 s and is refused with 'Attendance is being processed; try again in a moment.'; no PUNCH_PLACEMENT or
   PUNCH_PLACEMENT_LOG row is written. The same for _TakeBack, usp_Attendance_GiveBackDay, usp_PunchCheck_Decide and
   usp_PunchPlacement_AutoRange; usp_Attendance_ProcessPunches answers EmployeeDaysProcessed 0 instead (as the processor).
   And the other way round: session A runs EXEC attendance.usp_Attendance_ReprocessDays @From = '2026-11-01', @To =
   '2026-11-30' on a copy with many people (tens of seconds); session B, started meanwhile, places a punch or runs
   usp_Attendance_ProcessPunches: B answers within a few seconds (the lock is taken again for each person and each day),
   never with the 15-second refusal. */
