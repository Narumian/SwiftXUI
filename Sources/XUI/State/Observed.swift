/// What views read of the world outside them while they are declared.
///
/// A view is declared from its own state and from what it is handed; what it is handed is often a way to read something
/// that lives elsewhere and changes there (a document, what plays). Read through here, the reading is noted for whatever
/// is being declared: a subtree kept from one frame to the next (`RetainedLayout`), and the screen as a whole, are
/// declared again once what they read is told differently. Nobody lists what a view depends on; reading it is the list.
///
/// What is told need not be the whole of what is read. A view that is declared from which sliders there are, and paints
/// where each stands, tells of the sliders and leaves their places out: turning one then declares nothing again.
///
/// Outside a declaration (a view painting, another thread) reading notes nothing and costs nothing more: what is read
/// while painting is read again at the next frame.
public enum Observed {
    /// The store whose views are being declared in this task, while a kept subtree or the screen is declared.
    @TaskLocal static var declaring: StateStore?

    /// Reads what `key` names. `told` is what of it the views are declared from, asked again once a frame for as long as
    /// something kept has read it; a key names one thing wherever it is read, so every reading of it must tell the same.
    public static func read<Value, Told: Equatable>(_ key: some Hashable, _ read: @escaping () -> Value,
                                                    told: @escaping (Value) -> Told) -> Value {
        let value = read()
        declaring?.noteOutside(AnyHashable(key)) { told(read()) }
        return value
    }

    /// Reads what `key` names, all of which the views are declared from.
    public static func read<Value: Equatable>(_ key: some Hashable, _ read: @escaping () -> Value) -> Value {
        Self.read(key, read) { $0 }
    }

    /// Whether a view is being declared here and now: what is read is noted.
    public static var isDeclaring: Bool { declaring != nil }
}
