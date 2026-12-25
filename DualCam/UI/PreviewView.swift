import AVFoundation
import SwiftUI
import UIKit

/// 预览画面：默认单摄原色场景由原生硬件 AVCaptureVideoPreviewLayer 直接上屏（零 CI 拷贝）；
/// 双摄画中画 / 分屏 / 滤镜合成时回落到 CameraManager 的 AVSampleBufferDisplayLayer。
/// 两层叠放在同一 bounds 内通过 isHidden 原子切换，SwiftUI 网格/小窗/液态玻璃始终在上层。
final class PreviewUIView: UIView {
    private var hosted: CALayer?
    private var nativeHosted: CALayer?
    weak var camera: CameraManager?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        clipsToBounds = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attach(_ l: CALayer) {
        guard hosted !== l else { return }
        // 独立创建的图层 contentsScale 默认是 1，会按「点」而不是「像素」渲染，画面发软
        l.contentsScale = traitCollection.displayScale
        l.removeFromSuperlayer()
        layer.addSublayer(l)
        hosted = l
        setNeedsLayout()
    }

    func attachNative(_ l: CALayer) {
        if nativeHosted !== l {
            l.contentsScale = traitCollection.displayScale
            l.removeFromSuperlayer()
            if let h = hosted {
                layer.insertSublayer(l, above: h)
            } else {
                layer.addSublayer(l)
            }
            nativeHosted = l
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hosted?.frame = bounds
        nativeHosted?.frame = bounds
        CATransaction.commit()
        // LaunchPerf v46: feed exact on-screen physical pixel size to preview renderer.
        let scale = window?.screen.nativeScale ?? traitCollection.displayScale
        camera?.updatePreviewDisplayPixelSize(CGSize(width: bounds.width * scale, height: bounds.height * scale))
    }
}

struct PreviewRepresentable: UIViewRepresentable {
    @EnvironmentObject private var cam: CameraManager

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.camera = cam
        view.attach(cam.displayLayer)
        view.attachNative(cam.nativePreviewLayer)
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.camera = cam
        uiView.attach(cam.displayLayer)
        uiView.attachNative(cam.nativePreviewLayer)
    }
}
