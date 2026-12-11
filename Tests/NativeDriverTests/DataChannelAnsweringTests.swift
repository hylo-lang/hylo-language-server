import Foundation
import JSONRPC
import XCTest

@testable import hylo_language_server

/// Tests of the channel answering requests that the protocol library does not decode.
final class DataChannelAnsweringTests: XCTestCase {

  func testRequestsForMethodAreAnsweredAndOthersPassedOn() async throws {
    let written = Written()
    let (input, client) = DataChannel.DataSequence.makeStream()
    let c = DataChannel(writeHandler: { (d) in await written.append(d) }, dataSequence: input)
      .answering("workspace/diagnostic") { (id, m) in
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
