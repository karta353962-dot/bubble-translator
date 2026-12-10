import CoreMedia
import AudioToolbox

/// 統計 ReplayKit 音訊（V15：喇叭／耳機時 .audioApp 是否有資料）；
/// 直播模式時把 App 音訊交給 LiveAudioWriter 轉檔，主 App 再做語音辨識。
final class AudioTap {
    enum Source { case app, mic }

    private let stats: ExtensionStatsBox
    private var peakSinceLog: Double = 0
    private var buffersSinceLog = 0
    private var lastLog: TimeInterval = 0
    private var formatLogged = false
    let liveWriter = LiveAudioWriter()
    private let liveLock = NSLock()
    private var liveOn = false
    private var chunksAtLastLog = 0

    /// 直播模式開關（任意執行緒呼叫）
    var liveEnabled: Bool {
        get { liveLock.lock(); defer { liveLock.unlock() }; return liveOn }
        set { liveLock.lock(); liveOn = newValue; liveLock.unlock() }
    }

    init(stats: ExtensionStatsBox) {
        self.stats = stats
    }

    func handle(_ sampleBuffer: CMSampleBuffer, source: Source) {
        switch source {
        case .mic:
            stats.update { $0.audioMicBuffers += 1 }
        case .app:
            let peak = Self.peakLevel(sampleBuffer)
            peakSinceLog = max(peakSinceLog, peak)
            buffersSinceLog += 1
            if !formatLogged, let desc = Self.formatDescription(sampleBuffer) {
                formatLogged = true
                stats.update { $0.audioAppFormat = desc }
                DebugLog.log("audioApp format \(desc)")
            }
            stats.update {
                $0.audioAppBuffers += 1
                $0.audioAppPeak = peak
            }
            if liveEnabled { liveWriter.consume(sampleBuffer) }
        }
    }

    /// 每 5 秒記錄一次音量摘要。
    func logIfDue() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastLog >= 5 else { return }
        lastLog = now
        if buffersSinceLog > 0 {
            let chunks = liveWriter.chunksWritten
            let live = liveEnabled ? String(format: " live chunks=%d (+%d) writeErrors=%d", chunks, chunks - chunksAtLastLog, liveWriter.writeErrors) : ""
            chunksAtLastLog = chunks
            DebugLog.log(String(format: "audioApp buffers=%d peak=%.3f", buffersSinceLog, peakSinceLog) + live)
        }
        buffersSinceLog = 0
        peakSinceLog = 0
    }

    private static func asbd(_ sampleBuffer: CMSampleBuffer) -> AudioStreamBasicDescription? {
        guard let fmt = CMSampleBufferGetFormatDescription(sampleBuffer),
              let ptr = CMAudioFormatDescriptionGetStreamBasicDescription(fmt) else { return nil }
        return ptr.pointee
    }

    private static func formatDescription(_ sampleBuffer: CMSampleBuffer) -> String? {
        guard let d = asbd(sampleBuffer) else { return nil }
        let isFloat = d.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let isBigEndian = d.mFormatFlags & kAudioFormatFlagIsBigEndian != 0
        return "\(Int(d.mSampleRate))Hz \(d.mChannelsPerFrame)ch \(d.mBitsPerChannel)bit \(isFloat ? "float" : "int")\(isBigEndian ? " BE" : "")"
    }

    /// 取前 4 KB 樣本估算峰值（0…1）。
    private static func peakLevel(_ sampleBuffer: CMSampleBuffer) -> Double {
        guard let d = asbd(sampleBuffer), let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return 0 }
        let length = min(CMBlockBufferGetDataLength(block), 4096)
        guard length > 0 else { return 0 }
        var bytes = [UInt8](repeating: 0, count: length)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &bytes) == noErr else { return 0 }

        let isFloat = d.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let isBigEndian = d.mFormatFlags & kAudioFormatFlagIsBigEndian != 0
        var peak: Double = 0
        bytes.withUnsafeBytes { raw in
            if isFloat && d.mBitsPerChannel == 32 {
                for i in stride(from: 0, to: length - 3, by: 4) {
                    var bits = raw.loadUnaligned(fromByteOffset: i, as: UInt32.self)
                    if isBigEndian { bits = bits.byteSwapped }
                    peak = max(peak, Double(abs(Float(bitPattern: bits))))
                }
            } else if d.mBitsPerChannel == 16 {
                for i in stride(from: 0, to: length - 1, by: 2) {
                    var v = raw.loadUnaligned(fromByteOffset: i, as: Int16.self)
                    if isBigEndian { v = v.byteSwapped }
                    peak = max(peak, Double(abs(Int(v))) / 32768)
                }
            }
        }
        return min(1, peak)
    }
}
