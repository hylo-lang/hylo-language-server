import Foundation
import XCTest

@testable import HyloLanguageServerCore

final class ProjectTests: XCTestCase {

  /// Returns the project of `modules` whose manifest is at `path`.
  private func project(
    _ modules: [ProjectManifest.Entry], at path: String = "/w/hylo-project.json",
    modifiedAt date: Date? = nil
  ) -> Project {
    Project(.init(modules: modules), at: .init(fromPath: path), modifiedAt: date)
  }

  func testOrderIsTopologicalAndDownIsImportClosed() {
    let p = project([
      .init(name: "App", imports: ["B", "A"]), .init(name: "A"),
      .init(name: "B", imports: ["A"]), .init(name: "Unused"),
    ])
    XCTAssertEqual(p.diagnostics, [])
    for (i, m) in p.manifest.modules.enumerated() {
      let o = p.order.firstIndex(of: i)!
      for d in m.imports {
        let j = p.manifest.modules.firstIndex(where: { (e) in e.name == d })!
        XCTAssertLessThan(p.order.firstIndex(of: j)!, o)
      }
    }
    XCTAssertEqual(p.down(0).map({ (i) in p.manifest.modules[i].name }), ["A", "B", "App"])
    XCTAssertEqual(p.down(2), [1, 2])
  }

  func testUnresolvableImportsExcludeTheirDependents() {
    let p = project([
      .init(name: "A", imports: ["Missing"]), .init(name: "B", imports: ["A"]),
      .init(name: "C", imports: ["D"]), .init(name: "D", imports: ["C"]),
      .init(name: "Main"), .init(name: "Main"), .init(name: "E", imports: ["Main"]),
      .init(name: "F"),
    ])
    XCTAssertEqual(p.order, [4, 5, 7])
    XCTAssertEqual(p.diagnostics.map(\.severity), [.error, .error, .error])
  }

  func testSeveralStandardLibrariesAreExcluded() {
    let p = project([
      .init(name: "Hylo"), .init(name: "Hylo"), .init(name: "App"), .init(name: "Main"),
      .init(name: "Main"),
    ])
    XCTAssertEqual(p.order, [2, 3, 4])
    XCTAssertEqual(p.diagnostics, [.init(.error, "2 modules are named 'Hylo'")])
  }

  func testMembershipIsLexical() {
    let p = project([
      .init(name: "A", sources: ["../shared/x.hylo", "./lib/y.hylo"]),
      .init(name: "B", sourceRoot: "."),
      .init(name: "C", sourceRoot: "lib"),
    ])
    XCTAssertEqual(p.entry(containing: .init(fromPath: "/shared/x.hylo")), 0)
    XCTAssertEqual(p.entry(containing: .init(fromPath: "/w/lib/y.hylo")), 0)
    XCTAssertEqual(p.entry(containing: .init(fromPath: "/w/lib/z.hylo")), 2)
    XCTAssertEqual(p.entry(containing: .init(fromPath: "/w/main.hylo")), 1)
    XCTAssertNil(p.entry(containing: .init(fromPath: "/w/notes.txt")))
    XCTAssertNil(p.entry(containing: .init(fromPath: "/elsewhere/a.hylo")))
    XCTAssertEqual(p.diagnostics.map(\.severity), [.warning])
  }

  func testPrimaryProjectIsTheNearest() {
    let outer = project([.init(name: "O", sourceRoot: ".")], at: "/w/hylo-project.json")
    let inner = project([.init(name: "I", sourceRoot: ".")], at: "/w/sub/hylo-project.json")
    let f = AbsoluteURL(fromPath: "/w/sub/f.hylo")
    XCTAssertEqual(
      Project.primary(of: f, among: [outer, inner], preferring: [])?.manifestURL,
      inner.manifestURL)
    XCTAssertEqual(
      Project.primary(of: .init(fromPath: "/w/g.hylo"), among: [outer, inner], preferring: [])?
        .manifestURL, outer.manifestURL)
    XCTAssertNil(Project.primary(of: .init(fromPath: "/x.hylo"), among: [outer], preferring: []))
  }

  func testEquallyNearManifestsAreOrderedByPreferenceThenDateThenPath() {
    let m: [ProjectManifest.Entry] = [.init(name: "M", sources: ["../../src/m.hylo"])]
    let debug = project(m, at: "/w/build/Debug/hylo-project.json", modifiedAt: .init(seconds: 1))
    let release = project(
      m, at: "/w/build/Release/hylo-project.json", modifiedAt: .init(seconds: 2))
    let other = project(m, at: "/w/build/Other/hylo-project.json", modifiedAt: .init(seconds: 2))
    let f = AbsoluteURL(fromPath: "/w/src/m.hylo")
    let all = [debug, release, other]
    func primary(_ ps: [String]) -> String? {
      Project.primary(of: f, among: all, preferring: ps)?.manifestURL.pathComponents[2]
    }
    XCTAssertEqual(primary([]), "Other")
    XCTAssertEqual(primary(["Debug/*.json"]), "Debug")
    XCTAssertEqual(primary(["/w/**/Release/hylo-project.json", "**/Debug/*"]), "Release")
  }

  func testDistinctRootsKeepThePrimaryOfEachNearness() {
    let m: [ProjectManifest.Entry] = [.init(name: "M", sources: ["../../sub/m.hylo"])]
    let debug = project(m, at: "/w/build/Debug/hylo-project.json")
    let release = project(m, at: "/w/build/Release/hylo-project.json")
    let sub = project([.init(name: "M", sourceRoot: ".")], at: "/w/sub/hylo-project.json")
    let unrelated = project([.init(name: "N", sourceRoot: ".")], at: "/v/hylo-project.json")
    let f = AbsoluteURL(fromPath: "/w/sub/m.hylo")
    let all = [debug, release, sub, unrelated]
    XCTAssertEqual(
      Project.distinctRoots(of: f, among: all, preferring: ["Release/*"]).map(\.manifestURL),
      [sub.manifestURL, release.manifestURL])
    XCTAssertEqual(
      Project.distinctRoots(of: f, among: all, preferring: []).first?.manifestURL,
      Project.primary(of: f, among: all, preferring: [])?.manifestURL)
    XCTAssert(
      Project.distinctRoots(of: .init(fromPath: "/x.hylo"), among: all, preferring: []).isEmpty)
  }

  func testGlobs() {
    func m(_ p: String, _ s: String) -> Bool { globMatches(Array(p), Array(s)) }
    XCTAssert(m("*.json", "/a/b.json"))
    XCTAssertFalse(m("/*.json", "/a/b.json"))
    XCTAssert(m("/**/b.json", "/a/c/b.json"))
    XCTAssert(m("/**/b.json", "/b.json"))
    XCTAssert(m("a/?.json", "/x/a/b.json"))
    XCTAssertFalse(m("a/*.json", "/x/a/c/b.json"))
  }

  func testGlobsMatchWholePathSegments() {
    func m(_ p: String, _ s: String) -> Bool { globMatches(Array(p), Array(s)) }
    XCTAssertFalse(m("Debug/hylo-project.json", "/myDebug/hylo-project.json"))
    XCTAssertFalse(m("/w/**/b.json", "/w/ab.json"))
    XCTAssert(m("Debug/hylo-project.json", "/w/Debug/hylo-project.json"))
    XCTAssert(m("/w/**/b.json", "/w/x/b.json"))
  }

  func testEntriesWithoutNameAreNotAnalyzed() {
    let p = project([.init(name: ""), .init(name: "A")])
    XCTAssertEqual(p.order, [1])
  }

}

extension Date {

  /// Creates the instance `seconds` after the reference date.
  fileprivate init(seconds: Double) { self.init(timeIntervalSinceReferenceDate: seconds) }

}
