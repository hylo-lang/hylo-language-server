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
  /// the name of the type, regardless of case, because enumerating the initializers of every
  /// visible type would cost a member lookup per type. Clients filter completions so, or more
  /// strictly (e.g., by prefix), so they would hide the omitted applications, unless they filter
  /// more loosely (e.g., tolerating typos). Hence the list is incomplete, so that clients request
  /// it again as the name is typed, if a type is completed without its applications, even one that
  /// has none (e.g., a type without initializers), since telling so would cost the member lookup
  /// avoided. A complete list omits no application.
  ///
  /// - Complexity: One type check of the document.
  public func completion(_ params: CompletionParams) throws -> CompletionList {
    let d = try document(at: params.textDocument.uri)
    let f = d.program[sourceFile: d.source]
    let cursor = f.text.utf8.distance(
      from: f.text.startIndex, to: SourcePosition(params.position, in: f).index)
    guard let s = CompletionSite(atUTF8Offset: cursor, in: f.text) else {
      return CompletionList(isIncomplete: false, items: [])
    }

    var (p, g) = program(scoping: Document(uri: d.url, version: d.doc.version, text: s.text))
    guard let n = p.nameExpression(at: s.sentinelOffsets, in: g) else {
      return CompletionList(isIncomplete: false, items: [])
    }
    let (cs, isIncomplete) = p.completions(
      of: n, in: p.parent(containing: n), typedPrefix: s.typedPrefix)
    return CompletionList(
      isIncomplete: isIncomplete,
      items: cs.items(withLabelDetails: isLabelDetailsSupported, withSnippets: isSnippetSupported))
  }

}

extension Program {

  /// Returns the name expression whose name is at the UTF-8 code units at `offsets` of `f`, if
  /// any.
  fileprivate func nameExpression(
    at offsets: Range<Int>, in f: SourceFile.ID
  ) -> NameExpression.ID? {
    select(from: f.module, .tag(NameExpression.self)).lazy
      .filter({ (n) in n.file == f })
      .map({ (n) in castUnchecked(n, to: NameExpression.self) })
      .first(where: { (e) in self[e].name.site.utf8Offsets == offsets })
  }

  /// Type checks the module containing `e` and returns the completions of the name in `e` in
  /// `scope`, together with whether any type's initializer applications were omitted.
  ///
  /// - Requires: The module containing `e` has been scoped but not type checked; its dependencies
  ///   have been type checked.
  fileprivate mutating func completions(
    of e: NameExpression.ID, in scope: ScopeIdentity, typedPrefix: String
  ) -> (completions: [Completion], isIncomplete: Bool) {
    var items: [Completion] = []
    var omitsApplications = false
    for (n, q) in candidates(of: e, in: scope) {
      guard let c = Completion(n, qualifiedAs: q, in: &self) else { continue }
      items.append(c)
      guard types[n.type] is Metatype else { continue }
      if admitsApplications(of: n, for: typedPrefix) {
        items += members(exceptImplementedRequirementsOf: n.type, visibleFrom: scope)
          .compactMap({ (i) in Completion(applying: c, to: i, in: &self) })
      } else {
        omitsApplications = true
      }
    }
    return (items, omitsApplications)
  }

  /// Type checks the module containing `e` and returns the visible names completing `e` in `scope`,
  /// each paired with how it is qualified.
  private mutating func candidates(
    of e: NameExpression.ID, in scope: ScopeIdentity
  ) -> [(VisibleName, Completion.Qualification)] {
    if let (i, c) = implicitlyQualifiedArgument(e) {
      return candidates(ofArgument: i, of: c, in: scope)
    }

    assignTypes(e.module, loggingInferenceWhere: nil)
    guard let q = self[e].qualification else { return candidates(in: scope) }
    guard let t = type(maybeAssignedTo: q), !t[.hasVariable] else { return [] }

    let k: Completion.Qualification = types[types.head(t)] is Metatype ? .metatype : .instance
    return candidates(ofMembersOf: t, qualifiedAs: k, in: scope)
  }

  /// Returns the position of `e` among the arguments of the call of which it is an implicitly
  /// qualified argument, and that call, if any.
  ///
  /// - Complexity: O(n) where n is the number of calls in the module of `e`.
  private func implicitlyQualifiedArgument(
    _ e: NameExpression.ID
  ) -> (position: Int, call: Call.ID)? {
    guard let q = self[e].qualification, tag(of: q) == ImplicitQualification.self else {
      return nil
    }
    let v = ExpressionIdentity(e)
    for n in select(from: e.module, .tag(Call.self)) {
      let c = castUnchecked(n, to: Call.self)
      if let i = self[c].arguments.firstIndex(where: { (a) in a.value == v }) { return (i, c) }
    }
    return nil
  }

  /// Type checks the module containing `c` and returns the members completing argument `i` of `c`
  /// in `scope`, qualified implicitly by any of the types inferred for it.
  ///
  /// - Requires: The module containing `c` has been scoped but not type checked; its dependencies
  ///   have been type checked.
  private mutating func candidates(
    ofArgument i: Int, of c: Call.ID, in scope: ScopeIdentity
  ) -> [(VisibleName, Completion.Qualification)] {
    assignTypes(inferringTypesOfArgument: i, of: c).flatMap { (t) in
      candidates(
        ofMembersOf: types.demand(Metatype(inhabitant: t)).erased, qualifiedAs: .metatype,
        in: scope)
    }
  }

  /// Returns the visible names completing an unqualified name in `scope`.
  ///
  /// If `self` is visible, its members are completed as selections on `self` because Hylo never
  /// selects members implicitly, and the other visible names are completed as they are. A type is
  /// a member of the instances of its enclosing type but denotes the same type without `self`, so
  /// it is completed as it is where it is visible.
  private mutating func candidates(
    in scope: ScopeIdentity
  ) -> [(VisibleName, Completion.Qualification)] {
    let ns = names(visibleFrom: scope)
    let visible = Set(ns.compactMap(\.declaration.target))
    let ms =
      ns.first(where: { (n) in n.name.identifier == "self" }).map { (s) in
        members(exceptImplementedRequirementsOf: s.type, visibleFrom: scope).filter { (m) in
          !isType(m, declaredByOneOf: visible)
        }
      } ?? []
    let selected = Set(ms.compactMap(\.declaration.target))

    return ms.map({ (m) in (m, .implicitSelf) })
      + ns.compactMap { (n) in
        (n.declaration.target.map(selected.contains) ?? false) ? nil : (n, .none)
      }
  }

  /// `true` iff `n` denotes a type and refers to one of `declarations`.
  private func isType(_ n: VisibleName, declaredByOneOf declarations: Set<DeclarationIdentity>)
    -> Bool
  {
    (types[n.type] is Metatype) && (n.declaration.target.map(declarations.contains) ?? false)
  }

  /// Returns the members of `q` in `scope`, each paired with `k`.
  private mutating func candidates(
    ofMembersOf q: AnyTypeIdentity, qualifiedAs k: Completion.Qualification,
    in scope: ScopeIdentity
  ) -> [(VisibleName, Completion.Qualification)] {
    members(exceptImplementedRequirementsOf: q, visibleFrom: scope).map({ (n) in (n, k) })
  }

  /// Returns the members of `q` in `scope`, except the requirements whose implementations are
  /// also members of `q`, which would be completed alike.
  private mutating func members(
    exceptImplementedRequirementsOf q: AnyTypeIdentity, visibleFrom scope: ScopeIdentity
  ) -> [VisibleName] {
    let ms = members(of: q, visibleFrom: scope)
    let ds = Set(ms.compactMap(\.declaration.target))
    return ms.filter { (m) in
      implementation(of: m.declaration).map({ (d) in !ds.contains(d) }) ?? true
    }
  }

  /// Returns the declaration implementing the requirement to which `r` refers, if any.
  ///
  /// A requirement inherited through a conformance that defines no witness table of its trait,
  /// such as one required by a trait or one that the front end rejects, has no implementation.
  private func implementation(of r: DeclarationReference) -> DeclarationIdentity? {
    guard case .inherited(let w, let d, _) = r, let t = traitRequiring(d) else { return nil }
    let c = flatCast(
      declaration(maybeReferredToBy: w.value)?.target, to: ConformanceDeclaration.self)
    guard let table = c.flatMap(implementations(maybeDefinedBy:)),
      types[table.concept].declaration == t
    else { return nil }
    return table.member(implementing: d)?.target
  }

  /// Returns `true` iff the applications of the type denoted by `n` to its initializers are
  /// completed for `typedPrefix`, which is the case iff `typedPrefix` is not empty and a
  /// subsequence of the identifier of `n`, regardless of case because clients filter completions
  /// so.
  private func admitsApplications(of n: VisibleName, for typedPrefix: String) -> Bool {
    !typedPrefix.isEmpty
      && typedPrefix.lowercased().isSubsequence(of: n.name.identifier.lowercased())
  }

}
