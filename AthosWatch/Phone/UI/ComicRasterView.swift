import SwiftUI
import UIKit

/// 复盘页展示用：直接显示已经生成好的缓存 JPEG（服务已校验落盘），
/// 避免每次切到复盘 Tab 都重新布局 1080×1440 的向量漫画页。
struct ComicRasterView: View {

    let imageURL: URL
    let comic: DailyComic
    /// 外部刷新标记：强制重新生成同指纹图片后递增，驱动重新解码（review R08）。
    var reloadToken: Int = 0

    @State private var image: UIImage?
    @State private var failed = false
    @State private var retryToken = 0

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(ComicLayout.width / ComicLayout.height, contentMode: .fit)
            } else if failed {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(0.55))
                    .aspectRatio(ComicLayout.width / ComicLayout.height, contentMode: .fit)
                    .overlay {
                        VStack(spacing: 10) {
                            Image(systemName: "photo.badge.exclamationmark")
                                .font(.system(size: 26, weight: .semibold))
                                .foregroundStyle(Theme.pending)
                            Text("漫画图片加载失败")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                            Text("缓存图可能已损坏，可点重试重新解码。")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Button("重试") {
                                failed = false
                                retryToken &+= 1
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(16)
                    }
            } else {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(0.55))
                    .aspectRatio(ComicLayout.width / ComicLayout.height, contentMode: .fit)
                    .overlay(ProgressView())
            }
        }
        .task(id: "\(imageURL.path)|\(reloadToken)|\(retryToken)") {
            await load()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ComicAccessibilityText.make(for: comic))
    }

    private func load() async {
        if let cached = ComicImageCache.shared.cachedImage(for: imageURL) {
            image = cached
            failed = false
            return
        }
        let loaded = await ComicImageCache.shared.loadImage(for: imageURL)
        guard !Task.isCancelled else { return }
        if let loaded {
            image = loaded
            failed = false
        } else {
            image = nil
            failed = true
            ComicImageCache.shared.removeImage(for: imageURL)
        }
    }
}

/// 复盘成图的内存解码缓存：后台读盘并强制解码，主线程只拿现成 `UIImage`。
@MainActor
final class ComicImageCache {

    static let shared = ComicImageCache()

    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: (id: UUID, task: Task<UIImage?, Never>)] = [:]

    private init() {
        cache.countLimit = 6
        cache.totalCostLimit = 72 * 1024 * 1024
    }

    func cachedImage(for url: URL) -> UIImage? {
        cache.object(forKey: url.path as NSString)
    }

    /// 淘汰某张图的解码缓存（重新生成/解码失败时调用，review R08）。
    func removeImage(for url: URL) {
        cache.removeObject(forKey: url.path as NSString)
        inFlight[url.path]?.task.cancel()
        inFlight[url.path] = nil
    }

    func loadImage(for url: URL) async -> UIImage? {
        if let cached = cachedImage(for: url) { return cached }
        let key = url.path
        if let existing = inFlight[key] { return await existing.task.value }
        let token = UUID()
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = try? Data(contentsOf: url),
                  let decoded = UIImage(data: data) else { return nil }
            // 在后台完成位图解码，避免主线程第一次绘制时卡一下。
            return decoded.preparingForDisplay() ?? decoded
        }
        inFlight[key] = (token, task)
        let image = await task.value
        if inFlight[key]?.id == token { inFlight[key] = nil }
        if Task.isCancelled || task.isCancelled { return nil }
        if let image {
            let pixels = image.size.width * image.size.height * image.scale * image.scale
            cache.setObject(image, forKey: key as NSString, cost: Int(max(1, pixels * 4)))
        }
        return image
    }
}
