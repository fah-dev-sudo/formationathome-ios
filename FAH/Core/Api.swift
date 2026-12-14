import Foundation
import Security

struct ApiError: LocalizedError {
    let status: Int
    let code: String
    let message: String
    var errorDescription: String? { message }
    var isAuth: Bool { status == 401 }
    var isOffline: Bool { status == -1 }

    static let offline = ApiError(status: -1, code: "offline", message: "لا يوجد اتصال بالإنترنت.")
}

/// الاتصال بواجهة المنصة fahapp/v1
final class Api {
    static let shared = Api()
    private let session: URLSession

    private init() {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        session = URLSession(configuration: c)
    }

    private func request(_ path: String, method: String = "GET", query: [String: String] = [:],
                         json: Any? = nil, body: Data? = nil, contentType: String? = nil,
                         accept: String = "application/json", absolute: URL? = nil,
                         extraHeaders: [String: String] = [:]) async throws -> Data {
        let url: URL
        if let absolute { url = absolute } else {
            var comps = URLComponents(string: Config.api + path)!
            if !query.isEmpty { comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
            url = comps.url!
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(accept, forHTTPHeaderField: "Accept")
        if absolute == nil, let t = Session.shared.token {
            req.setValue(t, forHTTPHeaderField: "X-FAH-Token")
            req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        }
        for (k, v) in extraHeaders { req.setValue(v, forHTTPHeaderField: k) }
        if let json {
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        } else if let body {
            req.httpBody = body
            if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        }
        let result: (Data, URLResponse)
        do { result = try await session.data(for: req) } catch { throw ApiError.offline }
        let (data, resp) = result
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let err = try? JSONDecoder().decode(ApiErrorBody.self, from: data)
            let msg = (err?.message ?? "").isEmpty ? "حدث خطأ في الاتصال بالمنصة (\(code))." : err!.message!
            throw ApiError(status: code, code: err?.code ?? "http_\(code)", message: msg)
        }
        return data
    }

    /// طلب GET يرجع البيانات الخام (للإضافات في ملفات أخرى)
    func rawGet(_ path: String, _ q: [String: String] = [:]) async throws -> Data {
        try await request(path, query: q)
    }

    /// تسجيل هاتف الآيفون للإشعارات (رمز Firebase)
    func pushRegister(_ token: String) async throws {
        _ = try await request("push/register", method: "POST", json: ["token": token, "platform": "ios"])
    }

    func pushUnregister(_ token: String) async {
        _ = try? await request("push/unregister", method: "POST", json: ["token": token])
    }

    private func decode<T: Decodable>(_ t: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw ApiError(status: 500, code: "decode", message: "استجابة غير متوقعة من المنصة.") }
    }

    private func get<T: Decodable>(_ path: String, _ q: [String: String] = [:]) async throws -> T {
        try decode(T.self, try await request(path, query: q))
    }

    private func post<T: Decodable>(_ path: String, _ body: [String: Any] = [:]) async throws -> T {
        try decode(T.self, try await request(path, method: "POST", json: body))
    }

    /* ---------- الحساب ---------- */

    func config() async throws -> AppConfig { try await get("config") }

    func login(_ username: String, _ password: String) async throws -> LoginResponse {
        try await post("login", [
            "username": username.trimmingCharacters(in: .whitespaces),
            "password": password,
            "device_id": Session.shared.deviceId,
            "device_name": Session.shared.deviceName,
        ])
    }

    func logout() async { _ = try? await request("logout", method: "POST", json: [String: Any]()) }

    func me() async throws -> User { try await get("me") }

    func webLogin(_ url: String) async throws -> String {
        let r: WebLoginResponse = try await post("weblogin", ["url": url])
        return r.url
    }

    /* ---------- الفيديو والوثائق ---------- */

    func ticket(_ key: String) async throws -> Ticket { try await post("video/ticket", ["key": key]) }

    func mapped() async throws -> Set<String> {
        let r: MappedResponse = try await get("mapped")
        return Set(r.keys ?? [])
    }

    func document(post: Int, id: String, url: String?) async throws -> Data {
        var q = ["post": String(post), "id": id]
        if let url { q["url"] = url }
        return try await request("doc", query: q, accept: "application/pdf,*/*")
    }

    /// جلب ملف بنفس جلسة المتصفح الداخلي (وثائق مفتوحة من صفحات المنصة)
    func fetch(_ url: URL, cookies: [HTTPCookie]) async throws -> Data {
        let host = (url.host ?? "").replacingOccurrences(of: "www.", with: "")
        guard host == Config.siteHost || host.hasSuffix("google.com") || host.hasSuffix("googleusercontent.com") else {
            throw ApiError(status: 403, code: "host", message: "هذا الرابط غير مسموح.")
        }
        let headers = HTTPCookie.requestHeaderFields(with: cookies)
        return try await request("", accept: "application/pdf,*/*", absolute: url, extraHeaders: headers)
    }

    func docsAll() async throws -> DocsAllResponse { try await get("docs/all") }

    func examsPack() async throws -> ExamPack { try await get("exams/pack") }

    func examOffline(_ examId: Int, body: Data) async throws -> JSONValue {
        try decode(JSONValue.self, try await request("exams/\(examId)/offline", method: "POST", body: body,
                                                     contentType: "application/json; charset=utf-8"))
    }

    /* ---------- المجتمع ---------- */

    func feed(before: Int = 0) async throws -> FeedResponse {
        try await get("feed", before > 0 ? ["before": String(before)] : [:])
    }

    func createPost(content: String, images: [(mime: String, data: Data)], pinned: Bool) async throws {
        var mp = Multipart()
        mp.field("content", content)
        mp.field("pinned", pinned ? "1" : "0")
        for (i, img) in images.enumerated() {
            let ext = img.mime.contains("png") ? "png" : "jpg"
            mp.file("images[]", filename: "image\(i).\(ext)", mime: img.mime, data: img.data)
        }
        _ = try await request("feed", method: "POST", body: mp.finish(), contentType: mp.contentType)
    }

    func deletePost(_ id: Int) async throws { _ = try await request("feed/\(id)", method: "DELETE") }

    func like(_ id: Int) async throws -> LikeResponse { try await post("feed/\(id)/like") }

    func comments(_ id: Int) async throws -> CommentsResponse { try await get("feed/\(id)/comments") }

    func addComment(_ id: Int, _ text: String, parent: Int = 0) async throws -> CommentAdded {
        var body: [String: Any] = ["content": text]
        if parent > 0 { body["parent"] = parent }
        return try await post("feed/\(id)/comments", body)
    }

    func likeComment(_ id: Int) async throws -> LikeResponse { try await post("comments/\(id)/like") }

    func deleteComment(_ id: Int) async throws { _ = try await request("comments/\(id)", method: "DELETE") }

    func support(teacher: Int = 0) async throws -> SupportThread {
        try await get("support", teacher > 0 ? ["teacher": String(teacher)] : [:])
    }

    func sendSupport(_ body: String, teacher: Int = 0) async throws {
        var b: [String: Any] = ["body": body]
        if teacher > 0 { b["teacher"] = teacher }
        _ = try await request("support", method: "POST", json: b)
    }

    func threads() async throws -> ThreadsResponse { try await get("support/threads") }

    func badges() async throws -> Badges { try await get("badges") }
}

struct Multipart {
    let boundary = "FAH-" + UUID().uuidString
    private var data = Data()
    var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    mutating func field(_ name: String, _ value: String) {
        data.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
    }

    mutating func file(_ name: String, filename: String, mime: String, data d: Data) {
        data.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(mime)\r\n\r\n".data(using: .utf8)!)
        data.append(d)
        data.append("\r\n".data(using: .utf8)!)
    }

    func finish() -> Data {
        var d = data
        d.append("--\(boundary)--\r\n".data(using: .utf8)!)
        return d
    }
}

/// جلسة الأستاذ: الرمز في Keychain، ومعرّف الجهاز، وبيانات المستخدم
final class Session {
    static let shared = Session()
    private let d = UserDefaults.standard

    var token: String? { Keychain.get("token") }

    var user: User? {
        get { d.data(forKey: "user").flatMap { try? JSONDecoder().decode(User.self, from: $0) } }
        set { d.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "user") }
    }

    var deviceId: String {
        if let v = Keychain.get("device") { return v }
        let v = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        Keychain.set("device", v)
        return v
    }

    var deviceName: String {
        var sys = utsname()
        uname(&sys)
        let machine = withUnsafeBytes(of: &sys.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return "Apple \(machine)"
    }

    func save(token: String, user: User) {
        Keychain.set("token", token)
        self.user = user
    }

    func clear() {
        Keychain.delete("token")
        d.removeObject(forKey: "user")
    }

    /* حماية بسيطة من إرجاع ساعة الهاتف للخلف لتمديد صلاحية الفيديوهات */
    func observedTime() -> Int64 {
        let now = Int64(Date().timeIntervalSince1970)
        if now > Int64(d.integer(forKey: "last_time")) { d.set(Int(now), forKey: "last_time") }
        return now
    }

    func clockTampered() -> Bool {
        let now = Int64(Date().timeIntervalSince1970)
        return Int64(d.integer(forKey: "last_time")) - now > 2 * 3600
    }

    func syncServerTime(_ t: Int64?) {
        guard let t, t > 0 else { return }
        if t > Int64(d.integer(forKey: "last_time")) { d.set(Int(t), forKey: "last_time") }
    }
}

enum Keychain {
    private static let service = "com.formationathome.teacher"

    static func set(_ key: String, _ value: String) {
        delete(key)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ key: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(q as CFDictionary)
    }
}
