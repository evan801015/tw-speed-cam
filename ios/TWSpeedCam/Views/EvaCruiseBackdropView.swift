import SwiftUI

/// 新世紀福音戰士「初號機插入栓 (EVA-01 Entry Plug)」一般巡航背景。
/// 零方格設計：透視八角深環 ＋ 雙向慢轉刻度 ＋ 慢速三軌同步率波形 ＋ 左側即時 GPS 訊號光條 ＋ 右側即時車速光條 ＋ 底部 MAGI 三核模組。
struct EvaCruiseBackdropView: View {
    let speedKmh: Int
    let speedLimitKmh: Int?
    let gpsAccuracyMeters: Double?
    let isBarometerActive: Bool
    let hasOsmLimit: Bool

    private let emerald = Color(red: 0.06, green: 0.72, blue: 0.50)
    private let mint = Color(red: 0.20, green: 0.83, blue: 0.60)
    private let violet = Color(red: 0.66, green: 0.33, blue: 0.97)
    private let sky = Color(red: 0.22, green: 0.74, blue: 0.97)

    /// 將 GPS 精度轉換成 0~10 格（±5m 以內滿 10 格，±50m 以上 2 格）
    private var gpsBarCount: Int {
        guard let acc = gpsAccuracyMeters, acc > 0 else { return 6 }
        if acc <= 6 { return 10 }
        if acc <= 10 { return 9 }
        if acc <= 15 { return 8 }
        if acc <= 22 { return 7 }
        if acc <= 35 { return 5 }
        return 3
    }

    /// 將目前車速轉換成 0~10 格（有速限時以速限*1.15為滿格，否則以 120 km/h 為滿格）
    private var speedBarCount: Int {
        let cap = Double(speedLimitKmh.map { max(60, Int(Double($0) * 1.15)) } ?? 120)
        let ratio = min(1.0, max(0.0, Double(speedKmh) / cap))
        return Int((ratio * 10.0).rounded())
    }

    var body: some View {
        ZStack {
            // 1. 透視深度背景、八角插入栓深環、雙向慢轉刻度與慢速三軌同步率波形
            TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    let cx = size.width / 2
                    let cy = size.height / 2

                    // 柔光漸層
                    let glowRect = CGRect(origin: .zero, size: size)
                    ctx.fill(
                        Path(glowRect),
                        with: .radialGradient(
                            Gradient(colors: [
                                emerald.opacity(0.14),
                                violet.opacity(0.13),
                                Color.clear
                            ]),
                            center: CGPoint(x: cx, y: cy),
                            startRadius: 10,
                            endRadius: max(size.width, size.height) * 0.62
                        )
                    )

                    // 四角放射透視線（取代方格）
                    var persp = Path()
                    persp.move(to: CGPoint(x: 0, y: 0)); persp.addLine(to: CGPoint(x: cx - 48, y: cy - 54))
                    persp.move(to: CGPoint(x: size.width, y: 0)); persp.addLine(to: CGPoint(x: cx + 48, y: cy - 54))
                    persp.move(to: CGPoint(x: 0, y: size.height)); persp.addLine(to: CGPoint(x: cx - 48, y: cy + 54))
                    persp.move(to: CGPoint(x: size.width, y: size.height)); persp.addLine(to: CGPoint(x: cx + 48, y: cy + 54))
                    ctx.stroke(persp, with: .color(violet.opacity(0.22)), lineWidth: 1.0)

                    // 透視八角深環（緩慢呼吸）
                    let breath1 = 0.25 + 0.22 * sin(t * 0.9)
                    let breath2 = 0.22 + 0.18 * sin(t * 0.9 + 1.6)
                    ctx.stroke(makeOctagonPath(cx: cx, cy: cy, rx: size.width * 0.40, ry: size.height * 0.34), with: .color(violet.opacity(breath1)), lineWidth: 1.2)
                    ctx.stroke(makeOctagonPath(cx: cx, cy: cy, rx: size.width * 0.31, ry: size.height * 0.26), with: .color(emerald.opacity(breath2)), lineWidth: 1.0)

                    // 雙向慢轉戰術刻度環
                    let rOuter = min(size.width, size.height) * 0.36
                    let rInner = min(size.width, size.height) * 0.30
                    drawArcRing(ctx: ctx, center: CGPoint(x: cx, y: cy), radius: rOuter, angleOffset: t * 0.12, segments: 6, color: emerald.opacity(0.42), lineWidth: 1.4)
                    drawArcRing(ctx: ctx, center: CGPoint(x: cx, y: cy), radius: rOuter + 9, angleOffset: -t * 0.08, segments: 12, color: violet.opacity(0.36), lineWidth: 1.0)
                    drawArcRing(ctx: ctx, center: CGPoint(x: cx, y: cy), radius: rInner, angleOffset: -t * 0.16, segments: 4, color: sky.opacity(0.42), lineWidth: 1.4)

                    // 頂部慢速三軌同步率示波波形（放在頂部波形盒範圍內）
                    let waveBox = CGRect(x: 12, y: 20, width: size.width - 24, height: 42)
                    ctx.fill(Path(roundedRect: waveBox, cornerRadius: 8), with: .color(Color.black.opacity(0.36)))
                    ctx.stroke(Path(roundedRect: waveBox, cornerRadius: 8), with: .color(emerald.opacity(0.28)), lineWidth: 1.0)

                    var midLine = Path()
                    midLine.move(to: CGPoint(x: waveBox.minX, y: waveBox.midY))
                    midLine.addLine(to: CGPoint(x: waveBox.maxX, y: waveBox.midY))
                    ctx.stroke(midLine, with: .color(emerald.opacity(0.22)), lineWidth: 0.8)

                    drawSineWave(ctx: ctx, rect: waveBox, amp: 14, freq: 3.4, phase: t * 1.15, color: mint.opacity(0.92), width: 1.9)
                    drawSineWave(ctx: ctx, rect: waveBox, amp: 11, freq: 2.3, phase: -t * 0.75, color: violet.opacity(0.85), width: 1.5)
                    drawSineWave(ctx: ctx, rect: waveBox, amp: 7, freq: 4.5, phase: t * 0.55, color: sky.opacity(0.65), width: 1.1)
                }
            }

            // 2. 頂部標籤、左右動態光條與底部 MAGI 三核心
            VStack {
                HStack {
                    Text("HARMONICS // SYNC")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .tracking(2)
                        .foregroundColor(mint.opacity(0.9))
                    Spacer()
                    Text("EVA-01")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .tracking(2)
                        .foregroundColor(violet.opacity(0.9))
                }
                .padding(.horizontal, 14)
                .padding(.top, 5)

                Spacer()

                HStack {
                    verticalLedBar(
                        title: "GPS",
                        footer: gpsAccuracyMeters.map { "±\(Int($0.rounded()))m" } ?? "WAIT",
                        activeCount: gpsBarCount,
                        accent: mint,
                        topAccent: violet
                    )
                    Spacer()
                    verticalLedBar(
                        title: "SPD",
                        footer: "\(speedKmh)K",
                        activeCount: speedBarCount,
                        accent: sky,
                        topAccent: violet
                    )
                }
                .padding(.horizontal, 10)

                Spacer()

                // 底部中央 MAGI 三核狀態模組（位於左右兩顆圓鈕中間）
                magiCoreTriad
                    .padding(.bottom, 16)
            }
        }
        .background(Color(red: 0.02, green: 0.03, blue: 0.07).opacity(0.75))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(violet.opacity(0.28), lineWidth: 1.1))
        .allowsHitTesting(false)
    }

    // MARK: - Subviews

    private func verticalLedBar(title: String, footer: String, activeCount: Int, accent: Color, topAccent: Color) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 7.5, weight: .black, design: .monospaced))
                .tracking(1)
                .foregroundColor(accent)

            VStack(spacing: 3) {
                ForEach((0..<10).reversed(), id: \.self) { idx in
                    let isOn = idx < activeCount
                    let segColor: Color = (idx >= 8) ? topAccent : (idx >= 3 ? accent : emerald)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(isOn ? segColor : Color.white.opacity(0.10))
                        .frame(width: 16, height: 4)
                }
            }
            .padding(4)
            .background(Color.black.opacity(0.45))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(accent.opacity(0.32), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 5))

            Text(footer)
                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                .foregroundColor(Color(white: 0.65))
        }
    }

    private var magiCoreTriad: some View {
        VStack(spacing: 4) {
            magiChip("GPS", active: gpsAccuracyMeters != nil, color: mint)
            HStack(spacing: 6) {
                magiChip("BARO", active: isBarometerActive, color: violet)
                magiChip("OSM", active: hasOsmLimit, color: sky)
            }
        }
    }

    private func magiChip(_ label: String, active: Bool, color: Color) -> some View {
        Text(label)
            .font(.system(size: 7.5, weight: .black, design: .monospaced))
            .tracking(1)
            .foregroundColor(active ? color : Color(white: 0.45))
            .frame(width: 42, height: 15)
            .background(active ? color.opacity(0.20) : Color.black.opacity(0.35))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(active ? color.opacity(0.75) : Color.white.opacity(0.15), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 3))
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
