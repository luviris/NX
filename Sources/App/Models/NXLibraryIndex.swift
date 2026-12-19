import Foundation

struct NXTile: Identifiable {
    let post: HistoryItem
    let clip: NXClip?
    var id: String { post.id.uuidString + "/" + (clip?.id ?? "post") }
    var cover: URL? {
        let raw = clip?.poster ?? post.mediaThumbURLs.first ?? ""
        return raw.isEmpty ? nil : URL(string: raw)
    }
    var originals: [URL] {
        guard clip == nil else { return [] }
        return post.mediaThumbURLs.compactMap { raw -> URL? in
            guard var c = URLComponents(string: raw), c.host == "pbs.twimg.com", c.path.hasPrefix("/media/") else { return nil }
            var params = c.queryItems ?? []
            params.removeAll { $0.name == "name" }
            params.append(URLQueryItem(name:"name",value:"orig"))
            c.queryItems = params
            return c.url
        }
    }
    var caption: String {
        if let clip {
            if clip.completed { return "已看完" }
            if clip.resume > 0 { return "续播 " + String(format:"%d:%02d",Int(clip.resume)/60,Int(clip.resume)%60) }
            return clip.duration > 0 ? String(format:"%d:%02d",Int(clip.duration)/60,Int(clip.duration)%60) : "视频"
        }
        if post.isGif { return "GIF" }
        if post.isVideo { return "回原帖" }
        return "\(post.mediaThumbURLs.count) 图"
    }
}

/// One cached result per displayed library. Byte progress and selection
/// changes do not alter the grid. Only the saved tab consults transfers.
final class NXLibraryIndex {
    struct Key: Equatable {
        let owner: UUID
        let revision: UInt64
        let tab: String
        let query: String
        let minimum: Int
        let newest: Bool
        let savedRevision: UInt64
    }
    private var key: Key?
    private var cached: [NXTile] = []

    func tiles(for key: Key, history: [HistoryItem], playing: Bool = false,
               savedURLs: () -> Set<String>) -> [NXTile] {
        // The full-screen player can write progress every eight seconds.
        // Apply the latest revision once when the grid becomes visible again.
        if self.key == key || (playing && self.key?.owner == key.owner) { return cached }
        let tab = key.tab, query = key.query, minimum = key.minimum, newest = key.newest
        let saved = tab == "已保存" ? savedURLs() : []
        var rows: [NXTile] = []
        for item in history where !item.mediaThumbURLs.isEmpty || item.isVideo || item.isGif {
            if !query.isEmpty {
                let search = [item.authorName, item.authorHandle, item.title, item.subtitle].joined(separator: " ")
                if !search.localizedCaseInsensitiveContains(query) { continue }
            }
            var entries = item.clips?.map { NXTile(post: item,clip: $0) } ?? []
            if entries.isEmpty { entries.append(NXTile(post:item,clip:nil)) }
            else if let photos = item.attachedPhotos, !photos.isEmpty {
                var images = item
                images.isVideo = false
                images.isGif = false
                images.mediaThumbURLs = photos
                images.clips = nil
                entries.append(NXTile(post:images,clip:nil))
            }
            for row in entries {
                if minimum > 0 && (row.clip?.duration ?? 0) < Double(minimum) { continue }
                switch tab {
                case "未看完": if (row.clip?.resume ?? 0) == 0 { continue }
                case "已看完": if row.clip?.completed != true { continue }
                case "视频": if !row.post.isVideo || row.post.isGif { continue }
                case "GIF": if !item.isGif { continue }
                case "图片": if row.originals.isEmpty { continue }
                case "已保存":
                    guard let clip = row.clip, saved.contains(clip.stream) || saved.contains(clip.download) else { continue }
                default: break
                }
                rows.append(row)
            }
        }
        rows.sort {
            let a = $0.clip?.playedAt ?? $0.post.visitedAt
            let b = $1.clip?.playedAt ?? $1.post.visitedAt
            return newest ? a > b : a < b
        }
        self.key = key
        cached = rows
        return rows
    }
}
