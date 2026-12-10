import FrontEnd
import JSONRPC
import LanguageServerProtocol
import Logging
import XCTest

@testable import HyloLanguageServerCore

final class WorkspaceProjectTests: XCTestCase {

  /// The manifest of a library and an application importing it.
  private let manifest = """
    { "schemaVersion": 1, "modules": [
      { "name": "Lib", "sourceRoot": "lib" },
      { "name": "App", "imports": ["Lib"], "sourceRoot": "app" }] }
    """

  private let library = "public fun double(x: Int) -> Int { x + x }\n"

  private let application = "import Lib\n\nfun f() -> Int { double(2) }\n"

  private let libraryURL = AbsoluteURL(fromPath: "/w/lib/lib.hylo")

  private let applicationURL = AbsoluteURL(fromPath: "/w/app/main.hylo")

  /// Returns a workspace configured with the folder `/w` holding the library and application,
  /// with `application` open.
  private func workspace(options: LSPAny? = nil) throws -> Workspace {
    let fs = InMemoryFileSystem([
      .init(fromPath: "/w/hylo-project.json"): manifest, libraryURL: library,
      applicationURL: application,
    ])
    var w = Workspace(
      standardLibrary: try bundledStandardLibrary(),
      logger: Logger(label: "project", factory: SwiftLogNoOpLogHandler.init), fileSystem: fs)
    _ = w.initialize(
      InitializeParams(
        processId: nil, locale: nil, rootPath: nil, rootUri: "file:///w",
        initializationOptions: options, capabilities: noCapabilities, trace: nil,
        workspaceFolders: nil))
    try w.open(open(applicationURL, application))
    return w
  }

  /// Returns the parameters of opening `text` at `u`.
  private func open(_ u: AbsoluteURL, _ text: String) -> DidOpenTextDocumentParams {
    .init(textDocument: .init(uri: u.description, languageId: "hylo", version: 0, text: text))
  }

  /// Returns the position of the first occurrence of `s` in `text`, plus `offset` characters.
  private func position(of s: String, in text: String, plus offset: Int = 0) -> Position {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    let l = lines.firstIndex(where: { (l) in l.contains(s) })!
    let c = lines[l].distance(from: lines[l].startIndex, to: lines[l].firstRange(of: s)!.lowerBound)
    return Position(line: l, character: c + offset)
  }

  /// Returns the diagnostics of the document at `u` in `w`.
  private func diagnostics(
    of u: AbsoluteURL, in w: Workspace
  ) throws -> [LanguageServerProtocol.Diagnostic] {
    try w.diagnostics(.init(textDocument: .init(uri: u.description))).items ?? []
  }

  func testManifestIsFoundAndDiagnosticsUseImports() throws {
    let w = try workspace()
    XCTAssertEqual(w.manifestDiagnostics.keys.map(\.nativePath), ["/w/hylo-project.json"])
    XCTAssertEqual(try diagnostics(of: applicationURL, in: w), [])
  }

  func testDefinitionReachesClosedDependency() throws {
    let w = try workspace()
    let r = try w.definition(
      .init(
        textDocument: .init(uri: applicationURL.description),
        position: position(of: "double", in: application, plus: 1)))
    guard case .optionA(let l) = r else { return XCTFail("expected one location, got \(r!)") }
    XCTAssertEqual(try AbsoluteURL(fromUrlString: l.uri), libraryURL)
    XCTAssertEqual(l.range.start.line, 0)
  }

  func testHoverOnImportedFunction() throws {
    let w = try workspace()
    let h = try w.hover(
      .init(
        textDocument: .init(uri: applicationURL.description),
        position: position(of: "double", in: application, plus: 1)))
    XCTAssertNotNil(h)
  }

  func testCompletionListsImportedNames() throws {
    let w = try workspace()
    let c = try w.completion(
      CompletionParams(
        uri: applicationURL.description,
        position: position(of: "double", in: application, plus: 3), triggerKind: .invoked,
        triggerCharacter: nil))
    XCTAssert(c.items.contains(where: { (i) in i.label.hasPrefix("double") }))
  }

  func testOpenDependencyEditReachesDependent() throws {
    var w = try workspace()
    XCTAssertEqual(try diagnostics(of: applicationURL, in: w), [])
    try w.open(open(libraryURL, "public fun triple(x: Int) -> Int { x + x + x }\n"))
    XCTAssertEqual(try diagnostics(of: libraryURL, in: w), [])
    XCTAssertNotEqual(try diagnostics(of: applicationURL, in: w), [])
  }

  func testCreatedFileJoinsItsModuleWhenOpened() throws {
    var w = try workspace()
    let u = AbsoluteURL(fromPath: "/w/lib/more.hylo")
    try w.open(open(u, "public fun twice(x: Int) -> Int { double(x) }\n"))
    XCTAssertEqual(try diagnostics(of: u, in: w), [])
  }

  func testDocumentOutsideProjectsIsAnalyzedAlone() throws {
    var w = try workspace()
    let u = AbsoluteURL(fromPath: "/elsewhere/main.hylo")
    try w.open(open(u, "fun f() -> Int { double(2) }\n"))
    XCTAssertNotEqual(try diagnostics(of: u, in: w), [])
  }

  func testOutOfTreeManifestIsRead() throws {
    let fs = InMemoryFileSystem([
      .init(fromPath: "/build/hylo-project.json"):
        #"{ "schemaVersion": 1, "modules": [{ "name": "M", "sources": ["/src/m.hylo"] }] }"#
    ])
    var w = Workspace(
      standardLibrary: [], logger: Logger(label: "project", factory: SwiftLogNoOpLogHandler.init),
      fileSystem: fs)
    _ = w.initialize(
      InitializeParams(
        processId: nil, locale: nil, rootPath: nil, rootUri: nil,
        initializationOptions: .hash([
          "projectManifests": .array([.string("file:///build/hylo-project.json")])
        ]), capabilities: noCapabilities, trace: nil, workspaceFolders: nil))
    XCTAssertEqual(w.affiliation(of: .init(fromPath: "/src/m.hylo"))?.entry, 0)
  }

}

/// The capabilities of a client supporting nothing optional.
private let noCapabilities = ClientCapabilities(
  workspace: nil, textDocument: nil, window: nil, general: nil, experimental: nil)
