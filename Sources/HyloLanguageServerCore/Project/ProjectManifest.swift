#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

/// The contents of a `hylo-project.json` file: the modules of one build.
///
/// Only the fields the server reads are decoded: `schemaVersion`, `target`, and
/// `modules[].{name, originTarget, imports, sources, sourceRoot}`. Any other field is ignored
/// with an informational diagnostic.
public struct ProjectManifest: Sendable, Hashable {

  /// A module of a manifest.
  public struct Entry: Sendable, Hashable {

    /// The name of the module.
    public let name: String

    /// The identity of the build target declaring the module, if any.
    public let originTarget: String?

    /// The names of the modules imported by the module.
    public let imports: [String]

    /// The paths of the sources listed explicitly, relative to the manifest's directory unless
    /// absolute.
    public let sources: [String]

    /// The path of a directory whose `.hylo` files are sources, relative to the manifest's
    /// directory unless absolute, if any.
    public let sourceRoot: String?

    /// Creates an instance with the given properties.
    public init(
      name: String, originTarget: String? = nil, imports: [String] = [],
      sources: [String] = [], sourceRoot: String? = nil
    ) {
      self.name = name
      self.originTarget = originTarget
      self.imports = imports
      self.sources = sources
      self.sourceRoot = sourceRoot
    }

  }

  /// The only schema version this server reads.
  public static let supportedSchemaVersion = 1

  /// The target triple of the build, or `nil` for the compiler's default.
  public let target: String?

  /// The modules of the build, in the order of the manifest.
  public let modules: [Entry]

  /// Creates an instance with the given properties.
  public init(target: String? = nil, modules: [Entry]) {
    self.target = target
    self.modules = modules
  }

  /// Returns the manifest encoded in `text`, if it can be read, along with the problems found in
  /// `text`.
  public static func decode(
    _ text: String
  ) -> (manifest: ProjectManifest?, diagnostics: [ManifestDiagnostic]) {
    let raw: RawManifest
    do {
      raw = try JSONDecoder().decode(RawManifest.self, from: Data(text.utf8))
    } catch {
      return (nil, [.init(.error, "invalid manifest: \(describe(error))")])
    }

    var ds: [ManifestDiagnostic] = raw.ignoredFields.map(ManifestDiagnostic.ignoredField(named:))
    guard raw.schemaVersion == supportedSchemaVersion else {
      ds.append(
        .init(
          .error,
          "unsupported schema version \(raw.schemaVersion); this server reads version "
            + "\(supportedSchemaVersion)"))
      return (nil, ds)
    }

    for (i, m) in raw.modules.enumerated() {
      ds += m.ignoredFields.map({ (f) in .ignoredField(named: "modules[\(i)].\(f)") })
      if m.entry.name.isEmpty { ds.append(.init(.error, "module \(i) has an empty name")) }
    }
    var targets = Set<String>()
    for case let t? in raw.modules.map(\.entry.originTarget) where !targets.insert(t).inserted {
      ds.append(.init(.error, "origin target '\(t)' is declared more than once"))
    }
    return (ProjectManifest(target: raw.target, modules: raw.modules.map(\.entry)), ds)
  }

}

/// A problem found in a manifest.
public struct ManifestDiagnostic: Sendable, Hashable, CustomStringConvertible {

  /// The importance of a problem.
  public enum Severity: Sendable, Hashable {

    /// The manifest, or part of it, cannot be used.
    case error

    /// The manifest can be used, but something in it is not what its author likely meant.
    case warning

    /// Something in the manifest is ignored by this server.
    case information

  }

  /// The importance of `self`.
  public let severity: Severity

  /// A description of the problem.
  public let message: String

  /// Creates an instance with the given properties.
  public init(_ severity: Severity, _ message: String) {
    self.severity = severity
    self.message = message
  }

  /// Returns the diagnostic of a field ignored by the server, whose path in the manifest is
  /// `path`.
  static func ignoredField(named path: String) -> ManifestDiagnostic {
    .init(.information, "field '\(path)' is ignored by this server")
  }

  public var description: String { "\(severity): \(message)" }

}

/// Returns a description of decoding error `e`.
private func describe(_ e: Error) -> String {
  guard let d = e as? DecodingError else { return "\(e)" }
  switch d {
  case .typeMismatch(_, let c):
    return "\(c.debugDescription) at '\(path(c.codingPath))'"
  case .valueNotFound(_, let c):
    return "\(c.debugDescription) at '\(path(c.codingPath))'"
  case .keyNotFound(let k, let c):
    return "missing field '\(path(c.codingPath + [k]))'"
  case .dataCorrupted(let c):
    return c.debugDescription
  @unknown default:
    return "\(d)"
  }
}

/// Returns `keys` rendered as a path in a JSON document.
private func path(_ keys: [any CodingKey]) -> String {
  keys.map({ (k) in k.intValue.map({ (i) in "[\(i)]" }) ?? ".\(k.stringValue)" })
    .joined().trimmingPrefix(".").description
}

/// Any key of a JSON object.
private struct AnyKey: CodingKey {

  let stringValue: String

  let intValue: Int? = nil

  init(stringValue: String) { self.stringValue = stringValue }

  init?(intValue: Int) { nil }

}

/// Returns the keys of the object decoded by `d` that are not in `known`, in sorted order.
private func unknownKeys<K: CodingKey & CaseIterable>(
  of d: Decoder, knowing known: K.Type
) throws -> [String] {
  let names = Set(K.allCases.map(\.stringValue))
  return try d.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue)
    .filter({ (k) in !names.contains(k) }).sorted()
}

/// A manifest as decoded, before validation.
private struct RawManifest: Decodable {

  enum CodingKeys: String, CodingKey, CaseIterable {
    case schemaVersion, target, modules
  }

  let schemaVersion: Int

  let target: String?

  let modules: [RawEntry]

  /// The fields of the manifest's object that are not read.
  let ignoredFields: [String]

  init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    self.schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
    self.target = try c.decodeIfPresent(String.self, forKey: .target)
    self.modules = try c.decode([RawEntry].self, forKey: .modules)
    self.ignoredFields = try unknownKeys(of: d, knowing: CodingKeys.self)
  }

}

/// A module entry as decoded, before validation.
private struct RawEntry: Decodable {

  enum CodingKeys: String, CodingKey, CaseIterable {
    case name, originTarget, imports, sources, sourceRoot
  }

  let entry: ProjectManifest.Entry

  /// The fields of the entry's object that are not read.
  let ignoredFields: [String]

  init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    self.entry = .init(
      name: try c.decode(String.self, forKey: .name),
      originTarget: try c.decodeIfPresent(String.self, forKey: .originTarget),
      imports: try c.decodeIfPresent([String].self, forKey: .imports) ?? [],
      sources: try c.decodeIfPresent([String].self, forKey: .sources) ?? [],
      sourceRoot: try c.decodeIfPresent(String.self, forKey: .sourceRoot))
    self.ignoredFields = try unknownKeys(of: d, knowing: CodingKeys.self)
  }

}
