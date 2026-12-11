#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

/// The modules of a build described by a manifest, their import graph and their membership.
///
/// Membership is lexical: relative paths resolve from the manifest's directory, and no symbolic
/// link is resolved. A file is a member of an entry if the entry lists it in `sources` or if it is
/// a `.hylo` file under the entry's `sourceRoot`.
public struct Project: Sendable {

  /// The location of the manifest.
  public let manifestURL: AbsoluteURL

  /// The manifest.
  public let manifest: ProjectManifest

  /// The time the manifest was last written, if known.
  public let modificationDate: Date?

  /// The problems of the manifest, including those of its import graph.
  public let diagnostics: [ManifestDiagnostic]

  /// The indices of the entries that can be analyzed, each after the entries it imports.
  ///
  /// An entry cannot be analyzed if one of its imports is unknown, ambiguous, or cyclic, if it
  /// imports an entry that cannot be analyzed, or if it is one of several entries named `Hylo`.
  public let order: [Int]

  /// For each entry, the indices of the entries it imports, if they resolve.
  private let imports: [[Int]]

  /// For each entry, the path components of the sources it lists explicitly.
  private let explicitSources: [Set<[String]>]

  /// For each entry, the path components of its source root, if any.
  private let sourceRoots: [[String]?]

  /// The path components of the manifest's directory.
  public let directoryComponents: [String]

  /// Creates an instance describing `manifest`, which is at `manifestURL` and was written at
  /// `modificationDate`, with the problems `diagnostics` found when decoding it.
  public init(
    _ manifest: ProjectManifest, at manifestURL: AbsoluteURL, modifiedAt modificationDate: Date?,
    diagnostics: [ManifestDiagnostic] = []
  ) {
    self.manifestURL = manifestURL
    self.manifest = manifest
    self.modificationDate = modificationDate
    let directory = Array(manifestURL.pathComponents.dropLast())
    self.directoryComponents = directory

    let resolve = { (p: String) in resolved(p, from: directory) }
    self.explicitSources = manifest.modules.map({ (m) in Set(m.sources.map(resolve)) })
    self.sourceRoots = manifest.modules.map({ (m) in m.sourceRoot.map(resolve) })

    var ds = diagnostics
    let (imports, order) = Self.importGraph(of: manifest, reportingTo: &ds)
    self.imports = imports
    self.order = order
    ds += Self.overlaps(explicitSources, sourceRoots, in: manifest)
    self.diagnostics = ds
  }

  /// Returns the indices of the entries in the scope of `i`: `i` and the entries it imports,
  /// transitively, each after the entries it imports.
  ///
  /// - Requires: `i` is in `order`.
  public func down(_ i: Int) -> [Int] {
    var reached = Set<Int>()
    var stack = [i]
    while let j = stack.popLast() {
      if reached.insert(j).inserted { stack += imports[j] }
    }
    return order.filter(reached.contains)
  }

  /// Returns the index of the entry of which `u` is a member, if any.
  ///
  /// The first entry listing `u` in its `sources` takes precedence over the others, an entry
  /// listing `u` takes precedence over one whose source root contains `u`, and the deepest source
  /// root takes precedence over the others.
  public func entry(containing u: AbsoluteURL) -> Int? {
    let c = u.pathComponents
    if let i = explicitSources.firstIndex(where: { (s) in s.contains(c) }) { return i }
    guard c.last?.hasSuffix(".hylo") ?? false else { return nil }
    var best: (index: Int, depth: Int)? = nil
    for (i, r) in sourceRoots.enumerated() {
      guard let r, c.count > r.count, c.starts(with: r) else { continue }
      if r.count > (best?.depth ?? -1) { best = (i, r.count) }
    }
    return best?.index
  }

  /// Returns the path components of the source root of entry `i`, if any.
  public func sourceRoot(of i: Int) -> [String]? {
    sourceRoots[i]
  }

  /// Returns the path components of the sources listed explicitly by entry `i`.
  public func explicitSources(of i: Int) -> Set<[String]> {
    explicitSources[i]
  }

  /// Returns the indices of the entries imported by each entry of `manifest` and the indices of
  /// the entries that can be analyzed in topological order, appending the problems of the graph
  /// to `ds`.
  private static func importGraph(
    of manifest: ProjectManifest, reportingTo ds: inout [ManifestDiagnostic]
  ) -> (imports: [[Int]], order: [Int]) {
    let ms = manifest.modules
    let entriesByName = Dictionary(grouping: ms.indices, by: { (i) in ms[i].name })
    // An entry without a name cannot be imported nor analyzed.
    var valid = ms.map({ (m) in !m.name.isEmpty })
    // Neither can several standard libraries, which no other entry could tell apart.
    if let ls = entriesByName[standardLibraryName], ls.count > 1 {
      for i in ls { valid[i] = false }
      ds.append(.init(.error, "\(ls.count) modules are named '\(standardLibraryName)'"))
    }
    let imports = ms.indices.map { (i) -> [Int] in
      ms[i].imports.compactMap { (n) -> Int? in
        let candidates = entriesByName[n] ?? []
        if candidates.count == 1 { return candidates[0] }
        valid[i] = false
        let problem = candidates.isEmpty ? "unknown" : "ambiguous"
        ds.append(.init(.error, "module '\(ms[i].name)' imports \(problem) module '\(n)'"))
        return nil
      }
    }

    // Depth-first postorder; an entry on the current path again is a cycle.
    enum Mark { case visiting, done }
    var marks: [Int: Mark] = [:]
    var order: [Int] = []
    func visit(_ i: Int) -> Bool {
      switch marks[i] {
      case .visiting:
        ds.append(.init(.error, "module '\(ms[i].name)' imports itself, transitively"))
        return false
      case .done:
        return order.contains(i)
      case nil:
        marks[i] = .visiting
        var ok = valid[i]
        for j in imports[i] where !visit(j) { ok = false }
        marks[i] = .done
        if ok { order.append(i) }
        return ok
      }
    }
    for i in ms.indices { _ = visit(i) }
    return (imports, order)
  }

  /// Returns the problems of entries of `manifest` whose explicit sources `ss` or source roots `rs`
  /// overlap.
  private static func overlaps(
    _ ss: [Set<[String]>], _ rs: [[String]?], in manifest: ProjectManifest
  ) -> [ManifestDiagnostic] {
    var ds: [ManifestDiagnostic] = []
    let names = manifest.modules.map(\.name)
    for i in ss.indices {
      for j in ss.indices where i < j {
        if !ss[i].isDisjoint(with: ss[j]) {
          ds.append(.init(.warning, "modules '\(names[i])' and '\(names[j])' share sources"))
        }
        if let a = rs[i], let b = rs[j], a.starts(with: b) || b.starts(with: a) {
          ds.append(.init(.warning, "source roots of '\(names[i])' and '\(names[j])' overlap"))
        }
      }
    }
    return ds
  }

}

extension AbsoluteURL {

  /// The components of the path, with `.` and `..` resolved lexically, without the root.
  public var pathComponents: [String] {
    url.standardized.pathComponents.filter({ (c) in c != "/" })
  }

  /// Returns `true` iff the path of `a` precedes the path of `b`, component-wise.
  static func pathOrder(_ a: AbsoluteURL, _ b: AbsoluteURL) -> Bool {
    a.pathComponents.lexicographicallyPrecedes(b.pathComponents)
  }

}

/// The name of the module that a project declaring it uses as its standard library.
let standardLibraryName = "Hylo"

/// Returns the path components of `path` resolved lexically from the directory whose path
/// components are `directory`.
private func resolved(_ path: String, from directory: [String]) -> [String] {
  var cs = path.hasPrefix("/") ? [] : directory
  for c in path.split(separator: "/", omittingEmptySubsequences: true) {
    switch c {
    case ".":
      continue
    case "..":
      _ = cs.popLast()
    default:
      cs.append(String(c))
    }
  }
  return cs
}
