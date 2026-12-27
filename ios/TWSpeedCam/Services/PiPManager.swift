import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import UIKit

/// 利用 AVSampleBufferDisplayLayer + AVPictureInPictureController
/// 將即時車速、路層與前方測速倒數繪製成浮動畫中畫 (PiP) 小視窗，
/// 讓你在開啟 Google Maps / Apple Maps 導航時仍可在螢幕角落即時查看車速與警示。
final class PiPManager: NSObject, ObservableObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    @Published private(set) var isPiPActive: Bool = false
    @Published private(set) var isPiPPossible: Bool = false

    let displayLayer = AVSampleBufferDisplayLayer()
    private var pipController: AVPictureInPictureController?
    private var renderTimer: Timer?
    private var latestSnapshot: PiPDisplayState = .empty
    private var frameTick: Int = 0

    struct PiPDisplayState {
        var speedKmh: Int
        var modeBadge: String
        var alertTitle: String?
        var alertDistanceM: Int?
        var speedLimit: Int?
        var isOverspeed: Bool
        var isElevatedMode: Bool

        static let empty = PiPDisplayState(
            speedKmh: 0,
            modeBadge: "自動｜平面",
            alertTitle: nil,
            alertDistanceM: nil,
            speedLimit: nil,
            isOverspeed: false,
            isElevatedMode: false
        )
    }

    override init() {
        super.init()
        displayLayer.videoGravity = .resizeAspect
        setupPiPController()
    }

    private func setupPiPController() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        // 關閉「上滑返回桌面自動跳出 PiP」：僅在手動點擊「浮動PiP」按鈕時才開啟
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        // 隱藏影音播放器的快轉 10 秒／倒退 10 秒與進度條
        controller.requiresLinearPlayback = true
        self.pipController = controller
        self.isPiPPossible = true
    }

    func updateState(_ newState: PiPDisplayState) {
        latestSnapshot = newState
        if isPiPActive {
            enqueueCurrentFrame()
        }
    }

    func togglePiP(audioAlerter: AudioAlerter) {
        guard let controller = pipController else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else {
            audioAlerter.configureForPassivePiP()
            displayLayer.flush()
            enqueueCurrentFrame()
            startRenderLoop()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self.enqueueCurrentFrame()
                controller.startPictureInPicture()
            }
        }
    }

    func stopPiP() {
        pipController?.stopPictureInPicture()
        stopRenderLoop()
    }

    private func startRenderLoop() {
        stopRenderLoop()
        renderTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.enqueueCurrentFrame()
        }
    }

    private func stopRenderLoop() {
        renderTimer?.invalidate()
        renderTimer = nil
    }

    private func enqueueCurrentFrame() {
        frameTick += 1
        if displayLayer.status == .failed {
            displayLayer.flush()
        }
        guard let pixelBuffer = renderPixelBuffer(state: latestSnapshot, tick: frameTick),
              let sampleBuffer = createSampleBuffer(from: pixelBuffer) else {
            return
        }
        if #available(iOS 17.0, *) {
            displayLayer.sampleBufferRenderer.enqueue(sampleBuffer)
        } else {
            displayLayer.enqueue(sampleBuffer)
        }
    }

    // MARK: - CoreGraphics 繪製 360x150 車用高對比 EVA 畫中畫影格

    private func renderPixelBuffer(state: PiPDisplayState, tick: Int) -> CVPixelBuffer? {
        let width = 360
        let height = 150
        // 關鍵修正：實機 iOS 的 PiP 跨行程畫面合成必須啟用 IOSurface，否則會顯示全黑！
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        guard status == kCVReturnSuccess, let pixelBuffer = pb else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        UIGraphicsPushContext(ctx)
        // 翻轉為標準 UIKit 座標系（原點在左上）
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        let hasAlert = (state.alertTitle != nil)
        let isDanger = state.isOverspeed
        // 黃色慢閃（每 1 秒切一次明暗），紅色快閃（每 0.5 秒切一次明暗）
        let isBrightPhase = isDanger ? (tick % 2 == 0) : ((tick / 2) % 2 == 0)
        let evaAccent = isDanger
            ? UIColor(red: 1.0, green: 0.18, blue: 0.18, alpha: 1.0)
            : UIColor(red: 0.98, green: 0.80, blue: 0.08, alpha: 1.0)

        // 1. 背景色（超速深紅／接近警示深琥珀／正常初號機機甲紫黑）
        let bgColor: UIColor
        if isDanger {
            bgColor = UIColor(red: isBrightPhase ? 0.36 : 0.24, green: 0.04, blue: 0.07, alpha: 1.0)
        } else if hasAlert {
            bgColor = UIColor(red: isBrightPhase ? 0.22 : 0.14, green: isBrightPhase ? 0.15 : 0.10, blue: 0.03, alpha: 1.0)
        } else {
            bgColor = UIColor(red: 0.12, green: 0.05, blue: 0.24, alpha: 1.0)
        }
        bgColor.setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: width, height: height))

        // 待機狀態加上初號機螢光綠上飾條＋機甲紫邊框
        if !hasAlert {
            UIColor(red: 0.24, green: 0.96, blue: 0.45, alpha: 0.9).setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: width, height: 4))
            UIColor(red: 0.68, green: 0.34, blue: 1.0, alpha: 0.8).setStroke()
            let border = UIBezierPath(rect: CGRect(x: 1, y: 1, width: width - 2, height: height - 2))
            border.lineWidth = 2
            border.stroke()
        }

        // 2. 接近執法點時：繪製微六角蜂巢底紋 ＋ 最左側 EVA 警戒／警告圖示欄
        if hasAlert {
            let hexAlpha: CGFloat = isBrightPhase ? 0.22 : 0.10
            evaAccent.withAlphaComponent(hexAlpha).setStroke()
            let r: CGFloat = 18
            let dx = r * 1.5
            let dy = r * sqrt(3)
            var col = 0
            var gx: CGFloat = 52
            while gx < CGFloat(width) + r {
                let yOff: CGFloat = (col % 2 == 0) ? 0 : dy / 2
                var gy: CGFloat = -dy + yOff
                while gy < CGFloat(height) + dy {
                    let hexPath = UIBezierPath()
                    for i in 0..<6 {
                        let a = CGFloat(i) * .pi / 3.0
                        let pt = CGPoint(x: gx + r * 0.9 * cos(a), y: gy + r * 0.9 * sin(a))
                        if i == 0 { hexPath.move(to: pt) } else { hexPath.addLine(to: pt) }
                    }
                    hexPath.close()
                    hexPath.lineWidth = 1.0
                    hexPath.stroke()
                    gy += dy
                }
                gx += dx
                col += 1
            }

            // 最左側斜條紋警戒邊條 (x: 0..9)
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: 0, width: 9, height: height))
            evaAccent.withAlphaComponent(isBrightPhase ? 0.9 : 0.45).setFill()
            var sy: CGFloat = -20
            while sy < CGFloat(height) + 20 {
                let stripe = UIBezierPath()
                stripe.move(to: CGPoint(x: 0, y: sy))
                stripe.addLine(to: CGPoint(x: 9, y: sy - 7))
                stripe.addLine(to: CGPoint(x: 9, y: sy + 1))
                stripe.addLine(to: CGPoint(x: 0, y: sy + 8))
                stripe.close()
                stripe.fill()
                sy += 15
            }
            ctx.restoreGState()

            // 左側 EVA 直式戰術框 (x: 13..52, y: 12..138)：三角驚嘆號 ＋ 直式「警／戒」或「警／告」
            let stampRect = CGRect(x: 13, y: 12, width: 39, height: 126)
            UIColor.black.withAlphaComponent(0.48).setFill()
            UIBezierPath(roundedRect: stampRect, cornerRadius: 6).fill()
            evaAccent.withAlphaComponent(isBrightPhase ? 0.92 : 0.45).setStroke()
            let stampBorder = UIBezierPath(roundedRect: stampRect, cornerRadius: 6)
            stampBorder.lineWidth = 1.6
            stampBorder.stroke()

            // 頂部三角驚嘆號圖示
            let triPath = UIBezierPath()
            triPath.move(to: CGPoint(x: stampRect.midX, y: 20))
            triPath.addLine(to: CGPoint(x: stampRect.midX + 11, y: 39))
            triPath.addLine(to: CGPoint(x: stampRect.midX - 11, y: 39))
            triPath.close()
            evaAccent.withAlphaComponent(0.22).setFill()
            triPath.fill()
            evaAccent.withAlphaComponent(isBrightPhase ? 0.95 : 0.6).setStroke()
            triPath.lineWidth = 1.6
            triPath.stroke()

            let bang = "!" as NSString
            let bangAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 12, weight: .black),
                .foregroundColor: evaAccent
            ]
            let bangSize = bang.size(withAttributes: bangAttrs)
            bang.draw(at: CGPoint(x: stampRect.midX - bangSize.width / 2, y: 24), withAttributes: bangAttrs)

            // 橫隔線
            evaAccent.withAlphaComponent(0.7).setFill()
            UIRectFill(CGRect(x: 20, y: 45, width: 25, height: 2))

            // 直式「警」＋「戒／告」
            let c1 = "警" as NSString
            let c2 = (isDanger ? "告" : "戒") as NSString
            let serifDesc = UIFont.systemFont(ofSize: 24, weight: .black).fontDescriptor.withDesign(.serif)
            let zhFont = serifDesc.map { UIFont(descriptor: $0, size: 24) } ?? UIFont.systemFont(ofSize: 24, weight: .black)
            let zhAttrs: [NSAttributedString.Key: Any] = [
                .font: zhFont,
                .foregroundColor: evaAccent.withAlphaComponent(isBrightPhase ? 1.0 : 0.65)
            ]
            let s1 = c1.size(withAttributes: zhAttrs)
            c1.draw(at: CGPoint(x: stampRect.midX - s1.width / 2, y: 52), withAttributes: zhAttrs)
            let s2 = c2.size(withAttributes: zhAttrs)
            c2.draw(at: CGPoint(x: stampRect.midX - s2.width / 2, y: 84), withAttributes: zhAttrs)

            // 底部小英文標籤
            let miniEn = (isDanger ? "WARN" : "CAUT") as NSString
            let miniAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 8.5, weight: .black),
                .foregroundColor: evaAccent.withAlphaComponent(0.85)
            ]
            let miniSize = miniEn.size(withAttributes: miniAttrs)
            miniEn.draw(at: CGPoint(x: stampRect.midX - miniSize.width / 2, y: 120), withAttributes: miniAttrs)
        }

        // 3. 中左側：大字體即時車速（有警報時右移閃開左側 EVA 圖示欄）
        let speedZoneMinX: CGFloat = hasAlert ? 56 : 10
        let speedZoneWidth: CGFloat = hasAlert ? 116 : 160
        let speedFontSize: CGFloat = hasAlert ? 56 : 70
        let speedStr = "\(state.speedKmh)" as NSString
        let speedColor: UIColor = isDanger
            ? UIColor(red: 1.0, green: 0.35, blue: 0.35, alpha: 1.0)
            : (hasAlert ? UIColor(red: 0.99, green: 0.85, blue: 0.22, alpha: 1.0) : .white)
        let speedAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: speedFontSize, weight: .black),
            .foregroundColor: speedColor
        ]
        let speedSize = speedStr.size(withAttributes: speedAttrs)
        speedStr.draw(at: CGPoint(x: speedZoneMinX + (speedZoneWidth - speedSize.width) / 2, y: hasAlert ? 24 : 18), withAttributes: speedAttrs)

        let unitStr = "KM/H" as NSString
        let unitAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .bold),
            .foregroundColor: UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1.0)
        ]
        let unitSize = unitStr.size(withAttributes: unitAttrs)
        unitStr.draw(at: CGPoint(x: speedZoneMinX + (speedZoneWidth - unitSize.width) / 2, y: hasAlert ? 88 : 96), withAttributes: unitAttrs)

        let modeStr = state.modeBadge as NSString
        let modeColor: UIColor = state.isElevatedMode
            ? UIColor(red: 0.99, green: 0.75, blue: 0.14, alpha: 1.0)
            : UIColor(red: 0.20, green: 0.83, blue: 0.60, alpha: 1.0)
        let modeAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .bold),
            .foregroundColor: modeColor
        ]
        let modeSize = modeStr.size(withAttributes: modeAttrs)
        modeStr.draw(at: CGPoint(x: speedZoneMinX + (speedZoneWidth - modeSize.width) / 2, y: 116), withAttributes: modeAttrs)

        // 分隔線
        UIColor(white: 1.0, alpha: 0.18).setFill()
        UIRectFill(CGRect(x: 176, y: 16, width: 1.5, height: 118))

        // 4. 右側：執法警報或安全狀態
        if let alertTitle = state.alertTitle {
            // 台灣紅框速限牌
            let signRect = CGRect(x: 190, y: 18, width: 62, height: 62)
            UIColor.white.setFill()
            UIBezierPath(ovalIn: signRect).fill()
            let ringColor: UIColor = state.speedLimit != nil ? UIColor(red: 0.86, green: 0.15, blue: 0.15, alpha: 1.0) : UIColor(red: 0.66, green: 0.33, blue: 0.97, alpha: 1.0)
            ringColor.setStroke()
            let ringPath = UIBezierPath(ovalIn: signRect.insetBy(dx: 3.5, dy: 3.5))
            ringPath.lineWidth = 6.5
            ringPath.stroke()

            let signText = (state.speedLimit != nil ? "\(state.speedLimit!)" : "科技") as NSString
            let signFont = UIFont.monospacedDigitSystemFont(ofSize: state.speedLimit != nil ? 23 : 16, weight: .black)
            let sSize = signText.size(withAttributes: [.font: signFont])
            signText.draw(
                at: CGPoint(x: signRect.midX - sSize.width / 2, y: signRect.midY - sSize.height / 2),
                withAttributes: [.font: signFont, .foregroundColor: UIColor.black]
            )

            // 距離倒數
            let distStr = "\(state.alertDistanceM ?? 0)m" as NSString
            distStr.draw(at: CGPoint(x: 262, y: 22), withAttributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 27, weight: .black),
                .foregroundColor: UIColor.white
            ])

            let titleNS = alertTitle as NSString
            titleNS.draw(at: CGPoint(x: 262, y: 56), withAttributes: [
                .font: UIFont.systemFont(ofSize: 14, weight: .bold),
                .foregroundColor: evaAccent
            ])

            let statusMsg = (isDanger ? "⚠ 已超速請減速！" : "前方執法注意") as NSString
            statusMsg.draw(at: CGPoint(x: 190, y: 102), withAttributes: [
                .font: UIFont.systemFont(ofSize: 16, weight: .heavy),
                .foregroundColor: isDanger ? UIColor(red: 1.0, green: 0.42, blue: 0.42, alpha: 1.0) : UIColor(white: 0.92, alpha: 1.0)
            ])
        } else {
            if let roadLim = state.speedLimit {
                let signRect = CGRect(x: 200, y: 24, width: 58, height: 58)
                UIColor.white.setFill()
                UIBezierPath(ovalIn: signRect).fill()
                UIColor(red: 0.86, green: 0.15, blue: 0.15, alpha: 1.0).setStroke()
                let ringPath = UIBezierPath(ovalIn: signRect.insetBy(dx: 3, dy: 3))
                ringPath.lineWidth = 6
                ringPath.stroke()

                let limText = "\(roadLim)" as NSString
                let limFont = UIFont.monospacedDigitSystemFont(ofSize: 22, weight: .black)
                let lSize = limText.size(withAttributes: [.font: limFont])
                limText.draw(
                    at: CGPoint(x: signRect.midX - lSize.width / 2, y: signRect.midY - lSize.height / 2),
                    withAttributes: [.font: limFont, .foregroundColor: UIColor.black]
                )

                let tag = (state.isOverspeed ? "超過路段速限" : "目前路段速限") as NSString
                tag.draw(at: CGPoint(x: 200, y: 94), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 14, weight: .bold),
                    .foregroundColor: state.isOverspeed ? UIColor(red: 1.0, green: 0.4, blue: 0.4, alpha: 1.0) : UIColor(white: 0.82, alpha: 1.0)
                ])
            } else {
                let safeTitle = "監控中" as NSString
                safeTitle.draw(at: CGPoint(x: 204, y: 46), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 22, weight: .heavy),
                    .foregroundColor: UIColor(red: 0.20, green: 0.83, blue: 0.60, alpha: 1.0)
                ])
                let safeSub = "前方無測速執法" as NSString
                safeSub.draw(at: CGPoint(x: 204, y: 82), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 15, weight: .medium),
                    .foregroundColor: UIColor(white: 0.72, alpha: 1.0)
                ])
            }
        }

        UIGraphicsPopContext()
        return pixelBuffer
    }

    private func createSampleBuffer(from pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var formatDesc: CMVideoFormatDescription?
        let status1 = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDesc
        )
        guard status1 == noErr, let format = formatDesc else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 2),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let status2 = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard status2 == noErr, let sb = sampleBuffer else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sb
    }

    // MARK: - AVPictureInPictureControllerDelegate

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async {
            self.isPiPActive = true
            self.startRenderLoop()
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async {
            self.isPiPActive = false
            self.stopRenderLoop()
        }
    }

    // MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {}

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        // 回傳有限短區間並搭配 requiresLinearPlayback = true，隱藏快轉倒退與進度拉條
        CMTimeRange(start: .zero, duration: CMTime(seconds: 1, preferredTimescale: 1))
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        enqueueCurrentFrame()
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}
