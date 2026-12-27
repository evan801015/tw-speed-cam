import AVFoundation
import SwiftUI
import UIKit

/// 將 AVSampleBufferDisplayLayer 掛載進畫面樹中，讓系統 AVPictureInPictureController 可以隨時啟動浮動車速視窗。
struct PiPHostView: UIViewRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> LayerHostUIView {
        let view = LayerHostUIView()
        view.attach(displayLayer)
        return view
    }

    func updateUIView(_ uiView: LayerHostUIView, context: Context) {}

    final class LayerHostUIView: UIView {
        private var hostedLayer: AVSampleBufferDisplayLayer?

        func attach(_ layerToHost: AVSampleBufferDisplayLayer) {
            hostedLayer?.removeFromSuperlayer()
            hostedLayer = layerToHost
            layer.addSublayer(layerToHost)
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            hostedLayer?.frame = bounds
        }
    }
}
