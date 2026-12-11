import JSONRPC
import LanguageServerProtocol
import XCTest

@testable import HyloLanguageServerCore

final class WorkspaceDiagnosticsTests: XCTestCase {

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

  /// Returns the files of the library and the application, with `files`.
  private func files(_ files: [AbsoluteURL: String] = [:]) -> [AbsoluteURL: String] {
    [manifestURL: manifest, libraryURL: library, applicationURL: application].merging(
      files, uniquingKeysWith: { (_, b) in b })
  }

  /// Returns the report on the document at `u` in `w`, whose previous result is `previous`.
  private func pull(
    _ u: AbsoluteURL, in w: inout Workspace, previous: String? = nil
  ) throws -> DocumentDiagnosticReport {
    try w.diagnostics(
      DocumentDiagnosticParams(textDocument: .init(uri: u.description), previousResultId: previous))
  }

  func testUnchangedInputsAreReportedUnchanged() throws {
    var w = try projectWorkspace(files())
    try w.open(didOpen(applicationURL, application))
    let first = try pull(applicationURL, in: &w)
    XCTAssertEqual(first.kind, .full)
    XCTAssertEqual(first.items, [])
    let second = try pull(applicationURL, in: &w, previous: first.resultId)
    XCTAssertEqual(second.kind, .unchanged)
    XCTAssertEqual(second.resultId, first.resultId)
    XCTAssertNil(second.items)
  }

  func testDependencyEditChangesResultIdentifier() throws {
    var w = try projectWorkspace(files())
    try w.open(didOpen(applicationURL, application))
    let first = try pull(applicationURL, in: &w)
    try w.open(didOpen(libraryURL, "public fun triple(x: Int) -> Int { x + x + x }\n"))
    let second = try pull(applicationURL, in: &w, previous: first.resultId)
    XCTAssertEqual(second.kind, .full)
    XCTAssertNotEqual(second.resultId, first.resultId)
    XCTAssertNotEqual(second.items, [])
  }

  func testDocumentOutsideProjectsIsReportedUnchangedUntilEdited() throws {
    var w = try projectWorkspace(files())
    let u = AbsoluteURL(fromPath: "/elsewhere/main.hylo")
    try w.open(didOpen(u, "fun f() -> Int { g() }\n"))
    let first = try pull(u, in: &w)
    XCTAssertEqual(first.items?.count, 1)
    XCTAssertEqual(try pull(u, in: &w, previous: first.resultId).kind, .unchanged)
    try w.change(
      .init(
        textDocument: .init(uri: u.description, version: 1),
        contentChanges: [.init(range: nil, rangeLength: nil, text: "fun f() {}\n")]))
    XCTAssertEqual(try pull(u, in: &w, previous: first.resultId).items, [])
  }

  func testDistinctRootsAreUnitedAndTaggedWithTheirManifest() throws {
    // The submodule's manifest lists the helper; its parent's does not.
    let sub = AbsoluteURL(fromPath: "/w/sub/hylo-project.json")
    let lib = AbsoluteURL(fromPath: "/w/sub/lib.hylo")
    let text = """
      public fun one() -> Int { helper() }
      public fun g() -> Int { missing }
      """
    var w = try projectWorkspace([
      manifestURL:
        #"{ "schemaVersion": 1, "modules": [{ "name": "Lib", "sources": ["sub/lib.hylo"] }] }"#,
      sub: #"{ "schemaVersion": 1, "modules": [{ "name": "Lib", "sourceRoot": "." }] }"#,
      lib: text,
      .init(fromPath: "/w/sub/helper.hylo"): "fun helper() -> Int { 1 }\n",
    ])
    try w.open(didOpen(lib, text))
    let ds = try XCTUnwrap(pull(lib, in: &w).items)
    XCTAssertEqual(
      Set(ds.map({ (d) in "\(d.source ?? "-"): \(d.message)" })),
      [
        "/w/sub/hylo-project.json: undefined symbol 'missing'",
        "/w/hylo-project.json: undefined symbol 'helper'",
      ])
  }

  func testSameDiagnosticOfTwoVariantsIsReportedOnce() throws {
    let sub = AbsoluteURL(fromPath: "/w/lib/hylo-project.json")
    let text = "public fun g() -> Int { missing }\n"
    var w = try projectWorkspace(
      files([
        manifestURL: manifest.replacingOccurrences(
          of: "\"modules\"", with: "\"target\": \"t\", \"modules\""),
        sub: #"{ "schemaVersion": 1, "modules": [{ "name": "Lib", "sourceRoot": "." }] }"#,
      ]))
    try w.open(didOpen(libraryURL, text))
    let ds = try XCTUnwrap(pull(libraryURL, in: &w).items)
    XCTAssertEqual(ds.map(\.source), [sub.nativePath])
  }

  func testOnlyThePrimaryOfEquallyNearConfigurationsReports() throws {
    let m = AbsoluteURL(fromPath: "/w/src/m.hylo")
    let text = "fun f() -> Int { helper() }\n"
    let files: [AbsoluteURL: String] = [
      .init(fromPath: "/w/build/Debug/hylo-project.json"):
        #"{ "schemaVersion": 1, "modules": [{ "name": "M", "sources": ["../../src/m.hylo"] }] }"#,
      .init(fromPath: "/w/build/Release/hylo-project.json"): """
      { "schemaVersion": 1, "modules": [
        { "name": "M", "sources": ["../../src/m.hylo", "../../src/extra.hylo"] }] }
      """,
      m: text, .init(fromPath: "/w/src/extra.hylo"): "fun helper() -> Int { 1 }\n",
    ]
    func diagnostics(preferring p: String) throws -> [LanguageServerProtocol.Diagnostic]? {
      var w = try projectWorkspace(
        files, options: .hash(["preferredManifests": .array([.string(p)])]))
      try w.open(didOpen(m, text))
      return try pull(m, in: &w).items
    }
    XCTAssertEqual(try diagnostics(preferring: "Release/*"), [])
    let ds = try XCTUnwrap(diagnostics(preferring: "Debug/*"))
    XCTAssertEqual(ds.map(\.message), ["undefined symbol 'helper'"])
    XCTAssertEqual(ds.map(\.source), [nil])
  }

  func testManifestDiagnosticsComeFromItsOpenDocumentElseFromItsFile() throws {
    let text = manifest.replacingOccurrences(of: "\"modules\"", with: "\"x\": 1, \"modules\"")
    var w = try projectWorkspace(files([manifestURL: text]))
    let stored = try XCTUnwrap(pull(manifestURL, in: &w).items)
    XCTAssertEqual(stored.map(\.severity), [.information])
    XCTAssertEqual(stored.map(\.message), ["field 'x' is ignored by this server"])

    try w.open(didOpen(manifestURL, "{"))
    XCTAssert(w.isOpen(manifestURL))
    let live = try XCTUnwrap(pull(manifestURL, in: &w).items)
    XCTAssertEqual(live.map(\.severity), [.error])
    XCTAssertEqual(w.affiliation(of: applicationURL)?.entry, 1, "project changed before save")

    try w.close(.init(textDocument: .init(uri: manifestURL.description)))
    XCTAssertEqual(try pull(manifestURL, in: &w).items, stored)
  }

  func testExcludedModuleReportsManifestErrorsAndParseErrors() throws {
    let broken = manifest.replacingOccurrences(
      of: #""imports": ["Lib"]"#, with: #""imports": ["Lib", "Missing"]"#)
    var w = try projectWorkspace(files([manifestURL: broken]))
    try w.open(didOpen(applicationURL, application))
    let ds = try XCTUnwrap(pull(applicationURL, in: &w).items)
    XCTAssertEqual(ds.map(\.message), ["module 'App' imports unknown module 'Missing'"])
    XCTAssertEqual(ds.map(\.source), [manifestURL.nativePath])

    try w.change(
      .init(
        textDocument: .init(uri: applicationURL.description, version: 1),
        contentChanges: [.init(range: nil, rangeLength: nil, text: application + "fun (")]))
    let withParseError = try XCTUnwrap(pull(applicationURL, in: &w).items)
    XCTAssertEqual(withParseError.first?.message, ds.first?.message)
    XCTAssertGreaterThan(withParseError.count, 1)
    XCTAssertFalse(withParseError.contains(where: { (d) in d.message.contains("undefined") }))
  }

  func testWorkspacePullCoversProjectsPrimaryForAnOpenDocument() throws {
    let other = AbsoluteURL(fromPath: "/w/other/hylo-project.json")
    var w = try projectWorkspace(
      files([
        libraryURL: library + "public fun g() -> Int { missing }\n",
        other: #"{ "schemaVersion": 1, "modules": [{ "name": "O", "sourceRoot": "." }] }"#,
        .init(fromPath: "/w/other/o.hylo"): "fun o() { missing() }\n",
      ]))
    XCTAssertEqual(
      w.diagnostics(WorkspaceDiagnosticParams()).items.map(\.uri),
      [
        manifestURL.description, other.description,
      ])

    try w.open(didOpen(applicationURL, application))
    let first = w.diagnostics(WorkspaceDiagnosticParams())
    XCTAssertEqual(
      first.items.map(\.uri),
      [manifestURL, other, applicationURL, libraryURL].map(\.description))
    XCTAssert(first.items.allSatisfy({ (i) in i.kind == .full }))
    let lib = try XCTUnwrap(first.items.last)
    XCTAssertEqual(lib.items?.map(\.message), ["undefined symbol 'missing'"])
    XCTAssertNil(lib.version)
    XCTAssertEqual(first.items[2].version, 0)

    let previous = first.items.map({ (i) in PreviousResultId(uri: i.uri, value: i.resultId!) })
    let second = w.diagnostics(WorkspaceDiagnosticParams(previousResultIds: previous))
    XCTAssertEqual(second.items.map(\.kind), Array(repeating: .unchanged, count: 4))
  }

  func testWorkspaceReportEncodesVersionOfClosedDocumentAsNull() throws {
    let r = WorkspaceDocumentDiagnosticReport(
      kind: .unchanged, resultId: "a", items: nil, uri: "file:///a.hylo", version: nil)
    let json = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
    XCTAssert(json.contains(#""version":null"#), json)
  }

  func testWorkspacePullClearsReportsThatVanished() throws {
    var w = try projectWorkspace(files())
    try w.open(didOpen(applicationURL, application))
    let first = w.diagnostics(WorkspaceDiagnosticParams())
    XCTAssertEqual(
      first.items.map(\.uri), [manifestURL, applicationURL, libraryURL].map(\.description))

    var fs = w.fileSystem as! InMemoryFileSystem
    fs.files[manifestURL] = nil
    w.fileSystem = fs
    w.invalidate(manifestURL, .deleted)
    let previous = first.items.map({ (i) in PreviousResultId(uri: i.uri, value: i.resultId!) })
    let second = w.diagnostics(WorkspaceDiagnosticParams(previousResultIds: previous))
    XCTAssertEqual(second.items.map(\.uri), [manifestURL, libraryURL].map(\.description))
    for i in second.items {
      XCTAssertEqual(i.kind, .full)
      XCTAssertEqual(i.items, [])
      XCTAssertNil(i.resultId)
    }
  }

  func testClosedFilesAreReadAgainOnlyAfterTheirChangeIsReported() throws {
    var w = try projectWorkspace(files())
    try w.open(didOpen(applicationURL, application))
    let first = w.diagnostics(WorkspaceDiagnosticParams())
    let previous = first.items.map({ (i) in PreviousResultId(uri: i.uri, value: i.resultId!) })

    var fs = w.fileSystem as! InMemoryFileSystem
    fs.files[libraryURL] = (library + "public fun g() -> Int { missing }\n", nil)
    w.fileSystem = fs
    let second = w.diagnostics(WorkspaceDiagnosticParams(previousResultIds: previous))
    XCTAssertEqual(second.items.map(\.kind), [.unchanged, .unchanged, .unchanged])

    w.invalidate(libraryURL, .changed)
    let third = w.diagnostics(WorkspaceDiagnosticParams(previousResultIds: previous))
    XCTAssertEqual(third.items.last?.items?.map(\.message), ["undefined symbol 'missing'"])
  }

}
