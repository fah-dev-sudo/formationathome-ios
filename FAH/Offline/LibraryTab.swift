import SwiftUI

/// تبويب «المحمّلات»: الفيديوهات والوثائق والاختبارات المتاحة بدون إنترنت
struct LibraryTab: View {
    @Binding var overlay: Overlay?
    @ObservedObject private var dm = DownloadManager.shared
    @ObservedObject private var store = OfflineStore.shared
    @EnvironmentObject var net: Net
    @State private var section = 0
    @State private var message: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $section) {
                    Text("الفيديوهات").tag(0)
                    Text("الوثائق").tag(1)
                    Text("الاختبارات").tag(2)
                }
                .pickerStyle(.segmented)
                .padding()

                if !net.isOnline {
                    Label("أنت بدون إنترنت — يمكنك استعمال كل ما حمّلته", systemImage: "wifi.slash")
                        .font(.footnote).foregroundColor(.secondary).padding(.bottom, 6)
                }

                switch section {
                case 0: videos
                case 1: docs
                default: exams
                }
            }
            .background(Color.fahBg.ignoresSafeArea())
            .navigationTitle("المحمّلات")
            .navigationBarTitleDisplayMode(.inline)
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("حسناً", role: .cancel) {}
            }
        }
    }

    /* ---------- الفيديوهات ---------- */

    @ViewBuilder private var videos: some View {
        let list = dm.sorted
        if list.isEmpty {
            EmptyStateView(icon: "arrow.down.circle", text: "لا توجد فيديوهات محمّلة.\nافتح فيديو من دوراتك واضغط «تحميل الفيديو» لتشاهده بدون إنترنت.")
        } else {
            List {
                Section(footer: Text("المساحة المستعملة: \(formatSize(dm.totalSize)) • تُحذف الفيديوهات تلقائياً بعد 6 أسابيع")) {
                    ForEach(list) { e in
                        Button {
                            overlay = .video(key: e.key, title: e.title, youtube: e.youtube, course: e.course)
                        } label: {
                            HStack(spacing: 12) {
                                AsyncImage(url: URL(string: "https://i.ytimg.com/vi/\(e.youtube)/mqdefault.jpg")) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: { Color.fahBlue.opacity(0.15) }
                                .frame(width: 96, height: 54).clipShape(RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(e.title).font(.subheadline.bold()).lineLimit(2).foregroundColor(.primary)
                                    if !e.course.isEmpty { Text(e.course).font(.caption).foregroundColor(.secondary).lineLimit(1) }
                                    statusLine(e)
                                }
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) { dm.delete(e.key) } label: { Label("حذف", systemImage: "trash") }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    @ViewBuilder private func statusLine(_ e: DownloadEntry) -> some View {
        switch e.status {
        case .done: Text("✓ محمّل • يبقى \(e.daysLeft) يوماً").font(.caption2).foregroundColor(.fahGreen)
        case .queued, .running: ProgressView(value: e.fraction).tint(.fahBlue)
        case .paused: Text("متوقف مؤقتاً").font(.caption2).foregroundColor(.orange)
        case .failed: Text(e.error).font(.caption2).foregroundColor(.fahRed).lineLimit(2)
        }
    }

    /* ---------- الوثائق ---------- */

    @ViewBuilder private var docs: some View {
        let list = store.docs
        if list.isEmpty {
            EmptyStateView(icon: "doc.text", text: net.isOnline ? "لا توجد وثائق في دوراتك بعد." : "اتصل بالإنترنت مرة واحدة لتظهر قائمة وثائق دوراتك.",
                           action: net.isOnline ? "تحديث" : nil) { refreshDocs() }
        } else {
            List {
                ForEach(groups(list), id: \.0) { course, items in
                    Section(course) {
                        ForEach(items) { d in docRow(d) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { await refreshDocsAsync() }
        }
    }

    private func groups(_ list: [DocInfo]) -> [(String, [DocInfo])] {
        var order: [String] = []
        var map: [String: [DocInfo]] = [:]
        for d in list {
            let c = (d.course ?? "").isEmpty ? "وثائق أخرى" : d.course!
            if map[c] == nil { order.append(c) }
            map[c, default: []].append(d)
        }
        return order.map { ($0, map[$0]!) }
    }

    private func docRow(_ d: DocInfo) -> some View {
        let ready = store.isDocReady(d)
        let busy = store.downloading.contains(d.url)
        return HStack {
            Image(systemName: "doc.richtext.fill").foregroundColor(.fahRed)
            Button {
                overlay = .pdf(source: .doc(d), title: d.title ?? "وثيقة")
            } label: {
                VStack(alignment: .leading) {
                    Text(d.title ?? "وثيقة").font(.subheadline).foregroundColor(.primary).lineLimit(2)
                    if let s = d.size, s > 0 { Text(formatSize(s)).font(.caption2).foregroundColor(.secondary) }
                }
            }
            .disabled(!ready && !net.isOnline)
            Spacer()
            if busy {
                ProgressView()
            } else if ready {
                Menu {
                    Button(role: .destructive) { store.deleteDoc(d) } label: { Label("حذف من الهاتف", systemImage: "trash") }
                } label: { Image(systemName: "checkmark.circle.fill").foregroundColor(.fahGreen) }
            } else {
                Button {
                    Task {
                        do { try await store.downloadDoc(d) } catch { message = error.localizedDescription }
                    }
                } label: { Image(systemName: "arrow.down.circle").font(.title3) }
                .buttonStyle(.borderless)
                .disabled(!net.isOnline)
            }
        }
    }

    private func refreshDocs() { Task { await refreshDocsAsync() } }

    private func refreshDocsAsync() async {
        do { try await store.refreshDocs() } catch { message = error.localizedDescription }
    }

    /* ---------- الاختبارات ---------- */

    @ViewBuilder private var exams: some View {
        List {
            if !store.pending.isEmpty {
                Section("محاولات تنتظر الإرسال") {
                    ForEach(store.pending) { p in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(p.examTitle).font(.subheadline.bold())
                            Text(p.error.isEmpty ? "ستُرسل تلقائياً عند الاتصال بالإنترنت" : p.error)
                                .font(.caption).foregroundColor(p.error.isEmpty ? .secondary : .fahRed)
                        }
                        .swipeActions {
                            if !p.error.isEmpty {
                                Button(role: .destructive) { store.discardPending(p.clientId) } label: { Label("حذف", systemImage: "trash") }
                            }
                        }
                    }
                    if net.isOnline {
                        Button("إرسال الآن") {
                            Task {
                                do { let n = try await store.sendPending(); if n > 0 { message = "تم إرسال \(n) محاولة وتصحيحها." } }
                                catch { message = error.localizedDescription }
                            }
                        }
                    }
                }
            }
            if !store.results.isEmpty {
                Section("النتائج") {
                    ForEach(store.results.prefix(20)) { r in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(r.examTitle).font(.subheadline)
                                Text(relativeDate(r.finishedAt)).font(.caption2).foregroundColor(.secondary)
                            }
                            Spacer()
                            if let pc = r.percent {
                                Text("\(Int(pc.rounded()))٪").bold().foregroundColor((r.passed ?? (pc >= 50)) ? .fahGreen : .fahRed)
                            } else if let s = r.score, let m = r.maxScore {
                                Text("\(fmt(s))/\(fmt(m))").bold()
                            }
                        }
                    }
                }
            }
            Section(footer: Text("حمّل الاختبار مع الإنترنت لتجتازه لاحقاً بدونه، وتُرسل إجاباتك للتصحيح عند عودة الاتصال.")) {
                if store.exams.isEmpty {
                    Text(net.isOnline ? "لا توجد اختبارات متاحة في دوراتك حالياً." : "اتصل بالإنترنت لتحميل قائمة الاختبارات.")
                        .font(.footnote).foregroundColor(.secondary)
                }
                ForEach(store.exams) { e in examRow(e) }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            do { try await store.refreshExams() } catch { message = error.localizedDescription }
        }
        .task { if store.exams.isEmpty && net.isOnline { try? await store.refreshExams() } }
    }

    private func examRow(_ e: Exam) -> some View {
        let saved = store.isExamSaved(e.id)
        let rem = store.remaining(e)
        return HStack {
            Button { overlay = .exam(e.id) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(e.displayTitle).font(.subheadline.bold()).foregroundColor(.primary)
                    Text([
                        "\(e.allQuestions.count) سؤال",
                        (e.time_limit ?? 0) > 0 ? "\((e.time_limit ?? 0) / 60) دقيقة" : nil,
                        rem >= 0 ? "المحاولات المتبقية: \(rem)" : nil,
                    ].compactMap { $0 }.joined(separator: " • "))
                    .font(.caption).foregroundColor(.secondary)
                }
            }
            .disabled(rem == 0)
            Spacer()
            Button {
                if saved { store.removeExam(e.id) } else { store.saveExam(e.id) }
            } label: {
                Image(systemName: saved ? "checkmark.circle.fill" : "arrow.down.circle")
                    .foregroundColor(saved ? .fahGreen : .fahBlue).font(.title3)
            }
            .buttonStyle(.borderless)
        }
    }

    private func fmt(_ d: Double) -> String { d == d.rounded() ? String(Int(d)) : String(format: "%.1f", d) }
}
