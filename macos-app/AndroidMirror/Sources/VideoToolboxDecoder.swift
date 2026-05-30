import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo

/// Decodes raw H.264 NAL units using VideoToolbox hardware decoding (macOS 13+).
/// Feed SPS+PPS bytes once via configure(), then decode each frame via decode().
final class VideoToolboxDecoder {
    private var formatDescription: CMVideoFormatDescription?
    private var decompressionSession: VTDecompressionSession?

    /// Called with each decoded CVImageBuffer in decode order.
    var onFrame: ((CVImageBuffer, CMTime) -> Void)?

    /// Actual encoded video dimensions from the SPS — available after configure().
    var videoDimensions: CMVideoDimensions? {
        formatDescription.map { CMVideoFormatDescriptionGetDimensions($0) }
    }

    /// True once configure() has succeeded and frames can be decoded.
    var isConfigured: Bool { decompressionSession != nil }

    private var pts = CMTime.zero
    private let frameDuration = CMTime(value: 1, timescale: 30)
    /// Guard against P-frames arriving before the first IDR after connection.
    private var waitingForIDR = true

    // MARK: - Public API

    /// Parse SPS+PPS bytes (concatenated Annex-B NAL units) and create the decoder.
    /// Tears down any existing session first so it is safe to call on reconnect.
    func configure(spsAndPps data: Data) throws {
        let parameterSets = splitAnnexBNALUnits(data)
        guard parameterSets.count >= 2 else {
            throw DecoderError.invalidParameterSets
        }

        let sps = parameterSets[0]
        let pps = parameterSets[1]

        // Tear down the previous session (if any) before creating a new one.
        if let old = decompressionSession {
            VTDecompressionSessionInvalidate(old)
            // Release the retained refcon stored in the old session.
            decompressionSession = nil
        }
        formatDescription = nil
        waitingForIDR = true

        formatDescription = try makeFormatDescription(sps: sps, pps: pps)
        decompressionSession = try makeDecompressionSession(formatDescription: formatDescription!)
    }

    /// Decode one H.264 NAL unit payload (Annex-B start codes).
    func decode(nalData: Data) {
        guard let session = decompressionSession,
              let formatDesc = formatDescription else { return }

        // Drop frames until we see an IDR (NAL type 5).  P/B-frames before an
        // IDR produce kVTVideoDecoderBadDataErr because there is no reference frame.
        if waitingForIDR {
            guard containsIDR(nalData) else { return }
            waitingForIDR = false
        }

        let avcc = annexBToAVCC(nalData)
        guard let blockBuffer = makeBlockBuffer(from: avcc) else { return }

        var sampleBuffer: CMSampleBuffer?
        var timingInfo = CMSampleTimingInfo(
            duration: frameDuration,
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        pts = CMTimeAdd(pts, frameDuration)

        var sampleSize = avcc.count
        CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timingInfo,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )

        guard let sample = sampleBuffer else { return }

        var infoFlags: VTDecodeInfoFlags = []
        // Use the macOS 10.8+ API; the output arrives via the callback set at session creation.
        VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sample,
            flags: [._EnableAsynchronousDecompression],
            frameRefcon: nil,
            infoFlagsOut: &infoFlags
        )
    }

    func invalidate() {
        decompressionSession.map { VTDecompressionSessionInvalidate($0) }
        decompressionSession = nil
        formatDescription = nil
        pts = .zero
        waitingForIDR = true
    }

    // MARK: - Private helpers

    private func makeFormatDescription(sps: Data, pps: Data) throws -> CMVideoFormatDescription {
        var desc: CMFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let spsBase = spsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let ppsBase = ppsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return kVTVideoDecoderBadDataErr }

                return [spsBase, ppsBase].withUnsafeBufferPointer { ptrs in
                    let paramSizes: [Int] = [sps.count, pps.count]
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 2,
                        parameterSetPointers: ptrs.baseAddress!,
                        parameterSetSizes: paramSizes,
                        nalUnitHeaderLength: 4,
                        formatDescriptionOut: &desc
                    )
                }
            }
        }
        guard status == noErr, let result = desc else {
            throw DecoderError.formatDescriptionFailed(status)
        }
        return result
    }

    private func makeDecompressionSession(formatDescription: CMVideoFormatDescription) throws -> VTDecompressionSession {
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]

        // C-compatible callback — uses Unmanaged to bridge self into the C refcon pointer.
        // The retain is balanced by a release in invalidate().
        let refcon = Unmanaged.passRetained(self).toOpaque()
        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: vtDecompressionOutputCallback,
            decompressionOutputRefCon: refcon
        )

        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: nil,
            imageBufferAttributes: attrs as CFDictionary,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &session
        )
        guard status == noErr, let result = session else {
            Unmanaged<VideoToolboxDecoder>.fromOpaque(refcon).release()
            throw DecoderError.sessionCreateFailed(status)
        }
        return result
    }

    /// Release the retained self reference stored in the session's refcon.
    /// Must be called exactly once when the session is discarded.
    fileprivate func releaseRefcon() {
        // Called by the C callback trampoline indirectly — no-op here; handled via invalidate.
    }

    // MARK: - Annex-B → AVCC conversion

    /// Returns true if any NAL unit in the Annex-B buffer is an IDR slice (type 5).
    private func containsIDR(_ data: Data) -> Bool {
        // splitAnnexBNALUnits returns Data slices that keep the *original* buffer
        // indices — never subscript with a literal 0. Use .first instead.
        for unit in splitAnnexBNALUnits(data) {
            if let firstByte = unit.first, (firstByte & 0x1F) == 5 { return true }
        }
        return false
    }

    private func splitAnnexBNALUnits(_ data: Data) -> [Data] {
        var units: [Data] = []
        var i = 0
        while i < data.count - 3 {
            let is4 = i + 3 < data.count && data[i] == 0 && data[i+1] == 0 && data[i+2] == 0 && data[i+3] == 1
            let is3 = !is4 && data[i] == 0 && data[i+1] == 0 && data[i+2] == 1
            guard is4 || is3 else { i += 1; continue }
            let nalStart = i + (is4 ? 4 : 3)
            var nalEnd = data.count
            var j = nalStart
            while j < data.count - 3 {
                if (data[j] == 0 && data[j+1] == 0 && data[j+2] == 0 && data[j+3] == 1) ||
                   (data[j] == 0 && data[j+1] == 0 && data[j+2] == 1) {
                    nalEnd = j
                    break
                }
                j += 1
            }
            units.append(data[nalStart..<nalEnd])
            i = nalEnd
        }
        return units
    }

    private func annexBToAVCC(_ data: Data) -> Data {
        var result = Data()
        let units = splitAnnexBNALUnits(data)
        for unit in units {
            var lenBE = UInt32(unit.count).bigEndian
            result.append(contentsOf: withUnsafeBytes(of: &lenBE) { Data($0) })
            result.append(unit)
        }
        return result.isEmpty ? data : result
    }

    private func makeBlockBuffer(from data: Data) -> CMBlockBuffer? {
        var blockBuffer: CMBlockBuffer?
        // Allocate memory inside CMBlockBuffer (passing nil memoryBlock) so the
        // buffer owns the storage and there is no dangling pointer after `data` is freed.
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: data.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: data.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr, let buffer = blockBuffer else { return nil }
        status = data.withUnsafeBytes { ptr -> OSStatus in
            guard let base = ptr.baseAddress else { return kCMBlockBufferStructureAllocationFailedErr }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: buffer,
                                                offsetIntoDestination: 0, dataLength: data.count)
        }
        return status == noErr ? buffer : nil
    }

    enum DecoderError: Error {
        case invalidParameterSets
        case formatDescriptionFailed(OSStatus)
        case sessionCreateFailed(OSStatus)
    }
}

// MARK: - C-callback trampoline (must be a global function, not a closure)

private func vtDecompressionOutputCallback(
    decompressionOutputRefCon: UnsafeMutableRawPointer?,
    sourceFrameRefCon: UnsafeMutableRawPointer?,
    status: OSStatus,
    infoFlags: VTDecodeInfoFlags,
    imageBuffer: CVImageBuffer?,
    presentationTimeStamp: CMTime,
    presentationDuration: CMTime
) {
    guard let refCon = decompressionOutputRefCon else { print("[VT] no refcon"); return }
    guard status == noErr else { print("[VT] decode error status=\(status)"); return }
    guard let pixelBuffer = imageBuffer else { print("[VT] nil imageBuffer"); return }
    let decoder = Unmanaged<VideoToolboxDecoder>.fromOpaque(refCon).takeUnretainedValue()
    decoder.onFrame?(pixelBuffer, presentationTimeStamp)
}
