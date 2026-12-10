import HyloLanguageServerCore
import XCTest

final class ProjectManifestTests: XCTestCase {

  func testDecodesEveryReadField() throws {
    let (m, ds) = ProjectManifest.decode(
      """
      {
        "schemaVersion": 1, "target": "x86_64-unknown-linux-gnu",
        "modules": [
          { "name": "Lib", "originTarget": "lib", "sources": ["a.hylo"] },
          { "name": "Main", "imports": ["Lib"], "sourceRoot": "app" }
        ]
      }
      """)
    XCTAssertEqual(ds, [])
    XCTAssertEqual(
      m,
      ProjectManifest(
        target: "x86_64-unknown-linux-gnu",
        modules: [
          .init(name: "Lib", originTarget: "lib", sources: ["a.hylo"]),
          .init(name: "Main", imports: ["Lib"], sourceRoot: "app"),
        ]))
  }

  func testIgnoredFieldsAreInformational() throws {
    let (m, ds) = ProjectManifest.decode(
      """
      { "schemaVersion": 1, "generator": "Ninja",
        "modules": [{ "name": "M", "sourceRoot": ".", "archive": "M.hylomodule" }] }
      """)
    XCTAssertNotNil(m)
    XCTAssertEqual(ds.map(\.severity), [.information, .information])
    XCTAssert(ds[0].message.contains("'generator'"))
    XCTAssert(ds[1].message.contains("'modules[0].archive'"))
  }

  func testUnreadableManifestIsAnError() throws {
    for text in [
      "{", #"{ "modules": [] }"#, #"{ "schemaVersion": 2, "modules": [] }"#,
      #"{ "schemaVersion": 1, "modules": [{ "sources": [] }] }"#,
    ] {
      let (m, ds) = ProjectManifest.decode(text)
      XCTAssertNil(m, text)
      XCTAssertEqual(ds.last?.severity, .error, text)
    }
  }

  func testMissingFieldIsNamed() throws {
    let (_, ds) = ProjectManifest.decode(#"{ "schemaVersion": 1, "modules": [{ "imports": [] }] }"#)
    XCTAssert(ds[0].message.contains("modules[0].name"), ds[0].message)
  }

  func testRepeatedOriginTargetIsAnError() throws {
    let (_, ds) = ProjectManifest.decode(
      """
      { "schemaVersion": 1, "modules": [
        { "name": "A", "originTarget": "t" }, { "name": "B", "originTarget": "t" }] }
      """)
    XCTAssertEqual(ds.map(\.severity), [.error])
  }

  func testInputsAreIndependentOfListingOrder() throws {
    let a = ModuleInputs.Source(url: .init(fromPath: "/p/a.hylo"), text: "a")
    let b = ModuleInputs.Source(url: .init(fromPath: "/p/b.hylo"), text: "b")
    let l = ModuleInputs(
      name: "L", target: nil, standardLibrary: .host, sources: [a], imports: [])
    let k = ModuleInputs(
      name: "K", target: nil, standardLibrary: .host, sources: [b], imports: [])
    func m(_ ss: [ModuleInputs.Source], _ ms: [ModuleInputs]) -> ModuleInputs {
      .init(name: "M", target: nil, standardLibrary: .host, sources: ss, imports: ms)
    }
    XCTAssertEqual(m([a, b], [l, k]), m([b, a], [k, l]))
  }

  func testInputsDistinguishSignificantChanges() throws {
    let a = ModuleInputs.Source(url: .init(fromPath: "/p/a.hylo"), text: "a")
    let base = ModuleInputs(
      name: "M", target: nil, standardLibrary: .host, sources: [a], imports: [])
    let edited = ModuleInputs(
      name: "M", target: nil, standardLibrary: .host,
      sources: [.init(url: a.url, text: "b")], imports: [])
    let retargeted = ModuleInputs(
      name: "M", target: "wasm32", standardLibrary: .host, sources: [a], imports: [])
    let ownLibrary = ModuleInputs(
      name: "M", target: nil, standardLibrary: .manifest, sources: [a], imports: [])
    XCTAssertEqual(Set([base, edited, retargeted, ownLibrary]).count, 4)
  }

}
