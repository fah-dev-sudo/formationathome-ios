import SwiftUI
import AVKit
import WebKit
import PDFKit

enum MappedCache { static var keys: Set<String>? }

/// يُخفي المحتوى أثناء تسجيل الشاشة أو بثها (إلا لحسابات الإدارة)
struct CaptureShield: ViewModifier {
    @EnvironmentObject var app: AppState
    @State private var captured = UIScreen.main.isCaptured

    func body(content: Content) -> some View {
        content
            .overlay {
                if captured && !(app.user?.canCapture ?? false) {
                    ZStack {
                        Color.black
                        VStack(spacing: 10) {
                            Image(systemName: "record.circle").font(.largeTitle)
                            Text("تسجيل الشاشة غير مسموح لحماية المحتوى").multilineTextAlignment(.center)
                        }
                        .foregroundColor(.white).padding()
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
                captured = UIScreen.main.isCaptured
            }
    }
}

extension View {
    func captureShield() -> some View { modifier(CaptureShield()) }
}

struct VideoScreen: View {
    let key: String
    let title: String
    let youtube: String
    let course: String

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var net: Net
    @ObservedObject private var dm = DownloadManager.shared
    @State private var player: AVPlayer?
    @State private var block: String?

    private var entry: DownloadEntry? { dm.entries[key] }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    playerArea
                        .background(Color.black)
                        .screenProtected()
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 16))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.headline)
                        if !course.isEmpty && course != title {
                            Text(course).font(.subheadline).foregroundColor(.secondary)
                        }
                    }

                    DownloadCard(key: key, title: title, course: course, youtube: youtube)

                    Text("الفيديوهات المحمّلة محمية ولا تعمل إلا داخل هذا التطبيق وبحسابك، وتُحذف تلقائياً بعد 6 أسابيع.")
                        .font(.caption).foregroundColor(.secondary)
                }
                .padding()
            }
            .background(Color.fahBg.ignoresSafeArea())
            .navigationTitle("الفيديو")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                }
            }
        }
        .onAppear {
            AppState.shared.allowLandscape = true
            preparePlayer()
        }
        .onDisappear {
            AppState.shared.allowLandscape = false
            player?.pause()
        }
        .onChange(of: entry?.status) { _ in preparePlayer() }
    }

    @ViewBuilder private var playerArea: some View {
        if let player {
            VideoPlayer(player: player)
        } else if let block {
            message(block, icon: "exclamationmark.triangle")
        } else if net.isOnline && !youtube.isEmpty {
            YouTubeEmbed(videoId: youtube)
        } else {
            message("أنت بدون إنترنت. حمّل الفيديو عندما يتوفر الاتصال لتشاهده بدونه.", icon: "wifi.slash")
        }
    }

    private func message(_ t: String, icon: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.largeTitle)
            Text(t).multilineTextAlignment(.center).font(.subheadline)
        }
        .foregroundColor(.white).padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func preparePlayer() {
        guard player == nil, let e = entry, e.isDone else { return }
        if let reason = dm.playBlockReason(e) {
            block = reason
            return
        }
        block = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let p = AVPlayer(url: dm.fileURL(e))
        p.allowsExternalPlayback = AppState.shared.user?.canCapture ?? false
        p.preventsDisplaySleepDuringVideoPlayback = true
        player = p
        p.play()
    }
}

struct DownloadCard: View {
    let key: String
    let title: String
    let course: String
    let youtube: String

    @ObservedObject private var dm = DownloadManager.shared
    @EnvironmentObject var net: Net
    @State private var available: Bool? = nil
    @State private var confirmDelete = false

    var body: some View {
        let e = dm.entries[key]
        VStack(alignment: .leading, spacing: 10) {
            Text("المشاهدة بدون إنترنت").font(.subheadline.bold())
            if let e {
                switch e.status {
                case .done:
                    Label("محمّل على الهاتف • يبقى \(e.daysLeft) يوماً • \(formatSize(e.total))", systemImage: "checkmark.circle.fill")
                        .font(.footnote).foregroundColor(.fahGreen)
                    Button(role: .destructive) { confirmDelete = true } label: { Label("حذف من الهاتف", systemImage: "trash") }
                case .queued, .running:
                    ProgressView(value: e.fraction).tint(.fahBlue)
                    Text(e.total > 0 ? "\(formatSize(e.bytes)) / \(formatSize(e.total)) — \(Int(e.fraction * 100))٪" : "جارٍ بدء التحميل…")
                        .font(.footnote).foregroundColor(.secondary)
                    HStack {
                        Button { dm.pause(key) } label: { Label("إيقاف مؤقت", systemImage: "pause.fill") }
                        Spacer()
                        Button(role: .destructive) { dm.delete(key) } label: { Label("إلغاء", systemImage: "xmark") }
                    }
                case .paused, .failed:
                    if e.total > 0 { ProgressView(value: e.fraction).tint(.orange) }
                    Text(e.status == .paused ? "التحميل متوقف مؤقتاً." : e.error).font(.footnote).foregroundColor(e.status == .failed ? .fahRed : .secondary)
                    HStack {
                        Button { dm.resume(key) } label: { Label("متابعة", systemImage: "play.fill") }.disabled(!net.isOnline)
                        Spacer()
                        Button(role: .destructive) { dm.delete(key) } label: { Label("حذف", systemImage: "trash") }
                    }
                }
            } else if available == true {
                Button {
                    dm.start(key: key, title: title, course: course, post: 0, youtube: youtube)
                } label: {
                    Label("تحميل الفيديو", systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!net.isOnline)
            } else {
                Text(available == nil ? "جارٍ التحقق…" : "تحميل هذا الفيديو غير مفعّل بعد من طرف الإدارة.")
                    .font(.footnote).foregroundColor(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color(.systemBackground)))
        .task {
            available = MappedCache.keys?.contains(key)
            guard dm.entries[key] == nil else { return }
            if let keys = try? await Api.shared.mapped() {
                MappedCache.keys = keys
                available = keys.contains(key)
            }
            if available == nil { available = false }
        }
        .confirmationDialog("حذف الفيديو من الهاتف؟", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("حذف", role: .destructive) { dm.delete(key) }
            Button("إلغاء", role: .cancel) {}
        }
    }
}

struct YouTubeEmbed: UIViewRepresentable {
    let videoId: String

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsPictureInPictureMediaPlayback = false
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.allowsLinkPreview = false
        w.isOpaque = false
        w.backgroundColor = .black
        w.scrollView.isScrollEnabled = false
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>html,body{margin:0;background:#000;height:100%}iframe{position:absolute;inset:0;width:100%;height:100%;border:0}</style></head>
        <body><iframe src="https://www.youtube-nocookie.com/embed/\(videoId)?playsinline=1&rel=0&modestbranding=1&autoplay=1&fs=0&disablekb=1"
        allow="autoplay; encrypted-media"></iframe></body></html>
        """
        w.loadHTMLString(html, baseURL: URL(string: Config.site))
        return w
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/* ======================= الوثائق ======================= */

enum PdfSource {
    case web(URL)
    case doc(DocInfo)
    var id: String {
        switch self {
        case .web(let u): return u.absoluteString
        case .doc(let d): return d.url
        }
    }
}

struct PdfScreen: View {
    let source: PdfSource
    let title: String
    @Environment(\.dismiss) private var dismiss
    @State private var document: PDFDocument?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let document {
                    PDFKitView(document: document).screenProtected()
                } else if let error {
                    EmptyStateView(icon: "doc.badge.ellipsis", text: error)
                } else {
                    ProgressView("جارٍ فتح الوثيقة…")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        do {
            var data: Data
            switch source {
            case .doc(let d):
                if let local = OfflineStore.shared.localDoc(d) { data = local }
                else { data = try await Api.shared.document(post: d.post ?? 0, id: d.id, url: d.url) }
            case .web(let u):
                data = try await Api.shared.fetch(u, cookies: await WebController.shared.cookies(for: u))
            }
            data = pdfBody(data) ?? data
            guard let doc = PDFDocument(data: data) else { throw ApiError(status: 500, code: "pdf", message: "تعذّر فتح هذه الوثيقة.") }
            document = doc
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// بعض الوثائق تصل مع بايتات قبل بداية ملف PDF
func pdfBody(_ b: Data) -> Data? {
    let sig = Data("%PDF-".utf8)
    guard let r = b.range(of: sig, in: 0..<min(b.count, 1100)) else { return nil }
    return r.lowerBound == 0 ? b : b.subdata(in: r.lowerBound..<b.count)
}

struct PDFKitView: UIViewRepresentable {
    let document: PDFDocument
    func makeUIView(context: Context) -> PDFView {
        let v = NoCopyPDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displayDirection = .vertical
        v.document = document
        return v
    }
    func updateUIView(_ uiView: PDFView, context: Context) {}
}
