import AVFoundation
import Foundation

/// 管理系統級音訊壓低 (Audio Ducking)、合成提示音與中文 TTS 語音播報。
/// 播報前啟用 `.duckOthers` 平滑壓低 Spotify / Apple Music / YouTube 音量，
/// 播報結束後自動恢復背景音樂音量，絕不中斷播放。
final class AudioAlerter: NSObject, AVSpeechSynthesizerDelegate {
    enum ToneKind {
        case click
        case soft
        case danger
    }

    private let synthesizer = AVSpeechSynthesizer()
    private var tonePlayer: AVAudioPlayer?
    private var restoreWorkItem: DispatchWorkItem?
    private var cachedWav: [ToneKind: Data] = [:]

    /// 由外部回報目前畫中畫 (PiP) 是否開啟；若 PiP 開啟中，播報完畢只解除 ducking 而保留 session 存活
    var isPiPActiveProvider: () -> Bool = { false }

    override init() {
        super.init()
        synthesizer.delegate = self
        cachedWav[.click] = Self.makeChimeWav(notes: [(660, 0.07, 0.25)])
        cachedWav[.soft] = Self.makeChimeWav(notes: [(880, 0.11, 0.28), (1174, 0.14, 0.25)])
        cachedWav[.danger] = Self.makeChimeWav(notes: [(1046, 0.10, 0.42), (0, 0.04, 0), (880, 0.10, 0.42), (0, 0.04, 0), (1046, 0.15, 0.45)])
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
        } catch {
            // 靜默忽略，避免影響背景流程
        }
    }

    func playTone(_ kind: ToneKind, enabled: Bool = true) {
        guard enabled else { return }
        activateDuckingSession()
        if let data = cachedWav[kind] {
            do {
                tonePlayer = try AVAudioPlayer(data: data)
                tonePlayer?.volume = (kind == .danger) ? 0.95 : 0.7
                tonePlayer?.prepareToPlay()
                tonePlayer?.play()
            } catch {}
        }
        // 若後續沒有接著講語音，在提示音播完後自動恢復音樂音量
        if !synthesizer.isSpeaking {
            scheduleRestoreAudio(delay: 0.55)
        }
    }

    func speak(_ text: String, urgent: Bool = false, enabled: Bool = true) {
        guard enabled, !text.isEmpty else { return }
        restoreWorkItem?.cancel()
        activateDuckingSession()

        if urgent && synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-TW")
        utterance.rate = urgent ? 0.54 : 0.51
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        utterance.postUtteranceDelay = 0.08
        synthesizer.speak(utterance)
    }

    func stopAll() {
        restoreWorkItem?.cancel()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        tonePlayer?.stop()
        restoreBackgroundAudio()
    }

    // MARK: - AVAudioSession Ducking Lifecycle

    private func activateDuckingSession() {
        restoreWorkItem?.cancel()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playback,
                mode: .voicePrompt,
                options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers, .allowBluetoothA2DP]
            )
            try session.setActive(true)
        } catch {}
    }

    private func scheduleRestoreAudio(delay: TimeInterval) {
        restoreWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.restoreBackgroundAudio()
        }
        restoreWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func restoreBackgroundAudio() {
        let session = AVAudioSession.sharedInstance()
        do {
            if isPiPActiveProvider() {
                // PiP 運行中：解除 duckOthers 改為純 mixWithOthers，音樂恢復 100% 且 PiP 不關閉
                try session.setCategory(
                    .playback,
                    mode: .default,
                    options: [.mixWithOthers, .allowBluetoothA2DP]
                )
                try session.setActive(true)
            } else {
                // 一般背景／前景：通知系統讓 Spotify / Apple Music / Podcast 平滑恢復原音量
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            }
        } catch {}
    }

    // MARK: - AVSpeechSynthesizerDelegate

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        if !synthesizer.isSpeaking {
            scheduleRestoreAudio(delay: 0.25)
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        if !synthesizer.isSpeaking {
            scheduleRestoreAudio(delay: 0.2)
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
