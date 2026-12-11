import Foundation
import FrontEnd
import HyloLanguageServerCore
import JSONRPC
import LanguageServer
import LanguageServerProtocol
import Logging
import Semaphore

/// Serves a language server analyzing documents with the standard library `sources` through
/// `channel`, logging to `logger`.
func serveLanguageServer(
  channel: DataChannel, logger: Logger, standardLibrary sources: [SourceFile]
) async {
  logger.debug("Starting Hylo LSP server...")

  let documents = DocumentProvider(
    Workspace(standardLibrary: sources, logger: logger, fileSystem: DiskFileSystem()))
  let requestHandler = HyloRequestHandler(logger: logger, documents: documents)
  let connection = JSONRPCClientConnection(
    channel.bypassing("workspace/diagnostic") { (id, message) in
      let r: Result<WorkspaceDiagnosticReport, AnyJSONRPCResponseError>
      do {
        let m = try JSONDecoder().decode(
          JSONRPCRequest<WorkspaceDiagnosticParams>.self, from: message)
        r = await requestHandler.workspaceDiagnostics(id: id, params: m.params ?? .init())
      } catch {
        r = .failure(.init(code: ErrorCodes.InvalidParams, message: "\(error)"))
      }
      return (try? JSONEncoder().encode(JSONRPCResponse(id: id, content: r))) ?? Data()
    })
  let exitSemaphore = AsyncSemaphore(value: 0)

  let dispatcher = createLSPEventDispatcher(
    exitSemaphore: exitSemaphore, connection: connection, channel: channel,
    documents: documents, requestHandler: requestHandler, logger: logger)

  await dispatcher.run()
  logger.debug("dispatcher completed")
  await exitSemaphore.wait()
  logger.debug("exit")
}

/// Creates the dispatcher that dispatches events to different event handlers.
private func createLSPEventDispatcher(
  exitSemaphore: AsyncSemaphore, connection: JSONRPCClientConnection, channel: DataChannel,
  documents: DocumentProvider, requestHandler: HyloRequestHandler, logger: Logger
) -> EventDispatcher {
  let notificationHandler = HyloNotificationHandler(
    connection: connection, channel: channel, logger: logger, documents: documents,
    exitSemaphore: exitSemaphore)

  let errorHandler = HyloErrorHandler(logger: logger)

  return EventDispatcher(
    connection: connection,
    requestHandler: requestHandler,
    notificationHandler: notificationHandler,
    errorHandler: errorHandler
  )
}
