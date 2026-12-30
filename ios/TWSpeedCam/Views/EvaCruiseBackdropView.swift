import SwiftUI

/// 新世紀福音戰士「初號機 EVA-01 TEST TYPE」高辨識度一般巡航背景。
/// 經典初號機配色：深機甲紫 (#230B44 / #7C3AED) × 螢光初號機綠 (#34F57A) × 肩甲橘 (#FB923C)。
/// 零方格設計：八角裝甲深度框 ＋ 慢速三軌同步波形 ＋ 左側真實 GPS 精度光條 ＋ 右側車速光條 ＋ 底部中央 MAGI 三核方塊。
struct EvaCruiseBackdropView: View {
    let speedKmh: Int
    let speedLimitKmh: Int?
    let gpsAccuracyMeters: Double?
    let isBarometerActive: Bool
    let hasOsmLimit: Bool
    let ringRadius: CGFloat

    private let evaGreen  = Color(red: 0.22, green: 0.96, blue: 0.48) // 初號機螢光綠
    private let evaPurple = Color(red: 0.62, green: 0.28, blue: 1.00) // 初號機機甲紫
    private let evaDeep   = Color(red: 0.14, green: 0.05, blue: 0.28) // 初號機裝甲深紫底
    private let evaOrange = Color(red: 0.99, green: 0.56, blue: 0.18) // 肩甲警示橘點綴

    private var gpsBarCount: Int {
        guard let acc = gpsAccuracyMeters, acc > 0 else { return 0 }
        if acc > 180 { return 0 }
        if acc > 90 { return 1 }
        if acc > 55 { return 2 }
        if acc > 38 { return 3 }
        if acc > 25 { return 4 }
        if acc > 18 { return 6 }
        if acc > 12 { return 7 }
        if acc > 8 { return 8 }
        if acc > 5 { return 9 }
        return 10
    }

    private var gpsFooterText: String {
        guard let acc = gpsAccuracyMeters, acc > 0 else { return "LOST" }
        if acc > 180 { return "LOST" }
        return "±\(Int(acc.rounded()))m"
    }

    private var speedBarCount: Int {
        let cap = Double(speedLimitKmh.map { max(60, Int(Double($0) * 1.15)) } ?? 120)
        let ratio = min(1.0, max(0.0, Double(speedKmh) / cap))
        return Int((ratio * 10.0).rounded())
    }

    var body: some View {
        ZStack {
            // 1. 初號機機甲深紫底色 ＋ 動態裝甲線條 ＋ 慢速三軌同步波形
            TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    let cx = size.width / 2
                    let cy = size.height * 0.50 // 與中央時速圓環 100% 同心對齊

                    // 濃郁初號機紫＋中心螢光綠光暈（在 OLED 實機上清楚呈現初號機機甲色調）
                    ctx.fill(
                        Path(CGRect(origin: .zero, size: size)),
                        with: .radialGradient(
                            Gradient(colors: [
                                evaGreen.opacity(0.20),
                                evaPurple.opacity(0.32),
                                evaDeep.opacity(0.92),
                                Color(red: 0.05, green: 0.02, blue: 0.11)
                            ]),
                            center: CGPoint(x: cx, y: cy),
                            startRadius: 12,
                            endRadius: max(size.width, size.height) * 0.68
                        )
                    )

                    // 四角初號機裝甲斜切透視線
                    var persp = Path()
                    persp.move(to: CGPoint(x: 0, y: 0)); persp.addLine(to: CGPoint(x: cx - ringRadius * 0.72, y: cy - ringRadius * 0.72))
                    persp.move(to: CGPoint(x: size.width, y: 0)); persp.addLine(to: CGPoint(x: cx + ringRadius * 0.72, y: cy - ringRadius * 0.72))
                    persp.move(to: CGPoint(x: 0, y: size.height)); persp.addLine(to: CGPoint(x: cx - ringRadius * 0.72, y: cy + ringRadius * 0.72))
                    persp.move(to: CGPoint(x: size.width, y: size.height)); persp.addLine(to: CGPoint(x: cx + ringRadius * 0.72, y: cy + ringRadius * 0.72))
                    ctx.stroke(persp, with: .color(evaPurple.opacity(0.45)), lineWidth: 1.3)

                    // 雙層初號機八角裝甲框架（緊密對應預覽圖比例）
                    let breath1 = 0.55 + 0.22 * sin(t * 0.85)
                    let breath2 = 0.45 + 0.20 * sin(t * 0.85 + 1.5)
                    ctx.stroke(makeOctagonPath(cx: cx, cy: cy, rx: size.width * 0.42, ry: min(size.height * 0.34, ringRadius * 1.92)), with: .color(evaPurple.opacity(breath1)), lineWidth: 1.8)
                    ctx.stroke(makeOctagonPath(cx: cx, cy: cy, rx: size.width * 0.34, ry: min(size.height * 0.27, ringRadius * 1.56)), with: .color(evaGreen.opacity(breath2)), lineWidth: 1.4)

                    // 雙向慢轉戰術刻度環（緊扣時速圓環外緣，與預覽圖同比例無黑洞空隙）
                    let rInner = ringRadius * 1.17
                    let rMid   = ringRadius * 1.34
                    let rOuter = ringRadius * 1.47
                    drawArcRing(ctx: ctx, center: CGPoint(x: cx, y: cy), radius: rMid, angleOffset: t * 0.10, segments: 6, color: evaGreen.opacity(0.75), lineWidth: 2.2)
                    drawArcRing(ctx: ctx, center: CGPoint(x: cx, y: cy), radius: rOuter, angleOffset: -t * 0.07, segments: 12, color: evaPurple.opacity(0.70), lineWidth: 1.5)
                    drawArcRing(ctx: ctx, center: CGPoint(x: cx, y: cy), radius: rInner, angleOffset: -t * 0.14, segments: 4, color: evaOrange.opacity(0.72), lineWidth: 1.8)

                    // 四角初號機橘色微裝甲括號
                    let m: CGFloat = 11
                    let arm: CGFloat = 18
                    var corners = Path()
                    corners.move(to: CGPoint(x: m, y: m + arm)); corners.addLine(to: CGPoint(x: m, y: m)); corners.addLine(to: CGPoint(x: m + arm, y: m))
                    corners.move(to: CGPoint(x: size.width - m - arm, y: m)); corners.addLine(to: CGPoint(x: size.width - m, y: m)); corners.addLine(to: CGPoint(x: size.width - m, y: m + arm))
                    corners.move(to: CGPoint(x: m, y: size.height - m - arm)); corners.addLine(to: CGPoint(x: m, y: size.height - m)); corners.addLine(to: CGPoint(x: m + arm, y: size.height - m))
                    corners.move(to: CGPoint(x: size.width - m - arm, y: size.height - m)); corners.addLine(to: CGPoint(x: size.width - m, y: size.height - m)); corners.addLine(to: CGPoint(x: size.width - m, y: size.height - m - arm))
                    ctx.stroke(corners, with: .color(evaOrange.opacity(0.82)), lineWidth: 2.2)

                    // 頂部慢速三軌同步率示波器（螢光綠 × 初號機紫 × 裝甲橘）
                    let waveBox = CGRect(x: 14, y: 26, width: size.width - 28, height: 48)
                    ctx.fill(Path(roundedRect: waveBox, cornerRadius: 8), with: .color(Color.black.opacity(0.52)))
                    ctx.stroke(Path(roundedRect: waveBox, cornerRadius: 8), with: .color(evaGreen.opacity(0.55)), lineWidth: 1.3)

                    var midLine = Path()
                    midLine.move(to: CGPoint(x: waveBox.minX, y: waveBox.midY))
                    midLine.addLine(to: CGPoint(x: waveBox.maxX, y: waveBox.midY))
                    ctx.stroke(midLine, with: .color(evaGreen.opacity(0.35)), lineWidth: 0.9)

                    drawSineWave(ctx: ctx, rect: waveBox, amp: 16, freq: 3.2, phase: t * 1.05, color: evaGreen, width: 2.4)
                    drawSineWave(ctx: ctx, rect: waveBox, amp: 13, freq: 2.2, phase: -t * 0.70, color: evaPurple, width: 2.0)
                    drawSineWave(ctx: ctx, rect: waveBox, amp: 8, freq: 4.2, phase: t * 0.50, color: evaOrange.opacity(0.85), width: 1.4)
                }
            }

            // 2. 頂部標籤、左右動態光條與底部中央 MAGI 三核方塊
            VStack(spacing: 0) {
                HStack {
                    Text("HARMONICS // SYNC")
                        .font(.system(size: 9, weight: .black, design: .monospaced))
                        .tracking(2)
                        .foregroundColor(evaGreen)
                    Spacer()
                    Text("UNIT-01 TEST TYPE")
                        .font(.system(size: 9, weight: .black, design: .monospaced))
                        .tracking(1.8)
                        .foregroundColor(evaOrange)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Spacer()

                HStack {
                    verticalLedBar(
                        title: "GPS",
                        footer: gpsFooterText,
                        activeCount: gpsBarCount,
                        accent: gpsBarCount == 0 ? .red : evaGreen,
                        topAccent: evaPurple
                    )
                    Spacer()
                    verticalLedBar(
                        title: "SPD",
                        footer: "\(speedKmh)K",
                        activeCount: speedBarCount,
                        accent: evaOrange,
                        topAccent: evaPurple
                    )
                }
                .padding(.horizontal, 12)

                Spacer()

                // 底部中央 MAGI 三核方塊（回到原本底部中央位置，填補左右圓鈕之間的留白）
                magiCoreTriad
                    .padding(.bottom, 16)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(evaPurple.opacity(0.65), lineWidth: 1.6))
        .allowsHitTesting(false)
    }

    // MARK: - Subviews

    private func verticalLedBar(title: String, footer: String, activeCount: Int, accent: Color, topAccent: Color) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 10, weight: .black, design: .monospaced))
                .tracking(1)
                .foregroundColor(accent)

            VStack(spacing: 3.5) {
                ForEach((0..<10).reversed(), id: \.self) { idx in
                    let isOn = idx < activeCount
                    let segColor: Color = (idx >= 8) ? topAccent : (idx >= 3 ? accent : evaGreen)
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(isOn ? segColor : Color.white.opacity(0.14))
                        .frame(width: 19, height: 5)
                }
            }
            .padding(4.5)
            .background(Color.black.opacity(0.58))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(accent.opacity(0.55), lineWidth: 1.2))
            .clipShape(RoundedRectangle(cornerRadius: 5))

            Text(footer)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundColor(Color(white: 0.80))
        }
    }

    private var magiCoreTriad: some View {
        VStack(spacing: 6) {
            magiBox("GPS", active: gpsAccuracyMeters != nil, color: evaGreen)
            HStack(spacing: 9) {
                magiBox("BARO", active: isBarometerActive, color: evaPurple)
                magiBox("OSM", active: hasOsmLimit, color: evaOrange)
            }
        }
    }

    private func magiBox(_ label: String, active: Bool, color: Color) -> some View {
        Text(label)
            .font(.system(size: 10, weight: .black, design: .monospaced))
            .tracking(1)
            .foregroundColor(active ? color : Color(white: 0.55))
            .frame(width: 54, height: 21)
            .background(active ? color.opacity(0.24) : Color.black.opacity(0.45))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(active ? color.opacity(0.88) : Color.white.opacity(0.22), lineWidth: 1.2)
            )
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    // MARK: - Vector Drawing Helpers

    private func makeOctagonPath(cx: CGFloat, cy: CGFloat, rx: CGFloat, ry: CGFloat) -> Path {
        let cutX = rx * 0.34
        let cutY = ry * 0.34
        var p = Path()
        p.move(to: CGPoint(x: cx - rx + cutX, y: cy - ry))
        p.addLine(to: CGPoint(x: cx + rx - cutX, y: cy - ry))
        p.addLine(to: CGPoint(x: cx + rx, y: cy - ry + cutY))
        p.addLine(to: CGPoint(x: cx + rx, y: cy + ry - cutY))
        p.addLine(to: CGPoint(x: cx + rx - cutX, y: cy + ry))
        p.addLine(to: CGPoint(x: cx - rx + cutX, y: cy + ry))
        p.addLine(to: CGPoint(x: cx - rx, y: cy + ry - cutY))
        p.addLine(to: CGPoint(x: cx - rx, y: cy - ry + cutY))
        p.closeSubpath()
        return p
    }

    private func drawArcRing(ctx: GraphicsContext, center: CGPoint, radius: CGFloat, angleOffset: Double, segments: Int, color: Color, lineWidth: CGFloat) {
        let step = (2.0 * Double.pi) / Double(segments)
        let span = step * 0.58
        for i in 0..<segments {
            let start = Angle(radians: angleOffset + Double(i) * step)
            let end = Angle(radians: angleOffset + Double(i) * step + span)
            var p = Path()
            p.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
            ctx.stroke(p, with: .color(color), lineWidth: lineWidth)
        }
    }

    private func drawSineWave(ctx: GraphicsContext, rect: CGRect, amp: CGFloat, freq: Double, phase: Double, color: Color, width: CGFloat) {
        var p = Path()
        let steps = 80
        for i in 0...steps {
            let frac = Double(i) / Double(steps)
            let x = rect.minX + CGFloat(frac) * rect.width
            let y = rect.midY + sin(frac * Double.pi * 2.0 * freq + phase) * amp
            if i == 0 { p.move(to: CGPoint(x: x, y: y)) }
            else { p.addLine(to: CGPoint(x: x, y: y)) }
        }
        ctx.stroke(p, with: .color(color), lineWidth: width)
    }
}
