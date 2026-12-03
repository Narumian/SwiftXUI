import Foundation

/// A storage adapter must reject a write if the contents have changed since
/// `expected` was read. `nil` means that the document must not already exist.
/// Adapters are responsible for coordinating their own I/O and permissions.
public protocol DocumentStorage: Sendable {
    associatedtype Location: Sendable
    func read(from location: Location) throws -> Data
    func write(_ data: Data, to location: Location, replacing expected: Data?) throws
}

/// Converts between a document and its on-disk representation. The session's
/// internal JSON snapshots are independent of this format.
public struct DocumentCodec<Document: Codable & Sendable>: Sendable {
    public let encode: @Sendable (Document) throws -> Data
    public let decode: @Sendable (Data) throws -> Document

    public init(encode: @escaping @Sendable (Document) throws -> Data,
                decode: @escaping @Sendable (Data) throws -> Document) {
        self.encode = encode
        self.decode = decode
    }

    public static var json: Self {
        Self(encode: { value in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(value)
        }, decode: { try JSONDecoder().decode(Document.self, from: $0) })
    }
}

public enum DocumentSessionError: Error, Equatable, Sendable, LocalizedError {
    case closed
    case unsavedChanges
    case undoUnavailable
    case redoUnavailable
    case externalModification
    case editInProgress
    case noEditInProgress

    public var errorDescription: String? {
        switch self {
        case .closed: "This document session is closed."
        case .unsavedChanges: "This document has unsaved changes."
        case .undoUnavailable: "There is no edit to undo."
        case .redoUnavailable: "There is no edit to redo."
        case .externalModification: "The document changed on disk since it was opened. Reopen it before editing again."
        case .editInProgress: "Finish or cancel the current edit before saving."
        case .noEditInProgress: "There is no edit in progress to finish or cancel."
        }
    }
}

/// What a conflicting save found: the storage's contents now (`nil` when unreadable or missing), what the
/// session had last saved or read, and what the save wrote over it.
public struct DocumentExternalChange: Sendable {
    public let onDisk: Data?
    public let expected: Data?
    public let replacement: Data
}

/// Immutable metadata suitable for presenting commands and save state.
public struct DocumentStatus: Equatable, Sendable {
    public let isClosed: Bool
    public let isDirty: Bool
    public let canUndo: Bool
    public let canRedo: Bool
    public let undoName: String?
    public let redoName: String?
    /// The marker the next undo (or redo) steps over, when that step is one (`DocumentSession.mark`): the document stays as
    /// it is, and what the marker stands for is the caller's to take back (or to make again).
    public let undoMarker: UUID?
    public let redoMarker: UUID?
}

/// Owns one document and its history. The document must encode its complete
/// persistent state. Values returned to callers are decoded copies; mutation
/// only becomes part of the session through `edit`.
///
/// Storage methods are synchronous and run on this actor. Implementations
/// should avoid lengthy operations or provide their own dedicated execution
/// strategy. Platform access tokens and restoration belong to the host.
public actor DocumentSession<Document: Codable & Sendable, Storage: DocumentStorage> {
    private struct Entry: Sendable {
        let name: String
        let before: Data
        let after: Data
        let beforeID: UUID
        let afterID: UUID
        /// How many amendments both snapshots already hold; the later ones are made to them when they are restored.
        let amended: Int
        /// Set for a step that changes nothing in the document (`mark`): it has no snapshots.
        var marker: UUID? = nil
    }
    private struct Group: Sendable {
        let name: String
        let before: Data
        let beforeID: UUID
    }

    private let storage: Storage
    private let codec: DocumentCodec<Document>
    private let location: Storage.Location
    private var current: Data
    private var currentID = UUID()
    private var savedID: UUID?
    private var savedData: Data?
    private var undoEntries: [Entry] = []
    private var redoEntries: [Entry] = []
    private var closed = false
    private var group: Group?
    /// The `amend` changes the history's snapshots do not all hold yet; `amendments[0]` is amendment number
    /// `amendmentBase`. Kept only back to the oldest entry's `amended`.
    private var amendments: [@Sendable (inout Document) throws -> Void] = []
    private var amendmentBase = 0
    private var amendmentCount: Int { amendmentBase + amendments.count }
    /// The most undo steps kept; older ones are dropped. Each step holds a whole snapshot of the document.
    public let historyLimit: Int

    private init(document: Data, location: Storage.Location, storage: Storage, codec: DocumentCodec<Document>, savedData: Data?, historyLimit: Int) {
        self.current = document
        self.location = location
        self.storage = storage
        self.codec = codec
        self.savedData = savedData
        self.historyLimit = max(1, historyLimit)
        if savedData != nil { self.savedID = currentID }
    }

    /// Creates a dirty, unsaved document. The destination is not touched until save.
    public static func create(_ document: Document, at location: Storage.Location, storage: Storage, codec: DocumentCodec<Document> = .json,
                              historyLimit: Int = 50) throws -> Self {
        try Self(document: encode(document), location: location, storage: storage, codec: codec, savedData: nil, historyLimit: historyLimit)
    }

    /// A failed read or decode leaves any existing session untouched.
    public static func open(at location: Storage.Location, storage: Storage, codec: DocumentCodec<Document> = .json,
                            historyLimit: Int = 50) throws -> Self {
        let data = try storage.read(from: location)
        let document = try codec.decode(data)
        return try Self(document: encode(document), location: location, storage: storage, codec: codec, savedData: data, historyLimit: historyLimit)
    }

    public func document() throws -> Document {
        try requireOpen()
        return try JSONDecoder().decode(Document.self, from: current)
    }

    public func status() -> DocumentStatus {
        DocumentStatus(isClosed: closed, isDirty: !closed && savedID != currentID,
                       canUndo: !closed && group == nil && !undoEntries.isEmpty, canRedo: !closed && group == nil && !redoEntries.isEmpty,
                       undoName: closed ? nil : undoEntries.last?.name,
                       redoName: closed ? nil : redoEntries.last?.name,
                       undoMarker: closed || group != nil ? nil : undoEntries.last?.marker,
                       redoMarker: closed || group != nil ? nil : redoEntries.last?.marker)
    }

    /// One invocation is one atomic undo step. Throwing discards the edit.
    @discardableResult
    public func edit(_ name: String, _ change: @Sendable (inout Document) throws -> Void) throws -> Bool {
        try requireOpen()
        guard group == nil else { throw DocumentSessionError.editInProgress }
        var value = try JSONDecoder().decode(Document.self, from: current)
        try change(&value)
        let next = try Self.encode(value)
        guard next != current else { return false }
        let nextID = UUID()
        record(Entry(name: name, before: current, after: next, beforeID: currentID, afterID: nextID, amended: amendmentCount))
        current = next
        currentID = nextID
        return true
    }

    /// Changes the document without an undo step, for what is not an edit but is kept with the document (a choice made
    /// while performing). The change is made to every state the history can go back or forward to as well, so an undo or a
    /// redo of another edit never brings the old value back. The history's snapshots are not rewritten here (that cost
    /// grew with the history on every call): the change is kept and made to a snapshot when an undo or redo restores it.
    /// A change that throws on an older snapshot is left out of that one.
    public func amend(_ change: @escaping @Sendable (inout Document) throws -> Void) throws {
        try requireOpen()
        guard group == nil else { throw DocumentSessionError.editInProgress }
        var value = try JSONDecoder().decode(Document.self, from: current)
        try change(&value)
        let next = try Self.encode(value)
        guard next != current else { return }
        current = next
        currentID = UUID()
        amendments.append(change)
        dropHeldAmendments()
    }

    /// A step that changes nothing in the document. It stands in the history, in order with the edits, for a change kept
    /// somewhere else: something the application did outside its document and still wants taken back in turn. Undoing or
    /// redoing it leaves the document as it is; `status()` says beforehand that the next step is this marker, and the caller
    /// takes its own change back or makes it again. Like an edit it ends what could be redone.
    public func mark(_ name: String, id: UUID) throws {
        try requireOpen()
        guard group == nil else { throw DocumentSessionError.editInProgress }
        record(Entry(name: name, before: Data(), after: Data(), beforeID: currentID, afterID: currentID, amended: amendmentCount, marker: id))
    }

    public func undo() throws {
        try requireOpen()
        guard group == nil else { throw DocumentSessionError.editInProgress }
        guard let entry = undoEntries.last else { throw DocumentSessionError.undoUnavailable }
        if entry.marker != nil {
            undoEntries.removeLast()
            redoEntries.append(entry)
            return
        }
        let restored = try restoring(entry.before, amended: entry.amended)
        undoEntries.removeLast()
        current = restored
        currentID = entry.beforeID
        redoEntries.append(entry)
    }

    public func redo() throws {
        try requireOpen()
        guard group == nil else { throw DocumentSessionError.editInProgress }
        guard let entry = redoEntries.last else { throw DocumentSessionError.redoUnavailable }
        if entry.marker != nil {
            redoEntries.removeLast()
            undoEntries.append(entry)
            return
        }
        let restored = try restoring(entry.after, amended: entry.amended)
        redoEntries.removeLast()
        current = restored
        currentID = entry.afterID
        undoEntries.append(entry)
    }

    /// A failed write does not change the save point or undo history.
    public func save() throws {
        try requireOpen()
        guard group == nil else { throw DocumentSessionError.editInProgress }
        let value = try JSONDecoder().decode(Document.self, from: current)
        let data = try codec.encode(value)
        try storage.write(data, to: location, replacing: savedData)
        savedData = data
        savedID = currentID
    }

    /// For a host that is the authoritative editor (a live show must never stop on a conflict): the session's
    /// state replaces whatever is on disk now, and the disk becomes the new comparison baseline. Whatever
    /// the other writer changed is lost. Returns what was found on disk and what the session expected, so the
    /// host can record what differed.
    @discardableResult
    public func saveOverwritingExternalChanges() throws -> DocumentExternalChange {
        try requireOpen()
        guard group == nil else { throw DocumentSessionError.editInProgress }
        let value = try JSONDecoder().decode(Document.self, from: current)
        let data = try codec.encode(value)
        let onDisk = try? storage.read(from: location)
        let change = DocumentExternalChange(onDisk: onDisk, expected: savedData, replacement: data)
        try storage.write(data, to: location, replacing: onDisk)
        savedData = data
        savedID = currentID
        return change
    }

    /// Closing a dirty session requires an explicit discard decision.
    public func close(discardChanges: Bool = false) throws {
        try requireOpen()
        guard group == nil || discardChanges else { throw DocumentSessionError.editInProgress }
        guard discardChanges || savedID == currentID else { throw DocumentSessionError.unsavedChanges }
        closed = true
        undoEntries.removeAll()
        redoEntries.removeAll()
        dropHeldAmendments()
        group = nil
    }

    /// Start an interactive edit. Updates are visible immediately and are
    /// committed as one undo step, or rolled back by `cancelEditGroup`.
    public func beginEditGroup(_ name: String) throws {
        try requireOpen()
        guard group == nil else { throw DocumentSessionError.editInProgress }
        group = Group(name: name, before: current, beforeID: currentID)
    }

    public func updateEditGroup(_ change: @Sendable (inout Document) throws -> Void) throws {
        try requireOpen()
        guard let group else { throw DocumentSessionError.noEditInProgress }
        var value = try JSONDecoder().decode(Document.self, from: current)
        try change(&value)
        let next = try Self.encode(value)
        guard next != current else { return }
        current = next
        currentID = next == group.before ? group.beforeID : UUID()
    }

    public func endEditGroup() throws {
        try requireOpen()
        guard let group else { throw DocumentSessionError.noEditInProgress }
        if current != group.before {
            // `amend` refuses to run while a group is open, so both snapshots hold every amendment so far.
            record(Entry(name: group.name, before: group.before, after: current,
                         beforeID: group.beforeID, afterID: currentID, amended: amendmentCount))
        }
        self.group = nil
    }

    public func cancelEditGroup() throws {
        try requireOpen()
        guard let group else { throw DocumentSessionError.noEditInProgress }
        current = group.before
        currentID = group.beforeID
        self.group = nil
    }

    /// A new undo step: the redo side is gone, and the oldest steps beyond `historyLimit` are dropped.
    private func record(_ entry: Entry) {
        undoEntries.append(entry)
        redoEntries.removeAll()
        if undoEntries.count > historyLimit { undoEntries.removeFirst(undoEntries.count - historyLimit) }
        dropHeldAmendments()
    }

    /// A snapshot from the history with the amendments made since it was taken.
    private func restoring(_ snapshot: Data, amended: Int) throws -> Data {
        let pending = amendments.dropFirst(max(0, amended - amendmentBase))
        guard !pending.isEmpty else { return snapshot }
        var value = try JSONDecoder().decode(Document.self, from: snapshot)
        for change in pending {
            var changed = value
            if (try? change(&changed)) != nil { value = changed }
        }
        return try Self.encode(value)
    }

    /// Forgets the amendments every snapshot in the history already holds.
    private func dropHeldAmendments() {
        let oldest = (undoEntries + redoEntries).map(\.amended).min() ?? amendmentCount
        let held = min(max(0, oldest - amendmentBase), amendments.count)
        guard held > 0 else { return }
        amendments.removeFirst(held)
        amendmentBase += held
    }

    private func requireOpen() throws {
        guard !closed else { throw DocumentSessionError.closed }
    }

    private static func encode(_ document: Document) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(document)
    }
}
