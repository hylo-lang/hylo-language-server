import JSONRPC
import LanguageServerProtocol

extension Workspace {

  /// Updates the projects after the file at `u`, a manifest or a Hylo source, was changed as
  /// described by `change` in `fileSystem`, analyzing again the open documents it affects.
  ///
  /// A created or changed manifest adds or replaces its project, unless it no longer decodes, and
  /// a deleted one removes its project; the open documents are then affiliated again. A created or
  /// deleted source joins or leaves the modules whose source roots contain it. An open document
  /// takes the place of its file until it is closed.
  public mutating func invalidate(_ u: AbsoluteURL, _ change: FileChangeType) {
    diskTexts[u] = nil
    if u.pathComponents.contains(where: Self.ignoredDirectories.contains) { return }
    if u.isManifest {
      if change == .deleted {
        projects[u] = nil
        sourceRootFiles[u] = nil
        manifestDiagnostics[u] = nil
      } else {
        load(manifestAt: u)
      }
      for d in documents.values.map(\.doc) { analyze(d) }
    } else if u.pathComponents.last?.hasSuffix(".hylo") ?? false {
      for p in projects.values {
        guard let i = p.entry(containing: u), p.sourceRoot(of: i) != nil else { continue }
        sourceRootFiles[p.manifestURL]?[i].removeAll(where: { (f) in
          f.pathComponents == u.pathComponents
        })
        if change != .deleted { sourceRootFiles[p.manifestURL]?[i].append(u) }
      }
      if documents[u] == nil { analyzeDependents(of: u) }
    }
  }

  /// Adds the workspace folders `added` and removes the workspace folders `removed`, finding the
  /// projects again if the folders changed.
  ///
  /// - Complexity: One scan of each folder and source root if the folders changed.
  public mutating func changeWorkspaceFolders(added: [AbsoluteURL], removed: [AbsoluteURL]) {
    var fs = folders.filter({ (f) in !removed.contains(f) })
    for f in added where !fs.contains(f) { fs.append(f) }
    if fs != folders { configure(folders: fs, manifests: configuredManifests) }
  }

  /// Applies the settings described by `parameters`, keeping the options they do not set.
  public mutating func changeConfiguration(_ parameters: DidChangeConfigurationParams) {
    let o = ProjectOptions(parameters.settings)
    updateConfiguration(manifests: o.projectManifests, preferredManifests: o.preferredManifests)
  }

  /// Replaces the manifests outside every workspace folder by `manifests` and the patterns
  /// ordering equally near manifests by `preferredManifests`, keeping those that are `nil`, and
  /// analyzes the open documents again if they changed.
  ///
  /// - Complexity: One scan of each folder and source root if `manifests` changed.
  public mutating func updateConfiguration(
    manifests: [AbsoluteURL]?, preferredManifests: [String]?
  ) {
    let preferencesChanged = preferredManifests.map({ (p) in p != self.preferredManifests })
    if let p = preferredManifests { self.preferredManifests = p }
    if let m = manifests, m != configuredManifests {
      configure(folders: folders, manifests: m)
    } else if preferencesChanged ?? false {
      for d in documents.values.map(\.doc) { analyze(d) }
    }
  }

  /// Returns the methods of the requests asking the client to pull again what may have changed,
  /// among those it supports: semantic tokens, and diagnostics too iff `diagnostics` is `true`.
  ///
  /// Diagnostics need a refresh after the projects or files changed, but not after an edit,
  /// after which the client pulls them again.
  public func refreshMethods(diagnostics: Bool) -> [String] {
    var methods: [String] = []
    if diagnostics && isDiagnosticRefreshSupported {
      methods.append("workspace/diagnostic/refresh")
    }
    if isSemanticTokensRefreshSupported { methods.append("workspace/semanticTokens/refresh") }
    return methods
  }

  /// The options of a registration for `workspace/didChangeWatchedFiles`: the Hylo sources and
  /// manifests of the workspace folders, and the manifests outside them.
  public var watchedFilesRegistrationOptions: LSPAny {
    var watchers: [LSPAny] = [
      .hash(["globPattern": .string("**/*.hylo")]),
      .hash(["globPattern": .string("**/hylo-project.json")]),
    ]
    let outside = configuredManifests.filter { (m) in
      !folders.contains(where: { (f) in m.pathComponents.starts(with: f.pathComponents) })
    }
    for m in outside {
      let directory = AbsoluteURL(fromComponents: m.pathComponents.dropLast())
      watchers.append(
        .hash([
          "globPattern": .hash([
            "baseUri": .string(directory.description), "pattern": .string("hylo-project.json"),
          ])
        ]))
    }
    return .hash(["watchers": .array(watchers)])
  }

}
