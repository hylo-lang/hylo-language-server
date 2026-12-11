import LanguageServerProtocol

// The types of `workspace/diagnostic`, which `LanguageServerProtocol` does not declare.

/// The parameters of a `workspace/diagnostic` request.
public struct WorkspaceDiagnosticParams: Codable, Hashable, Sendable {

  /// The identifier of the diagnostics provider, if any.
  public let identifier: String?

  /// The result identifiers of the reports the client holds.
  public let previousResultIds: [PreviousResultId]

  /// Creates an instance with the given properties.
  public init(identifier: String? = nil, previousResultIds: [PreviousResultId] = []) {
    self.identifier = identifier
    self.previousResultIds = previousResultIds
  }

}

/// The result identifier of a report a client holds about a document.
public struct PreviousResultId: Codable, Hashable, Sendable {

  /// The URI of the document.
  public let uri: DocumentUri

  /// The result identifier.
  public let value: String

  /// Creates an instance with the given properties.
  public init(uri: DocumentUri, value: String) {
    self.uri = uri
    self.value = value
  }

}

/// The answer to a `workspace/diagnostic` request.
public struct WorkspaceDiagnosticReport: Codable, Hashable, Sendable {

  /// The reports about each document.
  public let items: [WorkspaceDocumentDiagnosticReport]

  /// Creates an instance with the given properties.
  public init(items: [WorkspaceDocumentDiagnosticReport]) {
    self.items = items
  }

}

/// The report about one document in the answer to a `workspace/diagnostic` request.
public struct WorkspaceDocumentDiagnosticReport: Codable, Hashable, Sendable {

  /// Whether the report is full or reports unchanged diagnostics.
  public let kind: DocumentDiagnosticReportKind

  /// The identifier of the result, if any.
  public let resultId: String?

  /// The diagnostics if `kind` is `.full`, `nil` otherwise.
  public let items: [Diagnostic]?

  /// The URI of the document.
  public let uri: DocumentUri

  /// The version of the open document, or `nil` if the document is not open.
  public let version: Int?

  /// Creates an instance with the given properties.
  public init(
    kind: DocumentDiagnosticReportKind, resultId: String?, items: [Diagnostic]?,
    uri: DocumentUri, version: Int?
  ) {
    self.kind = kind
    self.resultId = resultId
    self.items = items
    self.uri = uri
    self.version = version
  }

  /// The keys of the members of an instance.
  private enum CodingKeys: CodingKey {
    case kind, resultId, items, uri, version
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(kind, forKey: .kind)
    try c.encodeIfPresent(resultId, forKey: .resultId)
    try c.encodeIfPresent(items, forKey: .items)
    try c.encode(uri, forKey: .uri)
    // The protocol requires the version, `null` for a document that is not open.
    try c.encode(version, forKey: .version)
  }

}
