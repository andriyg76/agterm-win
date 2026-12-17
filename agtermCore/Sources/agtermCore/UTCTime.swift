import Foundation

/// UTCTime formats a date in UTC from its Unix time alone, with no time zone or calendar in the way: a DateFormatter
/// on Windows wrote the local time with a `Z` (#752).
enum UTCTime {
    /// fields are year, month, day, hour, minute and second; Howard Hinnant's civil_from_days.
    static func fields(_ date: Date) -> [Int] {
        let (day, second) = Int(date.timeIntervalSince1970.rounded(.down)).quotientAndRemainder(dividingBy: 86400)
        let (days, seconds) = second < 0 ? (day - 1, second + 86400) : (day, second)
        let shifted = days + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthIndex = (5 * dayOfYear + 2) / 153
        let month = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
        return [yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, dayOfYear - (153 * monthIndex + 2) / 5 + 1,
                seconds / 3600, seconds % 3600 / 60, seconds % 60]
    }

    static func padded(_ value: Int, _ width: Int) -> String {
        String(repeating: "0", count: max(0, width - String(value).count)) + String(value)
    }

    /// compact is `yyyyMMddHHmmssZ`, the form of an authorized_keys `expiry-time`.
    static func compact(_ date: Date) -> String {
        zip(fields(date), [4, 2, 2, 2, 2, 2]).map { padded($0, $1) }.joined() + "Z"
    }

    /// iso8601 is `yyyy-MM-ddTHH:mm:ssZ`.
    static func iso8601(_ date: Date) -> String {
        let parts = zip(fields(date), [4, 2, 2, 2, 2, 2]).map { padded($0, $1) }
        return "\(parts[0])-\(parts[1])-\(parts[2])T\(parts[3]):\(parts[4]):\(parts[5])Z"
    }
}
