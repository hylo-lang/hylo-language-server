import FrontEnd
import LanguageServerProtocol

/// A name offered for insertion at some position, before its presentation to a client.
struct Completion {

  /// The name, as inserted.
  let name: String

  /// The text inserted before `name`.
  let prefix: String

  /// The kind of entity to which `name` refers.
  let kind: CompletionItemKind

  /// The type of `name`.
  let type: AnyTypeIdentity

  /// The style and parameters of an application of `name` if it denotes a callable, `nil`
  /// otherwise.
  let call: (style: Call.Style, parameters: [Parameter])?

  /// `true` iff `name` denotes a member function that must be applied to an explicit `self:`
  /// argument, which is recognized by the shape of its type.
  let isUnbound: Bool

  /// The name of the declaration whose scope declares the entity to which `name` refers, if any.
  let origin: String?

  /// The way in which a completed name is qualified.
  enum Qualification {

    /// The name is not qualified.
    case none

    /// The name is selected on an instance whose type is not a metatype.
    case instance

    /// The name is selected on an instance of a metatype.
    case metatype

    /// The name is selected on `self`, which is inserted before it.
    case implicitSelf

  }

}

extension Completion {

  /// Creates the completion of `n`, a name visible in `p` and qualified as described by `q`, or
  /// returns `nil` if `n` is not completable so (see `Program.isCompletable(_:qualifiedAs:)`).
  ///
  /// An initializer selected on a metatype is spelled `new`, which constructs an instance.
  init?(_ n: VisibleName, qualifiedAs q: Qualification, in p: inout Program) {
    guard p.isCompletable(n, qualifiedAs: q) else { return nil }
    let d = n.declaration.target
    let isInitializer = d.map(p.isInitializer(_:)) ?? false
    let constructor = isInitializer && (q == .metatype) ? p.types.asConstructor(n.type) : nil
    let type = constructor ?? n.type
    let arrow = p.types.seenAsTermAbstraction(type).map({ (a) in p.types[a] })

    self.name = constructor != nil ? "new" : n.name.identifier
    self.prefix = q == .implicitSelf ? "self." : ""
    self.type = type
    self.isUnbound = p.types.asBoundMemberFunction(type) != nil
    self.call = arrow.map { (a) in (a.style, a.inputs) }
    self.origin = d.flatMap({ (m) in p.nameOfParent(of: m) })
    self.kind =
      if constructor != nil {
        .constructor
      } else if arrow != nil {
        (d.map({ (m) in p.isMember(m) }) ?? false) ? .method : .function
      } else if p.types[n.type] is Namespace {
        .module
      } else if p.types[p.types.head(n.type)] is Metatype {
        d.map({ (m) in p.typeKind(of: m) }) ?? .class
      } else {
        .variable
      }
  }

  /// Creates the completion of the application of the type completed by `t` to `n`, a member of
  /// that type in `p`, or returns `nil` if `n` is not an initializer.
  init?(applying t: Completion, to n: VisibleName, in p: inout Program) {
    if let c = Completion(n, qualifiedAs: .metatype, in: &p), c.kind == .constructor {
      self.init(
        name: t.name, prefix: t.prefix, kind: .constructor, type: c.type, call: c.call,
        isUnbound: false, origin: t.origin)
    } else {
      return nil
    }
  }

}

extension Program {

  /// `true` iff `n`, qualified as described by `q`, can be completed.
  ///
  /// An operator cannot be spelled as a name, and an initializer cannot be spelled without
  /// qualification. A name whose type is erroneous is not completed either: it is typically the
  /// name of an entity whose declaration contains the site, which is not meant to be completed
  /// there.
  func isCompletable(_ n: VisibleName, qualifiedAs q: Completion.Qualification) -> Bool {
    let isInitializer = n.declaration.target.map(isInitializer(_:)) ?? false
    return (n.name.notation == .none) && !n.type[.hasError] && !(isInitializer && (q == .none))
  }

  /// Returns the name of the declaration whose scope contains `d`, if any.
  fileprivate func nameOfParent(of d: DeclarationIdentity) -> String? {
    parent(containing: d).node.flatMap({ (s) in castToDeclaration(s) })
      .flatMap({ (s) in name(of: s)?.identifier })
  }

  /// `true` iff `d` declares an initializer.
  fileprivate func isInitializer(_ d: DeclarationIdentity) -> Bool {
    cast(d, to: FunctionDeclaration.self).map({ (f) in self[f].introducer.value.isInitializer })
      ?? false
  }

  /// Returns the kind of the type declared by `d`.
  ///
  /// The kind is `.class` for a type that is neither a struct, an enum, a trait nor a parameter
  /// because no kind is more apt.
  fileprivate func typeKind(of d: DeclarationIdentity) -> CompletionItemKind {
    switch tag(of: d) {
    case StructDeclaration.self:
      .struct
    case EnumDeclaration.self:
      .enum
    case TraitDeclaration.self:
      .interface
    case GenericParameterDeclaration.self, AssociatedTypeDeclaration.self:
      .typeParameter
    default:
      .class
    }
  }

}

extension Parameter {

  /// The type and default argument, if any, rendered in `program` as in a placeholder.
  fileprivate func placeholder(in program: Program) -> String {
    program.show(type) + (defaultValue.map({ (v) in " = \(program.show(v))" }) ?? "")
  }

}

extension Array where Element == Completion {

  /// Returns the presentation of `self` in `program`, putting the signatures of callables and the
  /// origins of names in label details iff `withLabelDetails` is `true`, and inserting the
  /// applications of callables as snippets iff `withSnippets` is `true`. A callable otherwise
  /// inserts its name.
  ///
  /// The signature of a callable shows its argument labels and, if overloads sharing its name and
  /// labels have different types at some positions, its types at these positions. The origin of
  /// a name is shown iff it is presented like another name otherwise. Types are told apart as
  /// they are rendered, since distinct types rendered alike (e.g., the generic parameters `T` of
  /// two functions) cannot be told apart by a reader.
  ///
  /// The items are ordered by their texts, so that the result does not depend on the order of
  /// `self`, which the front end leaves unspecified.
  ///
  /// - Complexity: O(n * m + k log k) where n is the number of parameters in `self`, m is the
  ///   largest number of overloads sharing a name and argument labels, and k is `count`.
  func items(
    in program: Program, withLabelDetails: Bool, withSnippets: Bool
  ) -> [CompletionItem] {
    let keys = map(\.overloadKey)
    let types = map({ (c) in c.call?.parameters.map({ (a) in program.show(a.type) }) })
    let overloads = Dictionary(grouping: indices, by: { (i) in keys[i] })
    let items = indices.map { (i) in
      let c = self[i]
      // The rivals of `c` share its argument labels, so they are callable iff `c` is.
      let rivals = overloads[keys[i]]!.filter({ (j) in j != i }).map({ (j) in types[j] })
      let signature = c.call.map { (call) in
        c.signature(
          call.style, call.parameters, types[i]!,
          distinguishingFrom: rivals.compactMap({ (r) in r }))
      }
      let origin = rivals.contains(types[i]) ? c.origin : nil
      let label = withLabelDetails ? c.name : c.label(signature: signature, origin: origin)
      let isDetailed = withLabelDetails && ((signature != nil) || (origin != nil))
      let insertText = withSnippets ? c.insertText(in: program) : c.prefix + c.name
      return CompletionItem(
        label: label,
        labelDetails: isDetailed ? .init(detail: signature, description: origin) : nil,
        kind: c.kind, detail: program.show(c.type),
        sortText: (c.isUnbound ? "1" : "0") + c.name,
        filterText: label == c.name ? nil : c.name,
        insertText: insertText == label ? nil : insertText,
        insertTextFormat: (withSnippets && (c.call != nil)) ? .snippet : nil)
    }
    return items.map({ (i) in (texts: i.texts, i) })
      .sorted(by: { (a, b) in a.texts.lexicographicallyPrecedes(b.texts) })
      .map(\.1)
  }

}

extension CompletionItem {

  /// The texts presented or inserted by `self`, in the order in which they sort completions.
  fileprivate var texts: [String] {
    [sortText, label, labelDetails?.detail, labelDetails?.description, detail, insertText]
      .map({ (t) in t ?? "" })
  }

}

extension Completion {

  /// The name and argument labels of `self`, which overloads share.
  fileprivate var overloadKey: String {
    prefix + name + (call.map({ (c) in labels(c.style, c.parameters) }) ?? "")
  }

  /// Returns `name` qualified by `origin` and followed by `signature`.
  fileprivate func label(signature: String?, origin: String?) -> String {
    (origin.map({ (o) in o + "." }) ?? "") + name + (signature ?? "")
  }

  /// Returns the text inserted by `self`, rendered in `program`.
  fileprivate func insertText(in program: Program) -> String {
    guard let (style, parameters) = call else { return prefix + name }
    let (open, close) = style.delimiters
    let arguments = parameters.enumerated().map { (i, a) in
      (a.label.map({ "\($0): " }) ?? "")
        + "${\(i + 1):\(escapedForSnippet(a.placeholder(in: program)))}"
    }
    return prefix + name + open + arguments.joined(separator: ", ") + close + "$0"
  }

  /// Returns the argument labels of an application in `style` with `parameters`.
  fileprivate func labels(_ style: Call.Style, _ parameters: [Parameter]) -> String {
    let (open, close) = style.delimiters
    return open + parameters.map({ (a) in "\(a.label ?? "_"):" }).joined() + close
  }

  /// Returns the argument labels of an application in `style` with `parameters`, whose types
  /// are rendered as `types`, with the types at the positions where `types` differs from some of
  /// `rivals`.
  ///
  /// - Requires: `types` and each element of `rivals` have as many elements as `parameters`.
  fileprivate func signature(
    _ style: Call.Style, _ parameters: [Parameter], _ types: [String],
    distinguishingFrom rivals: [[String]]
  ) -> String {
    let distinct = types.indices.filter { (i) in rivals.contains(where: { (r) in r[i] != types[i] })
    }
    if distinct.isEmpty { return labels(style, parameters) }
    let (open, close) = style.delimiters
    let pieces = parameters.enumerated().map { (i, a) in
      "\(a.label ?? "_"):" + (distinct.contains(i) ? " \(types[i])" : "")
    }
    return open + pieces.joined(separator: ", ") + close
  }

}

extension Call.Style {

  /// The delimiters of the arguments of a call in this style.
  fileprivate var delimiters: (open: String, close: String) {
    switch self {
    case .parenthesized: ("(", ")")
    case .bracketed: ("[", "]")
    }
  }

}

/// Returns `s` with the characters having a meaning in the placeholder of a snippet escaped.
private func escapedForSnippet(_ s: String) -> String {
  s.reduce(into: "") { (r, c) in
    if c == "\\" || c == "$" || c == "}" { r.append("\\") }
    r.append(c)
  }
}
