import Foundation
import Testing
@testable import OpenIslandCore

/// Regression coverage for `BridgeCodec.decodeLines`.
///
/// NDJSON is a stream of independent frames. The fix that just landed makes a
/// single malformed line skip-and-continue rather than tearing down the whole
/// decode, while the `maxLineByteCount` cap remains a hard `lineTooLong` throw
/// (a DoS guard, not a recoverable parse error).
struct BridgeCodecResilienceTests {
    // A small, deterministic valid envelope used as a fixture.
    private func validEnvelope(label: String) -> BridgeEnvelope {
        .hello(BridgeHello(protocolVersion: 1, serverLabel: label))
    }

    @Test
    func skipsMalformedLineBetweenTwoValidEnvelopes() throws {
        let first = validEnvelope(label: "first")
        let second = validEnvelope(label: "second")

        var buffer = Data()
        buffer.append(try BridgeCodec.encodeLine(first))
        // A syntactically broken JSON line wedged between two valid frames.
        buffer.append(Data("{ this is not json }\n".utf8))
        buffer.append(try BridgeCodec.encodeLine(second))

        let decoded = try BridgeCodec.decodeLines(from: &buffer)

        #expect(decoded.count == 2)
        #expect(decoded.first == first)
        #expect(decoded.last == second)
        // All complete lines consumed.
        #expect(buffer.isEmpty)
    }

    @Test
    func malformedLineWithValidSchemaShapeIsStillSkipped() throws {
        let valid = validEnvelope(label: "survivor")

        var buffer = Data()
        // Valid JSON, but not a decodable BridgeEnvelope (unknown type).
        buffer.append(Data(#"{"type":"totallyUnknown"}"#.utf8))
        buffer.append(Data("\n".utf8))
        buffer.append(try BridgeCodec.encodeLine(valid))

        let decoded = try BridgeCodec.decodeLines(from: &buffer)

        #expect(decoded.count == 1)
        #expect(decoded.first == valid)
    }

    @Test
    func emptyLinesAreSkipped() throws {
        let envelope = validEnvelope(label: "between-blanks")

        var buffer = Data()
        buffer.append(Data("\n\n".utf8)) // leading blank lines
        buffer.append(try BridgeCodec.encodeLine(envelope))
        buffer.append(Data("\n".utf8))   // trailing blank line

        let decoded = try BridgeCodec.decodeLines(from: &buffer)

        #expect(decoded.count == 1)
        #expect(decoded.first == envelope)
        #expect(buffer.isEmpty)
    }

    @Test
    func unterminatedLineExceedingCapThrowsLineTooLong() {
        // A single line with no trailing newline that overruns the cap.
        var buffer = Data(repeating: UInt8(ascii: "x"), count: BridgeCodec.maxLineByteCount + 1)

        #expect(throws: BridgeTransportError.lineTooLong) {
            _ = try BridgeCodec.decodeLines(from: &buffer)
        }
    }

    @Test
    func unterminatedLineUnderCapIsBufferedNotThrown() throws {
        // No newline yet, under the cap: decode returns nothing and leaves the
        // partial frame in the buffer for the next read.
        let partial = Data("{\"type\":\"hel".utf8)
        var buffer = partial

        let decoded = try BridgeCodec.decodeLines(from: &buffer)

        #expect(decoded.isEmpty)
        #expect(buffer == partial)
    }
}
