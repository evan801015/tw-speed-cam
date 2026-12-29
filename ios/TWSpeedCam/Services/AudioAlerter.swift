import AVFoundation
import Foundation

/// 管理系統級音訊壓低 (Audio Ducking)、合成提示音與中文 TTS 語音播報。
/// 播報前啟用 `.duckOthers` 平滑壓低 Spotify / Apple Music / YouTube 音量，
/// 播報最後一字結束「0 秒」立刻解除壓低並自動重試通知背景音樂恢復 100% 音量。
final class AudioAlerter: NSObject, AVSpeechSynthesizerDelegate {
    enum ToneKind {
        case click
        case soft
        case danger
        case pass
    }

    private let synthesizer = AVSpeechSynthesizer()
    private var tonePlayer: AVAudioPlayer?
    private var restoreWorkItem: DispatchWorkItem?
    private var failsafeWorkItem: DispatchWorkItem?
    private var pendingUtterances: Int = 0
    private var cachedWav: [ToneKind: Data] = [:]

    /// 由外部回報目前畫中畫 (PiP) 是否開啟；若 PiP 開啟中，播報完畢只解除 ducking 而保留 session 存活
    var isPiPActiveProvider: () -> Bool = { false }

    override init() {
        super.init()
        synthesizer.delegate = self
        cachedWav[.click] = Self.makeChimeWav(notes: [(660, 0.06, 0.25)])
        cachedWav[.soft] = Self.makeChimeWav(notes: [(880, 0.08, 0.28), (1174, 0.10, 0.25)])
        cachedWav[.danger] = Self.makeChimeWav(notes: [(1046, 0.08, 0.42), (0, 0.03, 0), (880, 0.08, 0.42), (0, 0.03, 0), (1046, 0.11, 0.45)])
        cachedWav[.pass] = Self.makeChimeWav(notes: [(784, 0.06, 0.26), (1318, 0.09, 0.28)])
    }

    /// 供 PiP 啟動時保持可混音的音訊工作階段（不會壓低或中斷背景音樂）
    func configureForPassivePiP() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playback,
                mode: .default,
                options: [.mixWithOthers, .allowBluetoothA2DP]
            )
            try session.setActive(true)
        } catch {}
    }

    func playTone(_ kind: ToneKind, enabled: Bool = true) {
        guard enabled else { return }
        restoreWorkItem?.cancel()
        activateDuckingSession()
        if let data = cachedWav[kind] {
            do {
                tonePlayer?.stop()
                tonePlayer = try AVAudioPlayer(data: data)
                tonePlayer?.volume = (kind == .danger) ? 0.95 : 0.72
                tonePlayer?.prepareToPlay()
                tonePlayer?.play()
            } catch {}
        }
        // 若後續沒有語音排隊，依提示音實際長度播完立刻恢復背景音樂音量
        if pendingUtterances == 0 {
            let exactDuration = (tonePlayer?.duration ?? 0.18) + 0.03
            scheduleRestoreAudio(delay: exactDuration)
        }
    }

    func speak(_ text: String, urgent: Bool = false, enabled: Bool = true) {
        guard enabled, !text.isEmpty else { return }
        restoreWorkItem?.cancel()
        failsafeWorkItem?.cancel()
        activateDuckingSession()

        if urgent && pendingUtterances > 0 {
            synthesizer.stopSpeaking(at: .immediate)
            pendingUtterances = 0
        }

        pendingUtterances += 1

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-TW")
        utterance.rate = urgent ? 0.59 : 0.56
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        utterance.preUtteranceDelay = 0.0
        utterance.postUtteranceDelay = 0.0
        synthesizer.speak(utterance)

        // 強制保底計時器：即使鎖屏背景漏收 didFinish，最晚在語音結束瞬間也一定強制恢復 Apple Music 音量
        let estimatedSec = min(4.5, max(1.0, Double(text.count) * 0.19) + 0.55)
        let guardItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.pendingUtterances = 0
            self.restoreBackgroundAudio(retryCount: 0)
        }
        failsafeWorkItem = guardItem
        DispatchQueue.main.asyncAfter(deadline: .now() + estimatedSec, execute: guardItem)
    }

    func stopAll() {
        restoreWorkItem?.cancel()
        failsafeWorkItem?.cancel()
        pendingUtterances = 0
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        tonePlayer?.stop()
        tonePlayer = nil
        restoreBackgroundAudio(retryCount: 0)
    }

    // MARK: - AVAudioSession Ducking Lifecycle

    private func activateDuckingSession() {
        restoreWorkItem?.cancel()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playback,
                mode: .voicePrompt,
                options: [.duckOthers, .allowBluetoothA2DP]
            )
            try session.setActive(true)
        } catch {}
    }

    private func scheduleRestoreAudio(delay: TimeInterval) {
        restoreWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, self.pendingUtterances == 0 else { return }
            self.restoreBackgroundAudio(retryCount: 0)
        }
        restoreWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func restoreBackgroundAudio(retryCount: Int = 0) {
        // 先釋放提示音播放器，避免 AVAudioPlayer 佔住音訊通道導致 setActive(false) 報 isBusy
        tonePlayer?.stop()
        tonePlayer = nil

        let session = AVAudioSession.sharedInstance()
        // 第一步：立刻將 category 從 .duckOthers 改回純 .mixWithOthers，第一時間移除壓低旗標
        try? session.setCategory(
            .playback,
            mode: .default,
            options: [.mixWithOthers, .allowBluetoothA2DP]
        )

        if isPiPActiveProvider() {
            // PiP 運行中：維持 session 存活但已解除 duckOthers，背景音樂立刻回升 100%
            try? session.setActive(true)
            return
        }

        // 第二步：通知 Apple Music / Spotify 立刻恢復原音量；若硬體緩衝剛釋放中報忙線，0.12s 後重試最多 3 次
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            if retryCount < 3 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    guard let self = self, self.pendingUtterances == 0 else { return }
                    self.restoreBackgroundAudio(retryCount: retryCount + 1)
                }
            }
        }
    }

    // MARK: - AVSpeechSynthesizerDelegate

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.pendingUtterances = max(0, self.pendingUtterances - 1)
            if self.pendingUtterances == 0 {
                self.failsafeWorkItem?.cancel()
                self.restoreWorkItem?.cancel()
                self.restoreBackgroundAudio(retryCount: 0)
            }
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.pendingUtterances = max(0, self.pendingUtterances - 1)
            if self.pendingUtterances == 0 {
                self.failsafeWorkItem?.cancel()
                self.restoreWorkItem?.cancel()
                self.restoreBackgroundAudio(retryCount: 0)
            }
        }
    }

    // MARK: - In-Memory PCM WAV Synthesizer

    private static func makeChimeWav(notes: [(freq: Double, duration: Double, amp: Double)]) -> Data {
        let sampleRate = 22050
        var samples: [Int16] = []

        for note in notes {
            let count = Int(Double(sampleRate) * note.duration)
            let fadeSamples = max(1, Int(Double(sampleRate) * 0.012))
            for i in 0..<count {
                if note.freq <= 0 {
                    samples.append(0)
                } else {
                    let t = Double(i) / Double(sampleRate)
                    let envIn = min(1.0, Double(i) / Double(fadeSamples))
                    let envOut = min(1.0, Double(count - i) / Double(fadeSamples))
                    let env = min(envIn, envOut)
                    let val = sin(2.0 * Double.pi * note.freq * t) * note.amp * env
                    let clamped = max(-1.0, min(1.0, val))
                    samples.append(Int16(clamped * Double(Int16.max)))
                }
            }
        }

        let dataSize = samples.count * 2
        var wav = Data()
        wav.append("RIFF".data(using: .ascii)!)
        wav.append(uint32LE(UInt32(36 + dataSize)))
        wav.append("WAVE".data(using: .ascii)!)
        wav.append("fmt ".data(using: .ascii)!)
        wav.append(uint32LE(16))
        wav.append(uint16LE(1)) // PCM
        wav.append(uint16LE(1)) // Mono
        wav.append(uint32LE(UInt32(sampleRate)))
        wav.append(uint32LE(UInt32(sampleRate * 2)))
        wav.append(uint16LE(2))
        wav.append(uint16LE(16))
        wav.append("data".data(using: .ascii)!)
        wav.append(uint32LE(UInt32(dataSize)))
        samples.withUnsafeBufferPointer { ptr in
            wav.append(UnsafeBufferPointer(start: UnsafeRawPointer(ptr.baseAddress!).assumingMemoryBound(to: UInt8.self), count: dataSize))
        }
        return wav
    }

    private static func uint16LE(_ v: UInt16) -> Data {
        var le = v.littleEndian
        return Data(bytes: &le, count: 2)
    }

    private static func uint32LE(_ v: UInt32) -> Data {
        var le = v.littleEndian
        return Data(bytes: &le, count: 4)
    }
}
