import Foundation
import HyloLanguageServerCore
import JSONRPC
import LanguageServerProtocol
import Logging
import XCTest

@testable import hylo_language_server

/// Tests of the workspace shared by the handlers of the native driver.
final class DocumentProviderTests: XCTestCase {

  func testQueryOpensDocumentFromDisk() async throws {
    let f = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).hylo")
    try "fun f() {}".write(to: f, atomically: true, encoding: .utf8)
    addTeardownBlock { try FileManager.default.removeItem(at: f) }

    let documents = DocumentProvider(Workspace(standardLibrary: [], logger: quiet))
    let p = DocumentSymbolParams(textDocument: TextDocumentIdentifier(uri: f.absoluteString))
    let symbols = try await documents.query(openingIfNeeded: f.absoluteString) { (w) in
      try w.documentSymbols(p)
    }
    guard case .optionA(let s) = symbols else { return XCTFail("Expected document symbols") }
    XCTAssertEqual(s.map(\.name), ["f"])
  }

  func testQueryOnMissingFile() async throws {
    let f = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).hylo")
    let documents = DocumentProvider(Workspace(standardLibrary: [], logger: quiet))
    do {
      _ = try await documents.query(openingIfNeeded: f.absoluteString) { (w) in
        w.isOpen(try AbsoluteURL(fromUrlString: f.absoluteString))
      }
      XCTFail("Expected an error")
    } catch LSPError.invalidParameter(_) {}
  }

  func testDocumentOpenedFromDiskIsReadAgainAfterItsFileChanged() async throws {
    let f = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).hylo")
    try "fun f() {}".write(to: f, atomically: true, encoding: .utf8)
    addTeardownBlock { try FileManager.default.removeItem(at: f) }
    let documents = DocumentProvider(Workspace(standardLibrary: [], logger: quiet))
    let before = try await symbols(of: f, in: documents)
    XCTAssertEqual(before, ["f"])

    try "fun g() {}".write(to: f, atomically: true, encoding: .utf8)
    await documents.invalidate([FileEvent(uri: f.absoluteString, type: .changed)])
    let after = try await symbols(of: f, in: documents)
    XCTAssertEqual(after, ["g"])
  }

  func testDocumentOpenedByTheClientIsKeptAfterItsFileChanged() async throws {
    let f = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).hylo")
    try "fun f() {}".write(to: f, atomically: true, encoding: .utf8)
    addTeardownBlock { try FileManager.default.removeItem(at: f) }
    let documents = DocumentProvider(Workspace(standardLibrary: [], logger: quiet))
    let before = try await symbols(of: f, in: documents)
    XCTAssertEqual(before, ["f"])
    _ = try await documents.open(
      DidOpenTextDocumentParams(
        textDocument: .init(
          uri: f.absoluteString, languageId: "hylo", version: 1, text: "fun h() {}")))

    try "fun g() {}".write(to: f, atomically: true, encoding: .utf8)
    await documents.invalidate([FileEvent(uri: f.absoluteString, type: .changed)])
    let after = try await symbols(of: f, in: documents)
    XCTAssertEqual(after, ["h"])
  }

  /// Returns the names of the symbols of the document at `f` in `documents`, which reads it from
  /// disk if it is not open.
  private func symbols(of f: URL, in documents: DocumentProvider) async throws -> [String] {
    let p = DocumentSymbolParams(textDocument: TextDocumentIdentifier(uri: f.absoluteString))
    let symbols = try await documents.query(openingIfNeeded: f.absoluteString) { (w) in
      try w.documentSymbols(p)
    }
    guard case .optionA(let s) = symbols else {
      XCTFail("Expected document symbols")
      return []
    }
    return s.map(\.name)
  }

  /// A logger discarding every message.
  private let quiet = Logger(label: "quiet", factory: SwiftLogNoOpLogHandler.init)

}

/// Tests of the file system of the native driver.
final class DiskFileSystemTests: XCTestCase {

  func testFilesUnderSkipsPrunedDirectories() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())")
    addTeardownBlock { try FileManager.default.removeItem(at: root) }
    for p in ["a.hylo", ".git/b.hylo", "build/hylo-project.json", "c.txt"] {
      let f = root.appendingPathComponent(p)
      try FileManager.default.createDirectory(
        at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
      try p.write(to: f, atomically: true, encoding: .utf8)
    }
    let fs = DiskFileSystem()
    let found = try fs.files(
      under: AbsoluteURL(root), shouldDescend: { (d) in d.pathComponents.last != ".git" },
      where: { (n) in n.hasSuffix(".hylo") || n == "hylo-project.json" })
    XCTAssertEqual(
      Set(found.map({ (u) in u.pathComponents.suffix(2).joined(separator: "/") })),
      ["\(root.lastPathComponent)/a.hylo", "build/hylo-project.json"])
    let a = AbsoluteURL(root.appendingPathComponent("a.hylo"))
    XCTAssertEqual(try fs.contents(of: a), "a.hylo")
    XCTAssertNotNil(try fs.modificationDate(of: a))
  }

}

/// Tests of the request handler of the native driver.
final class HyloRequestHandlerTests: XCTestCase {

  func testWorkspaceDiagnosticsReadProjectFromDisk() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())")
    addTeardownBlock { try FileManager.default.removeItem(at: root) }
    let files = [
      "hylo-project.json":
        #"{ "schemaVersion": 1, "modules": [{ "name": "M", "sourceRoot": "." }] }"#,
      "a.hylo": "fun a() {}\n",
      "b.hylo": "fun b() { missing() }\n",
    ]
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for (n, t) in files {
      try t.write(to: root.appendingPathComponent(n), atomically: true, encoding: .utf8)
    }

    let documents = DocumentProvider(
      Workspace(standardLibrary: [], logger: quiet, fileSystem: DiskFileSystem()))
    let h = HyloRequestHandler(logger: quiet, documents: documents)
    _ = await h.initialize(
      id: .numericId(1),
      params: InitializeParams(
        processId: nil, locale: nil, rootPath: nil, rootUri: root.absoluteString,
        initializationOptions: nil,
        capabilities: ClientCapabilities(
          workspace: nil, textDocument: nil, window: nil, general: nil, experimental: nil),
        trace: nil, workspaceFolders: nil))
    let a = AbsoluteURL(root.appendingPathComponent("a.hylo"))
    let pulled = await h.diagnostics(
      id: .numericId(2), params: DocumentDiagnosticParams(textDocument: .init(uri: a.description)))
    XCTAssertEqual(try pulled.get().items, [])

    let r = try await h.workspaceDiagnostics(id: .numericId(3), params: .init()).get()
    XCTAssertEqual(
      Set(r.items.map({ (i) in String(i.uri.split(separator: "/").last!) })),
      ["a.hylo", "b.hylo", "hylo-project.json"])
    XCTAssertEqual(r.items.first(where: { (i) in i.uri.hasSuffix("b.hylo") })?.items?.count, 1)
  }

  /// A logger discarding every message.
  private let quiet = Logger(label: "quiet", factory: SwiftLogNoOpLogHandler.init)

}
