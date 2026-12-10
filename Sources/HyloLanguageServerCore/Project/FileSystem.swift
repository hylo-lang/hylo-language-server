#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

/// The files a workspace reads besides the documents a client opened: manifests, and sources of
/// projects that are not open.
public protocol FileSystem: Sendable {

  /// Returns the text of the file at `u`.
  ///
  /// - Throws: If the file cannot be read or is not UTF-8.
  func contents(of u: AbsoluteURL) throws -> String

  /// Returns the time the file at `u` was last written, if known.
  func modificationDate(of u: AbsoluteURL) throws -> Date?

  /// Returns the files under the directory at `root` whose names satisfy `isIncluded`, descending
  /// only into the subdirectories that satisfy `shouldDescend`.
  ///
  /// - Complexity: O(n) where n is the number of entries in the directories visited.
  func files(
    under root: AbsoluteURL, shouldDescend: (AbsoluteURL) -> Bool,
    where isIncluded: (String) -> Bool
  ) throws -> [AbsoluteURL]

}

/// A file system held in memory, for hosts without one (WebAssembly) and for tests.
public struct InMemoryFileSystem: FileSystem {

  /// The text and modification time of each file.
  public var files: [AbsoluteURL: (text: String, modificationDate: Date?)]

  /// Creates an instance holding `files`.
  public init(_ files: [AbsoluteURL: String] = [:]) {
    self.files = files.mapValues({ (t) in (t, nil) })
  }

  public func contents(of u: AbsoluteURL) throws -> String {
    guard let f = files[u] else { throw LSPError.invalidParameter(message: "No such file: \(u)") }
    return f.text
  }

  public func modificationDate(of u: AbsoluteURL) throws -> Date? {
    files[u]?.modificationDate
  }

  public func files(
    under root: AbsoluteURL, shouldDescend: (AbsoluteURL) -> Bool,
    where isIncluded: (String) -> Bool
  ) throws -> [AbsoluteURL] {
    let r = root.pathComponents
    return files.keys.filter { (u) in
      let c = u.pathComponents
      guard c.count > r.count, c.starts(with: r), isIncluded(c.last!) else { return false }
      // Every directory between `root` and the file must be descended into.
      return (r.count + 1 ..< c.count).allSatisfy { (n) in
        shouldDescend(AbsoluteURL(fromComponents: c.prefix(n)))
      }
    }.sorted(by: AbsoluteURL.pathOrder)
  }

}

extension AbsoluteURL {

  /// Creates the URL of the local file whose absolute path has the components `cs`.
  init(fromComponents cs: some Sequence<String>) {
    self.init(URL(fileURLWithPath: "/" + cs.joined(separator: "/"), isDirectory: false))
  }

}
