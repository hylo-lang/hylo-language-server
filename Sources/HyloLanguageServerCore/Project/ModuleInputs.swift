#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

/// Everything significant to the analysis of a module: the identity of a variant of the module.
///
/// Two modules with equal inputs type identically, so a typed program of one serves the other.
public struct ModuleInputs: Sendable, Hashable {

  /// The standard library a module is analyzed with.
  public enum StandardLibrary: Sendable, Hashable {

    /// The standard library bundled with the server.
    case host

    /// The module named `Hylo` of the module's manifest.
    case manifest

  }

  /// The name of the module.
  public let name: String

  /// The target triple of the build, or `nil` for the compiler's default.
  public let target: String?

  /// The standard library the module is analyzed with.
  public let standardLibrary: StandardLibrary

  /// The sources of the module, each with its text, in order of URL.
  public let sources: [Source]

  /// The inputs of the modules imported by the module, in order of name.
  public let imports: [ModuleInputs]

  /// A source of a module.
  public struct Source: Sendable, Hashable {

    /// The location of the source.
    public let url: AbsoluteURL

    /// The text of the source, which fingerprints it exactly.
    public let text: String

    /// Creates an instance with the given properties.
    public init(url: AbsoluteURL, text: String) {
      self.url = url
      self.text = text
    }

  }

  /// Creates an instance with the given properties.
  public init(
    name: String, target: String?, standardLibrary: StandardLibrary, sources: [Source],
    imports: [ModuleInputs]
  ) {
    self.name = name
    self.target = target
    self.standardLibrary = standardLibrary
    self.sources = sources.sorted(by: { (a, b) in a.url.description < b.url.description })
    self.imports = imports.sorted(by: { (a, b) in a.name < b.name })
  }

}
