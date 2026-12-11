import Foundation
import JSONRPC
import LanguageServerProtocol

// `LanguageServer` drops the requests for methods that `LanguageServerProtocol` does not declare,
// such as `workspace/diagnostic`, and cannot send such requests, such as
// `workspace/diagnostic/refresh`. These messages bypass it.

extension DataChannel {

  /// Returns a channel passing on the framed messages of `self`, except the requests for
  /// `method`, which `answer` answers with the encoded response to the identity and encoding of
  /// each, and the responses to the requests sent by `sendRequest(_:parameters:)`.
  func bypassing(
    _ method: String, answeredBy answer: @escaping @Sendable (JSONId, Data) async -> Data
  ) -> DataChannel {
    let c = withMessageFraming()
    let (messages, continuation) = DataSequence.makeStream()
    Task {
      for await m in c.dataSequence {
        let h = try? JSONDecoder().decode(BypassHeader.self, from: m)
        if let h, h.method == method, let id = h.id {
          // A write fails only once the client is gone, leaving no one to answer.
          Task { _ = try? await c.writeHandler(await answer(id, m)) }
        } else if let h, h.method == nil, case .stringId(let s) = h.id, s.hasPrefix(requestPrefix) {
          continue  // The response to a request sent by `sendRequest(_:parameters:)`.
        } else {
          continuation.yield(framed(m))
        }
      }
      continuation.finish()
    }
    return DataChannel(writeHandler: writeHandler, dataSequence: messages)
  }

  /// Sends a request for `method` with `parameters`, if any, whose response
  /// `bypassing(_:answeredBy:)` drops.
  ///
  /// - Requires: The messages of `self` are framed.
  func sendRequest(_ method: String, parameters: JSONValue? = nil) async throws {
    let id = JSONId.stringId(requestPrefix + UUID().uuidString)
    let r = JSONRPCRequest(id: id, method: method, params: parameters)
    try await writeHandler(framed(try JSONEncoder().encode(r)))
  }

}

/// The prefix of the identities of the requests sent by `DataChannel.sendRequest(_:parameters:)`.
private let requestPrefix = "hylo/"

/// Returns `m` with the header of a framed message.
private func framed(_ m: Data) -> Data {
  Data("Content-Length: \(m.count)\r\n\r\n".utf8) + m
}

/// The parts of a JSON-RPC message telling whether it bypasses `LanguageServer`.
private struct BypassHeader: Decodable {

  /// The identity of the message, if any.
  let id: JSONId?

  /// The method of the message, if any.
  let method: String?

}
