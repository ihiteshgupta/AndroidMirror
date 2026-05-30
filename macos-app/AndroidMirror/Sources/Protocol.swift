import Foundation
import Network

/// Matches the Android-side Protocol.kt constants.
enum MirrorPacket {
    static let port: UInt16 = 27183
    static let serviceType = "_androidmirror._tcp"

    static let typeCodecConfig: UInt8 = 0x01
    static let typeVideoFrame:  UInt8 = 0x02
    static let typeInputEvent:  UInt8 = 0x03

    /// Serialize an input event to send to Android.
    static func makeInputPacket(_ json: [String: Any]) -> Data? {
        guard let body = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        var header = Data(count: 5)
        header[0] = typeInputEvent
        let len = UInt32(body.count).bigEndian
        withUnsafeBytes(of: len) { header.replaceSubrange(1..<5, with: $0) }
        return header + body
    }
}

/// Custom NWProtocolFramer that reads [1-byte type][4-byte BE length][payload].
final class MirrorFramer: NWProtocolFramerImplementation {
    static let definition = NWProtocolFramer.Definition(implementation: MirrorFramer.self)
    static var label: String { "MirrorFramer" }

    required init(framer: NWProtocolFramer.Instance) {}

    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult { .ready }
    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
    func cleanup(framer: NWProtocolFramer.Instance) {}
    func wakeup(framer: NWProtocolFramer.Instance) {}

    func handleInput(framer: NWProtocolFramer.Instance) -> Int {
        while true {
            // Need at least 5 bytes for the header
            var header = Data(count: 5)
            let headerParsed = framer.parseInput(minimumIncompleteLength: 5, maximumLength: 5) { buffer, _ in
                guard let buf = buffer, buf.count >= 5 else { return 0 }
                header = Data(buf[0..<5])
                return 5
            }
            guard headerParsed else { return 5 }

            let type   = header[0]
            let length = Int(UInt32(bigEndian: header[1..<5].withUnsafeBytes { $0.load(as: UInt32.self) }))

            let message = NWProtocolFramer.Message(definition: MirrorFramer.definition)
            message["type"] = type

            if !framer.deliverInputNoCopy(length: length, message: message, isComplete: true) {
                return 0
            }
        }
    }

    func handleOutput(
        framer: NWProtocolFramer.Instance,
        message: NWProtocolFramer.Message,
        messageLength: Int,
        isComplete: Bool
    ) {
        // Output is pre-framed by the caller (makeInputPacket), pass through as-is
        try? framer.writeOutputNoCopy(length: messageLength)
    }
}
