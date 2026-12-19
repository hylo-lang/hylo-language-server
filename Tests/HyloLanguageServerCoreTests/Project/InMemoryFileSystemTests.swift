import XCTest

@testable import HyloLanguageServerCore

final class InMemoryFileSystemTests: XCTestCase {

  func testFilesUnderPrunesDirectoriesAndFiltersNames() throws {
    let fs = InMemoryFileSystem([
      .init(fromPath: "/w/a.hylo"): "", .init(fromPath: "/w/.git/b.hylo"): "",
      .init(fromPath: "/w/build/hylo-project.json"): "", .init(fromPath: "/w/c.txt"): "",
      .init(fromPath: "/v/d.hylo"): "",
    ])
    let found = try fs.files(
      under: .init(fromPath: "/w"), shouldDescend: { (d) in d.pathComponents.last != ".git" },
      where: { (n) in n.hasSuffix(".hylo") || n == "hylo-project.json" })
    XCTAssertEqual(
      found, [.init(fromPath: "/w/a.hylo"), .init(fromPath: "/w/build/hylo-project.json")])
    XCTAssertEqual(try fs.contents(of: .init(fromPath: "/v/d.hylo")), "")
    XCTAssertThrowsError(try fs.contents(of: .init(fromPath: "/v/e.hylo")))
  }

}
