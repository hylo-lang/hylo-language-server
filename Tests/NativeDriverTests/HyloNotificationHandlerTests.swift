import Foundation
import HyloLanguageServerCore
import JSONRPC
import LanguageServer
import LanguageServerProtocol
import Logging
import Semaphore
import XCTest

@testable import hylo_language_server

/// Tests of the notification handler of the native driver.
final class HyloNotificationHandlerTests: XCTestCase {

  /// Returns a handler of notifications from a client with `capabilities` and `options`, and the
  /// methods of the requests it sent the client.
  private func handler(
    capabilities: ClientCapabilities, options: LSPAny? = nil
  ) async -> (HyloNotificationHandler, Sent) {
    let sent = Sent()
    let (input, _) = DataChannel.DataSequence.makeStream()
    let channel = DataChannel(writeHandler: { (d) in await sent.append(d) }, dataSequence: input)
    let connection = JSONRPCClientConnection(channel)
    let documents = DocumentProvider(Workspace(standardLibrary: [], logger: quiet))
    _ = await documents.update { (w) in
      w.initialize(
        InitializeParams(
          processId: nil, locale: nil, rootPath: nil, rootUri: "file:///w",
          initializationOptions: options, capabilities: capabilities, trace: nil,
          workspaceFolders: nil))
    }
    let h = HyloNotificationHandler(
      connection: connection, channel: channel, logger: quiet, documents: documents,
      exitSemaphore: AsyncSemaphore(value: 0))
    return (h, sent)
  }

  func testInitializedRegistersWatchedFilesIfSupported() async throws {
    let (h, sent) = await handler(
      capabilities: capabilities(watching: true),
      options: .hash(["projectManifests": .array([.string("file:///build/hylo-project.json")])]))
    await h.initialized(InitializedParams())
    let r = try await sent.request(0)
    XCTAssertEqual(r["method"], "client/registerCapability")
    let text = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
      .replacingOccurrences(of: "\\/", with: "/")
    for p in ["**/*.hylo", "**/hylo-project.json", "file:///build"] {
      XCTAssert(text.contains(p), "\(p) not in \(text)")
    }
  }

  func testInitializedRegistersNothingUnlessSupported() async throws {
    let (h, sent) = await handler(capabilities: capabilities(watching: false))
    await h.initialized(InitializedParams())
    try await Task.sleep(for: .milliseconds(100))
    let count = await sent.messages.count
    XCTAssertEqual(count, 0)
  }

  func testWatchedFileChangeRefreshesDiagnosticsAndSemanticTokens() async throws {
    let (h, sent) = await handler(capabilities: capabilities(watching: false))
    await h.workspaceDidChangeWatchedFiles(
      DidChangeWatchedFilesParams(changes: [.init(uri: "file:///w/a.hylo", type: .created)]))
    let methods = [try await sent.request(0)["method"], try await sent.request(1)["method"]]
    XCTAssertEqual(
      Set(methods), ["workspace/diagnostic/refresh", "workspace/semanticTokens/refresh"])
  }

  func testWatchedFilesRegistrationIsReplacedOnlyIfItChanges() async throws {
    let (h, sent) = await handler(capabilities: capabilities(watching: true))
    await h.initialized(InitializedParams())
    await h.initialized(InitializedParams())
    await h.workspaceDidChangeConfiguration(
      DidChangeConfigurationParams(
        settings: .hash([
          "projectManifests": .array([.string("file:///build/hylo-project.json")])
        ])))
    var requests: [[String: JSONValue]] = []
    for i in 0 ..< 5 { requests.append(try await sent.request(i)) }
    XCTAssertEqual(
      requests.map({ (r) in r["method"] }),
      [
        "client/registerCapability", "client/unregisterCapability", "client/registerCapability",
        "workspace/diagnostic/refresh", "workspace/semanticTokens/refresh",
      ])
    let id: JSONValue = "hylo-watched-files"
    XCTAssertEqual(
      requests[1]["params"],
      .hash(["unregisterations": [.hash(["id": id, "method": "workspace/didChangeWatchedFiles"])]]))
    guard case .hash(let p) = requests[2]["params"], case .array(let rs) = p["registrations"],
      case .hash(let r) = rs.first
    else { return XCTFail("Expected a registration") }
    XCTAssertEqual(r["id"], id)
    let count = await sent.messages.count
    XCTAssertEqual(count, 5)
  }

  func testWorkspaceFolderChangeIsAppliedAndRefreshes() async throws {
    let (h, sent) = await handler(capabilities: capabilities(watching: false))
    await h.workspaceDidChangeWorkspaceFolders(
      DidChangeWorkspaceFoldersParams(
        event: .init(added: [.init(uri: "file:///x", name: "x")], removed: [])))
    let methods = [try await sent.request(0)["method"], try await sent.request(1)["method"]]
    XCTAssertEqual(methods, ["workspace/diagnostic/refresh", "workspace/semanticTokens/refresh"])
  }

  /// Returns the capabilities of a client pulling diagnostics and refreshing them and semantic
  /// tokens, which accepts registrations of watched files iff `watching` is `true`.
  private func capabilities(watching: Bool) -> ClientCapabilities {
    ClientCapabilities(
      workspace: .init(
        applyEdit: false, workspaceEdit: nil, didChangeConfiguration: nil,
        didChangeWatchedFiles: .init(dynamicRegistration: watching), symbol: nil,
        executeCommand: nil, workspaceFolders: nil, configuration: nil,
        semanticTokens: .init(refreshSupport: true)),
      textDocument: .init(diagnostic: .init(relatedDocumentSupport: false)), window: nil,
      general: nil, experimental: nil)
  }

  /// A logger discarding every message.
  private let quiet = Logger(label: "quiet", factory: SwiftLogNoOpLogHandler.init)

}

/// The messages a server sent.
private actor Sent {

  /// The framed messages, in the order they were sent.
  private(set) var messages: [Data] = []

  /// Appends `d` to `messages`.
  func append(_ d: Data) { messages.append(d) }

  /// Returns the `i`-th message, waiting a second at most for it to be sent.
  func request(_ i: Int) async throws -> [String: JSONValue] {
    for _ in 0 ..< 100 where messages.count <= i { try await Task.sleep(for: .milliseconds(10)) }
    guard i < messages.count, let start = messages[i].firstRange(of: Data("\r\n\r\n".utf8)) else {
      throw TestFailure()
    }
    return try JSONDecoder().decode(
      [String: JSONValue].self, from: messages[i][start.upperBound...])
  }

}

/// A failed expectation of a test.
private struct TestFailure: Error {}
