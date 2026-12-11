import FrontEnd
import LanguageServerProtocol

extension Workspace {

  /// Returns the references to the declaration named at the position identified in `params`, in
  /// the programs of the modules depending on the module of the document, in every project.
  ///
  /// - Complexity: Types the modules of those programs that are not typed yet.
  public mutating func references(_ params: ReferenceParams) throws -> ReferenceResponse {
    let d = try document(at: params.textDocument.uri)
    if d.program.declaration(namedAt: params.position, in: d.source) == nil { return nil }
    let sites = dependentPrograms(of: d).flatMap { (p, s) in
      p.declaration(namedAt: params.position, in: s).map({ (t) in findReferences(of: t, in: p) })
        ?? []
    }
    return Array(sites.map(Location.init).uniqued())
  }

  func findReferences(
    of declaration: DeclarationIdentity, in program: Program
  ) -> [SourceSpan] {
    return program.select(.tag(NameExpression.self))
      .map(NameExpression.ID.init(uncheckedFrom:))
      .filter { program.declaration(maybeReferredToBy: $0)?.target == declaration }
      .map { program[$0].name.site }
  }

}

extension Program {

  /// Returns the declaration named at `position` in `source`, if any: the declaration introduced
  /// there or the one referred to by the name expression there.
  func declaration(
    namedAt position: LanguageServerProtocol.Position, in source: SourceFile.ID
  ) -> DeclarationIdentity? {
    let x = SourcePosition(position, in: self[sourceFile: source])
    guard let n = innermostTree(containing: x, in: source) else { return nil }
    if let e = cast(n, to: NameExpression.self) {
      return declaration(maybeReferredToBy: e)?.target
    }
    return castToDeclaration(n)
  }

}
