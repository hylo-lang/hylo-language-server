import Foundation
import HyloLanguageServerCore
import JSONRPC
import LanguageServer
import LanguageServerProtocol
import Logging
import Semaphore

/// A handler for observing LSP notifications from the client and adjusting the server state.
struct HyloNotificationHandler: NotificationHandler {

  /// The connection to the client.
  let connection: JSONRPCClientConnection

  /// The channel of `connection`, which sends requests that `connection` cannot send.
  let channel: DataChannel

  /// Where diagnostics of the server itself are logged.
  let logger: Logger

  /// The documents of the client.
  let documents: DocumentProvider

  /// Signaled when the client asks the server to exit.
  let exitSemaphore: AsyncSemaphore

  func handleNotification(_ notification: ClientNotification) async {
    let t0 = Date()
    logger.debug("Begin handle notification: \(notification.method)")
    await defaultNotificationDispatch(notification)
    let t = Date().timeIntervalSince(t0)
    logger.debug("Complete handle notification: \(notification.method), after \(Int(t*1000))ms")
  }

  func initialized(_ params: InitializedParams) async {
    await registerWatchedFiles()
  }

  func exit() async {
    await connection.stop()
    exitSemaphore.signal()
  }

  func textDocumentDidOpen(_ params: DidOpenTextDocumentParams) async {
    do {
      if try await documents.open(params) { await refresh(diagnostics: false) }
    } catch {
      logger.error("Failed to register document: \(params.textDocument.uri): \(error)")
    }
  }

  func textDocumentDidChange(_ params: DidChangeTextDocumentParams) async {
    do {
      if try await documents.update({ (w) in try w.change(params) }) {
        await refresh(diagnostics: false)
      }
    } catch {
      logger.error("textDocumentDidChange resulted in a failure: \(error)")
      // todo send failure to client
    }
  }

  func textDocumentDidClose(_ params: DidCloseTextDocumentParams) async {
    do {
      if try await documents.close(params) { await refresh(diagnostics: false) }
    } catch {
      logger.error("textDocumentDidClose resulted in a failure: \(error)")
      // todo send failure to client
    }
  }

  func textDocumentWillSave(_ params: WillSaveTextDocumentParams) async {

  }

  func textDocumentDidSave(_ params: DidSaveTextDocumentParams) async {
  }

  func protocolCancelRequest(_ params: CancelParams) async {
    // NOTE: For cancel to work we must pass JSONRPC request ids to handlers
    logger.debug("Cancel request: \(params.id)")
  }

  func protocolSetTrace(_ params: SetTraceParams) async {

  }

  func workspaceDidChangeWatchedFiles(_ params: DidChangeWatchedFilesParams) async {
    await documents.invalidate(params.changes)
    await refresh(diagnostics: true)
  }

  func windowWorkDoneProgressCancel(_ params: WorkDoneProgressCancelParams) async {

  }

  func workspaceDidChangeWorkspaceFolders(_ params: DidChangeWorkspaceFoldersParams) async {
    let urls = { (fs: [WorkspaceFolder]) in
      fs.compactMap({ (f) in try? AbsoluteURL(fromUrlString: f.uri) })
    }
    await documents.update { (w) in
      w.changeWorkspaceFolders(added: urls(params.event.added), removed: urls(params.event.removed))
    }
    // The manifests outside the workspace folders may have changed.
    await registerWatchedFiles()
    await refresh(diagnostics: true)
  }

  func workspaceDidChangeConfiguration(_ params: DidChangeConfigurationParams) async {
    await documents.update { (w) in w.changeConfiguration(params) }
    // The manifests outside the workspace folders may have changed.
    await registerWatchedFiles()
    await refresh(diagnostics: true)
  }

  func workspaceDidCreateFiles(_ params: CreateFilesParams) async {

  }

  func workspaceDidRenameFiles(_ params: RenameFilesParams) async {

  }

  func workspaceDidDeleteFiles(_ params: DeleteFilesParams) async {

  }

  /// Asks the client to watch the Hylo sources and manifests of the workspace, if it supports it,
  /// replacing the registration made before unless it watches the same files.
  private func registerWatchedFiles() async {
    let (isSupported, options) = await documents.query { (w) in
      (w.isWatchedFilesRegistrationSupported, w.watchedFilesRegistrationOptions)
    }
    guard isSupported else { return }
    let previous = await documents.replaceWatchedFilesOptions(with: options)
    if previous == options { return }
    let r: [String: LSPAny] = [
      "id": .string("hylo-watched-files"), "method": .string("workspace/didChangeWatchedFiles"),
    ]
    do {
      if previous != nil {
        // The protocol misspells the name of the member listing the unregistrations.
        try await channel.sendRequest(
          "client/unregisterCapability", parameters: .hash(["unregisterations": [.hash(r)]]))
      }
      var registration = r
      registration["registerOptions"] = options
      try await channel.sendRequest(
        "client/registerCapability", parameters: .hash(["registrations": [.hash(registration)]]))
    } catch {
      logger.error("Cannot register watched files: \(error)")
    }
  }

  /// Asks the client to pull semantic tokens again, and diagnostics too iff `diagnostics` is
  /// `true`, if it supports it.
  private func refresh(diagnostics: Bool) async {
    let methods = await documents.query { (w) in w.refreshMethods(diagnostics: diagnostics) }
    for m in methods {
      do {
        try await channel.sendRequest(m)
      } catch {
        logger.error("Cannot send \(m): \(error)")
      }
    }
  }

  /// Implementation of ErrorHandler. Never called in practice.
  @available(*, deprecated, message: "EventDispatcher uses the explicitly provided error handler.")
  func internalError(_ error: Error) async {}

}
