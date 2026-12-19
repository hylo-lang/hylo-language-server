import JSONRPC
import LanguageServerProtocol
import XCTest

@testable import HyloLanguageServerCore

final class WorkspaceWatchingTests: XCTestCase {

  /// The manifest of a library and an application importing it.
  private let manifest = """
    { "schemaVersion": 1, "modules": [
      { "name": "Lib", "sourceRoot": "lib" },
      { "name": "App", "imports": ["Lib"], "sourceRoot": "app" }] }
    """

  private let library = "public fun double(x: Int) -> Int { x + x }\n"

  private let application = "import Lib\n\nfun f() -> Int { double(2) }\n"

  private let manifestURL = AbsoluteURL(fromPath: "/w/hylo-project.json")

  private let libraryURL = AbsoluteURL(fromPath: "/w/lib/lib.hylo")

  private let applicationURL = AbsoluteURL(fromPath: "/w/app/main.hylo")

  /// Returns a workspace of the library and application, without manifest iff `withManifest` is
  /// `false`, in which the application is open.
  private func workspace(withManifest: Bool = true) throws -> Workspace {
    var files = [libraryURL: library, applicationURL: application]
    if withManifest { files[manifestURL] = manifest }
    var w = try projectWorkspace(files)
    try w.open(didOpen(applicationURL, application))
    return w
  }

  /// Writes `text` to the file at `u` of `w`, or deletes it if `text` is `nil`, and reports the
  /// change.
  private func write(_ text: String?, to u: AbsoluteURL, in w: inout Workspace) {
    var fs = w.fileSystem as! InMemoryFileSystem
    let change: FileChangeType = text == nil ? .deleted : (fs.files[u] == nil ? .created : .changed)
    fs.files[u] = text.map({ (t) in (t, nil) })
    w.fileSystem = fs
    w.invalidate(u, change)
  }

  /// Returns the messages of the diagnostics of the open document at `u` in `w`.
  private func messages(of u: AbsoluteURL, in w: inout Workspace) throws -> [String] {
    try w.diagnostics(DocumentDiagnosticParams(textDocument: .init(uri: u.description)))
      .items?.map(\.message) ?? []
  }

  func testCreatedManifestAffiliatesOpenDocuments() throws {
    var w = try workspace(withManifest: false)
    XCTAssertNotEqual(try messages(of: applicationURL, in: &w), [])
    write(manifest, to: manifestURL, in: &w)
    XCTAssertEqual(w.affiliation(of: applicationURL)?.entry, 1)
    XCTAssertEqual(try messages(of: applicationURL, in: &w), [])
  }

  func testDeletedManifestRemovesItsProject() throws {
    var w = try workspace()
    write(nil, to: manifestURL, in: &w)
    XCTAssertNil(w.affiliation(of: applicationURL))
    XCTAssertNil(w.manifestDiagnostics[manifestURL])
    XCTAssertNotEqual(try messages(of: applicationURL, in: &w), [])
  }

  func testChangedManifestReconfiguresItsProject() throws {
    var w = try workspace()
    let unimported = manifest.replacingOccurrences(of: #""imports": ["Lib"], "#, with: "")
    write(unimported, to: manifestURL, in: &w)
    XCTAssertNotEqual(try messages(of: applicationURL, in: &w), [])
  }

  func testManifestThatStopsDecodingKeepsItsLastProject() throws {
    var w = try workspace()
    write("{", to: manifestURL, in: &w)
    XCTAssertEqual(w.affiliation(of: applicationURL)?.entry, 1)
    XCTAssertEqual(w.manifestDiagnostics[manifestURL]?.map(\.severity), [.error])
    XCTAssertEqual(try messages(of: applicationURL, in: &w), [])
  }

  func testCreatedAndDeletedSourcesJoinAndLeaveTheirModule() throws {
    var w = try workspace()
    let more = AbsoluteURL(fromPath: "/w/lib/more.hylo")
    try w.change(
      .init(
        textDocument: .init(uri: applicationURL.description, version: 1),
        contentChanges: [
          .init(range: nil, rangeLength: nil, text: application + "fun g() -> Int { triple(2) }\n")
        ]))
    XCTAssertNotEqual(try messages(of: applicationURL, in: &w), [])

    write("public fun triple(x: Int) -> Int { x + x + x }\n", to: more, in: &w)
    XCTAssertEqual(try messages(of: applicationURL, in: &w), [])
    let pulled = w.diagnostics(WorkspaceDiagnosticParams()).items.map(\.uri)
    XCTAssert(pulled.contains(more.description))

    write(nil, to: more, in: &w)
    XCTAssertNotEqual(try messages(of: applicationURL, in: &w), [])
  }

  func testChangedClosedSourceReachesOpenDependents() throws {
    var w = try workspace()
    write("public fun triple(x: Int) -> Int { x + x + x }\n", to: libraryURL, in: &w)
    XCTAssertNotEqual(try messages(of: applicationURL, in: &w), [])
  }

  func testOpenDocumentTakesPrecedenceOverItsFile() throws {
    var w = try workspace()
    try w.open(didOpen(libraryURL, library))
    write(nil, to: libraryURL, in: &w)
    XCTAssertEqual(try messages(of: applicationURL, in: &w), [])
  }

  func testFilesOfIgnoredDirectoriesAreIgnored() throws {
    var w = try workspace(withManifest: false)
    write(manifest, to: .init(fromPath: "/w/node_modules/hylo-project.json"), in: &w)
    write(manifest, to: .init(fromPath: "/w/.git/x/hylo-project.json"), in: &w)
    XCTAssert(w.projects.isEmpty)
  }

  func testConfigurationReplacesOutOfTreeManifestsAndPreferences() throws {
    let debug = AbsoluteURL(fromPath: "/build/Debug/hylo-project.json")
    let release = AbsoluteURL(fromPath: "/build/Release/hylo-project.json")
    let m = #"{ "schemaVersion": 1, "modules": [{ "name": "M", "sources": ["/src/m.hylo"] }] }"#
    var w = try projectWorkspace([debug: m, release: m, .init(fromPath: "/src/m.hylo"): ""])
    let u = AbsoluteURL(fromPath: "/src/m.hylo")
    XCTAssertNil(w.affiliation(of: u))

    func settings(_ members: [String: LSPAny]) -> DidChangeConfigurationParams {
      .init(settings: .hash(["hylo": .hash(members)]))
    }
    let manifests: LSPAny = .array([.string(debug.description), .string(release.description)])
    w.changeConfiguration(
      settings(["projectManifests": manifests, "preferredManifests": .array([.string("Debug/*")])]))
    XCTAssertEqual(w.affiliation(of: u)?.project.manifestURL, debug)

    w.changeConfiguration(settings(["preferredManifests": .array([.string("Release/*")])]))
    XCTAssertEqual(w.affiliation(of: u)?.project.manifestURL, release, "manifests are kept")

    w.changeConfiguration(settings(["projectManifests": .array([])]))
    XCTAssertNil(w.affiliation(of: u))
  }

  func testRegistrationWatchesSourcesManifestsAndOutOfTreeManifests() throws {
    var w = try projectWorkspace([:])
    w.updateConfiguration(
      manifests: [
        .init(fromPath: "/build/hylo-project.json"), .init(fromPath: "/w/b/hylo-project.json"),
      ], preferredManifests: nil)
    XCTAssertEqual(
      w.watchedFilesRegistrationOptions,
      .hash([
        "watchers": .array([
          .hash(["globPattern": .string("**/*.hylo")]),
          .hash(["globPattern": .string("**/hylo-project.json")]),
          .hash([
            "globPattern": .hash([
              "baseUri": .string("file:///build"), "pattern": .string("hylo-project.json"),
            ])
          ]),
        ])
      ]))
  }

  func testInitializeRecordsRefreshAndRegistrationCapabilities() throws {
    var w = try projectWorkspace([:])
    XCTAssertFalse(w.isDiagnosticRefreshSupported)
    XCTAssertFalse(w.isSemanticTokensRefreshSupported)
    XCTAssertFalse(w.isWatchedFilesRegistrationSupported)
    XCTAssertEqual(w.refreshMethods(diagnostics: true), [])
    _ = w.initialize(
      InitializeParams(
        processId: nil, locale: nil, rootPath: nil, rootUri: nil, initializationOptions: nil,
        capabilities: ClientCapabilities(
          workspace: .init(
            applyEdit: false, workspaceEdit: nil, didChangeConfiguration: nil,
            didChangeWatchedFiles: .init(dynamicRegistration: true), symbol: nil,
            executeCommand: nil, workspaceFolders: nil, configuration: nil,
            semanticTokens: .init(refreshSupport: true)),
          textDocument: .init(diagnostic: .init(relatedDocumentSupport: false)), window: nil,
          general: nil, experimental: nil),
        trace: nil, workspaceFolders: nil))
    XCTAssert(w.isDiagnosticRefreshSupported)
    XCTAssert(w.isSemanticTokensRefreshSupported)
    XCTAssert(w.isWatchedFilesRegistrationSupported)
    XCTAssertEqual(
      w.refreshMethods(diagnostics: true),
      ["workspace/diagnostic/refresh", "workspace/semanticTokens/refresh"])
    XCTAssertEqual(w.refreshMethods(diagnostics: false), ["workspace/semanticTokens/refresh"])
  }

  func testChangeReportsWhetherOtherDocumentsDependOnIt() throws {
    var w = try workspace()
    try w.open(didOpen(libraryURL, library))
    func edit(_ u: AbsoluteURL, _ text: String) throws -> Bool {
      try w.change(
        .init(
          textDocument: .init(uri: u.description, version: 1),
          contentChanges: [.init(range: nil, rangeLength: nil, text: text)]))
    }
    XCTAssertTrue(try edit(libraryURL, library + "\n"))
    XCTAssertFalse(try edit(applicationURL, application + "\n"))
  }

  func testWorkspaceFolderChangesFindProjectsAgain() throws {
    var w = try workspace()
    let other = AbsoluteURL(fromPath: "/x/hylo-project.json")
    var fs = w.fileSystem as! InMemoryFileSystem
    fs.files[other] = (
      #"{ "schemaVersion": 1, "modules": [{ "name": "X", "sourceRoot": "." }] }"#, nil
    )
    w.fileSystem = fs

    w.changeWorkspaceFolders(added: [.init(fromPath: "/x")], removed: [.init(fromPath: "/w")])
    XCTAssertEqual(Array(w.manifestDiagnostics.keys), [.init(fromPath: "/x/hylo-project.json")])
    XCTAssertNil(w.affiliation(of: applicationURL))
    XCTAssertEqual(w.affiliation(of: .init(fromPath: "/x/x.hylo"))?.project.manifestURL, other)
  }

}
