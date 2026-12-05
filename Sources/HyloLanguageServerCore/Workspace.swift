import FrontEnd
import LanguageServerProtocol
import Logging

/// The documents a client opened, each analyzed in a program of its own with the standard library,
/// and the capabilities of that client.
public struct Workspace: Sendable {

  /// The sources of the standard library.
  private let standardLibrarySources: [SourceFile]

  /// The standard library, scoped and typed, if it has been analyzed yet.
  private var standardLibrary: Program?

  /// The open documents and their programs.
  private var documents: [AbsoluteURL: DocumentContext] = [:]

  /// Where diagnostics of the server itself are logged.
  let logger: Logger

  /// `true` iff the client renders the label details of completion items.
  private(set) var isLabelDetailsSupported = false

  /// `true` iff the client accepts completion items that insert snippets.
  private(set) var isSnippetSupported = false

  /// Creates an instance analyzing documents with the standard library `sources`, logging to
  /// `logger`.
  public init(standardLibrary sources: [SourceFile], logger: Logger) {
    self.standardLibrarySources = sources
    self.logger = logger
  }

  /// Records the capabilities of the client described by `parameters` and returns the answer to
  /// its `initialize` request.
  public mutating func initialize(_ parameters: InitializeParams) -> InitializationResponse {
    let c = parameters.capabilities.textDocument?.completion?.completionItem
    isLabelDetailsSupported = c?.labelDetailsSupport ?? false
    isSnippetSupported = c?.snippetSupport ?? false
    return initializationResponse
  }

  /// `true` iff the document at `uri` is open.
  public func isOpen(_ uri: AbsoluteURL) -> Bool {
    documents[uri] != nil
  }

  /// Opens the document described by `parameters`, replacing the one at its URI, if any.
  public mutating func open(_ parameters: DidOpenTextDocumentParams) throws {
    try open(Document(textDocument: parameters.textDocument))
  }

  /// Opens `d`, replacing the document at its URI, if any.
  public mutating func open(_ d: Document) {
    if standardLibrary == nil { standardLibrary = analyzedStandardLibrary() }
    var (p, s) = program(scoping: d)
    type(s.module, of: &p)
    documents[d.uri] = DocumentContext(d, program: p, source: s)
  }

  /// Applies the changes described by `parameters` to an open document.
  public mutating func change(_ parameters: DidChangeTextDocumentParams) throws {
    var d = try document(at: parameters.textDocument.uri).doc
    try d.applyChanges(parameters.contentChanges, version: parameters.textDocument.version)
    open(d)
    logger.debug("Updated changed document: \(d.uri), version: \(d.version ?? -1)")
  }

  /// Closes the document described by `parameters`.
  public mutating func close(_ parameters: DidCloseTextDocumentParams) throws {
    let u = try AbsoluteURL(fromUrlString: parameters.textDocument.uri)
    if documents.removeValue(forKey: u) == nil {
      throw LSPError.invalidParameter(message: "Document is not open: \(u)")
    }
  }

  /// Returns the open document at `uri` and its program.
  func document(at uri: DocumentUri) throws -> DocumentContext {
    let u = try AbsoluteURL(fromUrlString: uri)
    if let d = documents[u] {
      return d
    } else {
      throw LSPError.invalidParameter(message: "Document is not open: \(u)")
    }
  }

  /// Returns a program containing `d`, scoped but not typed, and the source of `d` in that program.
  ///
  /// If `d` is a source of the standard library, it takes the place of that source, whose text
  /// may differ from the text of `d`. Otherwise, it is in a module of its own depending on the
  /// standard library.
  ///
  /// - Requires: The standard library has been analyzed.
  func program(scoping d: Document) -> (program: Program, source: SourceFile.ID) {
    let s = SourceFile(name: d.uri.localFileName, contents: d.text)
    if let i = standardLibrarySources.firstIndex(where: { (l) in l.name == s.name }) {
      var sources = standardLibrarySources
      sources[i] = s
      let (p, ids) = standardLibrary(scoping: sources)
      return (p, ids[i])
    } else {
      guard var p = standardLibrary else { preconditionFailure("unanalyzed standard library") }
      let m = p.demandModule(.init("MainModule"))
      p[m].addDependency(Module.standardLibraryName)
      let ids = scope([s], into: m, of: &p)
      return (p, ids[0])
    }
  }

  /// Returns a program containing the standard library, scoped and typed.
  private func analyzedStandardLibrary() -> Program {
    var p = standardLibrary(scoping: standardLibrarySources).program
    type(p.demandModule(Module.standardLibraryName), of: &p)
    return p
  }

  /// Returns a program containing `sources` as the standard library, scoped but not typed, and
  /// the identities of `sources` in that program, in order.
  private func standardLibrary(
    scoping sources: [SourceFile]
  ) -> (program: Program, sources: [SourceFile.ID]) {
    // `forTesting` makes the frontend tolerate missing standard library entities rather than trap,
    // which is needed because the standard library may be incomplete. Only code that uses no
    // missing entity is tolerated: the frontend still traps on code that does (e.g., on an integer
    // literal if `Int` is missing).
    var p = Program(forTesting: true)
    let m = p.demandModule(Module.standardLibraryName)
    let ids = scope(sources, into: m, of: &p)
    return (p, ids)
  }

  /// Parses and scopes `sources` in module `m` of `p`, logging the time each phase takes, and
  /// returns the identities of `sources` in `p`, in order.
  ///
  /// - Requires: No source of `p` has the name of one of `sources`.
  private func scope(
    _ sources: [SourceFile], into m: Module.ID, of p: inout Program
  ) -> [SourceFile.ID] {
    let clock = ContinuousClock()
    var ids: [SourceFile.ID] = []
    let parsing = clock.measure { ids = sources.map({ (s) in p[m].addSource(s).identity }) }
    let scoping = clock.measure { p.assignScopesSerially(m) }
    logger.debug("Scoped \(p[m].name): parsing \(parsing), scoping \(scoping)")
    return ids
  }

  /// Types module `m` of `p`, logging the time it takes and the diagnostics of `m`.
  private func type(_ m: Module.ID, of p: inout Program) {
    let typing = ContinuousClock().measure { p.assignTypes(m, loggingInferenceWhere: nil) }
    logger.debug("Typed \(p[m].name) in \(typing)")
    if p[m].containsError {
      logger.debug("Diagnostics of \(p[m].name):\n\(render(p.diagnostics))")
    }
  }

  /// Returns the diagnostics in `ds` rendered as text.
  private func render(_ ds: some Sequence<FrontEnd.Diagnostic>) -> String {
    var o = ""
    for d in ds { d.render(into: &o, showingPaths: .absolute, style: .unstyled) }
    return o
  }

}
