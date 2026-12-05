import SwiftUI

/// اجتياز اختبار (يعمل بدون إنترنت، وتُرسل الإجابات للتصحيح عند الاتصال)
struct ExamScreen: View {
    let examId: Int

    private enum Stage { case intro, running, done }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = OfflineStore.shared
    @EnvironmentObject var net: Net
    @State private var stage = Stage.intro
    @State private var questions: [ExamQuestion] = []
    @State private var index = 0
    @State private var answers: [Int: Set<String>] = [:]
    @State private var texts: [Int: String] = [:]
    @State private var startedAt = Date()
    @State private var secondsLeft = 0
    @State private var confirmSubmit = false
    @State private var confirmExit = false
    @State private var resultText = ""
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var exam: Exam? { store.exam(examId) }

    var body: some View {
        NavigationStack {
            Group {
                if let exam {
                    switch stage {
                    case .intro: intro(exam)
                    case .running: running(exam)
                    case .done: done
                    }
                } else {
                    EmptyStateView(icon: "questionmark.folder", text: "هذا الاختبار غير متاح على هذا الهاتف.\nاتصل بالإنترنت وحدّث قائمة الاختبارات في «المحمّلات».")
                }
            }
            .background(Color.fahBg.ignoresSafeArea())
            .navigationTitle(exam?.displayTitle ?? "اختبار")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { if stage == .running { confirmExit = true } else { dismiss() } } label: { Image(systemName: "xmark") }
                }
                if stage == .running, (exam?.time_limit ?? 0) > 0 {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Label(timeString(secondsLeft), systemImage: "timer")
                            .foregroundColor(secondsLeft < 60 ? .fahGold : .white).monospacedDigit()
                    }
                }
            }
            .confirmationDialog("الخروج من الاختبار؟ ستضيع إجاباتك في هذه المحاولة.", isPresented: $confirmExit, titleVisibility: .visible) {
                Button("خروج", role: .destructive) { dismiss() }
                Button("متابعة الاختبار", role: .cancel) {}
            }
            .confirmationDialog("تأكيد تسليم الإجابات؟", isPresented: $confirmSubmit, titleVisibility: .visible) {
                Button("تسليم") { submit() }
                Button("مراجعة الإجابات", role: .cancel) {}
            }
            .onReceive(timer) { _ in
                guard stage == .running, (exam?.time_limit ?? 0) > 0 else { return }
                secondsLeft = max(0, (exam?.time_limit ?? 0) - Int(Date().timeIntervalSince(startedAt)))
                if secondsLeft == 0 { submit() }
            }
        }
        .interactiveDismissDisabled(stage == .running)
    }

    /* ---------- البداية ---------- */

    private func intro(_ e: Exam) -> some View {
        let rem = store.remaining(e)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "checklist").font(.system(size: 48)).foregroundColor(.fahBlue).frame(maxWidth: .infinity)
                Text(e.displayTitle).font(.title3.bold())
                if let d = e.description, !d.isEmpty { Text(stripHTML(d)).foregroundColor(.secondary) }
                VStack(alignment: .leading, spacing: 8) {
                    let n = (e.per_attempt ?? 0) > 0 && (e.per_attempt ?? 0) < e.allQuestions.count ? (e.per_attempt ?? 0) : e.allQuestions.count
                    Label("\(n) سؤال", systemImage: "list.number")
                    if (e.time_limit ?? 0) > 0 { Label("المدة: \((e.time_limit ?? 0) / 60) دقيقة", systemImage: "timer") }
                    if rem >= 0 { Label("المحاولات المتبقية: \(rem)", systemImage: "arrow.counterclockwise") }
                    if !net.isOnline { Label("أنت بدون إنترنت: ستُرسل إجاباتك للتصحيح عند عودة الاتصال", systemImage: "wifi.slash").foregroundColor(.orange) }
                }
                .font(.subheadline)
                .padding().frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color(.systemBackground)))

                Button {
                    questions = store.pickQuestions(e)
                    if e.shuffle?.truthy ?? false { questions.shuffle() }
                    startedAt = Date()
                    secondsLeft = e.time_limit ?? 0
                    index = 0
                    stage = .running
                } label: {
                    Text("بدء الاختبار").bold().frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .disabled(rem == 0 || e.allQuestions.isEmpty)
                if rem == 0 { Text("لقد استنفدت كل المحاولات المتاحة لهذا الاختبار.").font(.footnote).foregroundColor(.fahRed) }
            }
            .padding()
        }
    }

    /* ---------- الأسئلة ---------- */

    private func running(_ e: Exam) -> some View {
        let q = questions[index]
        return VStack(spacing: 0) {
            ProgressView(value: Double(index + 1), total: Double(questions.count)).tint(.fahBlue).padding(.horizontal)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("السؤال \(index + 1) من \(questions.count)").font(.caption).foregroundColor(.secondary)
                    Text(stripHTML(q.question ?? "")).font(.headline)
                    if q.isChoice {
                        if q.isMultiple { Text("يمكنك اختيار أكثر من إجابة").font(.caption).foregroundColor(.secondary) }
                        ForEach(options(q, e), id: \.id) { o in
                            let key = o.id.text
                            let sel = answers[q.id, default: []].contains(key)
                            Button {
                                var s = answers[q.id, default: []]
                                if q.isMultiple { if sel { s.remove(key) } else { s.insert(key) } } else { s = [key] }
                                answers[q.id] = s
                            } label: {
                                HStack(alignment: .top) {
                                    Image(systemName: q.isMultiple ? (sel ? "checkmark.square.fill" : "square") : (sel ? "largecircle.fill.circle" : "circle"))
                                        .foregroundColor(sel ? .fahBlue : .secondary)
                                    Text(stripHTML(o.text ?? "")).foregroundColor(.primary).multilineTextAlignment(.leading)
                                    Spacer()
                                }
                                .padding()
                                .background(RoundedRectangle(cornerRadius: 14).fill(sel ? Color.fahBlue.opacity(0.1) : Color(.systemBackground)))
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(sel ? Color.fahBlue : Color.clear, lineWidth: 1.5))
                            }
                        }
                    } else {
                        TextField("اكتب إجابتك هنا", text: Binding(get: { texts[q.id] ?? "" }, set: { texts[q.id] = $0 }), axis: .vertical)
                            .lineLimit(q.isMultiline ? 4...10 : 1...3)
                            .padding()
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color(.systemBackground)))
                    }
                }
                .padding()
            }
            HStack {
                Button("السابق") { index -= 1 }.disabled(index == 0)
                Spacer()
                Text("\(answeredCount)/\(questions.count) مُجاب").font(.caption).foregroundColor(.secondary)
                Spacer()
                if index < questions.count - 1 {
                    Button("التالي") { index += 1 }.buttonStyle(.borderedProminent)
                } else {
                    Button("تسليم") { confirmSubmit = true }.buttonStyle(.borderedProminent).tint(.fahGreen)
                }
            }
            .padding()
            .background(Color(.systemBackground))
        }
    }

    /// ترتيب الخيارات ثابت أثناء المحاولة (خلط حسب رقم السؤال إذا طُلب)
    private func options(_ q: ExamQuestion, _ e: Exam) -> [ExamOption] {
        let opts = q.options ?? []
        guard e.shuffle_answers?.truthy ?? false else { return opts }
        var gen = SeededGenerator(seed: UInt64(q.id) &* 2654435761 &+ UInt64(startedAt.timeIntervalSince1970))
        return opts.shuffled(using: &gen)
    }

    private var answeredCount: Int {
        questions.filter { q in
            q.isChoice ? !(answers[q.id] ?? []).isEmpty : !(texts[q.id] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        }.count
    }

    /* ---------- التسليم ---------- */

    private func submit() {
        guard stage == .running, let e = exam else { return }
        var resp: [String: JSONValue] = [:]
        for q in questions {
            if q.isChoice {
                let sel = answers[q.id] ?? []
                guard !sel.isEmpty else { continue }
                let els = (q.options ?? []).filter { sel.contains($0.id.text) }.map(\.id)
                resp[String(q.id)] = q.isMultiple ? .array(els) : els[0]
            } else if let t = texts[q.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                resp[String(q.id)] = .string(t)
            }
        }
        store.savePending(e, responses: resp, duration: Int(Date().timeIntervalSince(startedAt)), questionIds: questions.map(\.id))
        stage = .done
        resultText = "تم حفظ إجاباتك."
        if net.isOnline {
            resultText = "جارٍ إرسال إجاباتك للتصحيح…"
            Task {
                do {
                    _ = try await store.sendPending()
                    if let r = store.results.first(where: { $0.examId == e.id }) {
                        if let pc = r.percent { resultText = "نتيجتك: \(Int(pc.rounded()))٪" + ((r.passed ?? false) ? " — ناجح 🎉" : "") }
                        else { resultText = "تم تصحيح الاختبار. تجد النتيجة في «المحمّلات» ← الاختبارات." }
                    } else if let p = store.pending.first(where: { $0.examId == e.id }), !p.error.isEmpty {
                        resultText = p.error
                    }
                } catch {
                    resultText = "تم حفظ إجاباتك، وستُرسل تلقائياً عند عودة الاتصال."
                }
            }
        } else {
            resultText = "تم حفظ إجاباتك على الهاتف، وستُرسل للتصحيح تلقائياً عند الاتصال بالإنترنت."
        }
    }

    private var done: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 60)).foregroundColor(.fahGreen)
            Text("انتهى الاختبار").font(.title2.bold())
            Text(resultText).multilineTextAlignment(.center).foregroundColor(.secondary)
            Button("رجوع") { dismiss() }.buttonStyle(.borderedProminent)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func timeString(_ s: Int) -> String { String(format: "%02d:%02d", s / 60, s % 60) }
}

struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}
