extension Sequence where Element: Hashable {

  /// Returns the elements of `self` without duplicates, preserving their first occurrence.
  func deduplicated() -> [Element] {
    var seen = Set<Element>()
    return filter({ (x) in seen.insert(x).inserted })
  }

}

extension Collection where Element: Equatable {

  /// `true` iff the elements of `self` occur in `other` in the same order, not necessarily
  /// contiguously.
  ///
  /// - Complexity: O(n) where n is the length of `other`.
  func isSubsequence(of other: some Sequence<Element>) -> Bool {
    var i = startIndex
    for e in other where (i != endIndex) && (self[i] == e) { formIndex(after: &i) }
    return i == endIndex
  }

}
