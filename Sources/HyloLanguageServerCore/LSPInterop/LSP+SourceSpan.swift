import FrontEnd
import LanguageServerProtocol

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

extension FileName {

  /// The LSP absolute URL of `self`.
  public var absoluteUrl: AbsoluteURL {
    AbsoluteURL(self.url)
  }

}

extension LanguageServerProtocol.Location {

  public init(_ range: SourceSpan) {
    self.init(uri: range.absoluteURL.url.absoluteString, range: LSPRange(range))
  }

}

extension LanguageServerProtocol.LSPRange {

  public init(_ range: SourceSpan) {
    self.init(start: Position(range.start), end: Position(range.end))
  }

}

extension LanguageServerProtocol.Position {

  public init(_ pos: SourcePosition) {
    let p = pos.lineAndUTF16Offset
    self.init(line: p.line, character: p.offset)
  }

}

extension SourcePosition {

  /// Creates the position in `source` closest to `position`.
  ///
  /// A negative line or character is taken as zero, a character past the end of its line as the
  /// end of that line, and any other position that is not in `source` as the end of `source`. See
  /// `Position.stringIndex(in:)`.
  public init(_ position: LanguageServerProtocol.Position, in source: SourceFile) {
    let p = Position(line: max(0, position.line), character: max(0, position.character))
    self.init(p.stringIndex(in: source.text) ?? source.text.endIndex, in: source)
  }

}

extension SourceSpan {

  var absoluteURL: AbsoluteURL {
    source.name.absoluteUrl
  }

}
