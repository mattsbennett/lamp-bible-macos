import LampCore

/// The one owner of a writing workspace's tree, core's
/// (`LampWritingWorkspaceFiles`), under the name this app's code calls it.
public typealias WritingWorkspaceFiles = LampWritingWorkspaceFiles

public typealias WorkspaceTextFileSnapshot = LampWorkspaceTextFileSnapshot
public typealias WorkspaceTextFileStore = LampWorkspaceTextFileStore
/// A document just made, and what the library took down of it.
public typealias WorkspaceNewDocument = (snapshot: WorkspaceTextFileSnapshot, outcome: LampDocumentSaveOutcome)
public typealias WorkspaceContextFileStore = LampWorkspaceContextFileStore

/// The name a writing's file is shown by. Core's, because the phone names
/// the documents a writing chat links to as the Mac's tabs do.
public typealias WorkspaceDocumentTitle = LampWorkspaceDocumentTitle
