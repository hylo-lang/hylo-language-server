import FrontEnd
import JSONRPC
import LanguageServerProtocol

extension Workspace {

  /// The number of typed programs kept for reuse.
  static let typedProgramCapacity = 8

  /// Replaces the projects of the workspace by those of the manifests under `folders` and the
  /// manifests at `manifests`, and analyzes the open documents again.
  ///
  /// - Complexity: One scan of each folder and source root.
  public mutating func configure(folders: [AbsoluteURL], manifests: [AbsoluteURL]) {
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
    for u in found { load(manifestAt: u) }
    for d in documents.values.map(\.doc) { analyze(d) }
  }

  /// Reads the manifest at `u` and adds its project, if the manifest can be used.
  private mutating func load(manifestAt u: AbsoluteURL) {
    let text: String
    do {
      text = try fileSystem.contents(of: u)
    } catch {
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
          under: root, shouldDescend: Self.isScanned, where: { (n) in n.hasSuffix(".hylo") })
      } catch {
        logger.error("Cannot list the sources under \(root): \(error)")
        return []
      }
    }
    for d in p.diagnostics { logger.debug("\(u): \(d)") }
  }

  /// Returns `true` iff the directory at `u` is scanned for manifests and sources.
  private static func isScanned(_ u: AbsoluteURL) -> Bool {
    u.pathComponents.last != ".git"
  }

  /// Returns the primary project of the document at `u` and the index of its entry containing
  /// `u`, if `u` is a member of a project.
  func affiliation(of u: AbsoluteURL) -> (project: Project, entry: Int)? {
    guard let p = Project.primary(of: u, among: projects.values, preferring: preferredManifests)
    else { return nil }
    return (p, p.entry(containing: u)!)
  }

  /// Returns the program of entry `e` of `project` and the entries it imports, transitively, in
  /// which `d` is a source of `e` that is scoped but not typed, its dependencies being typed.
  ///
  /// The sources of the program are the open documents, `d` taking the place of the one at its
  /// URI, and the files of `fileSystem` otherwise.
  ///
  /// - Requires: `d` is a member of entry `e`, which is in `project.order`; the standard library
  ///   has been analyzed.
  func projectProgram(
    scoping d: Document, in project: Project, entry e: Int
  ) -> ProjectProgram {
    let ms = project.manifest.modules
    let library = project.order.first(where: { (i) in ms[i].name == standardLibraryName })
    // The standard library, then `e` and its imports, each after the entries it imports.
    let base = library.map({ (l) in l == e ? [] : project.down(l) }) ?? []
    let entries = base + project.down(e).filter({ (i) in !base.contains(i) })

    // The inputs of each entry in scope, by index.
    var inputs: [Int: ModuleInputs] = [:]
    for i in entries {
      inputs[i] = ModuleInputs(
        name: ms[i].name, target: project.manifest.target,
        standardLibrary: library == nil ? .host : .manifest,
        sources: sources(of: i, in: project, overriddenBy: d),
        imports: (ms[i].imports + (library == nil || i == library ? [] : [standardLibraryName]))
          .compactMap({ (n) in entries.first(where: { (j) in ms[j].name == n }) })
          .map({ (j) in inputs[j]! }))
    }
    let keys = entries.map({ (i) in inputs[i]! })
    let dependencies = Array(keys.dropLast())

    // Resume from the longest typed prefix available.
    var start = dependencies.count
    while start > 0, typedPrograms[Array(dependencies.prefix(start))] == nil { start -= 1 }
    var p =
      start > 0
      ? typedPrograms[Array(dependencies.prefix(start))]!
      : (library == nil ? standardLibrary! : Program(forTesting: true))

    var source: SourceFile.ID? = nil
    var prefix: Program? = typedPrograms[dependencies]
    for (k, i) in entries.enumerated().dropFirst(start) {
      let beforeScoping = p
      let m = p.demandModule(.init(ms[i].name))
      for j in keys[k].imports { p[m].addDependency(.init(j.name)) }
      if library == nil { p[m].addDependency(Module.standardLibraryName) }
      let ss = keys[k].sources.map { (s) in
        SourceFile(name: s.url.localFileName, contents: s.text)
      }
      let ids = scope(ss, into: m, of: &p)
      if i == e {
        if prefix == nil { prefix = beforeScoping }
        source = ids[keys[k].sources.firstIndex(where: { (s) in s.url == d.uri })!]
      } else {
        type(m, of: &p)
      }
    }
    return ProjectProgram(
      program: p, source: source!, inputs: keys, dependencies: dependencies,
      prefix: prefix!)
  }

  /// Returns the sources of entry `i` of `project`, in which `d` takes the place of the file at
  /// its URI and open documents take the place of the files at theirs.
  ///
  /// Files that cannot be read are left out.
  private func sources(
    of i: Int, in project: Project, overriddenBy d: Document
  ) -> [ModuleInputs.Source] {
    var urls = Set(project.explicitSources(of: i).map(AbsoluteURL.init(fromComponents:)))
    urls.formUnion(sourceRootFiles[project.manifestURL]?[i] ?? [])
    urls.formUnion(documents.keys.filter({ (u) in project.entry(containing: u) == i }))
    if project.entry(containing: d.uri) == i { urls.insert(d.uri) }
    return urls.compactMap { (u) in
      if u == d.uri { return .init(url: u, text: d.text) }
      if let o = documents[u] { return .init(url: u, text: o.doc.text) }
      do {
        return .init(url: u, text: try fileSystem.contents(of: u))
      } catch {
        logger.error("Cannot read \(u): \(error)")
        return nil
      }
    }
  }

  /// Stores `p` as the typed program of the modules whose inputs are `key`, forgetting the least
  /// recently stored program if there are too many.
  mutating func remember(_ key: [ModuleInputs], typedAs p: Program?) {
    guard let p, !key.isEmpty else { return }
    if typedPrograms.updateValue(p, forKey: key) == nil {
      typedProgramAges.append(key)
      if typedProgramAges.count > Self.typedProgramCapacity {
        typedPrograms[typedProgramAges.removeFirst()] = nil
      }
    }
  }

}

/// The program of a module of a project and the modules it imports.
struct ProjectProgram {

  /// The program, whose last module is scoped but not typed and whose other modules are typed.
  let program: Program

  /// The source of the document for which the program was built.
  let source: SourceFile.ID

  /// The inputs of the modules of `program`, dependencies first.
  let inputs: [ModuleInputs]

  /// The inputs of the modules of `program` other than the last.
  let dependencies: [ModuleInputs]

  /// The program of the modules other than the last, typed.
  let prefix: Program

}

/// The name of the module that a project declaring it uses as its standard library.
private let standardLibraryName = "Hylo"

/// The options a client passes in its `initialize` request.
struct InitializationOptions {

  /// The manifests outside every workspace folder.
  let projectManifests: [AbsoluteURL]

  /// Patterns ordering manifests that are equally near a document, the first preferred.
  let preferredManifests: [String]

  /// Creates an instance from `options`, ignoring what it does not understand.
  init(_ options: LSPAny?) {
    guard case .hash(let o) = options else {
      self.projectManifests = []
      self.preferredManifests = []
      return
    }
    self.projectManifests = Self.strings(o["projectManifests"])
      .compactMap({ (u) in try? AbsoluteURL(fromUrlString: u) })
    self.preferredManifests = Self.strings(o["preferredManifests"])
  }

  /// Returns the strings in `v` if it is an array.
  private static func strings(_ v: LSPAny?) -> [String] {
    guard case .array(let xs) = v else { return [] }
    return xs.compactMap { (x) in
      if case .string(let s) = x { s } else { nil }
    }
  }

}
