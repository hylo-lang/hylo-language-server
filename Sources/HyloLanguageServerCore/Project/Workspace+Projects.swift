import FrontEnd
import JSONRPC
import LanguageServerProtocol
import Logging

extension Workspace {

  /// The number of typed programs kept for reuse.
  static let typedProgramCapacity = 8

  /// Replaces the projects of the workspace by those of the manifests under `folders` and the
  /// manifests at `manifests`, and analyzes the open documents again.
  ///
  /// - Complexity: One scan of each folder and source root.
  public mutating func configure(folders: [AbsoluteURL], manifests: [AbsoluteURL]) {
    self.folders = folders
    self.configuredManifests = manifests
    var found = Set(manifests)
    for f in folders {
      do {
        found.formUnion(
          try fileSystem.files(
            under: f, shouldDescend: Self.isScanned, where: { (n) in n == "hylo-project.json" }))
      } catch {
        logger.error("Cannot scan \(f) for manifests: \(error)")
      }
    }

    projects = [:]
    sourceRootFiles = [:]
    manifestDiagnostics = [:]
    diskTexts = [:]
    for u in found { load(manifestAt: u) }
    for d in documents.values.map(\.doc) { analyze(d) }
  }

  /// Reads the manifest at `u` and replaces its project, if the manifest can be used.
  ///
  /// A project whose manifest no longer decodes is kept as it was, so that its documents are
  /// not analyzed alone while its manifest is being edited; one whose manifest cannot be read is
  /// removed.
  mutating func load(manifestAt u: AbsoluteURL) {
    let text: String
    do {
      text = try fileSystem.contents(of: u)
    } catch {
      projects[u] = nil
      sourceRootFiles[u] = nil
      manifestDiagnostics[u] = [.init(.error, "cannot read manifest: \(error)")]
      return
    }
    let (m, ds) = ProjectManifest.decode(text)
    guard let m else {
      manifestDiagnostics[u] = ds
      return
    }
    let p = Project(m, at: u, modifiedAt: try? fileSystem.modificationDate(of: u), diagnostics: ds)
    projects[u] = p
    manifestDiagnostics[u] = p.diagnostics
    sourceRootFiles[u] = m.modules.indices.map { (i) in
      guard let r = p.sourceRoot(of: i) else { return [] }
      let root = AbsoluteURL(fromComponents: r)
      do {
        return try fileSystem.files(
          under: root, shouldDescend: Self.isScanned, where: { (n) in n.hasSuffix(".hylo") }
        ).filter({ (f) in p.entry(containing: f) == i })
      } catch {
        logger.error("Cannot list the sources under \(root): \(error)")
        return []
      }
    }
    for d in p.diagnostics { logger.debug("\(u): \(d)") }
  }

  /// Returns the problems of the manifest at `u` whose text is `text`.
  static func validate(manifest text: String, at u: AbsoluteURL) -> [ManifestDiagnostic] {
    let (m, ds) = ProjectManifest.decode(text)
    return m.map({ (m) in Project(m, at: u, modifiedAt: nil, diagnostics: ds).diagnostics }) ?? ds
  }

  /// Returns `true` iff the directory at `u` is scanned for manifests and sources.
  private static func isScanned(_ u: AbsoluteURL) -> Bool {
    guard let name = u.pathComponents.last else { return true }
    return !ignoredDirectories.contains(name)
  }

  /// The names of the directories that are not scanned for manifests and sources.
  static let ignoredDirectories: Set<String> = [".git", "node_modules"]

  /// Returns the primary project of the document at `u` and the index of its entry containing
  /// `u`, if `u` is a member of a project.
  func affiliation(of u: AbsoluteURL) -> (project: Project, entry: Int)? {
    guard let p = Project.primary(of: u, among: projects.values, preferring: preferredManifests)
    else { return nil }
    return (p, p.entry(containing: u)!)
  }

  /// Returns the projects reporting diagnostics for `u`, nearest first.
  ///
  /// - See: `Project.distinctRoots(of:among:preferring:)`.
  func distinctRoots(of u: AbsoluteURL) -> [Project] {
    Project.distinctRoots(of: u, among: projects.values, preferring: preferredManifests)
  }

  /// Returns the inputs of the modules of the program of entry `e` of `project`, in the order of
  /// `project.scope(of: e)`.
  ///
  /// The sources of the modules are the open documents, `d` taking the place of the one at its
  /// URI, and the files of `fileSystem` otherwise.
  ///
  /// - Requires: `e` is in `project.order`.
  func inputs(of e: Int, in project: Project, scoping d: Document) -> [ModuleInputs] {
    let ms = project.manifest.modules
    let library = project.standardLibraryEntry
    // The standard library and its imports, which do not import it implicitly.
    let base = library.map(project.down) ?? []
    let entries = project.scope(of: e)

    // The inputs of each entry in scope, by index.
    var inputs: [Int: ModuleInputs] = [:]
    for i in entries {
      var imports = ms[i].imports
      if library != nil, !base.contains(i), !imports.contains(standardLibraryName) {
        imports.append(standardLibraryName)
      }
      inputs[i] = ModuleInputs(
        name: ms[i].name, target: project.manifest.target,
        standardLibrary: library == nil ? .host : .manifest,
        sources: sources(of: i, in: project, overriddenBy: d),
        imports: imports.compactMap({ (n) in entries.first(where: { (j) in ms[j].name == n }) })
          .map({ (j) in inputs[j]! }))
    }
    return entries.map({ (i) in inputs[i]! })
  }

  /// Returns the typed programs in which the declarations of `d` may be referred to, each with the
  /// source of `d` in it: for each project of which `d` is a member, the program of each root
  /// depending on the module of `d`, or the program of `d` if there are none.
  ///
  /// A program shared by several projects, whose modules have equal inputs, is returned once.
  ///
  /// - Complexity: Types the modules of those programs that are not typed yet.
  mutating func dependentPrograms(
    of d: DocumentContext
  ) -> [(program: Program, source: SourceFile.ID)] {
    analyzeStandardLibraryIfNeeded()
    var keys: [[ModuleInputs]] = []
    let members = projects.values.sorted(by: { (a, b) in
      AbsoluteURL.pathOrder(a.manifestURL, b.manifestURL)
    })
    for p in members {
      guard let e = p.entry(containing: d.url), p.order.contains(e) else { continue }
      keys += p.roots(dependingOn: e).map({ (r) in inputs(of: r, in: p, scoping: d.doc) })
    }
    if keys.isEmpty { return [(d.program, d.source)] }
    return keys.deduplicated().map({ (k) in typedProgram(scoping: d.doc, inputs: k) })
  }

  /// Returns the program of the modules whose inputs are `keys`, in which the last module is scoped
  /// but not typed, the other modules being typed.
  ///
  /// - Requires: `keys` is the result of `inputs(of:in:scoping:)` for `d` and an entry whose
  ///   program has a source at the URI of `d`; the standard library has been analyzed.
  func projectProgram(scoping d: Document, inputs keys: [ModuleInputs]) -> ProjectProgram {
    let dependencies = Array(keys.dropLast())
    let usesHostLibrary = keys.last!.standardLibrary == .host

    // Resume from the longest typed prefix available.
    var start = dependencies.count
    while start > 0, typedPrograms[Array(dependencies.prefix(start))] == nil { start -= 1 }
    let resumed = Array(dependencies.prefix(start))
    var p =
      start > 0
      ? typedPrograms[resumed]!
      : (usesHostLibrary ? standardLibrary! : Program(forTesting: true))

    var module: Module.ID? = nil
    var prefix: Program? = typedPrograms[dependencies]
    for (k, inputs) in keys.enumerated().dropFirst(start) {
      // The program of the dependencies is kept before the module of `d` is added to it.
      if (k == dependencies.count) && (prefix == nil) { prefix = p }
      let m = p.demandModule(.init(inputs.name))
      for j in inputs.imports { p[m].addDependency(.init(j.name)) }
      if usesHostLibrary { p[m].addDependency(Module.standardLibraryName) }
      let ss = inputs.sources.map { (s) in
        SourceFile(name: s.url.localFileName, contents: s.text)
      }
      _ = scope(ss, into: m, of: &p)
      if k == dependencies.count {
        module = m
      } else {
        type(m, of: &p)
      }
    }
    return ProjectProgram(
      program: p, module: module!, source: p.sourceFile(named: d.uri.localFileName)!,
      dependencies: dependencies, prefix: prefix!, resumed: resumed)
  }

  /// Returns the locations of the sources of entry `i` of `project`, `extra` included if it is a
  /// member of `i`.
  ///
  /// A file is listed once, under the URI of `extra` or of its document if it is open.
  func sourceURLs(
    of i: Int, in project: Project, including extra: AbsoluteURL? = nil
  ) -> [AbsoluteURL] {
    // The URL of each source, by path components.
    var urls: [[String]: AbsoluteURL] = [:]
    for c in project.explicitSources(of: i) {
      let u = AbsoluteURL(fromComponents: c)
      if project.entry(containing: u) == i { urls[c] = u }
    }
    for u in sourceRootFiles[project.manifestURL]?[i] ?? [] { urls[u.pathComponents] = u }
    for u in documents.keys where project.entry(containing: u) == i { urls[u.pathComponents] = u }
    if let u = extra, project.entry(containing: u) == i { urls[u.pathComponents] = u }
    return Array(urls.values)
  }

  /// Returns the sources of entry `i` of `project`, in which `d` takes the place of the file at
  /// its URI and open documents take the place of the files at theirs.
  ///
  /// Files that cannot be read are left out.
  private func sources(
    of i: Int, in project: Project, overriddenBy d: Document
  ) -> [ModuleInputs.Source] {
    sourceURLs(of: i, in: project, including: d.uri).compactMap { (u) in
      if u == d.uri { return .init(url: u, text: d.text) }
      if let o = documents[u] { return .init(url: u, text: o.doc.text) }
      do {
        return .init(url: u, text: try diskText(of: u))
      } catch {
        logger.error("Cannot read \(u): \(error)")
        return nil
      }
    }
  }

  /// Returns the text of the closed file at `u`, from `diskTexts` if it is there, or else from
  /// `fileSystem`.
  func diskText(of u: AbsoluteURL) throws -> String {
    try diskTexts[u] ?? fileSystem.contents(of: u)
  }

  /// Stores the texts of the sources of `keys` that are not open in `diskTexts`.
  ///
  /// - Requires: The text of each source of `keys` that is not open is the text of its file.
  mutating func cacheDiskTexts(of keys: [ModuleInputs]) {
    for s in keys.flatMap(\.sources) where documents[s.url] == nil { diskTexts[s.url] = s.text }
  }

  /// Stores `p` as the typed program of the modules whose inputs are `key`, marking it most
  /// recently used and forgetting the least recently used program if there are too many.
  ///
  /// - Complexity: O(`typedProgramCapacity`) comparisons of keys.
  mutating func remember(_ key: [ModuleInputs], typedAs p: Program?) {
    guard let p, !key.isEmpty else { return }
    typedPrograms[key] = p
    typedProgramAges.removeAll(where: { (k) in k == key })
    typedProgramAges.append(key)
    if typedProgramAges.count > Self.typedProgramCapacity {
      typedPrograms[typedProgramAges.removeFirst()] = nil
    }
  }

}

/// The program of a module of a project and the modules it imports.
struct ProjectProgram {

  /// The program, whose last module is scoped but not typed and whose other modules are typed.
  let program: Program

  /// The last module of `program`.
  let module: Module.ID

  /// The source of the document for which the program was built.
  let source: SourceFile.ID

  /// The inputs of the modules of `program` other than the last.
  let dependencies: [ModuleInputs]

  /// The program of the modules other than the last, typed.
  let prefix: Program

  /// The inputs of the typed program from which `program` was built, a prefix of `dependencies`
  /// that is empty if it was built from scratch.
  let resumed: [ModuleInputs]

}

extension AbsoluteURL {

  /// `true` iff `self` names a project manifest.
  public var isManifest: Bool {
    pathComponents.last == "hylo-project.json"
  }

}

extension Project {

  /// The index of the entry declaring the standard library of the project, if there is exactly one
  /// such entry that can be analyzed.
  var standardLibraryEntry: Int? {
    let libraries = order.filter({ (i) in manifest.modules[i].name == standardLibraryName })
    return libraries.count == 1 ? libraries[0] : nil
  }

  /// Returns the indices of the entries in the program of entry `e`, each after the entries it
  /// imports: the standard library and the entries it imports, if the project declares one, then
  /// `e` and the entries it imports, transitively.
  ///
  /// - Requires: `e` is in `order`.
  func scope(of e: Int) -> [Int] {
    let base = standardLibraryEntry.map(down) ?? []
    return base.contains(e) ? down(e) : base + down(e).filter({ (i) in !base.contains(i) })
  }

  /// Returns the indices of the roots depending on entry `e`: the entries whose scope contains
  /// `e` and that are in the scope of no other entry.
  ///
  /// - Requires: `e` is in `order`.
  /// - Complexity: O(n³) where n is the number of entries.
  func roots(dependingOn e: Int) -> [Int] {
    let scopes = order.map({ (i) in (entry: i, scope: Set(scope(of: i))) })
    let dependents = scopes.filter({ (s) in s.scope.contains(e) })
    return dependents.filter({ (r) in
      !dependents.contains(where: { (s) in s.entry != r.entry && s.scope.contains(r.entry) })
    }).map(\.entry)
  }

}

/// The project options a client passes in its `initialize` request or its settings.
struct ProjectOptions {

  /// The manifests outside every workspace folder, if set.
  let projectManifests: [AbsoluteURL]?

  /// Patterns ordering manifests that are equally near a document, the first preferred, if set.
  let preferredManifests: [String]?

  /// Creates an instance from `options`, an object whose members are the options or whose
  /// `hylo` member is, ignoring what it does not understand.
  init(_ options: LSPAny?) {
    guard case .hash(var o) = options else {
      self.projectManifests = nil
      self.preferredManifests = nil
      return
    }
    // Settings of VS Code are in the section of the extension.
    if case .hash(let section) = o["hylo"] { o = section }
    self.projectManifests = Self.strings(o["projectManifests"])?
      .compactMap({ (u) in try? AbsoluteURL(fromUrlString: u) })
    self.preferredManifests = Self.strings(o["preferredManifests"])
  }

  /// Returns the strings in `v` if it is an array, `nil` otherwise.
  private static func strings(_ v: LSPAny?) -> [String]? {
    guard case .array(let xs) = v else { return nil }
    return xs.compactMap { (x) in
      if case .string(let s) = x { s } else { nil }
    }
  }

}
