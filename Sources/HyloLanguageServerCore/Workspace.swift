import FrontEnd
import LanguageServerProtocol
import Logging

/// The documents a client opened, each analyzed in a program of its own, the projects they belong
/// to, and the capabilities of that client.
///
/// A document that is a member of a project is analyzed in the program of its module and the
/// modules it imports, transitively; any other document is analyzed alone with the standard
/// library.
public struct Workspace: Sendable {

  /// The sources of the standard library.
  let standardLibrarySources: [SourceFile]

  /// The standard library, scoped and typed, if it has been analyzed yet.
  private(set) var standardLibrary: Program?

  /// The open documents and their programs.
  private(set) var documents: [AbsoluteURL: DocumentContext] = [:]

  /// The open manifests, which are validated but not analyzed as Hylo sources.
  private(set) var openManifests: [AbsoluteURL: Document] = [:]

  /// Where diagnostics of the server itself are logged.
  let logger: Logger

  /// The files read besides open documents.
  ///
  /// Replacing it does not affect the projects until `invalidate(_:_:)` reports the changes.
  public var fileSystem: any FileSystem

  /// The workspace folders.
  var folders: [AbsoluteURL] = []

  /// The manifests named by the client, outside every workspace folder.
  var configuredManifests: [AbsoluteURL] = []

  /// The projects of the workspace, by location of their manifest.
  var projects: [AbsoluteURL: Project] = [:]

  /// For each project, by location of its manifest, the `.hylo` files under the source root of
  /// each entry when the workspace was configured.
  var sourceRootFiles: [AbsoluteURL: [[AbsoluteURL]]] = [:]

  /// The problems of each manifest of the workspace, including those that could not be read.
  public internal(set) var manifestDiagnostics: [AbsoluteURL: [ManifestDiagnostic]] = [:]

  /// Patterns ordering manifests that are equally near a document, the first preferred.
  var preferredManifests: [String] = []

  /// Typed programs by the inputs of the modules they contain, dependencies first.
  var typedPrograms: [[ModuleInputs]: Program] = [:]

  /// The keys of `typedPrograms`, least recently used first.
  var typedProgramAges: [[ModuleInputs]] = []

  /// The texts of closed files read from `fileSystem`, by location.
  ///
  /// A text is forgotten when `invalidate(_:_:)` reports a change of its file, when its document
  /// is closed, and when the workspace is configured.
  var diskTexts: [AbsoluteURL: String] = [:]

  /// `true` iff the client renders the label details of completion items.
  private(set) var isLabelDetailsSupported = false

  /// `true` iff the client accepts completion items that insert snippets.
  private(set) var isSnippetSupported = false

  /// `true` iff the client accepts `workspace/diagnostic/refresh` requests.
  ///
  /// The capability is not decoded by `LanguageServerProtocol`, so clients pulling diagnostics
  /// are assumed to have it.
  public private(set) var isDiagnosticRefreshSupported = false

  /// `true` iff the client accepts `workspace/semanticTokens/refresh` requests.
  public private(set) var isSemanticTokensRefreshSupported = false

  /// `true` iff the client accepts registrations for `workspace/didChangeWatchedFiles`.
  public private(set) var isWatchedFilesRegistrationSupported = false

  /// Creates an instance analyzing documents with the standard library `sources`, reading
  /// project files from `fileSystem` and logging to `logger`.
  public init(
    standardLibrary sources: [SourceFile], logger: Logger,
    fileSystem: any FileSystem = InMemoryFileSystem()
  ) {
    self.standardLibrarySources = sources
    self.logger = logger
    self.fileSystem = fileSystem
  }

  /// Records the capabilities of the client described by `parameters` and returns the answer to
  /// its `initialize` request.
  public mutating func initialize(_ parameters: InitializeParams) -> InitializationResponse {
    let c = parameters.capabilities.textDocument?.completion?.completionItem
    isLabelDetailsSupported = c?.labelDetailsSupport ?? false
    isSnippetSupported = c?.snippetSupport ?? false
    let w = parameters.capabilities.workspace
    isDiagnosticRefreshSupported = parameters.capabilities.textDocument?.diagnostic != nil
    isSemanticTokensRefreshSupported = w?.semanticTokens?.refreshSupport ?? false
    isWatchedFilesRegistrationSupported = w?.didChangeWatchedFiles?.dynamicRegistration ?? false
    let options = ProjectOptions(parameters.initializationOptions)
    preferredManifests = options.preferredManifests ?? []
    let roots = parameters.workspaceFolders?.map(\.uri) ?? [parameters.rootUri].compactMap({ $0 })
    let folders = roots.compactMap({ (u) in try? AbsoluteURL(fromUrlString: u) })
    configure(folders: folders, manifests: options.projectManifests ?? [])
    return initializationResponse
  }

  /// Returns the open document at `u`, if any.
  public func openDocument(at u: AbsoluteURL) -> Document? {
    documents[u]?.doc ?? openManifests[u]
  }

  /// `true` iff the document at `uri` is open.
  public func isOpen(_ uri: AbsoluteURL) -> Bool {
    documents[uri] != nil || openManifests[uri] != nil
  }

  /// Opens the document described by `parameters`, replacing the one at its URI, if any, and
  /// analyzes again the open documents of the modules depending on its module, returning `true`
  /// iff there are such documents.
  @discardableResult
  public mutating func open(_ parameters: DidOpenTextDocumentParams) throws -> Bool {
    try open(Document(textDocument: parameters.textDocument))
  }

  /// Opens `d`, replacing the document at its URI, if any, and analyzes again the open documents
  /// of the modules depending on the module of `d`, returning `true` iff there are such documents.
  ///
  /// A manifest is only kept as text, from which its diagnostics are computed; the project it
  /// describes changes when its file does.
  @discardableResult
  public mutating func open(_ d: Document) -> Bool {
    if d.uri.isManifest {
      openManifests[d.uri] = d
      return false
    }
    analyze(d)
    return analyzeDependents(of: d.uri)
  }

  /// Analyzes again the open documents other than the one at `u` whose programs contain a module
  /// of which `u` is a member, returning `true` iff there are such documents.
  @discardableResult
  mutating func analyzeDependents(of u: AbsoluteURL) -> Bool {
    var found = false
    for o in documents.values where o.url != u {
      if let (q, f) = affiliation(of: o.url), q.order.contains(f),
        let i = q.entry(containing: u), q.scope(of: f).contains(i)
      {
        analyze(o.doc)
        found = true
      }
    }
    return found
  }

  /// Analyzes `d` and stores it as an open document.
  mutating func analyze(_ d: Document) {
    let (p, s) = typedProgram(scoping: d)
    documents[d.uri] = DocumentContext(d, program: p, source: s)
  }

  /// Returns a typed program containing `d` and the source of `d` in that program: the program of
  /// the module of `d` in its primary project if that module can be analyzed, or else the program
  /// described by `program(scoping:)`.
  mutating func typedProgram(scoping d: Document) -> (program: Program, source: SourceFile.ID) {
    analyzeStandardLibraryIfNeeded()
    if let (project, e) = affiliation(of: d.uri), project.order.contains(e) {
      return typedProgram(scoping: d, inputs: inputs(of: e, in: project, scoping: d))
    }
    var (p, s) = program(scoping: d)
    type(s.module, of: &p)
    return (p, s)
  }

  /// Returns the typed program of the modules whose inputs are `keys` and the source of `d` in that
  /// program, reusing and remembering typed programs.
  ///
  /// - Requires: `keys` is the result of `inputs(of:in:scoping:)` for `d` and an entry whose
  ///   program has a source at the URI of `d`; the standard library has been analyzed.
  mutating func typedProgram(
    scoping d: Document, inputs keys: [ModuleInputs]
  ) -> (program: Program, source: SourceFile.ID) {
    if let p = typedPrograms[keys] {
      remember(keys, typedAs: p)
      return (p, p.sourceFile(named: d.uri.localFileName)!)
    }
    let b = projectProgram(scoping: d, inputs: keys)
    remember(b.resumed, typedAs: typedPrograms[b.resumed])
    remember(b.dependencies, typedAs: b.prefix)
    var p = b.program
    type(b.module, of: &p)
    remember(keys, typedAs: p)
    return (p, b.source)
  }

  /// Analyzes the standard library unless it has been analyzed already.
  mutating func analyzeStandardLibraryIfNeeded() {
    if standardLibrary == nil { standardLibrary = analyzedStandardLibrary() }
  }

  /// Applies the changes described by `parameters` to an open document, returning `true` iff
  /// other open documents depend on it and were analyzed again.
  @discardableResult
  public mutating func change(_ parameters: DidChangeTextDocumentParams) throws -> Bool {
    let u = try AbsoluteURL(fromUrlString: parameters.textDocument.uri)
    guard var d = documents[u]?.doc ?? openManifests[u] else {
      throw LSPError.invalidParameter(message: "Document is not open: \(u)")
    }
    try d.applyChanges(parameters.contentChanges, version: parameters.textDocument.version)
    logger.debug("Updated changed document: \(d.uri), version: \(d.version ?? -1)")
    return open(d)
  }

  /// Closes the document described by `parameters` and analyzes again the open documents of the
  /// modules depending on its module, which then read its file instead, returning `true` iff
  /// there are such documents.
  @discardableResult
  public mutating func close(_ parameters: DidCloseTextDocumentParams) throws -> Bool {
    let u = try AbsoluteURL(fromUrlString: parameters.textDocument.uri)
    if openManifests.removeValue(forKey: u) != nil { return false }
    if documents.removeValue(forKey: u) == nil {
      throw LSPError.invalidParameter(message: "Document is not open: \(u)")
    }
    // The client may have written the file in the meantime.
    diskTexts[u] = nil
    return analyzeDependents(of: u)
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
  /// If `d` is a member of a module of a project that can be analyzed, the program contains that
  /// module and the modules it imports, transitively, which are typed. Otherwise, if `d` is a
  /// source of the standard library, it takes the place of that source, whose text
  /// may differ from the text of `d`. Otherwise, it is in a module of its own depending on the
  /// standard library.
  ///
  /// - Requires: The standard library has been analyzed.
  func program(scoping d: Document) -> (program: Program, source: SourceFile.ID) {
    if let (project, e) = affiliation(of: d.uri), project.order.contains(e) {
      let b = projectProgram(scoping: d, inputs: inputs(of: e, in: project, scoping: d))
      return (b.program, b.source)
    }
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
  func analyzedStandardLibrary() -> Program {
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
  func scope(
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
  func type(_ m: Module.ID, of p: inout Program) {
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
