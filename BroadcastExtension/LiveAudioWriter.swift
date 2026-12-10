import CoreMedia
import AudioToolbox

/// 直播模式：把 ReplayKit 的 App 音訊（實測 44.1 kHz 雙聲道 16-bit big-endian）
/// 轉成 16 kHz 單聲道 Int16，每 0.5 秒交給 AudioChunkStore，再通知主 App。
/// 只在音訊執行緒上呼叫 consume。
final class LiveAudioWriter {
    private var pending: [Float] = []   // 來源取樣率的單聲道樣本（尚未轉換的部分）
    private var position: Double = 0    // pending 內的小數讀取位置
    private var output: [Int16] = []
    private var seq = 0
    private(set) var chunksWritten = 0
    private(set) var writeErrors = 0

    func reset() {
        pending.removeAll()
        position = 0
        output.removeAll()
        seq = 0
        chunksWritten = 0
        writeErrors = 0
        AudioChunkStore.reset()
    }

    func consume(_ sampleBuffer: CMSampleBuffer) {
        guard let fmt = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fmt),
              let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let d = asbdPtr.pointee
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0, d.mSampleRate > 0 else { return }
        var bytes = [UInt8](repeating: 0, count: length)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &bytes) == noErr else { return }

        let isFloat = d.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let isBigEndian = d.mFormatFlags & kAudioFormatFlagIsBigEndian != 0
        let nonInterleaved = d.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let bytesPerSample = Int(d.mBitsPerChannel) / 8
        guard (isFloat && bytesPerSample == 4) || (!isFloat && bytesPerSample == 2) else { return }
        // 非交錯格式只取第一個聲道（資料前段）
        let channels = nonInterleaved ? 1 : max(1, Int(d.mChannelsPerFrame))
        let frameStride = bytesPerSample * channels
        let frames = min(CMSampleBufferGetNumSamples(sampleBuffer), length / frameStride)
        guard frames > 0 else { return }

        pending.reserveCapacity(pending.count + frames)
        bytes.withUnsafeBytes { raw in
            for f in 0..<frames {
                var sum: Float = 0
                for c in 0..<channels {
                    let offset = f * frameStride + c * bytesPerSample
                    if isFloat {
                        var bits = raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                        if isBigEndian { bits = bits.byteSwapped }
                        sum += Float(bitPattern: bits)
                    } else {
                        var v = raw.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                        if isBigEndian { v = v.byteSwapped }
                        sum += Float(v) / 32768
                    }
                }
                pending.append(sum / Float(channels))
            }
        }
        resample(from: d.mSampleRate)
        flushChunks()
    }

    /// 降頻：每個輸出樣本取對應區間內輸入樣本的平均（兼做簡易抗混疊）。
    private func resample(from rate: Double) {
        let step = rate / AudioChunkStore.sampleRate
        while Int(position + step) < pending.count {
            let a = Int(position)
            let b = max(a + 1, Int(position + step))
            var s: Float = 0
            for i in a..<b { s += pending[i] }
            let v = max(-1, min(1, s / Float(b - a)))
            output.append(Int16((v * 32767).rounded()))
            position += step
        }
        let consumed = min(pending.count, Int(position))
        pending.removeFirst(consumed)
        position -= Double(consumed)
    }

    private func flushChunks() {
        let n = AudioChunkStore.chunkSamples
        while output.count >= n {
            let chunk = Array(output[0..<n])
            output.removeFirst(n)
            do {
                try AudioChunkStore.write(chunk, seq: seq)
                chunksWritten += 1
                DarwinCenter.shared.post(.audioReady)
            } catch {
                writeErrors += 1
                if writeErrors == 1 { DebugLog.log("live audio write failed: \(error.localizedDescription)") }
            }
            seq += 1
        }
    }
}
