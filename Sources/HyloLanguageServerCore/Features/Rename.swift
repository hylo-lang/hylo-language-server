import FrontEnd
import LanguageServerProtocol

// Note: Both prepareRename and rename features are implemented here.

extension Workspace {

  /// Returns the range of the renamable symbol at the position identified in `params`, if any.
  ///
  /// A declaration of the host standard library cannot be renamed.
  public func prepareRename(_ params: PrepareRenameParams) throws -> PrepareRenameResponse {
    let c = try cursor(at: params.position, in: params.textDocument.uri)
    guard let node = c.tree else { return nil }
    let p = c.program

    if let name = p.cast(node, to: NameExpression.self) {
      // If no target declaration, cannot be renamed.
      guard let referred = p.declaration(maybeReferredToBy: name)?.target,
        !isDeclaredInHostStandardLibrary(referred, in: p)
      else { return nil }

      // Cannot rename initializers.
      if let f = p.cast(referred, to: FunctionDeclaration.self) {
        if p[f].introducer.value != .fun { return nil }
      }
      // Cannot rename `self` parameter
      if let r = p.cast(referred, to: ParameterDeclaration.self) {
        if p[r].identifier.value == "self" { return nil }
      }

      return .optionA(LSPRange(p[name].name.site))
    }

    if let declaration = p.castToDeclaration(node),
      !isDeclaredInHostStandardLibrary(declaration, in: p),
      let identifier = p.identifier(of: declaration)
    {
      return .optionA(LSPRange(identifier.site))
    }

    return nil  // Cannot rename symbol at cursor.
  }

  /// Returns the edits renaming the declaration named at the position identified in `params`, in
  /// the programs of the modules depending on the module of the document, in every project, or
  /// `nil` if it cannot be renamed.
  ///
  /// A declaration of the host standard library cannot be renamed.
  ///
  /// - Complexity: Types the modules of those programs that are not typed yet.
  public mutating func rename(_ params: RenameParams) throws -> RenameResponse {
    // todo validate new name
    let d = try document(at: params.textDocument.uri)
    guard let t = d.program.declaration(namedAt: params.position, in: d.source),
      !isDeclaredInHostStandardLibrary(t, in: d.program)
    else { return nil }

    let sites = dependentPrograms(of: d).flatMap { (p, s) -> [SourceSpan] in
      guard let t = p.declaration(namedAt: params.position, in: s),
        !isDeclaredInHostStandardLibrary(t, in: p), let identifier = p.identifier(of: t)
      else { return [] }
      return findReferences(of: t, in: p) + [identifier.site]
    }
    return sites.isEmpty ? nil : workspaceEdits(renaming: sites, to: params.newName)
  }

  /// Returns `true` iff `d` is declared in a source of the host standard library of `p`.
  func isDeclaredInHostStandardLibrary(_ d: DeclarationIdentity, in p: Program) -> Bool {
    let n = p[d].site.source.name
    return standardLibrarySources.contains(where: { (s) in s.name == n })
  }

}

/// Returns the edit replacing the text at each of `sites` by `newName`, once per location.
func workspaceEdits(renaming sites: [SourceSpan], to newName: String) -> WorkspaceEdit {
  var changes: [DocumentUri: [TextEdit]] = [:]
  for l in sites.map(Location.init).deduplicated() {
    changes[l.uri, default: []].append(TextEdit(range: l.range, newText: newName))
  }
  return WorkspaceEdit(changes: changes, documentChanges: nil)
}

extension Program {

  func identifier(of declaration: DeclarationIdentity) -> Parsed<String>? {
    if let associatedTypeDeclaration = cast(declaration, to: AssociatedTypeDeclaration.self) {
      return self[associatedTypeDeclaration].identifier
    } else if cast(declaration, to: BindingDeclaration.self) != nil {
      return nil
    } else if let conformanceDeclaration = cast(declaration, to: ConformanceDeclaration.self) {
      return self[conformanceDeclaration].identifier
    } else if let enumCaseDeclaration = cast(declaration, to: EnumCaseDeclaration.self) {
      return self[enumCaseDeclaration].identifier
    } else if let enumDeclaration = cast(declaration, to: EnumDeclaration.self) {
      return self[enumDeclaration].identifier
    } else if cast(declaration, to: ExtensionDeclaration.self) != nil {
      return nil
    } else if let f = cast(declaration, to: FunctionBundleDeclaration.self) {
      return self[f].identifier
    } else if let f = cast(declaration, to: FunctionDeclaration.self),
      case .simple(let simpleIdentifier) = self[f].identifier.value  // todo rename operators?
    {
      return Parsed<String>(simpleIdentifier, at: self[f].identifier.site)
    } else if let gp = cast(declaration, to: GenericParameterDeclaration.self) {
      return self[gp].identifier
    } else if cast(declaration, to: ImportDeclaration.self) != nil {
      return nil
    } else if let p = cast(declaration, to: ParameterDeclaration.self) {
      return self[p].identifier
      // todo argument labels -> rename the call sites
    } else if let s = cast(declaration, to: StructDeclaration.self) {
      return self[s].identifier
    } else if let t = cast(declaration, to: TraitDeclaration.self) {
      return self[t].identifier
    } else if let t = cast(declaration, to: TypeAliasDeclaration.self) {
      return self[t].identifier
    } else if let v = cast(declaration, to: VariableDeclaration.self) {
      return self[v].identifier
    }

    return nil
  }

}
