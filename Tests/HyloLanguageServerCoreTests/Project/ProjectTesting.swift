import FrontEnd
import JSONRPC
import LanguageServerProtocol
import Logging

@testable import HyloLanguageServerCore

/// Returns a workspace configured with the folder `/w` of a file system holding `files`, with the
/// standard library `standardLibrary`, or the bundled one if `nil`, and the initialization options
/// `options`.
func projectWorkspace(
  _ files: [AbsoluteURL: String], options: LSPAny? = nil, standardLibrary: [SourceFile]? = nil
) throws -> Workspace {
  var w = Workspace(
    standardLibrary: try standardLibrary ?? bundledStandardLibrary(),
    logger: Logger(label: "project", factory: SwiftLogNoOpLogHandler.init),
    fileSystem: InMemoryFileSystem(files))
  _ = w.initialize(
    InitializeParams(
      processId: nil, locale: nil, rootPath: nil, rootUri: "file:///w",
      initializationOptions: options, capabilities: noCapabilities, trace: nil,
      workspaceFolders: nil))
  return w
}

/// Returns the parameters of opening `text` at `u`.
func didOpen(_ u: AbsoluteURL, _ text: String) -> DidOpenTextDocumentParams {
  .init(textDocument: .init(uri: u.description, languageId: "hylo", version: 0, text: text))
}

/// The capabilities of a client supporting nothing optional.
let noCapabilities = ClientCapabilities(
  workspace: nil, textDocument: nil, window: nil, general: nil, experimental: nil)
