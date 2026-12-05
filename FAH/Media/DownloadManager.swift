import Foundation

struct DownloadEntry: Codable, Identifiable, Hashable {
    enum Status: String, Codable { case queued, running, paused, done, failed }

    var key: String
    var title: String
    var course: String
    var post: Int
    var youtube: String
    var status: Status = .queued
    var bytes: Int64 = 0
    var total: Int64 = 0
    var error: String = ""
    var createdAt: Int64 = Int64(Date().timeIntervalSince1970)
    var completedAt: Int64 = 0
    var file: String = ""

    var id: String { key }
    var isDone: Bool { status == .done }
    var fraction: Double { total > 0 ? min(1, Double(bytes) / Double(total)) : 0 }
    var expiresAt: Int64 { completedAt > 0 ? completedAt + Config.keepSeconds : 0 }
    var daysLeft: Int {
        guard expiresAt > 0 else { return 0 }
        return max(0, Int((expiresAt - Int64(Date().timeIntervalSince1970)) / 86400))
    }
}

/// تحميل الفيديوهات للمشاهدة بدون إنترنت (يستمر التحميل حتى لو أُغلق التطبيق)
final class DownloadManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = DownloadManager()

    @Published private(set) var entries: [String: DownloadEntry] = [:]
    var backgroundCompletion: (() -> Void)?

    private let lock = NSLock()
    private let storeFile = Storage.dir("state").appendingPathComponent("downloads.json")
    private let videosDir = Storage.dir("videos")
    private let resumeDir = Storage.dir("resume")
    private var lastProgressSave = Date.distantPast
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: "com.formationathome.teacher.downloads")
        c.isDiscretionary = false
        c.sessionSendsLaunchEvents = true
        c.allowsCellularAccess = true
        c.httpMaximumConnectionsPerHost = 2
        c.timeoutIntervalForRequest = 120
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    private override init() {
        super.init()
        if let d = try? Data(contentsOf: storeFile), let e = try? JSONDecoder().decode([String: DownloadEntry].self, from: d) {
            entries = e
        }
        _ = session // إعادة الاتصال بالتحميلات الجارية في الخلفية
    }

    var sorted: [DownloadEntry] { entries.values.sorted { $0.createdAt > $1.createdAt } }
    var activeCount: Int { entries.values.filter { $0.status == .queued || $0.status == .running }.count }
    var totalSize: Int64 { Storage.size(of: videosDir) }

    func entry(_ key: String) -> DownloadEntry? { entries[key] }

    func fileURL(_ e: DownloadEntry) -> URL { videosDir.appendingPathComponent(e.file) }

    /* ---------- الحفظ ---------- */

    private func update(_ key: String, persist: Bool = true, _ change: @escaping (inout DownloadEntry) -> Void) {
        DispatchQueue.main.async {
            guard var e = self.entries[key] else { return }
            change(&e)
            self.entries[key] = e
            if persist { self.persist() }
        }
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(entries) { try? Storage.write(d, to: storeFile) }
    }

    /* ---------- الأوامر ---------- */

    func start(key: String, title: String, course: String, post: Int, youtube: String) {
        var e = entries[key] ?? DownloadEntry(key: key, title: title, course: course, post: post, youtube: youtube)
        if e.isDone { return }
        e.status = .queued
        e.error = ""
        entries[key] = e
        persist()
        Task { await begin(key) }
    }

    private func begin(_ key: String) async {
        do {
            let t = try await Api.shared.ticket(key)
            Session.shared.syncServerTime(t.server_time)
            guard let url = URL(string: t.url) else { throw ApiError(status: 500, code: "url", message: "رابط التحميل غير صالح.") }
            var req = URLRequest(url: url)
            for (k, v) in t.headers ?? [:] { req.setValue(v, forHTTPHeaderField: k) }
            if (t.mode ?? "proxy") == "proxy", let tok = Session.shared.token { req.setValue(tok, forHTTPHeaderField: "X-FAH-Token") }
            req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")

            let rfile = resumeFile(key)
            let task: URLSessionDownloadTask
            if let rd = try? Data(contentsOf: rfile) {
                try? FileManager.default.removeItem(at: rfile)
                task = session.downloadTask(withResumeData: rd)
            } else {
                task = session.downloadTask(with: req)
            }
            task.taskDescription = key
            let size = t.size ?? 0
            update(key) { $0.status = .running; if size > 0 { $0.total = size } }
            task.resume()
        } catch {
            let msg = error.localizedDescription
            update(key) { $0.status = .failed; $0.error = msg }
        }
    }

    private func resumeFile(_ key: String) -> URL { resumeDir.appendingPathComponent(String(sha256(key).prefix(32)) + ".resume") }

    private func withTask(_ key: String, _ body: @escaping (URLSessionTask) -> Void) {
        session.getAllTasks { tasks in tasks.filter { $0.taskDescription == key }.forEach(body) }
    }

    func pause(_ key: String) {
        entries[key]?.status = .paused
        persist()
        withTask(key) { t in
            (t as? URLSessionDownloadTask)?.cancel(byProducingResumeData: { data in
                if let data { try? data.write(to: self.resumeFile(key)) }
            })
        }
    }

    func resume(_ key: String) {
        guard entries[key] != nil else { return }
        entries[key]?.status = .queued
        entries[key]?.error = ""
        persist()
        Task { await begin(key) }
    }

    func delete(_ key: String) {
        withTask(key) { $0.cancel() }
        if let e = entries[key], !e.file.isEmpty { try? FileManager.default.removeItem(at: fileURL(e)) }
        try? FileManager.default.removeItem(at: resumeFile(key))
        entries[key] = nil
        persist()
    }

    func clearAll() {
        session.getAllTasks { $0.forEach { $0.cancel() } }
        try? FileManager.default.removeItem(at: videosDir)
        try? FileManager.default.removeItem(at: resumeDir)
        _ = Storage.dir("videos")
        _ = Storage.dir("resume")
        entries = [:]
        persist()
    }

    /// إعادة تشغيل التحميلات غير المكتملة عند فتح التطبيق
    func resumePending() {
        session.getAllTasks { tasks in
            let running = Set(tasks.compactMap { $0.taskDescription })
            DispatchQueue.main.async {
                for e in self.entries.values where (e.status == .queued || e.status == .running) && !running.contains(e.key) {
                    Task { await self.begin(e.key) }
                }
            }
        }
    }

    /// هل يمكن تشغيل الفيديو المحمّل الآن؟ يرجع nil إن كان مسموحاً، أو سبب المنع
    func playBlockReason(_ e: DownloadEntry) -> String? {
        if !e.isDone { return "لم يكتمل تحميل هذا الفيديو بعد." }
        if Session.shared.clockTampered() { return "تاريخ الهاتف غير صحيح. صحّح التاريخ والوقت ثم أعد المحاولة." }
        let now = Session.shared.observedTime()
        if e.expiresAt > 0 && e.expiresAt <= now {
            delete(e.key)
            return "انتهت مدة الاحتفاظ بهذا الفيديو (6 أسابيع) وحُذف من التطبيق. يمكنك تحميله من جديد."
        }
        if !FileManager.default.fileExists(atPath: fileURL(e).path) {
            delete(e.key)
            return "ملف الفيديو غير موجود. يمكنك تحميله من جديد."
        }
        return nil
    }

    /// حذف الفيديوهات التي مرّ على تحميلها 6 أسابيع (يعمل بدون إنترنت)
    func purgeExpired() {
        let now = max(Session.shared.observedTime(), Int64(Date().timeIntervalSince1970))
        for e in entries.values where e.expiresAt > 0 && e.expiresAt <= now { delete(e.key) }
    }

    /* ---------- URLSession ---------- */

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let key = downloadTask.taskDescription else { return }
        let persist = Date().timeIntervalSince(lastProgressSave) > 5
        if persist { lastProgressSave = Date() }
        update(key, persist: persist) {
            $0.bytes = totalBytesWritten
            if totalBytesExpectedToWrite > 0 { $0.total = totalBytesExpectedToWrite }
            if $0.status != .paused { $0.status = .running }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let key = downloadTask.taskDescription else { return }
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        if !(200..<300).contains(code) {
            var msg = "تعذّر تحميل الفيديو (\(code))."
            if let d = try? Data(contentsOf: location), d.count < 20000,
               let b = try? JSONDecoder().decode(ApiErrorBody.self, from: d), let m = b.message, !m.isEmpty { msg = m }
            update(key) { $0.status = .failed; $0.error = msg }
            return
        }
        let name = String(sha256(key).prefix(40)) + ".mp4"
        let dest = videosDir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            Storage.protect(dest)
            let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
            let now = Int64(Date().timeIntervalSince1970)
            update(key) {
                $0.file = name
                $0.status = .done
                $0.bytes = size
                $0.total = size
                $0.completedAt = now
                $0.error = ""
            }
        } catch {
            update(key) { $0.status = .failed; $0.error = "تعذّر حفظ الفيديو. تحقق من المساحة المتاحة في الهاتف." }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let key = task.taskDescription, let error else { return }
        let ns = error as NSError
        if let rd = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data { try? rd.write(to: resumeFile(key)) }
        DispatchQueue.main.async {
            guard let e = self.entries[key] else { return }
            if e.status == .paused || e.isDone { return }
            if ns.code == NSURLErrorCancelled { return }
            self.update(key) {
                $0.status = .failed
                $0.error = ns.code == NSURLErrorNotConnectedToInternet || ns.code == NSURLErrorNetworkConnectionLost
                    ? "انقطع الاتصال بالإنترنت. اضغط «متابعة» لإكمال التحميل."
                    : "توقف التحميل. اضغط «متابعة» للمحاولة من جديد."
            }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.backgroundCompletion?()
            self.backgroundCompletion = nil
        }
    }
}
