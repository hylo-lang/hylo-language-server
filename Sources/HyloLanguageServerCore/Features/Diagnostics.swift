import FrontEnd
import LanguageServerProtocol

extension Workspace {

  /// Returns the diagnostics of the document identified in `params`, or a report that they are
  /// unchanged if their result identifier is `params.previousResultId`.
  ///
  /// The document is an open document or a manifest of the workspace.
  public mutating func diagnostics(
    _ params: DocumentDiagnosticParams
  ) throws -> DocumentDiagnosticReport {
    let u = try AbsoluteURL(fromUrlString: params.textDocument.uri)
    let r: DiagnosticResult
    if u.isManifest {
      r = manifestDiagnostics(at: u, previousResultId: params.previousResultId)
    } else {
      let d = try document(at: params.textDocument.uri).doc
      r = diagnostics(of: d, previousResultId: params.previousResultId)
    }
    guard let items = r.items else { return .init(kind: .unchanged, resultId: r.resultId) }
    return .init(kind: .full, resultId: r.resultId, items: items, relatedDocuments: [:])
  }

  /// Returns the diagnostics of the manifests of the workspace and of the sources of the projects
  /// that are primary for an open document, each reported as unchanged if its result identifier
  /// is the one `params` lists for its URI.
  ///
  /// A closed file that `params` lists but that is no longer reported, such as a deleted file or
  /// a source of a project no longer primary for an open document, reports no diagnostics, so
  /// that the client clears those it showed.
  ///
  /// - Complexity: Types every module of those projects whose inputs changed.
  public mutating func diagnostics(
    _ params: WorkspaceDiagnosticParams
  ) -> WorkspaceDiagnosticReport {
    let previous = Dictionary(
      params.previousResultIds.map({ (r) in (r.uri, r.value) }), uniquingKeysWith: { (_, b) in b })
    var items: [WorkspaceDocumentDiagnosticReport] = []

    let manifests = Set(manifestDiagnostics.keys).union(openManifests.keys)
    for u in manifests.sorted(by: AbsoluteURL.pathOrder) {
      let r = manifestDiagnostics(at: u, previousResultId: previous[u.description])
      items.append(.init(uri: u.description, version: openManifests[u]?.version, r))
    }

    let scope = Set(documents.keys.compactMap({ (u) in affiliation(of: u)?.project.manifestURL }))
    var files = Set<AbsoluteURL>()
    for case let p? in scope.map({ (u) in projects[u] }) {
      for i in p.manifest.modules.indices { files.formUnion(sourceURLs(of: i, in: p)) }
    }
    for u in files.sorted(by: AbsoluteURL.pathOrder) {
      let d: Document
      if let o = documents[u] {
        d = o.doc
      } else if let text = try? diskText(of: u) {
        d = Document(uri: u, version: nil, text: text)
      } else {
        continue
      }
      let r = diagnostics(of: d, previousResultId: previous[u.description])
      items.append(.init(uri: u.description, version: d.version, r))
    }

    // An open document reports its diagnostics when the client pulls them for it.
    let reported = Set(items.compactMap({ (i) in try? AbsoluteURL(fromUrlString: i.uri) }))
    for u in previous.keys.sorted() {
      guard let v = try? AbsoluteURL(fromUrlString: u), !reported.contains(v), !isOpen(v)
      else { continue }
      items.append(.init(kind: .full, resultId: nil, items: [], uri: u, version: nil))
    }
    return .init(items: items)
  }

  /// Returns the diagnostics of the manifest at `u`, read from its open document if any, or
  /// `nil` items if their result identifier is `previousResultId`.
  private func manifestDiagnostics(
    at u: AbsoluteURL, previousResultId: String?
  ) -> DiagnosticResult {
    let ds =
      openManifests[u].map({ (d) in Self.validate(manifest: d.text, at: u) })
      ?? manifestDiagnostics[u] ?? []
    var h = Hasher()
    h.combine(ds)
    let id = resultIdentifier(h)
    if id == previousResultId { return .init(resultId: id, items: nil) }
    return .init(resultId: id, items: ds.map({ (d) in .init(d, in: u) }))
  }

  /// Returns the diagnostics of `d`, or `nil` items if their result identifier is
  /// `previousResultId`.
  ///
  /// The diagnostics of a member of projects are the union of the diagnostics of its module in
  /// the distinct roots of its projects, each tagged with the manifest of the first root reporting
  /// it if the module has several variants. A member of a module that cannot be analyzed reports
  /// the errors of its manifest and the parse errors of `d`.
  ///
  /// - Requires: `d` is open or has the text of its file.
  private mutating func diagnostics(
    of d: Document, previousResultId: String?
  ) -> DiagnosticResult {
    let roots = distinctRoots(of: d.uri).map { (p) in
      let e = p.entry(containing: d.uri)!
      return (project: p, inputs: p.order.contains(e) ? inputs(of: e, in: p, scoping: d) : nil)
    }

    var h = Hasher()
    h.combine(d.text)
    for r in roots {
      h.combine(r.project.manifestURL)
      h.combine(r.inputs?.last)
      if r.inputs == nil { h.combine(r.project.diagnostics) }
    }
    for case let keys? in roots.map(\.inputs) { cacheDiskTexts(of: keys) }
    let id = resultIdentifier(h)
    if id == previousResultId { return .init(resultId: id, items: nil) }

    analyzeStandardLibraryIfNeeded()
    if roots.isEmpty {
      let (p, s) =
        documents[d.uri].map({ (c) in (c.program, c.source) }) ?? typedProgram(scoping: d)
      return .init(resultId: id, items: p.diagnostics(in: s).elements.map({ (x) in .init(x) }))
    }

    // An excluded module is a variant of its own in each root.
    let variants =
      Set(roots.compactMap({ (r) in r.inputs?.last })).count
      + roots.count(where: { (r) in r.inputs == nil })
    var reported = Set<FrontEnd.Diagnostic>()
    var items: [LanguageServerProtocol.Diagnostic] = []
    for r in roots {
      let tag = variants > 1 ? r.project.manifestURL.nativePath : nil
      let ds: [FrontEnd.Diagnostic]
      if let keys = r.inputs {
        let (p, s) = typedProgram(scoping: d, inputs: keys)
        ds = Array(p.diagnostics(in: s).elements)
      } else {
        ds = parseDiagnostics(of: d)
        items += r.project.diagnostics.filter({ (x) in x.severity == .error })
          .map({ (x) in .init(x, in: r.project.manifestURL) })
      }
      for x in ds where reported.insert(x).inserted { items.append(.init(x, source: tag)) }
    }
    return .init(resultId: id, items: items)
  }

  /// Returns the problems found when parsing `d`.
  private func parseDiagnostics(of d: Document) -> [FrontEnd.Diagnostic] {
    var p = Program(forTesting: true)
    let m = p.demandModule(.init("MainModule"))
    let s = p[m].addSource(SourceFile(name: d.uri.localFileName, contents: d.text)).identity
    return Array(p.diagnostics(in: s).elements)
  }

  /// Returns the result identifier of the inputs hashed into `h`.
  private func resultIdentifier(_ h: Hasher) -> String {
    String(UInt(bitPattern: h.finalize()), radix: 36)
  }

}

/// The diagnostics of a document and the identifier of the inputs they are computed from.
private struct DiagnosticResult {

  /// The identifier of the inputs of the diagnostics.
  let resultId: String

  /// The diagnostics, or `nil` if they are unchanged since the client's previous request.
  let items: [LanguageServerProtocol.Diagnostic]?

}

extension WorkspaceDocumentDiagnosticReport {

  /// Creates the report of `r` for the document at `uri`, whose version is `version`.
  fileprivate init(uri: DocumentUri, version: Int?, _ r: DiagnosticResult) {
    self.init(
      kind: r.items == nil ? .unchanged : .full, resultId: r.resultId, items: r.items, uri: uri,
      version: version)
  }

}
