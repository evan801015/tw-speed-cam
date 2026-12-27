import SwiftUI

/// 新世紀福音戰士 (EVA / NERV MAGI) 風格背景警戒／警告圖式。
/// - `isDanger == false`：黃色蜂巢（交錯填入「警戒」、⚠ 三角驚嘆號、雙層六角框與戰術半透明格）＋左右直式「警／戒」慢速呼吸閃爍
/// - `isDanger == true`：紅色蜂巢（交錯填入「警告」、⚠ 三角驚嘆號、EMERGENCY 標語與實心戰術格）＋左右直式「警／告」急促閃爍
struct EvaAlertBackdropView: View {
    let isDanger: Bool
    @State private var pulse: Bool = false

    private var accentColor: Color {
        isDanger
            ? Color(red: 1.0, green: 0.16, blue: 0.16)
            : Color(red: 0.98, green: 0.80, blue: 0.08)
    }

    private var topChar: String { "警" }
    private var botChar: String { isDanger ? "告" : "戒" }
    private var cellZhWord: String { isDanger ? "警告" : "警戒" }
    private var cellEnWord: String { isDanger ? "DANGER" : "CAUTION" }
    private var topEnLabel: String { isDanger ? "WARNING // OVERSPEED" : "CAUTION // ENFORCEMENT" }
    private var botEnLabel: String { isDanger ? "EMERGENCY // SLOW DOWN" : "ALERT // CAMERA AHEAD" }

    var body: some View {
        ZStack {
            // 1. EVA 戰術蜂巢六角網格（交錯內含「警戒/警告」字樣、⚠ 三角圖示、雙層六角框與實心填充）
            Canvas { ctx, size in
                let r: CGFloat = 28
                let dx = r * 1.5
                let dy = r * sqrt(3)
                let fillOpacity: Double = isDanger ? 0.16 : 0.12
                let strokeOpacity: Double = isDanger ? 0.36 : 0.30

                var col = 0
                var x: CGFloat = -r
                while x < size.width + r {
                    let yOffset: CGFloat = (col % 2 == 0) ? 0 : dy / 2
                    var row = 0
                    var y: CGFloat = -dy + yOffset
                    while y < size.height + dy {
                        let center = CGPoint(x: x, y: y)
                        let outerHex = makeHexPath(center: center, radius: r * 0.92)
                        let pattern = abs(col * 3 + row * 5) % 5

                        switch pattern {
                        case 0:
                            // 半透明實心格 ＋ 中央「警戒／警告」明體字
                            ctx.fill(outerHex, with: .color(accentColor.opacity(fillOpacity)))
                            ctx.stroke(outerHex, with: .color(accentColor.opacity(strokeOpacity)), lineWidth: 1.2)
                            let label = Text(cellZhWord)
                                .font(.system(size: 13, weight: .black, design: .serif))
                                .foregroundColor(accentColor.opacity(0.62))
                            ctx.draw(label, at: center, anchor: .center)

                        case 1:
                            // 雙層六角框 ＋ 中央 EVA 三角驚嘆號圖示
                            ctx.stroke(outerHex, with: .color(accentColor.opacity(strokeOpacity)), lineWidth: 1.2)
                            let innerHex = makeHexPath(center: center, radius: r * 0.74)
                            ctx.stroke(innerHex, with: .color(accentColor.opacity(strokeOpacity * 0.65)), lineWidth: 0.9)
                            let tri = makeTrianglePath(center: CGPoint(x: x, y: y + 1), size: 17)
                            ctx.stroke(tri, with: .color(accentColor.opacity(0.68)), lineWidth: 1.4)
                            let bang = Text("!")
                                .font(.system(size: 11, weight: .black, design: .monospaced))
                                .foregroundColor(accentColor.opacity(0.75))
                            ctx.draw(bang, at: CGPoint(x: x, y: y + 2), anchor: .center)

                        case 2:
                            // 戰術微型英文標語格（CAUTION / DANGER）＋ 上下橫線
                            ctx.fill(outerHex, with: .color(accentColor.opacity(fillOpacity * 0.55)))
                            ctx.stroke(outerHex, with: .color(accentColor.opacity(strokeOpacity)), lineWidth: 1.1)
                            var barTop = Path()
                            barTop.move(to: CGPoint(x: x - 12, y: y - 7))
                            barTop.addLine(to: CGPoint(x: x + 12, y: y - 7))
                            barTop.move(to: CGPoint(x: x - 12, y: y + 7))
                            barTop.addLine(to: CGPoint(x: x + 12, y: y + 7))
                            ctx.stroke(barTop, with: .color(accentColor.opacity(0.45)), lineWidth: 1.0)
                            let enTxt = Text(cellEnWord)
                                .font(.system(size: 7.5, weight: .black, design: .monospaced))
                                .foregroundColor(accentColor.opacity(0.62))
                            ctx.draw(enTxt, at: center, anchor: .center)

                        case 3:
                            // 強化實心光暈戰術格（營造 NERV 螢幕深淺層次）
                            ctx.fill(outerHex, with: .color(accentColor.opacity(fillOpacity * 1.15)))
                            ctx.stroke(outerHex, with: .color(accentColor.opacity(strokeOpacity * 1.1)), lineWidth: 1.3)
                            let innerHex = makeHexPath(center: center, radius: r * 0.56)
                            ctx.stroke(innerHex, with: .color(accentColor.opacity(0.35)), lineWidth: 1.0)

                        default:
                            // 留白線框格（避免過度雜亂）
                            ctx.stroke(outerHex, with: .color(accentColor.opacity(strokeOpacity * 0.8)), lineWidth: 1.0)
                        }

                        y += dy
                        row += 1
                    }
                    x += dx
                    col += 1
                }
            }

            // 2. 上下斜紋帶 ＋ 左右直式「警／戒」或「警／告」（完全避開中央時速表圓環）
            VStack(spacing: 0) {
                evaStripeBand(text: topEnLabel, textBelow: true)
                Spacer()
                HStack {
                    verticalEvaStamp
                    Spacer()
                    verticalEvaStamp
                }
                .padding(.horizontal, 12)
                Spacer()
                evaStripeBand(text: botEnLabel, textBelow: false)
            }
            .padding(.vertical, 6)
        }
        .opacity(pulse ? (isDanger ? 0.96 : 0.88) : (isDanger ? 0.28 : 0.24))
        .onAppear { startPulse() }
        .onChange(of: isDanger) { _ in startPulse() }
        .allowsHitTesting(false)
    }

    private func makeHexPath(center: CGPoint, radius: CGFloat) -> Path {
        var hex = Path()
        for i in 0..<6 {
            let angle = CGFloat(i) * .pi / 3.0
            let pt = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
            if i == 0 { hex.move(to: pt) } else { hex.addLine(to: pt) }
        }
        hex.closeSubpath()
        return hex
    }

    private func makeTrianglePath(center: CGPoint, size: CGFloat) -> Path {
        let h = size * 0.866
        var p = Path()
        p.move(to: CGPoint(x: center.x, y: center.y - h * 0.62))
        p.addLine(to: CGPoint(x: center.x + size * 0.52, y: center.y + h * 0.42))
        p.addLine(to: CGPoint(x: center.x - size * 0.52, y: center.y + h * 0.42))
        p.closeSubpath()
        return p
    }

    private var verticalEvaStamp: some View {
        VStack(spacing: 6) {
            Rectangle()
                .fill(accentColor.opacity(0.75))
                .frame(width: 24, height: 2.5)
            Text(topChar)
                .font(.system(size: 32, weight: .black, design: .serif))
                .foregroundColor(accentColor.opacity(0.92))
            Text(botChar)
                .font(.system(size: 32, weight: .black, design: .serif))
                .foregroundColor(accentColor.opacity(0.92))
            Rectangle()
                .fill(accentColor.opacity(0.75))
                .frame(width: 24, height: 2.5)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 5)
        .background(Color.black.opacity(0.45))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(accentColor.opacity(0.55), lineWidth: 1.3)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func startPulse() {
        pulse = false
        withAnimation(.easeInOut(duration: isDanger ? 0.65 : 1.75).repeatForever(autoreverses: true)) {
            pulse = true
        }
    }

    private func evaStripeBand(text: String, textBelow: Bool) -> some View {
        VStack(spacing: 3) {
            if !textBelow {
                Text(text)
                    .font(.system(size: 10, weight: .black, design: .monospaced))
                    .tracking(2.5)
                    .foregroundColor(accentColor.opacity(0.92))
            }
            Canvas { ctx, size in
                let stripeW: CGFloat = 14
                var x: CGFloat = -size.height
                while x < size.width + size.height {
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: size.height))
                    p.addLine(to: CGPoint(x: x + stripeW * 0.65, y: size.height))
                    p.addLine(to: CGPoint(x: x + size.height + stripeW * 0.65, y: 0))
                    p.addLine(to: CGPoint(x: x + size.height, y: 0))
                    p.closeSubpath()
                    ctx.fill(p, with: .color(accentColor.opacity(0.62)))
                    x += stripeW * 1.45
                }
            }
            .frame(height: 10)
            .clipped()
            if textBelow {
                Text(text)
                    .font(.system(size: 10, weight: .black, design: .monospaced))
                    .tracking(2.5)
                    .foregroundColor(accentColor.opacity(0.92))
            }
        }
    }
}
