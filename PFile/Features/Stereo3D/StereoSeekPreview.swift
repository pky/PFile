#if !targetEnvironment(simulator)
import AVFoundation
import Observation

@MainActor
@Observable
final class StereoSeekPreview {
    private(set) var image: CGImage?
    private(set) var failed = false
    let dataSource: SMBByteRangeDataSource?
    private let loader: SMBResourceLoaderDelegate?
    private let generator: AVAssetImageGenerator
    private var pendingTime: CMTime?
    private var generationTask: Task<Void, Never>?
    private var selection = 0

    init(asset: AVAsset, dataSource: SMBByteRangeDataSource? = nil, loader: SMBResourceLoaderDelegate? = nil) {
        self.dataSource = dataSource
        self.loader = loader
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .zero
    }

    convenience init?(dataSource: SMBByteRangeDataSource, contentType: String, ownerID: String) {
        guard let url = URL(string: "\(SMBResourceLoaderDelegate.scheme)://preview/stream") else { return nil }
        let asset = AVURLAsset(url: url)
        let loader = SMBResourceLoaderDelegate(
            dataSource: dataSource, contentType: contentType, ownerID: ownerID, mediaID: ownerID
        ) { _ in }
        asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "jp.pky.pfile.stereo-preview"))
        self.init(asset: asset, dataSource: dataSource, loader: loader)
    }

    func request(seconds: Double?) {
        guard let seconds else {
            selection += 1
            pendingTime = nil
            image = nil
            failed = false
            // 確定直後の本編の読み込みと帯域を取り合わないように、取得中の画像も取り消す。
            generator.cancelAllCGImageGeneration()
            return
        }
        pendingTime = CMTime(seconds: seconds, preferredTimescale: 600)
        if generationTask == nil { generateNext() }
    }

    private func generateNext() {
        guard let time = pendingTime else { return }
        pendingTime = nil
        let currentSelection = selection
        generationTask = Task { [weak self, generator] in
            guard !Task.isCancelled else { return }
            let frame = try? await generator.image(at: time).image
            guard let self, !Task.isCancelled else { return }
            generationTask = nil
            // ドラッグ中は途中の画像も表示し、前回の選択の結果だけを破棄する。
            if currentSelection == selection {
                image = frame
                failed = frame == nil
            }
            generateNext()
        }
    }

    func stop() {
        request(seconds: nil)
        generationTask?.cancel()
        generationTask = nil
        // 写真ライブラリのアセットは本編と共有し、本編の終了時に読み込みを取り消す。
        if let loader, let asset = generator.asset as? AVURLAsset {
            loader.cancelAllLoadingRequests()
            asset.resourceLoader.setDelegate(nil, queue: nil)
            asset.cancelLoading()
        }
    }
}
#endif
