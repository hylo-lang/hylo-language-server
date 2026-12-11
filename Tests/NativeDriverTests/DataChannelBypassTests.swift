import Foundation
import JSONRPC
import XCTest

@testable import hylo_language_server

/// Tests of the messages bypassing the protocol library.
final class DataChannelBypassTests: XCTestCase {

  func testRequestsForMethodAreAnsweredAndOthersPassedOn() async throws {
    let written = Written()
    let (input, client) = DataChannel.DataSequence.makeStream()
    let c = DataChannel(writeHandler: { (d) in await written.append(d) }, dataSequence: input)
      .bypassing("workspace/diagnostic") { (id, m) in
        Data(
          #"{"answered":\#(String(decoding: try! JSONEncoder().encode(id), as: UTF8.self))}"#.utf8)
      }

    let notification = Data(#"{"jsonrpc":"2.0","method":"initialized","params":{}}"#.utf8)
    let request = Data(
      #"{"jsonrpc":"2.0","id":7,"method":"workspace/diagnostic","params":{}}"#.utf8)
    // Both messages in one chunk, split across a second one.
    let bytes = framed(notification) + framed(request)
    client.yield(Data(bytes.prefix(10)))
    client.yield(Data(bytes.dropFirst(10)))
    client.finish()

    var passed: [Data] = []
    for await d in c.dataSequence { passed.append(d) }
    XCTAssertEqual(passed.reduce(Data(), +), framed(notification))

    for _ in 0 ..< 100 where await written.data.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    let answers = await written.data
    XCTAssertEqual(answers, [framed(Data(#"{"answered":7}"#.utf8))])
  }

  func testResponsesToSentRequestsAreDropped() async throws {
    let written = Written()
    let (input, client) = DataChannel.DataSequence.makeStream()
    let raw = DataChannel(writeHandler: { (d) in await written.append(d) }, dataSequence: input)
    let c = raw.bypassing("workspace/diagnostic") { (_, _) in Data() }

    try await raw.sendRequest("workspace/diagnostic/refresh")
    let data = await written.data
    let sent = try XCTUnwrap(data.first)
    let body = sent[try XCTUnwrap(sent.firstRange(of: Data("\r\n\r\n".utf8))).upperBound...]
    let request = try JSONDecoder().decode(AnyJSONRPCRequest.self, from: body)
    XCTAssertEqual(request.method, "workspace/diagnostic/refresh")

    let id = String(decoding: try JSONEncoder().encode(request.id), as: UTF8.self)
    let other = Data(#"{"jsonrpc":"2.0","id":"x","result":null}"#.utf8)
    client.yield(framed(Data(#"{"jsonrpc":"2.0","id":\#(id),"result":null}"#.utf8)) + framed(other))
    client.finish()
    var passed: [Data] = []
    for await d in c.dataSequence { passed.append(d) }
    XCTAssertEqual(passed.reduce(Data(), +), framed(other))
  }

  /// Returns `m` with its header.
  private func framed(_ m: Data) -> Data {
    Data("Content-Length: \(m.count)\r\n\r\n".utf8) + m
  }

}

/// The data written to a channel.
private actor Written {

  /// The data, in the order it was written.
  private(set) var data: [Data] = []

  /// Appends `d` to `data`.
  func append(_ d: Data) { data.append(d) }

}
