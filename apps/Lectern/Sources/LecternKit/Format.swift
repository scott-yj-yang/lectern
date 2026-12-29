import Foundation

/// Human-readable durations, sizes and progress, worded like the approved mockups.
public enum Format {

    /// 45 → "45 s", 840 → "14 min", 4262 → "1 h 11 min", 7200 → "2 h".
    public static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0 s" }
        if seconds < 59.5 { return "\(Int(seconds.rounded())) s" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    /// 8100 → "≈ 2 h 15 min left".
    public static func eta(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "" }
        if seconds < 60 { return "less than a minute left" }
        return "≈ \(duration(seconds)) left"
    }

    /// Player clock: 178.2 → "2:58", 4262 → "1:11:02".
    public static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Playback speed: 1.25 → "1.25×", 1 → "1×".
    public static func speed(_ rate: Float) -> String {
        String(format: "%.2f", rate).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression) + "×"
    }

    /// Table cells: 4233 → "1 h 11 m", 844 → "14 m".
    public static func compact(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 30 else { return "< 1 m" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(minutes) m" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) m"
    }

    /// A rendered chapter's length: 522 → "8.7 min"; an hour or more like `duration` ("1 h 11 min").
    public static func minutes(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0 min" }
        if seconds >= 3_600 { return duration(seconds) }
        return String(format: "%.1f min", seconds / 60)
    }

    /// 0.41 → "41%" (floored, so 100% only when finished).
    public static func percent(_ fraction: Double) -> String {
        guard fraction.isFinite else { return "0%" }
        let clamped = min(1, max(0, fraction))
        return "\(Int((clamped * 100 + 1e-6).rounded(.down)))%"
    }

    /// 18_400_000 → "18.4 MB" (decimal units, as Finder shows file sizes).
    public static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    /// 60584 → "60,584".
    public static func count(_ n: Int) -> String {
        n.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    /// 72.7 → "72.7 GB", 41.0 → "41 GB".
    public static func gb(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() { return "\(Int(rounded)) GB" }
        return String(format: "%.1f GB", rounded)
    }

    /// Menu bar label: 72.7 → "72 GB".
    public static func gbWhole(_ value: Double) -> String { "\(Int(value.rounded(.down))) GB" }

    /// 840 → "14 min ago".
    public static func ago(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "" }
        if seconds < 90 { return "\(Int(seconds.rounded())) s ago" }
        if seconds < 5400 { return "\(Int((seconds / 60).rounded())) min ago" }
        let hours = (seconds / 360).rounded() / 10
        return hours == hours.rounded() ? "\(Int(hours)) h ago" : String(format: "%.1f h ago", hours)
    }

    /// Installed RAM as Apple labels it (GiB): 137,438,953,472 bytes → "128 GB".
    public static func installedMemory(bytes: UInt64) -> String {
        "\(Int((Double(bytes) / 1_073_741_824).rounded())) GB"
    }

    /// Unix time → "9:41 PM" in the user's locale.
    public static func time(_ epoch: Double, calendar: Calendar = .current, locale: Locale = .current) -> String {
        Date(timeIntervalSince1970: epoch).formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale,
                                                                      calendar: calendar, timeZone: calendar.timeZone))
    }

    /// When something happened, relative to `now`: "Today 08:35", "Yesterday 21:10", "Mon 08:35"
    /// (this week), "2 Nov 08:35" (this year), "2 Dec 2025" (in the locale's order and clock).
    public static func when(_ epoch: Double, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let date = Date(timeIntervalSince1970: epoch)
        let zone = calendar.timeZone
        let time = Self.time(epoch, calendar: calendar, locale: locale)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? .max
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: zone)
        switch days {
        case 0: return "Today \(time)"
        case 1: return "Yesterday \(time)"
        case 2..<7: return "\(date.formatted(style.weekday(.abbreviated))) \(time)"
        default:
            if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
                return "\(date.formatted(style.month(.abbreviated).day())) \(time)"
            }
            return date.formatted(style.year().month(.abbreviated).day())
        }
    }
}

/// "Unload Drama 3 when idle for" choices — the same as the old PyObjC menu.
public struct IdleChoice: Sendable, Hashable, Identifiable {
    public var seconds: Int
    public var label: String
    public var id: Int { seconds }

    public static let all: [IdleChoice] = [
        IdleChoice(seconds: 300, label: "5 min"), IdleChoice(seconds: 900, label: "15 min"),
        IdleChoice(seconds: 1800, label: "30 min"), IdleChoice(seconds: 3600, label: "1 h"),
        IdleChoice(seconds: 7200, label: "2 h"), IdleChoice(seconds: 0, label: "Never"),
    ]

    /// All of them, and in its place among them a time that was set in another way.
    public static func choices(current seconds: Int) -> [IdleChoice] {
        guard !all.contains(where: { $0.seconds == seconds }) else { return all }
        var choices = all
        let place = choices.firstIndex { $0.seconds == 0 || $0.seconds > seconds } ?? choices.endIndex
        choices.insert(IdleChoice(seconds: seconds, label: Format.duration(Double(seconds))), at: place)
        return choices
    }
}
