import Nuke
import SwiftUI

@main
struct another_iptv_playerApp: App {
    init() {
        _ = AppDatabase.shared
        Self.configureImagePipeline()
    }

    private static func configureImagePipeline() {
        var config = ImagePipeline.Configuration.withDataCache(
            name: "com.mtahca.odinstream.images",
            sizeLimit: 250 * 1024 * 1024 // 250 MB disk cache
        )
        let memoryCache = ImageCache(costLimit: 128 * 1024 * 1024, countLimit: 400)
        config.imageCache = memoryCache
        config.isDecompressionEnabled = true
        ImagePipeline.shared = ImagePipeline(configuration: config)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.appDatabase, .shared)
        }
    }
}
