import FrontEnd

extension Program {

  /// - Requires: The source file of `position` is present in `self`.
  public func innermostTree(
    containing position: SourcePosition, in f: SourceFile.ID
  ) -> AnySyntaxIdentity? {
    var v = NodeFinder(position)
    visit(topLevelDeclarations(in: f), calling: &v)
    return v.deepestMatch
  }

  /// Returns the first non-`nil` result of `match` for a syntax node in `f` whose enclosing scopes
  /// overlap `offsets`.
  public func firstSyntax<T>(
    in f: SourceFile.ID, overlapping offsets: Range<Int>,
    matching match: (AnySyntaxIdentity) -> T?
  ) -> T? {
    withoutActuallyEscaping(match) { (match) in
      var finder = FirstSyntaxFinder(offsets: offsets, match: match)
      visit(topLevelDeclarations(in: f), calling: &finder)
      return finder.result
    }
  }

}

/// Requires that the visiting happens in a depth-first order.
private struct NodeFinder: SyntaxVisitor {

  // todo use binary search for efficiency if we can assume AST entries are sorted by position (probably they aren't though)

  let targetPosition: SourcePosition
  private(set) var deepestMatch: AnySyntaxIdentity?
  private var deepestMatchDepth: Int = -1
  private var currentDepth: Int = 0

  public init(_ targetPosition: SourcePosition) {
    self.targetPosition = targetPosition
  }

  mutating func willEnter(_ n: AnySyntaxIdentity, in program: Program) -> Bool {
    if program[n].site.region.containsInclusive(targetPosition.index) {
      if currentDepth > deepestMatchDepth {
        deepestMatchDepth = currentDepth
        deepestMatch = n
      }
    } else {
      if program.isScope(n) {
        // If it's a scope, we know its children's sites are strictly subsumed, so we can skip them.
        return false
      }
    }

    currentDepth += 1

    return true  // continue visiting children
  }

  public mutating func willExit(_ node: AnySyntaxIdentity, in program: Program) {
    currentDepth -= 1
  }

}

/// A syntax visitor that finds the first node matching a predicate within scopes overlapping
/// `offsets`.
private struct FirstSyntaxFinder<T>: SyntaxVisitor {

  let offsets: Range<Int>
  let match: (AnySyntaxIdentity) -> T?
  private(set) var result: T?

  mutating func willEnter(_ n: AnySyntaxIdentity, in program: Program) -> Bool {
    if result != nil { return false }
    if let r = match(n) {
      result = r
      return false
    }
    if program.isScope(n), !program[n].site.utf8Offsets.overlaps(offsets) {
      return false
    }
    return true
  }

}

extension Range {

  func containsInclusive(_ i: Bound) -> Bool {
    return self.lowerBound <= i && i <= self.upperBound
  }

}
