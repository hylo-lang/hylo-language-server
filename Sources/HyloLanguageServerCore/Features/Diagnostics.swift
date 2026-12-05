import FrontEnd
import LanguageServerProtocol

extension Workspace {

  /// Returns the diagnostics of the document identified in `params`.
  public func diagnostics(_ params: DocumentDiagnosticParams) throws -> DocumentDiagnosticReport {
    let d = try document(at: params.textDocument.uri)
    let ds = d.program.diagnostics(in: d.source)
    return RelatedDocumentDiagnosticReport(
      kind: .full, items: ds.elements.map({ (x) in .init(x) }), relatedDocuments: [:])
  }

}
