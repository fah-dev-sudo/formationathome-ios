import Foundation

private struct OfflineState: Codable {
    var pack = ExamPack()
    var pending: [PendingAttempt] = []
    var results: [ExamResult] = []
    var docs: [DocInfo] = []
    var usedAttempts: [Int: Int] = [:]
    var docsSyncedAt: Int64 = 0
    var examsSyncedAt: Int64 = 0
    var seenQuestions: [Int: [Int: Int]] = [:]
    var savedExams: [Int: Exam] = [:]
}

/// كل ما يعمل بدون إنترنت (غير الفيديو): الاختبارات، المحاولات المنتظرة، والوثائق
@MainActor
final class OfflineStore: ObservableObject {
    static let shared = OfflineStore()

    @Published private var state = OfflineState()
    @Published private(set) var downloading: Set<String> = []
    @Published var syncing = false

    private let file = Storage.dir("state").appendingPathComponent("offline.json")
    private let docsDir = Storage.dir("docs")

    private init() {
        if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(OfflineState.self, from: d) { state = s }
    }

    private func mutate(_ change: (inout OfflineState) -> Void) {
        change(&state)
        if let d = try? JSONEncoder().encode(state) { try? Storage.write(d, to: file) }
    }

    /* ---------- الاختبارات ---------- */

    /// الاختبارات المتاحة للأستاذ (المحمّلة منها تبقى ظاهرة حتى بدون إنترنت)
    var exams: [Exam] {
        let avail = state.pack.exams ?? []
        let ids = Set(avail.map(\.id))
        return avail + state.savedExams.values.filter { !ids.contains($0.id) }
    }
    var pending: [PendingAttempt] { state.pending }
    var results: [ExamResult] { state.results }
    var docs: [DocInfo] { state.docs }
    var examsSyncedAt: Int64 { state.examsSyncedAt }

    func exam(_ id: Int) -> Exam? { state.savedExams[id] ?? exams.first { $0.id == id } }
    func isExamSaved(_ id: Int) -> Bool { state.savedExams[id] != nil }

    func saveExam(_ id: Int) {
        guard let e = (state.pack.exams ?? []).first(where: { $0.id == id }) else { return }
        mutate { $0.savedExams[id] = e }
    }

    func removeExam(_ id: Int) { mutate { $0.savedExams[id] = nil } }

    /// المحاولات المتبقية مع احتساب ما أُنجز بدون إنترنت ولم يُرسل بعد (-1 = غير محدود)
    func remaining(_ exam: Exam) -> Int {
        guard let r = exam.remaining, r >= 0 else { return -1 }
        return max(0, r - (state.usedAttempts[exam.id] ?? 0))
    }

    /// أسئلة محاولة جديدة: كل الأسئلة، أو سحب عشوائي بنفس طريقة المنصة (الأقل ظهوراً أولاً)
    func pickQuestions(_ exam: Exam) -> [ExamQuestion] {
        let all = exam.allQuestions
        let n = exam.per_attempt ?? 0
        guard n > 0, n < all.count else { return all }
        let seen = (exam.no_repeat?.truthy ?? false) ? (state.seenQuestions[exam.id] ?? [:]) : [:]
        var rnd: [Int: Int] = [:]
        for (i, q) in all.shuffled().enumerated() { rnd[q.id] = i }
        let pick = Set(all.sorted { a, b in
            let sa = seen[a.id] ?? 0, sb = seen[b.id] ?? 0
            return sa != sb ? sa < sb : (rnd[a.id] ?? 0) < (rnd[b.id] ?? 0)
        }.prefix(n).map(\.id))
        return all.filter { pick.contains($0.id) }
    }

    func refreshExams() async throws {
        let pack = try await Api.shared.examsPack()
        mutate { st in
            // الاختبارات المحمّلة تُحدَّث بآخر نسخة، وتُزال إن لم تعد متاحة للأستاذ
            var saved: [Int: Exam] = [:]
            for id in st.savedExams.keys { if let e = (pack.exams ?? []).first(where: { $0.id == id }) { saved[id] = e } }
            st.pack = pack
            st.savedExams = saved
            st.usedAttempts = [:]
            st.examsSyncedAt = Int64(Date().timeIntervalSince1970)
        }
    }

    func savePending(_ exam: Exam, responses: [String: JSONValue], duration: Int, questionIds: [Int]) {
        let partial = (exam.per_attempt ?? 0) > 0 && (exam.per_attempt ?? 0) < exam.allQuestions.count
        let att = PendingAttempt(
            clientId: "a" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            examId: exam.id, examTitle: exam.displayTitle, responses: responses, duration: duration,
            finishedAt: Int64(Date().timeIntervalSince1970), questionIds: partial ? questionIds : [])
        mutate { st in
            st.pending.append(att)
            st.usedAttempts[exam.id, default: 0] += 1
            var seen = st.seenQuestions[exam.id] ?? [:]
            for q in questionIds { seen[q, default: 0] += 1 }
            st.seenQuestions[exam.id] = seen
        }
    }

    /// إرسال كل المحاولات المنتظرة. يرجع عدد المرسلة بنجاح
    @discardableResult
    func sendPending() async throws -> Int {
        var sent = 0
        for p in state.pending {
            do {
                let body: [String: JSONValue] = [
                    "client_id": .string(p.clientId),
                    "responses": .object(p.responses),
                    "duration": .number(Double(p.duration)),
                    "question_ids": .array(p.questionIds.map { .number(Double($0)) }),
                ]
                let res = try await Api.shared.examOffline(p.examId, body: try JSONEncoder().encode(body))
                let s = res["summary"]
                let result = ExamResult(
                    clientId: p.clientId, examId: p.examId, examTitle: p.examTitle, finishedAt: p.finishedAt,
                    score: num(s, "score", "points", "earned"),
                    maxScore: num(s, "max_score", "total_points", "total", "max"),
                    percent: num(s, "percentage", "percent"),
                    passed: ["passed", "is_passed"].compactMap { s?[$0] }.first.map { $0.truthy })
                mutate { st in
                    st.pending.removeAll { $0.clientId == p.clientId }
                    st.results = Array(([result] + st.results).prefix(100))
                }
                sent += 1
            } catch let e as ApiError {
                if e.isOffline || e.isAuth { throw e }
                // خطأ نهائي من المنصة (الاختبار حُذف، المحاولات انتهت...): نحتفظ به مع السبب
                mutate { st in
                    if let i = st.pending.firstIndex(where: { $0.clientId == p.clientId }) { st.pending[i].error = e.message }
                }
            }
        }
        return sent
    }

    func discardPending(_ id: String) { mutate { $0.pending.removeAll { $0.clientId == id } } }

    private func num(_ o: JSONValue?, _ keys: String...) -> Double? {
        for k in keys { if let v = o?[k]?.double { return v } }
        return nil
    }

    /* ---------- الوثائق ---------- */

    private func docFile(_ url: String) -> URL {
        docsDir.appendingPathComponent("u_" + String(sha256(normalizeUrl(url)).prefix(40)) + ".pdf")
    }

    func isDocReady(_ d: DocInfo) -> Bool { FileManager.default.fileExists(atPath: docFile(d.url).path) }

    func localDoc(_ d: DocInfo) -> Data? { try? Data(contentsOf: docFile(d.url)) }

    func refreshDocs() async throws {
        let list = try await Api.shared.docsAll().docs ?? []
        mutate { $0.docs = list; $0.docsSyncedAt = Int64(Date().timeIntervalSince1970) }
        // وثائق محمّلة لم تعد ضمن دورات الأستاذ تُحذف
        let keep = Set(list.map { docFile($0.url).lastPathComponent })
        for f in (try? FileManager.default.contentsOfDirectory(at: docsDir, includingPropertiesForKeys: nil)) ?? []
        where !keep.contains(f.lastPathComponent) { try? FileManager.default.removeItem(at: f) }
    }

    func downloadDoc(_ d: DocInfo) async throws {
        guard !isDocReady(d), !downloading.contains(d.url) else { return }
        downloading.insert(d.url)
        defer { downloading.remove(d.url) }
        let raw = try await Api.shared.document(post: d.post ?? 0, id: d.id, url: d.url)
        guard let body = pdfBody(raw) else { throw ApiError(status: 500, code: "pdf", message: "تعذّر تحميل هذه الوثيقة.") }
        try Storage.write(body, to: docFile(d.url))
        objectWillChange.send()
    }

    func deleteDoc(_ d: DocInfo) {
        try? FileManager.default.removeItem(at: docFile(d.url))
        objectWillChange.send()
    }

    var docsSize: Int64 { Storage.size(of: docsDir) }

    /* ---------- المزامنة ---------- */

    func syncInBackground() async {
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        _ = try? await sendPending()
        try? await refreshExams()
        try? await refreshDocs()
    }

    func clearAll() {
        state = OfflineState()
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: docsDir)
        _ = Storage.dir("docs")
    }
}
