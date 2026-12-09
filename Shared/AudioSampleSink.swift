import CoreMedia

/// 預留：直播語音翻譯的音訊入口。
/// 第二階段的實作候選：
///  A) 擴充程式內直接餵給 Apple Speech（需實測 50 MB 記憶體上限）
///  B) 轉成 16 kHz 單聲道 PCM，經 App Group 環狀緩衝區交給主 App 辨識
protocol AudioSampleSink: AnyObject {
    func consume(_ sampleBuffer: CMSampleBuffer)
}
