import Foundation

/// What a dialog says and offers: a title, an explanation and the two answers. The caller owns the value (nil is "no dialog")
/// and what each answer does; the dialog itself holds no state.
public struct XDialog: Equatable, Sendable {
    public var title: String
    public var message: String
    public var confirmTitle: String
    public var cancelTitle: String
    /// The confirming answer throws something away (it is drawn in the danger colour rather than the primary one).
    public var isDestructive: Bool

    public init(title: String, message: String = "", confirmTitle: String = "OK", cancelTitle: String = "CANCEL", isDestructive: Bool = false) {
        self.title = title; self.message = message
        self.confirmTitle = confirmTitle; self.cancelTitle = cancelTitle; self.isDestructive = isDestructive
    }
}

/// The face of a dialog: title, message and the two answers. `id` prefixes the ids of the two buttons
/// (`<id>.cancel`, `<id>.confirm`) so a script or a test can answer it.
struct _DialogCard: XView {
    let dialog: XDialog
    let id: String
    let palette: XPalette
    let onConfirm: @Sendable () -> Void
    let onCancel: @Sendable () -> Void

    var body: some XView {
        VStack(alignment: .leading, spacing: 14) {
            Text(dialog.title, size: 15, color: .white)
            if !dialog.message.isEmpty {
                Text(dialog.message, size: 11, color: .gray)
            }
            HStack(spacing: 10) {
                Spacer()
                Text(dialog.cancelTitle, size: 11, color: .white).padding(9)
                    .background { RoundedRectangle(cornerRadius: 6, fill: palette.neutral.raised) }
                    .onTapGesture(id: "\(id).cancel", label: dialog.cancelTitle, onCancel)
                Text(dialog.confirmTitle, size: 11, color: .white).padding(9)
                    .background { RoundedRectangle(cornerRadius: 6, fill: dialog.isDestructive ? palette.danger.fill : palette.primary.fill) }
                    .onTapGesture(id: "\(id).confirm", label: dialog.confirmTitle, onConfirm)
            }
        }.padding(18).frame(width: .pt(320), alignment: .leading)
            .background { RoundedRectangle(cornerRadius: 8, fill: palette.neutral.raisedHigh) }
    }
}

public extension XView {
    /// A question the user answers before anything happens: a modal dialog over this view while `dialog` is not nil.
    /// Tapping outside it, like the cancel button, calls `onCancel`; the confirm button calls `onConfirm`. Neither clears
    /// `dialog` by itself: the caller does that in whichever it handles. `id` names the dialog (its focus scope and the
    /// prefix of its button ids), so two dialogs on one screen need two ids.
    func dialog(
        _ dialog: XDialog?,
        id: String = "dialog",
        palette: XPalette = .standard,
        onConfirm: @escaping @Sendable () -> Void,
        onCancel: @escaping @Sendable () -> Void
    ) -> some XView {
        sheet(isPresented: dialog != nil, scope: FocusScopeID(rawValue: id), onDismiss: onCancel) {
            if let dialog {
                _DialogCard(dialog: dialog, id: id, palette: palette, onConfirm: onConfirm, onCancel: onCancel)
            } else {
                Text("", size: 1, color: .white)
            }
        }
    }
}
