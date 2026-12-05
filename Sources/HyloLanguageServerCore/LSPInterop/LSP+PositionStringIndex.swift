import LanguageServerProtocol

extension Position {

  /// Calculates the position of the string index in the given string using UTF-16 offset encoding.
  public init(in text: String, at index: String.Index) {
    var line = 0
    var character = 0
    var i = text.startIndex
    while i < index {
      let c = text[i]
      if c.isNewline {
        line += 1
        character = 0
      } else {
        character += c.utf16.count
      }
      i = text.index(after: i)
    }
    self.init(line: line, character: character)
  }

  /// Returns the index in `text` of `self`, whose `character` counts UTF-16 code units from the
  /// start of its line and denotes the end of that line if it is larger than the line's length,
  /// or `nil` if `self` is not a position in `text`.
  ///
  /// Lines are terminated by "\n", "\r\n" or "\r", as the protocol defines them. `self` is not a
  /// position in `text` if its line is past the last one, if its line or character is negative,
  /// or if it is between the code units of a surrogate pair.
  ///
  /// - Complexity: O(n) where n is the length of `text`.
  public func stringIndex(in text: String) -> String.Index? {
    if (line < 0) || (character < 0) { return nil }
    let units = text.utf16
    let isTerminator = { (u: UInt16) in (u == 0x0A) || (u == 0x0D) }

    var start = units.startIndex
    for _ in 0 ..< line {
      guard let t = units[start...].firstIndex(where: isTerminator) else { return nil }
      start = units.index(after: t)
      if (units[t] == 0x0D) && (start != units.endIndex) && (units[start] == 0x0A) {
        start = units.index(after: start)
      }
    }

    let end = units[start...].firstIndex(where: isTerminator) ?? units.endIndex
    let i = units.index(start, offsetBy: character, limitedBy: end) ?? end
    return i.samePosition(in: text.unicodeScalars)
  }

}
