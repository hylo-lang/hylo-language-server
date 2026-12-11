#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

extension Project {

  /// Returns the number of leading path components that the manifest's directory shares with `u`.
  public func nearness(to u: AbsoluteURL) -> Int {
    zip(directoryComponents, u.pathComponents).prefix(while: { (a, b) in a == b }).count
  }

  /// Returns the primary project of `u` among `projects`, if `u` is a member of any.
  ///
  /// The primary project is the one whose manifest's directory is nearest to `u`. Ties between
  /// equally near manifests, which are alternative configurations of one build, are broken by
  /// the first of `preferences` (path patterns) matching a manifest's path, then by the most
  /// recent modification, then by the order of the manifests' paths.
  public static func primary(
    of u: AbsoluteURL, among projects: some Sequence<Project>, preferring preferences: [String]
  ) -> Project? {
    projects.filter({ (p) in p.entry(containing: u) != nil }).min { (a, b) in
      a.precedes(b, for: u, preferring: preferences)
    }
  }

  /// Returns the projects among `projects` reporting diagnostics for `u`, nearest first: the
  /// primary project among the members equally near `u`, for each nearness.
  ///
  /// Manifests equally near `u` are alternative configurations of one build, of which only one
  /// reports; manifests at different distances, such as a submodule's and its parent's, are
  /// distinct roots that all report.
  ///
  /// - Complexity: O(n log n) where n is the number of projects.
  public static func distinctRoots(
    of u: AbsoluteURL, among projects: some Sequence<Project>, preferring preferences: [String]
  ) -> [Project] {
    let members = projects.filter({ (p) in p.entry(containing: u) != nil }).sorted { (a, b) in
      a.precedes(b, for: u, preferring: preferences)
    }
    var roots: [Project] = []
    for p in members where roots.last.map({ (r) in r.nearness(to: u) }) != p.nearness(to: u) {
      roots.append(p)
    }
    return roots
  }

  /// Returns `true` iff `self` is preferred to `other` as the project of `u`, according to the
  /// rule of `primary(of:among:preferring:)`.
  private func precedes(
    _ other: Project, for u: AbsoluteURL, preferring preferences: [String]
  ) -> Bool {
    let (na, nb) = (nearness(to: u), other.nearness(to: u))
    if na != nb { return na > nb }
    let (pa, pb) = (preferenceRank(in: preferences), other.preferenceRank(in: preferences))
    if pa != pb { return pa < pb }
    if modificationDate != other.modificationDate {
      return (modificationDate ?? .distantPast) > (other.modificationDate ?? .distantPast)
    }
    return AbsoluteURL.pathOrder(manifestURL, other.manifestURL)
  }

  /// Returns the index of the first of `patterns` matching the manifest's path, or the number of
  /// `patterns` if none matches.
  private func preferenceRank(in patterns: [String]) -> Int {
    let path = "/" + manifestURL.pathComponents.joined(separator: "/")
    return patterns.firstIndex(where: { (p) in globMatches(Array(p), Array(path)) })
      ?? patterns.count
  }

}

/// Returns `true` iff `path` matches `pattern`, where `**` matches any characters, `*` any
/// characters but `/`, and `?` any character but `/`.
///
/// A pattern not starting with `/` matches at the end of the path, after a `/`.
///
/// - Complexity: O(m * n), where m and n are the lengths of the arguments.
func globMatches(_ pattern: [Character], _ path: [Character]) -> Bool {
  let p = pattern.first == "/" ? pattern : Array("**/") + pattern
  // `matches[i][j]` iff `p[i...]` matches `path[j...]`.
  var matches = Array(
    repeating: Array(repeating: false, count: path.count + 1), count: p.count + 1)
  matches[p.count][path.count] = true
  for i in p.indices.reversed() {
    for j in (0 ... path.count).reversed() {
      if p[i] == "*" && i + 1 < p.count && p[i + 1] == "*" {
        let afterStars = (i + 2 < p.count && p[i + 2] == "/") ? i + 3 : i + 2
        // `**/` matches nothing only at the start of a path segment.
        let atSegmentStart = j == 0 || path[j - 1] == "/"
        matches[i][j] =
          (atSegmentStart && matches[afterStars][j]) || matches[i + 2][j]
          || (j < path.count && matches[i][j + 1])
      } else if p[i] == "*" {
        matches[i][j] = matches[i + 1][j] || (j < path.count && path[j] != "/" && matches[i][j + 1])
      } else if j < path.count && (p[i] == path[j] || (p[i] == "?" && path[j] != "/")) {
        matches[i][j] = matches[i + 1][j + 1]
      }
    }
  }
  return matches[0][0]
}
