import FrontEnd
import LanguageServerProtocol

extension LanguageServerProtocol.DiagnosticSeverity {

  public init(_ level: FrontEnd.Diagnostic.Level) {
    switch level {
    case .note:
      self = .information
    case .warning:
      self = .warning
    case .error:
      self = .error
    }
  }

}

extension LanguageServerProtocol.DiagnosticSeverity {

  /// Creates the severity of a manifest problem of importance `severity`.
  init(_ severity: ManifestDiagnostic.Severity) {
    switch severity {
    case .error:
      self = .error
    case .warning:
      self = .warning
    case .information:
      self = .information
    }
  }

}

extension LanguageServerProtocol.Diagnostic {

  /// Creates an instance reporting `diagnostic`, whose origin is described by `source`, if any.
  public init(_ diagnostic: FrontEnd.Diagnostic, source: String? = nil) {
    self.init(
      range: LSPRange(diagnostic.site),
      severity: DiagnosticSeverity(diagnostic.level),
      code: nil,
      source: source,
      message: diagnostic.message,
      tags: nil,
      relatedInformation: diagnostic.notes.map { note in
        DiagnosticRelatedInformation(location: Location(note.site), message: note.message)
      }
    )
  }

}

extension LanguageServerProtocol.Diagnostic {

  /// Creates an instance reporting `diagnostic`, a problem of the manifest at `manifest`, at the
  /// start of a document.
  init(_ diagnostic: ManifestDiagnostic, in manifest: AbsoluteURL) {
    self.init(
      range: LSPRange(start: .init(line: 0, character: 0), end: .init(line: 0, character: 0)),
      severity: DiagnosticSeverity(diagnostic.severity), source: manifest.nativePath,
      message: diagnostic.message)
  }

}
