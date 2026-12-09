import CoreMedia

/// 預留：直播語音翻譯的語音辨識介面（第一階段不實作）。
/// 候選實作：
///  - AppleSpeechRecognizer：SFSpeechRecognizer(locale: ko-KR) + requiresOnDeviceRecognition
///  - iOS 26+：SpeechAnalyzer / SpeechTranscriber
/// 辨識結果以 SourceSegment(mode: .live) 送進 TranslationCoordinator。
protocol SpeechRecognizerEngine: AnyObject {
    var onFinalText: ((String, Date) -> Void)? { get set }
    func start() throws
    func feed(_ buffer: CMSampleBuffer)
    func stop()
}
