import Foundation
import HyloLanguageServerCore

/// The file system of the machine running the server.
struct DiskFileSystem: FileSystem {

  func contents(of u: AbsoluteURL) throws -> String {
    try String(contentsOfFile: u.nativePath, encoding: .utf8)
  }

  func modificationDate(of u: AbsoluteURL) throws -> Date? {
    try FileManager.default.attributesOfItem(atPath: u.nativePath)[.modificationDate] as? Date
  }

  func files(
    under root: AbsoluteURL, shouldDescend: (AbsoluteURL) -> Bool,
    where isIncluded: (String) -> Bool
  ) throws -> [AbsoluteURL] {
    let base = URL(fileURLWithPath: root.nativePath, isDirectory: true)
    guard
      let e = FileManager.default.enumerator(
        at: base, includingPropertiesForKeys: [.isDirectoryKey], options: [])
    else { return [] }
    var result: [AbsoluteURL] = []
    for case let u as URL in e {
      if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
        if !shouldDescend(AbsoluteURL(u)) { e.skipDescendants() }
      } else if isIncluded(u.lastPathComponent) {
        result.append(AbsoluteURL(u.standardizedFileURL))
      }
    }
    return result
  }

}
