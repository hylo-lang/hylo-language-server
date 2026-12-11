import Foundation
import JSONRPC
import LanguageServerProtocol

extension DataChannel {

  /// Returns a channel passing on the framed messages of `self`, except the requests for
  /// `method`, which `answer` answers with the encoded response to the identity and encoding of
  /// each.
  ///
  /// `LanguageServer` drops the requests for methods that `LanguageServerProtocol` does not
  /// declare, such as `workspace/diagnostic`, which must therefore be answered before.
  func answering(
    _ method: String, by answer: @escaping @Sendable (JSONId, Data) async -> Data
  ) -> DataChannel {
    let framed = withMessageFraming()
    let (messages, continuation) = DataSequence.makeStream()
    Task {
      for await m in framed.dataSequence {
        if let r = try? JSONDecoder().decode(AnyJSONRPCRequest.self, from: m), r.method == method {
          Task { try await framed.writeHandler(await answer(r.id, m)) }
        } else {
          continuation.yield(Data("Content-Length: \(m.count)\r\n\r\n".utf8) + m)
        }
      }
      continuation.finish()
    }
    return DataChannel(writeHandler: writeHandler, dataSequence: messages)
  }

}
