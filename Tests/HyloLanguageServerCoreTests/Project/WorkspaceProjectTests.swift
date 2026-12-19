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
    try projectWorkspace(files, options: options, standardLibrary: standardLibrary)
  }

  /// Returns the parameters of opening `text` at `u`.
  private func open(_ u: AbsoluteURL, _ text: String) -> DidOpenTextDocumentParams {
    didOpen(u, text)
  }

  /// Returns the position of the first occurrence of `s` in `text`, plus `offset` characters.
  private func position(of s: String, in text: String, plus offset: Int = 0) -> Position {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    let l = lines.firstIndex(where: { (l) in l.contains(s) })!
    let c = lines[l].distance(from: lines[l].startIndex, to: lines[l].firstRange(of: s)!.lowerBound)
    return Position(line: l, character: c + offset)
  }

  /// Returns the ranges of the occurrences of `s` in `text`, in order.
  private func ranges(of s: String, in text: String) -> [LSPRange] {
    text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().flatMap {
      (l, line) in
      line.ranges(of: s).map { (r) in
        let c = line.distance(from: line.startIndex, to: r.lowerBound)
        return LSPRange(
          start: Position(line: l, character: c), end: Position(line: l, character: c + s.count))
      }
    }
  }

  /// Returns the locations of the occurrences of `s` in `text`, which is at `u`, in order.
  private func locations(of s: String, in text: String, at u: AbsoluteURL) -> [Location] {
    ranges(of: s, in: text).map({ (r) in Location(uri: u.description, range: r) })
  }

  /// Returns the parameters of a request about the position of the first occurrence of `s` in
  /// `text`, which is at `u`.
  private func site(
    of s: String, in text: String, at u: AbsoluteURL
  ) -> (TextDocumentIdentifier, Position) {
    (.init(uri: u.description), position(of: s, in: text, plus: 1))
  }

  /// Returns the diagnostics of the document at `u` in `w`.
  private func diagnostics(
    of u: AbsoluteURL, in w: Workspace
  ) throws -> [LanguageServerProtocol.Diagnostic] {
    var w = w
    return try w.diagnostics(DocumentDiagnosticParams(textDocument: .init(uri: u.description)))
      .items ?? []
  }

  func testManifestIsFoundAndDiagnosticsUseImports() throws {
    let w = try workspace()
    XCTAssertEqual(Array(w.manifestDiagnostics.keys), [.init(fromPath: "/w/hylo-project.json")])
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
      w.affiliation(of: libraryURL)?.project.manifestURL,
      AbsoluteURL(fromPath: "/w/lib/hylo-project.json"))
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

  func testReferencesReachClosedDependentModules() throws {
    var w = try workspace([
      .init(fromPath: "/w/hylo-project.json"): manifest, libraryURL: library,
      applicationURL: application,
    ])
    try w.open(open(libraryURL, library))
    let (d, p) = site(of: "double", in: library, at: libraryURL)
    let r = try w.references(
      .init(textDocument: d, position: p, context: .init(includeDeclaration: false)))
    XCTAssertEqual(r, locations(of: "double", in: application, at: applicationURL))
  }

  func testReferencesAndRenameOfSubmoduleReachItsParentOnce() throws {
    let library = self.library + "public fun quadruple(x: Int) -> Int { double(double(x)) }\n"
    var w = try workspace([
      .init(fromPath: "/w/hylo-project.json"): manifest,
      .init(fromPath: "/w/lib/hylo-project.json"):
        #"{ "schemaVersion": 1, "modules": [{ "name": "Lib", "sourceRoot": "." }] }"#,
      libraryURL: library, applicationURL: application,
    ])
    try w.open(open(libraryURL, library))
    XCTAssertEqual(
      w.affiliation(of: libraryURL)?.project.manifestURL,
      AbsoluteURL(fromPath: "/w/lib/hylo-project.json"))
    let (d, p) = site(of: "double", in: library, at: libraryURL)

    let r = try w.references(
      .init(textDocument: d, position: p, context: .init(includeDeclaration: false)))
    XCTAssertEqual(
      r.map(Set.init),
      Set(
        locations(of: "double", in: library, at: libraryURL).dropFirst()
          + locations(of: "double", in: application, at: applicationURL)))
    XCTAssertEqual(r?.count, 3, "each reference is reported once")

    let e = try w.rename(.init(textDocument: d, position: p, newName: "twice"))
    let libraryEdits = e?.changes?[libraryURL.description]?.map(\.range)
    XCTAssertEqual(libraryEdits.map(Set.init), Set(ranges(of: "double", in: library)))
    XCTAssertEqual(libraryEdits?.count, 3, "each site is edited once")
    XCTAssertEqual(
      e?.changes?[applicationURL.description]?.map(\.range),
      ranges(of: "double", in: application))
  }

  func testRenameReachesEveryRootDependingOnTheModule() throws {
    let tool = AbsoluteURL(fromPath: "/w/tool/main.hylo")
    var w = try workspace([
      .init(fromPath: "/w/hylo-project.json"): """
      { "schemaVersion": 1, "modules": [
        { "name": "Lib", "sourceRoot": "lib" },
        { "name": "App", "imports": ["Lib"], "sourceRoot": "app" },
        { "name": "Tool", "imports": ["Lib"], "sourceRoot": "tool" }] }
      """,
      libraryURL: library, applicationURL: application, tool: application,
    ])
    try w.open(open(libraryURL, library))
    let (d, p) = site(of: "double", in: library, at: libraryURL)
    let e = try w.rename(.init(textDocument: d, position: p, newName: "twice"))
    XCTAssertEqual(
      e?.changes?.keys.sorted(),
      [applicationURL, libraryURL, tool].map(\.description).sorted())
  }

  func testEditOfManifestStandardLibraryReachesDependents() throws {
    let hylo = AbsoluteURL(fromPath: "/w/hylo/hylo.hylo")
    let app = AbsoluteURL(fromPath: "/w/app/app.hylo")
    let appText = "fun h() { g() }\n"
    var w = try workspace(
      [
        .init(fromPath: "/w/hylo-project.json"): """
        { "schemaVersion": 1, "modules": [
          { "name": "Hylo", "sourceRoot": "hylo" }, { "name": "App", "sourceRoot": "app" }] }
        """,
        hylo: "public fun g() {}\n", app: appText,
      ], standardLibrary: [])
    try w.open(open(app, appText))
    XCTAssertTrue(w.open(Document(uri: hylo, version: 0, text: "public fun k() {}\n")))
    let c = try XCTUnwrap(w.documents[app])
    XCTAssertEqual(
      c.program.diagnostics(in: c.source).elements.map(\.message), ["undefined symbol 'g'"])
  }

  func testSeveralStandardLibrariesDoNotMixIntoTheBundledOne() throws {
    let a = AbsoluteURL(fromPath: "/w/a/a.hylo")
    let app = AbsoluteURL(fromPath: "/w/app/app.hylo")
    let appText = "fun f() -> Int { 1 }\n"
    var w = try workspace([
      .init(fromPath: "/w/hylo-project.json"): """
      { "schemaVersion": 1, "modules": [
        { "name": "Hylo", "sourceRoot": "a" }, { "name": "Hylo", "sourceRoot": "b" },
        { "name": "App", "sourceRoot": "app" }] }
      """,
      a: "public fun g() {}\n", .init(fromPath: "/w/b/b.hylo"): "public fun h() {}\n",
      app: appText,
    ])
    try w.open(open(a, "public fun g() {}\n"))
    try w.open(open(app, appText))
    let c = try XCTUnwrap(w.documents[a])
    XCTAssertNotEqual(c.program[c.source.module].name, Module.standardLibraryName)
    XCTAssertEqual(try diagnostics(of: app, in: w), [])
  }

  func testSourceListedByTwoModulesIsAMemberOfTheFirst() throws {
    let b = AbsoluteURL(fromPath: "/w/b.hylo")
    let text = "import A\n\nfun g() { f() }\n"
    var w = try workspace([
      .init(fromPath: "/w/hylo-project.json"): """
      { "schemaVersion": 1, "modules": [
        { "name": "A", "sources": ["s.hylo"] },
        { "name": "B", "imports": ["A"], "sources": ["s.hylo", "b.hylo"] }] }
      """,
      .init(fromPath: "/w/s.hylo"): "public fun f() {}\n", b: text,
    ])
    try w.open(open(b, text))
    XCTAssertEqual(try diagnostics(of: b, in: w), [])
    let keys = w.typedPrograms.keys.first(where: { (k) in k.last?.name == "B" })
    XCTAssertEqual(keys?.last?.sources.map(\.url), [b])
  }

  func testResumedProgramIsMarkedRecentlyUsed() throws {
    let files: [AbsoluteURL: String] = [
      .init(fromPath: "/w/hylo-project.json"): """
      { "schemaVersion": 1, "modules": [
        { "name": "Lib", "sourceRoot": "lib" },
        { "name": "Mid", "imports": ["Lib"], "sourceRoot": "mid" },
        { "name": "App", "imports": ["Mid"], "sourceRoot": "app" },
        { "name": "Other", "sourceRoot": "other" }] }
      """,
      libraryURL: "public fun f() {}\n", .init(fromPath: "/w/mid/mid.hylo"): "public fun g() {}\n",
      applicationURL: "fun h() {}\n", .init(fromPath: "/w/other/other.hylo"): "fun o() {}\n",
    ]
    var w = try workspace(files, standardLibrary: [])
    for u in [libraryURL, .init(fromPath: "/w/other/other.hylo"), applicationURL] {
      try w.open(open(u, files[u]!))
    }
    XCTAssertEqual(w.typedProgramAges.map({ (k) in k.last!.name }), ["Other", "Lib", "Mid", "App"])
  }

  func testRenameLeavesTheBundledStandardLibraryOfOtherProjectsAlone() throws {
    let main = AbsoluteURL(fromPath: "/w/app/main.hylo")
    let hylo = AbsoluteURL(fromPath: "/w/app/hylo/hylo.hylo")
    let text = "fun f(x: Bool) {}\n"
    var w = try workspace([
      .init(fromPath: "/w/hylo-project.json"):
        #"{ "schemaVersion": 1, "modules": [{ "name": "App", "sources": ["app/main.hylo"] }] }"#,
      .init(fromPath: "/w/app/hylo-project.json"): """
      { "schemaVersion": 1, "modules": [
        { "name": "Hylo", "sourceRoot": "hylo" }, { "name": "App", "sources": ["main.hylo"] }] }
      """,
      hylo: "public struct Bool {}\n", main: text,
    ])
    try w.open(open(main, text))
    let (d, p) = site(of: "Bool", in: text, at: main)
    let e = try w.rename(.init(textDocument: d, position: p, newName: "stop"))
    XCTAssertEqual(e?.changes?.keys.sorted(), [hylo, main].map(\.description).sorted())
  }

}
