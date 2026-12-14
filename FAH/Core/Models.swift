import Foundation

/// قيمة JSON مرنة (PHP قد يرسل الأرقام نصوصاً والعكس)
enum JSONValue: Codable, Hashable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n):
            if n == n.rounded(), abs(n) < 1e15 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .bool(let b): try c.encode(b)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        case .null: try c.encodeNil()
        }
    }

    var text: String {
        switch self {
        case .string(let s): return s
        case .number(let n): return (n == n.rounded() && abs(n) < 1e15) ? String(Int64(n)) : String(n)
        case .bool(let b): return b ? "1" : "0"
        default: return ""
        }
    }

    var truthy: Bool {
        switch self {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .string(let s): return s == "1" || s.lowercased() == "true"
        default: return false
        }
    }

    var double: Double? {
        switch self {
        case .number(let n): return n
        case .string(let s): return Double(s.replacingOccurrences(of: ",", with: "."))
        case .bool(let b): return b ? 1 : 0
        default: return nil
        }
    }

    var int: Int? { double.map { Int($0) } }

    subscript(_ k: String) -> JSONValue? {
        if case .object(let o) = self { return o[k] }
        return nil
    }
}

struct ApiErrorBody: Decodable { var code: String?; var message: String? }

struct AppConfig: Decodable {
    var name: String?
    var slogan: String?
    var support_url: String?
    var register_url: String?
    var lost_password: String?
    var login_note: String?
}

struct User: Codable, Equatable {
    var id: Int?
    var name: String?
    var email: String?
    var avatar: String?
    var codes: [String]?
    var manager: Bool?
    var capture: Bool?

    var uid: Int { id ?? 0 }
    var displayName: String { name ?? "" }
    var isManager: Bool { manager ?? false }
    var canCapture: Bool { (capture ?? false) || isManager }
}

struct LoginResponse: Decodable { var token: String; var user: User }
struct WebLoginResponse: Decodable { var url: String }
struct MappedResponse: Decodable { var keys: [String]? }

struct Ticket: Decodable {
    var key: String?
    var name: String?
    var mime: String?
    var size: Int64?
    var license_until: Int64?
    var server_time: Int64?
    var mode: String?
    var url: String
    var headers: [String: String]?
}

/* ---------- المجتمع ---------- */

struct CUser: Codable, Hashable {
    var id: Int?
    var name: String?
    var avatar: String?
    var manager: Bool?
}

struct CImage: Codable, Hashable { var url: String; var w: Int?; var h: Int? }

struct FeedPost: Codable, Identifiable, Hashable {
    var id: Int
    var author: CUser?
    var content: String?
    var images: [CImage]?
    var likes: Int?
    var comments: Int?
    var liked: Bool?
    var pinned: Bool?
    var created: Int64?
}

struct FeedResponse: Decodable { var posts: [FeedPost]?; var more: Bool? }
struct LikeResponse: Decodable { var liked: Bool; var likes: Int }

struct CComment: Codable, Identifiable, Hashable {
    var id: Int
    var parent: Int?
    var user: CUser?
    var content: String?
    var created: Int64?
    var likes: Int?
    var liked: Bool?
    var can_delete: Bool?
}

struct CommentsResponse: Decodable { var comments: [CComment]? }
struct CommentAdded: Decodable { var comment: CComment; var comments: Int? }

struct SupportMessage: Codable, Identifiable, Hashable {
    var id: Int
    var body: String?
    var from_staff: Bool?
    var sender: CUser?
    var seen: Bool?
    var created: Int64?
}

struct SupportThread: Decodable { var teacher: CUser?; var messages: [SupportMessage]? }

struct ThreadSummary: Decodable, Identifiable {
    var teacher: CUser?
    var last: String?
    var from_staff: Bool?
    var unread: Int?
    var updated: Int64?
    var id: Int { teacher?.id ?? 0 }
}

struct ThreadsResponse: Decodable { var threads: [ThreadSummary]? }
struct Badges: Decodable, Equatable { var feed: Int?; var messages: Int? }

/* ---------- بدون إنترنت ---------- */

struct DocInfo: Codable, Identifiable, Hashable {
    var id: String
    var post: Int?
    var url: String
    var title: String?
    var size: Int64?
    var course_id: Int?
    var course: String?

    enum CodingKeys: String, CodingKey { case id, post, url, title, size, course_id, course }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(JSONValue.self, forKey: .id))?.text ?? ""
        post = (try? c.decodeIfPresent(JSONValue.self, forKey: .post))?.int
        url = try c.decode(String.self, forKey: .url)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        size = ((try? c.decodeIfPresent(JSONValue.self, forKey: .size))?.double).map { Int64($0) }
        course_id = (try? c.decodeIfPresent(JSONValue.self, forKey: .course_id))?.int
        course = try? c.decodeIfPresent(String.self, forKey: .course)
    }
}

struct DocsAllResponse: Decodable { var docs: [DocInfo]? }

struct ExamOption: Codable, Hashable { var id: JSONValue; var text: String? }

struct ExamQuestion: Codable, Identifiable, Hashable {
    var id: Int
    var type: String?
    var question: String?
    var points: JSONValue?
    var multiple: JSONValue?
    var multiline: JSONValue?
    var options: [ExamOption]?

    var isChoice: Bool { !(options ?? []).isEmpty }
    var isMultiple: Bool { multiple?.truthy ?? false }
    var isMultiline: Bool { multiline?.truthy ?? false }
}

struct Exam: Codable, Identifiable, Hashable {
    var id: Int
    var post: Int?
    var title: String?
    var description: String?
    var time_limit: Int?
    var shuffle: JSONValue?
    var shuffle_answers: JSONValue?
    var remaining: Int?
    var total_points: JSONValue?
    var questions: [ExamQuestion]?
    var version: String?
    var course_id: Int?
    var course: String?
    var per_attempt: Int?
    var no_repeat: JSONValue?

    var allQuestions: [ExamQuestion] { questions ?? [] }
    var displayTitle: String { title ?? "اختبار" }
}

struct ExamPack: Codable { var exams: [Exam]? = []; var server_time: Int64? = 0 }

struct PendingAttempt: Codable, Identifiable {
    var clientId: String
    var examId: Int
    var examTitle: String
    var responses: [String: JSONValue]
    var duration: Int
    var finishedAt: Int64
    var error: String = ""
    var questionIds: [Int] = []
    var id: String { clientId }
}

struct ExamResult: Codable, Identifiable {
    var clientId: String
    var examId: Int
    var examTitle: String
    var finishedAt: Int64
    var score: Double?
    var maxScore: Double?
    var percent: Double?
    var passed: Bool?
    var id: String { clientId }
}
