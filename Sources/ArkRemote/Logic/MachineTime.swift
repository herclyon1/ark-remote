import Foundation

// The machine's clock is Beijing (relay config.py SERVER_TZ = Asia/Shanghai): a receipt's at / sent are "%m-%d %H:%M"
// (modes.py:584-587), debug mode's end and the echo farm's 从 / 到 "%Y-%m-%d %H:%M" (modes.py:217, echofarm.py:355-357),
// all Beijing wall-clock strings with no zone. The page's own times (已寄出, 最后心跳, 体力读取) are the phone's clock —
// Tokyo for the user — so the machine's are converted here for display only (审查 B4: on one screen 「已寄出 10:00」 sat
// above 「09:00 发出 · 09:00 执行」). Every comparison (skip notes, the estop match, Beijing days) keeps the raw strings.

/// Thread-safe cache for POSIX DateFormatters keyed by format + timezone so hot rendering / receipt paths
/// do not construct a new ICU DateFormatter on every call.
private final class FormatterCache: @unchecked Sendable {
    static let shared = FormatterCache()
    private let lock = NSLock()
    private var cache: [String: DateFormatter] = [:]

    func string(from date: Date, format: String, zone: TimeZone) -> String {
        lock.lock()
        defer { lock.unlock() }
        return formatter(format, zone).string(from: date)
    }

    func date(from string: String, format: String, zone: TimeZone) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return formatter(format, zone).date(from: string)
    }

    private func formatter(_ format: String, _ zone: TimeZone) -> DateFormatter {
        let key = "\(format)|\(zone.identifier)|\(zone.secondsFromGMT())"
        if let f = cache[key] { return f }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = format
        cache[key] = f
        return f
    }
}

/// The machine's zone (relay config.py SERVER_TZ), with fixed UTC+8 fallback if tzdata lacks the identifier.
let machineZone: TimeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!

func formatMachineDate(_ date: Date, format: String) -> String {
    FormatterCache.shared.string(from: date, format: format, zone: machineZone)
}

func formatLocalDate(_ date: Date, format: String) -> String {
    FormatterCache.shared.string(from: date, format: format, zone: TimeZone.current)
}

/// "yyyy-MM-dd HH:mm" on the machine's clock → that moment; nil when unreadable.
func machineDate(full s: String) -> Date? {
    FormatterCache.shared.date(from: s.trimmingCharacters(in: .whitespaces), format: "yyyy-MM-dd HH:mm", zone: machineZone)
}

/// "MM-dd HH:mm" on the machine's clock (a receipt: no year) → that moment. The year is the machine's current one, or the
/// one before when that would put it more than a day ahead (a December receipt read in January) or when a Feb-29 receipt
/// is read in a non-leap year; nil when unreadable.
func machineDate(stamp s: String) -> Date? {
    let trimmed = s.trimmingCharacters(in: .whitespaces)
    let yearStr = formatMachineDate(Date(), format: "yyyy")
    guard let y = Int(yearStr) else { return nil }
    if let d = machineDate(full: "\(y)-\(trimmed)") {
        if d.timeIntervalSinceNow > 86400, let prev = machineDate(full: "\(y - 1)-\(trimmed)") { return prev }
        return d
    }
    // Non-leap year reading a Feb 29 receipt (e.g. from the preceding leap year).
    if trimmed.hasPrefix("02-29") {
        for back in 1...4 {
            if let prev = machineDate(full: "\(y - back)-\(trimmed)") { return prev }
        }
    }
    return nil
}

/// A machine "MM-dd HH:mm" as the phone's "MM-dd HH:mm"; an unreadable one as given.
func phoneStamp(fromMachine s: String) -> String {
    guard let d = machineDate(stamp: s) else { return s }
    return formatLocalDate(d, format: "MM-dd HH:mm")
}

/// A machine "yyyy-MM-dd HH:mm" as the phone's "HH:mm" (localClockWithDay); an unreadable one as given.
func localClock(fromMachineFull s: String) -> String {
    guard let d = machineDate(full: s) else { return s }
    return localClockWithDay(d)
}

/// The phone's "HH:mm", with the day in front when it is not today: 「昨天 23:10」 / 「明天 08:30」 / 「10月3日 08:30」
/// (审查 C2: a bare 「最后心跳 22:34」 read the next morning does not say which day).
func localClockWithDay(_ d: Date) -> String {
    let cal = Calendar.current
    let hm = formatLocalDate(d, format: "HH:mm")
    if cal.isDateInToday(d) { return hm }
    if cal.isDateInYesterday(d) { return "昨天 \(hm)" }
    if cal.isDateInTomorrow(d) { return "明天 \(hm)" }
    let c = cal.dateComponents([.month, .day], from: d)
    return "\(c.month ?? 0)月\(c.day ?? 0)日 \(hm)"
}

/// The machine's clock now, "HH:mm": an "HH:MM" the relay is sent is read on that clock (echofarm.py resolve_until).
func machineNowHHMM() -> String {
    formatMachineDate(Date(), format: "HH:mm")
}

/// `now` on the machine's clock, "HH:mm" (machineNowHHMM with the moment given, for tests).
func machineHHMM(_ now: Date) -> String {
    formatMachineDate(now, format: "HH:mm")
}

/// The moment the machine's clock reads `hhmm` on its own day of `now`, `days` days later; nil when `hhmm` is unreadable.
/// A shift's time is a machine "HH:MM" (plan.py), so its next run is today's or tomorrow's on that clock.
func machineMoment(_ hhmm: String, days: Int = 0, now: Date = Date()) -> Date? {
    let day = formatMachineDate(now, format: "yyyy-MM-dd")
    guard let d = machineDate(full: "\(day) \(hhmm)") else { return nil }
    return d.addingTimeInterval(TimeInterval(days) * 86400)
}

/// The phone's "HH:mm" with the day always said: 「今天 22:30」 / 「明天 10:00」 / 「昨天 23:10」, else 「10月3日 08:30」. For a
/// time that has to say which day it is (Clock's alarm list says 「Tomorrow」 for the next ring; HIG Writing: "Be clear").
func phoneDayClock(_ d: Date, now: Date = Date()) -> String {
    let cal = Calendar.current
    let hm = formatLocalDate(d, format: "HH:mm")
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: d)).day ?? 99
    switch days {
    case 0: return "今天 \(hm)"
    case 1: return "明天 \(hm)"
    case -1: return "昨天 \(hm)"
    default:
        let c = cal.dateComponents([.month, .day], from: d)
        return "\(c.month ?? 0)月\(c.day ?? 0)日 \(hm)"
    }
}

/// A machine "HH:MM" as the phone's "HH:mm" (no day); an unreadable one as given.
func phoneHHMM(fromMachine hhmm: String, now: Date = Date()) -> String {
    guard let d = machineMoment(hhmm, now: now) else { return hhmm }
    return formatLocalDate(d, format: "HH:mm")
}

/// A phone "HH:MM" as the machine's "HH:mm" (the inverse of phoneHHMM): the 刷声骸 time is picked on the phone's clock and
/// sent on the machine's, which echofarm.py resolve_until reads (a time not after its clock now is tomorrow's there).
/// The phone time is taken as the next one to come (today's when still ahead, else tomorrow's), so 00:30 picked at
/// 23:00 Tokyo is 23:30 on the machine, which is still ahead on its clock too. nil when unreadable.
func machineHHMM(fromPhone hhmm: String, now: Date = Date()) -> String? {
    let p = hhmm.split(separator: ":")
    guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]), (0...23).contains(h), (0...59).contains(m) else { return nil }
    let cal = Calendar.current
    guard var d = cal.date(bySettingHour: h, minute: m, second: 0, of: now) else { return nil }
    if d <= now { d = cal.date(byAdding: .day, value: 1, to: d) ?? d.addingTimeInterval(86400) }
    return machineHHMM(d)
}

/// `now` on the phone's clock, "HH:mm".
func phoneHHMM(_ now: Date) -> String {
    formatLocalDate(now, format: "HH:mm")
}
