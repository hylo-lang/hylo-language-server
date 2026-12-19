import FrontEnd
import LanguageServerProtocol

extension Workspace {

  /// Returns the completions at the position described by `params`.
  ///
  /// The completions are the members of the qualification of the name being typed at the
  /// position, if it has one, or the names visible there otherwise. They are not filtered by the
  /// part of the name already typed, which clients do.
  ///
  /// The qualification of an implicitly qualified argument (e.g., `.m` in `f(x: .m)`) is any of
  /// the types that the front end infers for that argument across the overloads of the call.
  ///
  /// The applications of a type to its initializers (e.g., `Point(x:y:)`) are completed only if
  /// the part of the name already typed is not empty and its characters occur in that order in
  /// the name of the type, regardless of case, as clients filter completions. The list is marked
  /// incomplete if a type is completed without its applications, so that clients request it again
  /// as the name is typed.
  ///
  /// - Complexity: One type check of the module containing the document.
  public func completion(_ params: CompletionParams) throws -> CompletionList {
    let d = try document(at: params.textDocument.uri)
    let f = d.program[sourceFile: d.source]
    let cursor = f.text.utf8.distance(
      from: f.text.startIndex, to: SourcePosition(params.position, in: f).index)
    guard let s = CompletionSite(atUTF8Offset: cursor, in: f.text) else {
      return CompletionList(isIncomplete: false, items: [])
    }

    let (scoped, g) = program(scoping: Document(uri: d.url, version: d.doc.version, text: s.text))
    guard let n = scoped.nameExpression(at: s.sentinelOffsets, in: g) else {
      return CompletionList(isIncomplete: false, items: [])
    }

    // The program is consumed by the typer and released after, so that it is never copied.
    var t = Typer(typing: n.module, of: consume scoped, loggingInferenceWhere: nil)
    let (candidates, isIncomplete) = t.completionCandidates(of: n, typedPrefix: s.typedPrefix)
    var p = t.release()

    let completions = candidates.flatMap({ (c) in c.completions(in: &p) })
    return CompletionList(
      isIncomplete: isIncomplete,
      items: completions.items(
        in: p, withLabelDetails: isLabelDetailsSupported, withSnippets: isSnippetSupported))
  }

}

/// A name completing a name expression, before it is presented.
private struct CompletionCandidate {

  /// The name.
  let name: VisibleName

  /// How `name` is qualified.
  let qualification: Completion.Qualification

  /// The initializers of the type denoted by `name` whose applications are completed.
  let initializers: [VisibleName]

  /// Returns the completion of `name` in `p` followed by the applications of `name` to
  /// `initializers`.
  ///
  /// - Requires: `name` is completable as qualified by `qualification`.
  func completions(in p: inout Program) -> [Completion] {
    let c = Completion(name, qualifiedAs: qualification, in: &p)!
    return [c] + initializers.compactMap({ (i) in Completion(applying: c, to: i, in: &p) })
  }

}

extension Program {

  /// Returns the name expression whose name is at the UTF-8 code units at `offsets` of `f`, if
  /// any.
  fileprivate func nameExpression(
    at offsets: Range<Int>, in f: SourceFile.ID
  ) -> NameExpression.ID? {
    firstSyntax(in: f, overlapping: offsets) { (n) in
      if let e = cast(n, to: NameExpression.self), self[e].name.site.utf8Offsets == offsets {
        e
      } else {
        nil
      }
    }
  }

  /// Returns the position of `e` among the arguments of the call of which it is an implicitly
  /// qualified argument, and that call, if any.
  fileprivate func implicitlyQualifiedArgument(
    _ e: NameExpression.ID
  ) -> (position: Int, call: Call.ID)? {
    guard let q = self[e].qualification, tag(of: q) == ImplicitQualification.self else {
      return nil
    }
    let v = ExpressionIdentity(e)
    return firstSyntax(in: e.file, overlapping: self[e].site.utf8Offsets) { (n) in
      if let c = cast(n, to: Call.self),
        let i = self[c].arguments.firstIndex(where: { (a) in a.value == v })
      {
        (i, c)
      } else {
        nil
      }
    }
  }

  /// Returns the declaration implementing the requirement to which `r` refers, if any.
  ///
  /// A requirement inherited through a conformance that defines no witness table of its trait,
  /// such as one required by a trait or one that the front end rejects, has no implementation.
  fileprivate func implementation(of r: DeclarationReference) -> DeclarationIdentity? {
    guard case .inherited(let w, let d, _) = r, let t = traitRequiring(d) else { return nil }
    let c = flatCast(
      declaration(maybeReferredToBy: w.value)?.target, to: ConformanceDeclaration.self)
    if let table = c.flatMap(implementations(maybeDefinedBy:)),
      types[table.concept].declaration == t
    {
      return table.member(implementing: d)?.target
    } else {
      return nil
    }
  }

}

extension Typer {

  /// Type checks `self.module`, which contains `e`, and returns the completable candidates
  /// completing `e`, together with whether the applications of some type were omitted.
  ///
  /// The applications of a type are completed iff `typedPrefix` is not empty and its characters
  /// occur in that order in the name of the type, regardless of case.
  ///
  /// - Requires: `self.module` has been scoped but not type checked; its dependencies have been
  ///   type checked.
  fileprivate mutating func completionCandidates(
    of e: NameExpression.ID, typedPrefix: String
  ) -> (candidates: [CompletionCandidate], isIncomplete: Bool) {
    let scope = program.parent(containing: e)
    let typed = typedPrefix.lowercased()
    var result: [CompletionCandidate] = []
    var isIncomplete = false
    for (n, k) in candidates(of: e, in: scope) where program.isCompletable(n, qualifiedAs: k) {
      let isType = denotesType(n)
      let completesApplications =
        isType && !typed.isEmpty && typed.isSubsequence(of: n.name.identifier.lowercased())
      isIncomplete = isIncomplete || (isType && !completesApplications)
      let initializers =
        completesApplications
        ? members(exceptImplementedRequirementsOf: n.type, named: "init", in: scope) : []
      result.append(.init(name: n, qualification: k, initializers: initializers))
    }
    return (result, isIncomplete)
  }

  /// Type checks `self.module`, which contains `e`, and returns the visible names completing `e`
  /// in `scope`, each paired with how it is qualified.
  ///
  /// `e` is completed as an implicitly qualified argument if it is one, as a member of its
  /// qualification if it has one, and as an unqualified name otherwise.
  private mutating func candidates(
    of e: NameExpression.ID, in scope: ScopeIdentity
  ) -> [(VisibleName, Completion.Qualification)] {
    if let (i, c) = program.implicitlyQualifiedArgument(e) {
      return candidates(ofArgument: i, of: c, in: scope)
    }
    apply()
    if let q = program[e].qualification {
      return candidates(qualifiedBy: q, in: scope)
    } else {
      return candidates(in: scope)
    }
  }

  /// Type checks `self.module`, which contains `c`, and returns the members completing argument
  /// `i` of `c` in `scope`, qualified implicitly by any of the types inferred for that argument.
  private mutating func candidates(
    ofArgument i: Int, of c: Call.ID, in scope: ScopeIdentity
  ) -> [(VisibleName, Completion.Qualification)] {
    apply(inferringTypesOfArgument: i, of: c).flatMap { (t) in
      members(exceptImplementedRequirementsOf: demand(Metatype(inhabitant: t)).erased, in: scope)
        .map({ (m) in (m, .metatype) })
    }
  }

  /// Returns the members completing a name qualified by `q` in `scope`.
  ///
  /// - Requires: `self.module`, which contains `q`, has been type checked.
  private mutating func candidates(
    qualifiedBy q: ExpressionIdentity, in scope: ScopeIdentity
  ) -> [(VisibleName, Completion.Qualification)] {
    guard let t = program.type(maybeAssignedTo: q), !t[.hasVariable] else { return [] }
    let k: Completion.Qualification =
      program.types[program.types.head(t)] is Metatype ? .metatype : .instance
    return members(exceptImplementedRequirementsOf: t, in: scope).map({ (m) in (m, k) })
  }

  /// Returns the visible names completing an unqualified name in `scope`.
  ///
  /// If `self` is visible, its members are completed as selections on `self` because Hylo never
  /// selects members implicitly, and the other visible names are completed as they are. A type is
  /// a member of the instances of its enclosing type but denotes the same type without `self`, so
  /// it is completed as it is where it is visible.
  ///
  /// - Requires: `self.module`, which contains `scope`, has been type checked.
  private mutating func candidates(
    in scope: ScopeIdentity
  ) -> [(VisibleName, Completion.Qualification)] {
    let visible = names(visibleFrom: scope)
    guard let s = visible.first(where: { (n) in n.name.identifier == "self" }) else {
      return visible.map({ (n) in (n, .none) })
    }

    let visibleDeclarations = Set(visible.compactMap(\.declaration.target))
    let selected = members(exceptImplementedRequirementsOf: s.type, in: scope).filter { (m) in
      !(denotesType(m) && m.refers(toOneOf: visibleDeclarations))
    }
    let selectedDeclarations = Set(selected.compactMap(\.declaration.target))
    let unqualified = visible.filter({ (n) in !n.refers(toOneOf: selectedDeclarations) })
    return selected.map({ (m) in (m, .implicitSelf) }) + unqualified.map({ (n) in (n, .none) })
  }

  /// Returns the members of `q` in `scope`, named `identifier` if it is not `nil`, except the
  /// requirements whose implementations are also members of `q`, which would be completed alike.
  private mutating func members(
    exceptImplementedRequirementsOf q: AnyTypeIdentity, named identifier: String? = nil,
    in scope: ScopeIdentity
  ) -> [VisibleName] {
    let ms =
      if let i = identifier {
        members(named: i, of: q, visibleFrom: scope)
      } else {
        members(of: q, visibleFrom: scope)
      }
    let ds = Set(ms.compactMap(\.declaration.target))
    return ms.filter { (m) in
      program.implementation(of: m.declaration).map({ (d) in !ds.contains(d) }) ?? true
    }
  }

  /// `true` iff `n` denotes a type.
  private func denotesType(_ n: VisibleName) -> Bool {
    program.types[n.type] is Metatype
  }

}

extension VisibleName {

  /// `true` iff `self` refers to one of `declarations`.
  fileprivate func refers(toOneOf declarations: Set<DeclarationIdentity>) -> Bool {
    declaration.target.map(declarations.contains) ?? false
  }

}
