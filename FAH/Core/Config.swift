import SwiftUI
import CryptoKit
import Network

enum Config {
    static let site = "https://formationathome.com"
    static let api = site + "/wp-json/fahapp/v1/"
    static let siteHost = "formationathome.com"
    /// "hakimx" تجعل إضافة fath-core تعرض الصفحات بنمط التطبيق (نفس سلوك تطبيق الأندرويد)
    static let uaSuffix = "hakimx FAHApp/1"
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS like Mac OS X) Mobile/15E148 " + uaSuffix
    static let coursesURL = site + "/user-page/?profiletab=cours-activated"
    static let deleteAccountURL = site + "/delete-account/"
    static let whatsapp = "https://wa.me/212694777159"
    /// مدة الاحتفاظ بالفيديو المحمّل: 6 أسابيع
    static let keepSeconds: Int64 = 42 * 24 * 3600

    static var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
    }
}

extension Color {
    static let fahBlue = Color(red: 0x41 / 255, green: 0x69 / 255, blue: 0xE1 / 255)
    static let fahDeep = Color(red: 0x27 / 255, green: 0x40 / 255, blue: 0x8B / 255)
    static let fahCyan = Color(red: 0x5B / 255, green: 0x8C / 255, blue: 0xFF / 255)
    static let fahGold = Color(red: 1, green: 0xD7 / 255, blue: 0x6A / 255)
    static let fahBg = Color(red: 0xEE / 255, green: 0xF2 / 255, blue: 0xFD / 255)
    static let fahRed = Color(red: 0xE5 / 255, green: 0x48 / 255, blue: 0x4D / 255)
    static let fahGreen = Color(red: 0x17 / 255, green: 0xA6 / 255, blue: 0x73 / 255)
}

func sha256(_ s: String) -> String {
    SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// توحيد الرابط (بدون # وبدون / في النهاية) لاستعماله كمفتاح
func normalizeUrl(_ s: String) -> String {
    var u = s
    if let i = u.firstIndex(of: "#") { u = String(u[..<i]) }
    u = u.replacingOccurrences(of: "://www.", with: "://")
    while u.hasSuffix("/") { u.removeLast() }
    return u.lowercased()
}

func youtubeId(_ url: String) -> String? {
    let pattern = #"(?:youtu\.be/|youtube(?:-nocookie)?\.com/(?:embed/|watch\?(?:.*&)?v=|shorts/|live/))([A-Za-z0-9_-]{11})"#
    guard let re = try? NSRegularExpression(pattern: pattern),
          let m = re.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)),
          let r = Range(m.range(at: 1), in: url) else { return nil }
    return String(url[r])
}

func stripHTML(_ s: String) -> String {
    var t = s.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
    t = t.replacingOccurrences(of: "</p>", with: "\n")
    t = t.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    let ents = ["&nbsp;": " ", "&amp;": "&", "&quot;": "\"", "&#039;": "'", "&lt;": "<", "&gt;": ">", "&rsquo;": "’", "&laquo;": "«", "&raquo;": "»"]
    for (k, v) in ents { t = t.replacingOccurrences(of: k, with: v) }
    return t.trimmingCharacters(in: .whitespacesAndNewlines)
}

func formatSize(_ b: Int64) -> String {
    let units = ["بايت", "ك.ب", "م.ب", "ج.ب"]
    var v = Double(max(0, b)), i = 0
    while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
    let n = i == 0 || v >= 100 ? String(Int(v.rounded())) : String(format: "%.1f", v)
    return n + " " + units[i]
}

func relativeDate(_ ts: Int64) -> String {
    guard ts > 0 else { return "" }
    let f = RelativeDateTimeFormatter()
    f.locale = Locale(identifier: "ar")
    f.unitsStyle = .short
    return f.localizedString(for: Date(timeIntervalSince1970: TimeInterval(ts)), relativeTo: Date())
}

/// حالة الاتصال بالإنترنت
final class Net: ObservableObject {
    static let shared = Net()
    @Published private(set) var isOnline = true
    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] p in
            DispatchQueue.main.async { self?.isOnline = p.status == .satisfied }
        }
        monitor.start(queue: DispatchQueue(label: "fah.net"))
    }
}

/// مجلدات التخزين المحمي داخل التطبيق (غير مرئية لتطبيق "الملفات" ولا تُنسخ احتياطياً)
enum Storage {
    static func dir(_ name: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var u = base.appendingPathComponent(name, isDirectory: true)
        if !FileManager.default.fileExists(atPath: u.path) {
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            var v = URLResourceValues()
            v.isExcludedFromBackup = true
            try? u.setResourceValues(v)
        }
        return u
    }

    static func protect(_ url: URL) {
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        var u = url
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? u.setResourceValues(v)
    }

    static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        protect(url)
    }

    static func size(of dir: URL) -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}
