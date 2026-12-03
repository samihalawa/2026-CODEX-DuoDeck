import SwiftUI
import UIKit

// ChoiceDialog and alerts on the open iPhone Duo (layouts.md, "Dialogs" and "Alerts"; FAMILY_RULES:
// nothing interactive on the fold). A system confirmation dialog spans the bottom of the whole
// screen and an alert is centred on it, so on the open Duo held sideways both lie across the fold.
// There the same question is a popover inside one pane: the pane of the row or button that asked,
// or the leading pane when the view that asks spans both. Everywhere else it is the system
// `confirmationDialog` or `alert`, unchanged.

extension View {
    func foldSafeConfirmationDialog<A: View, M: View>(_ title: String, isPresented: Binding<Bool>,
                                                       titleVisibility: Visibility = .automatic,
                                                       @ViewBuilder actions: @escaping () -> A,
                                                       @ViewBuilder message: @escaping () -> M) -> some View {
        modifier(FoldSafeQuestion(kind: .dialog, title: title, isPresented: isPresented,
                                  titleVisibility: titleVisibility, actions: actions, message: message))
    }

    func foldSafeConfirmationDialog<A: View>(_ title: String, isPresented: Binding<Bool>,
                                             titleVisibility: Visibility = .automatic,
                                             @ViewBuilder actions: @escaping () -> A) -> some View {
        modifier(FoldSafeQuestion(kind: .dialog, title: title, isPresented: isPresented,
                                  titleVisibility: titleVisibility, actions: actions, message: { EmptyView() }))
    }

    func foldSafeAlert<A: View, M: View>(_ title: String, isPresented: Binding<Bool>,
                                         @ViewBuilder actions: @escaping () -> A,
                                         @ViewBuilder message: @escaping () -> M) -> some View {
        modifier(FoldSafeQuestion(kind: .alert, title: title, isPresented: isPresented,
                                  titleVisibility: .visible, actions: actions, message: message))
    }

    func foldSafeAlert<A: View>(_ title: String, isPresented: Binding<Bool>,
                                @ViewBuilder actions: @escaping () -> A) -> some View {
        modifier(FoldSafeQuestion(kind: .alert, title: title, isPresented: isPresented,
                                  titleVisibility: .visible, actions: actions, message: { EmptyView() }))
    }
}

/// Whether a system dialog or alert would lie across the fold now: the Duo open (flat or
/// half-open) and held sideways.
enum FoldSafety {
    static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }

    static func questionsCrossFold(_ duo: DuoEnvironment) -> Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "DuoDeckDialogPopover") == "1" { return true }
        #endif
        guard duo.hinge == .partiallyOpen || duo.hinge == .fullyOpen, let bounds = window?.bounds else { return false }
        return bounds.width > bounds.height
    }

    /// Where, in a view whose frame on screen is `frame`, the question's popover is anchored: the
    /// centre of the pane the view lies in, or of the leading pane when it spans the fold.
    static func anchor(in frame: CGRect, screenWidth: CGFloat) -> CGPoint {
        let fold = screenWidth / 2
        let gutter: CGFloat = foldGutter / 2
        let y = frame.height / 2
        if frame.maxX <= fold + gutter || frame.minX >= fold - gutter { return CGPoint(x: frame.width / 2, y: y) }
        let leadingMid = (max(frame.minX, 0) + fold - gutter) / 2
        return CGPoint(x: leadingMid - frame.minX, y: y)
    }
}

private struct FoldSafeQuestion<A: View, M: View>: ViewModifier {
    enum Kind { case dialog, alert }
    let kind: Kind
    let title: String
    @Binding var isPresented: Bool
    let titleVisibility: Visibility
    let actions: () -> A
    let message: () -> M
    @Environment(\.duoEnvironment) private var duo

    func body(content: Content) -> some View {
        let inPane = FoldSafety.questionsCrossFold(duo)
        let system = Binding(get: { isPresented && !inPane }, set: { isPresented = $0 })
        Group {
            switch kind {
            case .dialog:
                content.confirmationDialog(title, isPresented: system, titleVisibility: titleVisibility,
                                           actions: actions, message: message)
            case .alert:
                content.alert(title, isPresented: system, actions: actions, message: message)
            }
        }
        .overlay {
            GeometryReader { geo in
                let point = FoldSafety.anchor(in: geo.frame(in: .global),
                                              screenWidth: FoldSafety.window?.bounds.width ?? geo.size.width)
                Color.clear
                    .frame(width: 1, height: 1)
                    .position(point)
                    .popover(isPresented: Binding(get: { isPresented && inPane }, set: { isPresented = $0 }),
                             attachmentAnchor: .point(.center)) {
                        question.presentationCompactAdaptation(.popover)
                    }
            }
            .allowsHitTesting(false)
        }
    }

    /// The same title, message and buttons, laid out as the system lays a dialog's.
    private var question: some View {
        VStack(spacing: 12) {
            Text(title).font(.headline).multilineTextAlignment(.center)
            message()
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            VStack(spacing: 8) {
                actions()
            }
            .textFieldStyle(.roundedBorder)
            // Any button closes the question after its action, as a dialog's buttons do.
            .buttonStyle(ClosingButtonStyle(close: { isPresented = false }))
            .controlSize(.large)
            .frame(maxWidth: .infinity)
        }
        .padding(20)
        .frame(width: 300)
    }
}

/// A bordered system button that also closes the popover it is in, after its own action.
private struct ClosingButtonStyle: PrimitiveButtonStyle {
    let close: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role) {
            configuration.trigger()
            close()
        } label: {
            configuration.label.frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
    }
}
