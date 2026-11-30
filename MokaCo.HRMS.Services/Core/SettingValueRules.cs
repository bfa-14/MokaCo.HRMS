using System.Globalization;

namespace MokaCo.HRMS.Services.Core;

/// <summary>
/// Settings whose value has a FORMAT the code depends on. A value the reader cannot parse is not a typo
/// but a switched-off rule: LeaveCarryOverExpiresOn = "31/03" made the carry-over expiry expire nothing,
/// silently (QA3, LEV-6). Refused at the door with a sentence instead.
/// </summary>
public static class SettingValueRules
{
    public const string CarryOverExpiresOnKey = "LeaveCarryOverExpiresOn";

    /// <summary>
    /// The month (yyyy-MM) from which an undecided day that is not on the roster blocks payroll (script 108).
    /// attendance.fn_PayrollReadiness reads an unreadable value as "never blocks": a typo would switch the
    /// gate off without a word.
    /// </summary>
    public const string OffRosterBlocksPayrollFromKey = "OffRosterBlocksPayrollFrom";

    /* Script 131, punches on the right day. The procedures read an unreadable value as their default (PunchAutoFrom as
       "off"), so a typo would switch the rule off or change it without a word; the bounds keep each one meaningful: a
       long-day margin of 0 would check every day, a repeat window of an hour would drop real punches. */

    /// <summary>The first work date the automatic placement, the trusted keys and the punch checks apply to (yyyy-MM-dd; empty = off).</summary>
    public const string PunchAutoFromKey = "PunchAutoFrom";

    /// <summary>A first punch earlier than this (HH:mm) may be the day before's time out.</summary>
    public const string PunchAutoBeforeKey = "PunchAutoBefore";

    /// <summary>A stretch longer than its shift by more than this many hours (1-12) is checked.</summary>
    public const string PunchLongDayHoursKey = "PunchLongDayHours";

    /// <summary>A second press this many minutes (0-60, 0 = off) after the previous one, leaving a punch unpaired, is set aside.</summary>
    public const string PunchRepeatMinutesKey = "PunchRepeatMinutes";

    /// <summary>The refusal for this value of this key, or null when it is acceptable.</summary>
    public static string? Problem(string key, string? value)
    {
        if (string.Equals(key, CarryOverExpiresOnKey, StringComparison.OrdinalIgnoreCase))
            return IsMonthDay(value)
                ? null
                : "The carry-over expiry date must be MM-DD, for example 03-31 (empty means carried days never expire).";

        if (string.Equals(key, OffRosterBlocksPayrollFromKey, StringComparison.OrdinalIgnoreCase))
            return IsYearMonth(value)
                ? null
                : "The month must be yyyy-MM, for example 2026-12 (empty means such days never block payroll).";

        if (string.Equals(key, PunchAutoFromKey, StringComparison.OrdinalIgnoreCase))
            return IsDate(value)
                ? null
                : "The date must be yyyy-MM-dd, for example 2026-12-01 (empty means punches are not placed or checked automatically).";

        if (string.Equals(key, PunchAutoBeforeKey, StringComparison.OrdinalIgnoreCase))
            return IsTimeOfDay(value) ? null : "The time must be HH:mm, for example 04:00.";

        if (string.Equals(key, PunchLongDayHoursKey, StringComparison.OrdinalIgnoreCase))
            return IsWhole(value, 1, 12) ? null : "The number of hours must be a whole number from 1 to 12.";

        if (string.Equals(key, PunchRepeatMinutesKey, StringComparison.OrdinalIgnoreCase))
            return IsWhole(value, 0, 60) ? null : "The number of minutes must be a whole number from 0 to 60 (0 counts every press).";

        return null;
    }

    /// <summary>Empty, or yyyy-MM-dd naming a real day of a year from 2000 on.</summary>
    private static bool IsDate(string? value)
    {
        var text = value?.Trim() ?? string.Empty;
        return text.Length == 0
               || (DateTime.TryParseExact(text, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var day)
                   && day.Year >= 2000);
    }

    /// <summary>HH:mm, 00:00 to 23:59 (never empty: the rule needs a time).</summary>
    private static bool IsTimeOfDay(string? value)
    {
        var text = value?.Trim() ?? string.Empty;
        return text.Length == 5 && text[2] == ':'
               && int.TryParse(text.AsSpan(0, 2), NumberStyles.None, CultureInfo.InvariantCulture, out var hour)
               && int.TryParse(text.AsSpan(3, 2), NumberStyles.None, CultureInfo.InvariantCulture, out var minute)
               && hour is >= 0 and <= 23 && minute is >= 0 and <= 59;
    }

    /// <summary>A whole number from <paramref name="min"/> to <paramref name="max"/> (never empty).</summary>
    private static bool IsWhole(string? value, int min, int max)
        => int.TryParse(value?.Trim(), NumberStyles.None, CultureInfo.InvariantCulture, out var n) && n >= min && n <= max;

    /// <summary>Empty, or yyyy-MM naming a real month of a year from 2000 on.</summary>
    private static bool IsYearMonth(string? value)
    {
        var text = value?.Trim() ?? string.Empty;
        if (text.Length == 0)
            return true;
        if (text.Length != 7 || text[4] != '-')
            return false;
        return int.TryParse(text.AsSpan(0, 4), NumberStyles.None, CultureInfo.InvariantCulture, out var year)
               && int.TryParse(text.AsSpan(5, 2), NumberStyles.None, CultureInfo.InvariantCulture, out var month)
               && year is >= 2000 and <= 9999 && month is >= 1 and <= 12;
    }

    /// <summary>Empty, or MM-DD naming a real day of the year; 02-29 counts (it means the last day of February).</summary>
    private static bool IsMonthDay(string? value)
    {
        var text = value?.Trim() ?? string.Empty;
        if (text.Length == 0)
            return true;
        if (text.Length != 5 || text[2] != '-')
            return false;
        if (!int.TryParse(text.AsSpan(0, 2), NumberStyles.None, CultureInfo.InvariantCulture, out var month)
            || !int.TryParse(text.AsSpan(3, 2), NumberStyles.None, CultureInfo.InvariantCulture, out var day))
            return false;
        return month is >= 1 and <= 12 && day >= 1 && day <= DateTime.DaysInMonth(2024, month);   // 2024: a leap year
    }
}
