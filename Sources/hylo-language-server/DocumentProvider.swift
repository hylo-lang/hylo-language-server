import Foundation
import HyloLanguageServerCore
import LanguageServerProtocol

/// The workspace shared by the request and notification handlers of a server.
actor DocumentProvider {

  /// The workspace.
  private var workspace: Workspace

  /// Creates an instance sharing `workspace`.
  init(_ workspace: Workspace) {
    self.workspace = workspace
  }

  /// Applies `update` to the workspace and returns its result.
  func update<T: Sendable>(_ update: (inout Workspace) throws -> T) rethrows -> T {
    try update(&workspace)
  }

  /// Returns the result of `query` on the workspace.
  func query<T: Sendable>(_ query: (Workspace) throws -> T) rethrows -> T {
    try query(workspace)
  }

  /// Returns the result of `query` on the workspace, after reading the document at `uri` from disk
  /// if the client did not open it.
  ///
  /// Clients may send requests about documents they did not open.
  /// - See https://github.com/microsoft/language-server-protocol/issues/1912
  func query<T: Sendable>(
    openingIfNeeded uri: DocumentUri, _ query: (Workspace) throws -> T
  ) throws -> T {
    try openIfNeeded(uri)
    return try query(workspace)
  }

  /// Applies `update` to the workspace and returns its result, after reading the document at
  /// `uri` from disk if the client did not open it.
  func update<T: Sendable>(
    openingIfNeeded uri: DocumentUri, _ update: (inout Workspace) throws -> T
  ) throws -> T {
    try openIfNeeded(uri)
    return try update(&workspace)
  }

  /// Opens the document at `uri` with the contents of its file unless it is open.
  private func openIfNeeded(_ uri: DocumentUri) throws {
    let u = try AbsoluteURL(fromUrlString: uri)
    if !workspace.isOpen(u) && !u.isManifest {
      workspace.open(Document(uri: u, version: 0, text: try contents(of: u)))
    }
  }

  /// Returns the contents of the file at `u`.
  private func contents(of u: AbsoluteURL) throws -> String {
    do {
      return try String(contentsOfFile: u.nativePath, encoding: .utf8)
    } catch {
      throw LSPError.invalidParameter(message: "Cannot read \(u): \(error)")
    }
  }

}
