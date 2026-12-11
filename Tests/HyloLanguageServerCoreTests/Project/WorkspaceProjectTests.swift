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
    var w = try workspace(
      [
        .init(fromPath: "/w/hylo-project.json"): manifest, libraryURL: library,
        applicationURL: application,
      ], options: options)
    try w.open(open(applicationURL, application))
    return w
  }

  /// Returns a workspace configured with the folder `/w` of a file system holding `files`, with
  /// the standard library `standardLibrary`.
  private func workspace(
    _ files: [AbsoluteURL: String], options: LSPAny? = nil,
    standardLibrary: [SourceFile]? = nil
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

  func testOpenDependencyEditReachesDependentOfAnotherProject() throws {
    var w = try workspace([
      .init(fromPath: "/w/hylo-project.json"): manifest,
      .init(fromPath: "/w/lib/hylo-project.json"):
        #"{ "schemaVersion": 1, "modules": [{ "name": "Lib", "sourceRoot": "." }] }"#,
      libraryURL: library, applicationURL: application,
    ])
    try w.open(open(applicationURL, application))
    XCTAssertEqual(try diagnostics(of: applicationURL, in: w), [])
    try w.open(open(libraryURL, "public fun triple(x: Int) -> Int { x + x + x }\n"))
    XCTAssertEqual(
      w.affiliation(of: libraryURL)?.project.manifestURL.nativePath,
      "/w/lib/hylo-project.json")
    XCTAssertNotEqual(try diagnostics(of: applicationURL, in: w), [])
  }

  func testClosingDependencyRestoresDependentToFileContents() throws {
    var w = try workspace()
    try w.open(open(libraryURL, "public fun triple(x: Int) -> Int { x + x + x }\n"))
    XCTAssertNotEqual(try diagnostics(of: applicationURL, in: w), [])
    try w.close(.init(textDocument: .init(uri: libraryURL.description)))
    XCTAssertEqual(try diagnostics(of: applicationURL, in: w), [])
  }

  func testNestedSourceRootsDoNotShareFiles() throws {
    var w = try workspace([
      .init(fromPath: "/w/hylo-project.json"): """
      { "schemaVersion": 1, "modules": [
        { "name": "Lib", "sourceRoot": "app/lib" },
        { "name": "App", "imports": ["Lib"], "sourceRoot": "app" }] }
      """,
      .init(fromPath: "/w/app/lib/lib.hylo"): library, applicationURL: application,
    ])
    try w.open(open(applicationURL, application))
    XCTAssertEqual(try diagnostics(of: applicationURL, in: w), [])
  }

  func testExplicitSourceOpenUnderUnstandardizedURIIsListedOnce() throws {
    let text = "public fun f() -> Int { 1 }\n"
    var w = try workspace([
      .init(fromPath: "/w/hylo-project.json"):
        #"{ "schemaVersion": 1, "modules": [{ "name": "M", "sources": ["m.hylo"] }] }"#,
      .init(fromPath: "/w/m.hylo"): text,
    ])
    let u = try AbsoluteURL(fromUrlString: "file:///w/x/../m.hylo")
    try w.open(open(u, text))
    XCTAssertEqual(try diagnostics(of: u, in: w), [])
    XCTAssertEqual(w.typedPrograms.keys.map({ (k) in k.last!.sources.map(\.url) }), [[u]])
  }

  func testManifestStandardLibraryMayImportModules() throws {
    let core = AbsoluteURL(fromPath: "/w/core/core.hylo")
    let app = AbsoluteURL(fromPath: "/w/app/app.hylo")
    let appText = "fun h() { g() }\n"
    var w = try workspace(
      [
        .init(fromPath: "/w/hylo-project.json"): """
        { "schemaVersion": 1, "modules": [
          { "name": "Core", "sourceRoot": "core" },
          { "name": "Hylo", "imports": ["Core"], "sourceRoot": "hylo" },
          { "name": "App", "imports": ["Hylo"], "sourceRoot": "app" }] }
        """,
        core: "public fun f() {}\n",
        .init(fromPath: "/w/hylo/hylo.hylo"): "import Core\n\npublic fun g() { f() }\n",
        app: appText,
      ], standardLibrary: [])
    try w.open(open(app, appText))
    XCTAssertEqual(try diagnostics(of: app, in: w), [])
    let keys = w.typedPrograms.keys.first(where: { (k) in k.last?.name == "App" })
    XCTAssertEqual(keys?.last?.imports.map(\.name), ["Hylo"])
    try w.open(open(core, "public fun f() {}\n"))
    XCTAssertEqual(try diagnostics(of: core, in: w), [])
  }

  func testTypedProgramsAreForgottenLeastRecentlyUsedFirst() throws {
    var w = try workspace([:])
    let keys = (0 ... Workspace.typedProgramCapacity).map { (i) in
      [
        ModuleInputs(
          name: "M\(i)", target: nil, standardLibrary: .host, sources: [], imports: [])
      ]
    }
    for k in keys.dropLast() { w.remember(k, typedAs: Program(forTesting: true)) }
    w.remember(keys[0], typedAs: Program(forTesting: true))
    w.remember(keys.last!, typedAs: Program(forTesting: true))
    XCTAssertNotNil(w.typedPrograms[keys[0]])
    XCTAssertNil(w.typedPrograms[keys[1]])
    XCTAssertEqual(w.typedPrograms.count, Workspace.typedProgramCapacity)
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
