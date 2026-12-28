import Photos
import SwiftUI

/// What the sidebar can show.
enum LibrarySection: Hashable {
    case all, videos, favorites, raw
    case album(String)
}

struct Album: Identifiable, Hashable {
    let id: String
    let title: String
}

@Observable
final class PhotoLibrary: NSObject {
    private(set) var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    private(set) var albums: [Album] = []
    private(set) var assets = PHFetchResult<PHAsset>()
    var section = LibrarySection.all { didSet { if section != oldValue { reload() } } }

    @ObservationIgnored private var isObserving = false
    @ObservationIgnored let images = PHCachingImageManager()

    var isReadable: Bool { status == .authorized || status == .limited }

    func start() async {
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        guard isReadable, !isObserving else { return }
        isObserving = true
        PHPhotoLibrary.shared().register(self)
        reload()
    }

    private func reload() {
        guard isReadable else { return }
        var found: [Album] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { collection, _, _ in
            found.append(Album(id: collection.localIdentifier, title: collection.localizedTitle ?? ""))
        }
        albums = found.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let videos = "mediaType == \(PHAssetMediaType.video.rawValue)", photos = "(mediaType == \(PHAssetMediaType.image.rawValue) OR \(videos))"
        options.predicate = NSPredicate(format: photos)
        switch section {
        case .all: assets = PHAsset.fetchAssets(with: options)
        case .videos:
            options.predicate = NSPredicate(format: videos)
            assets = PHAsset.fetchAssets(with: options)
        case .favorites:
            options.predicate = NSPredicate(format: photos + " AND favorite == YES")
            assets = PHAsset.fetchAssets(with: options)
        case .raw:
            if let collection = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumRAW, options: nil).firstObject {
                assets = PHAsset.fetchAssets(in: collection, options: options)
            } else { assets = PHFetchResult() }
        case .album(let id):
            if let collection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
                assets = PHAsset.fetchAssets(in: collection, options: options)
            } else { section = .all }
        }
    }

    func thumbnail(for asset: PHAsset, size: CGSize, deliver: @escaping (CGImage) -> Void) -> PHImageRequestID {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return images.requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { image, _ in
            // Opportunistic delivery arrives on the main thread.
            #if os(macOS)
            guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            #else
            guard let cg = image?.cgImage ?? image?.preparingForDisplay()?.cgImage else { return }
            #endif
            deliver(cg)
        }
    }
}

extension PhotoLibrary: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in self.reload() }
    }
}
