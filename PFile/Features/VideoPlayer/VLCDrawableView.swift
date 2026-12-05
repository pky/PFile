import UIKit

/// VLC の vout スレッドが CATransaction をコミットすると、このビューのレイアウトがメインスレッド外で呼ばれることがある。
final class VLCDrawableView: UIView {
    override func layoutSubviews() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.setNeedsLayout()
            }
            return
        }
        super.layoutSubviews()
    }
}
