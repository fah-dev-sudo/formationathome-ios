import SwiftUI
import UIKit
import PDFKit

/*
 حماية المحتوى من التصوير والنسخ (مثل تطبيق الأندرويد):
 - iOS لا يسمح بمنع لقطة الشاشة نفسها، لكن المحتوى الموضوع داخل "طبقة آمنة"
   (نفس الطبقة التي تخفي كلمات السر) يظهر أسود في لقطات الشاشة وتسجيل الشاشة والبث.
 - عند أخذ لقطة شاشة يظهر تنبيه للأستاذ.
 - حسابات الإدارة (capture) مستثناة كما في الأندرويد.
*/

/// منظر UIKit يضع محتواه داخل الطبقة الآمنة لحقل كلمة السر
final class SecureCanvasView: UIView {
    private let field = UITextField()
    private(set) var canvas: UIView?

    init(content: UIView, protected: Bool) {
        super.init(frame: .zero)
        backgroundColor = .clear
        var host: UIView = self
        if protected {
            field.isSecureTextEntry = true
            if let secure = field.layer.sublayers?.first?.delegate as? UIView {
                secure.subviews.forEach { $0.removeFromSuperview() }
                secure.isUserInteractionEnabled = true
                secure.translatesAutoresizingMaskIntoConstraints = false
                addSubview(secure)
                NSLayoutConstraint.activate([
                    secure.leadingAnchor.constraint(equalTo: leadingAnchor),
                    secure.trailingAnchor.constraint(equalTo: trailingAnchor),
                    secure.topAnchor.constraint(equalTo: topAnchor),
                    secure.bottomAnchor.constraint(equalTo: bottomAnchor),
                ])
                canvas = secure
                host = secure
            }
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            content.topAnchor.constraint(equalTo: host.topAnchor),
            content.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// يحمي منظر UIKit جاهز (مثل متصفح المنصة)
struct ProtectedUIView: UIViewRepresentable {
    let view: UIView
    let protected: Bool

    func makeUIView(context: Context) -> SecureCanvasView {
        view.removeFromSuperview()
        return SecureCanvasView(content: view, protected: protected)
    }

    func updateUIView(_ uiView: SecureCanvasView, context: Context) {}
}

/// يحمي محتوى SwiftUI
struct ProtectedContent<Content: View>: UIViewRepresentable {
    let protected: Bool
    let content: Content

    func makeCoordinator() -> UIHostingController<Content> {
        let h = UIHostingController(rootView: content)
        h.view.backgroundColor = .clear
        return h
    }

    func makeUIView(context: Context) -> SecureCanvasView {
        SecureCanvasView(content: context.coordinator.view, protected: protected)
    }

    func updateUIView(_ uiView: SecureCanvasView, context: Context) {
        context.coordinator.rootView = content
    }
}

extension View {
    /// يخفي المحتوى من لقطات الشاشة والتسجيل، ويعرض تنبيهاً عند أخذ لقطة
    func screenProtected() -> some View { modifier(ScreenProtectionModifier()) }
}

struct ScreenProtectionModifier: ViewModifier {
    @EnvironmentObject var app: AppState
    @State private var warn = false

    func body(content: Content) -> some View {
        let protected = !(app.user?.canCapture ?? false)
        ProtectedContent(protected: protected, content: content.environmentObject(app))
            .captureShield()
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
                if protected { warn = true }
            }
            .alert("المحتوى محمي", isPresented: $warn) {
                Button("حسناً", role: .cancel) {}
            } message: {
                Text("تصوير الشاشة غير مسموح. المحتوى المحمي لا يظهر في الصور.")
            }
    }
}

/// عارض PDF بدون نسخ أو مشاركة
final class NoCopyPDFView: PDFView {
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }

    override func buildMenu(with builder: UIMenuBuilder) {
        builder.remove(menu: .standardEdit)
        builder.remove(menu: .share)
        builder.remove(menu: .lookup)
        builder.remove(menu: .learn)
        super.buildMenu(with: builder)
    }

    override func addGestureRecognizer(_ g: UIGestureRecognizer) {
        // منع الضغط المطوّل (تحديد النص)
        if g is UILongPressGestureRecognizer { g.isEnabled = false }
        super.addGestureRecognizer(g)
    }
}
