import Foundation
import CryptoKit

/// One instance per reader session. Delayed callbacks keep their own instance after an account change.
@MainActor
final class ReaderProgress {
    struct Mark: Equatable, Codable {
        let key: String
        let offset: Double
    }

    private var marks = [Mark]()
    private var save: (([Mark]) -> Void)?

    func attach(_ records: [Mark], save: @escaping ([Mark]) -> Void) {
        marks = Array(records.prefix(64))
        self.save = save
    }

    func detach() {
        save = nil
        marks.removeAll()
    }

    nonisolated static func digest(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }

    private func movieKey(_ url: URL) -> String {
        // Never retain the media address or a temporary query parameter.
        let path = url.isFileURL ? url.lastPathComponent : (url.host ?? "") + url.path
        return "v." + Self.digest(path)
    }

    private func put(_ offset: Double?, for key: String) {
        let old = marks.first { $0.key == key }
        guard old?.offset != offset else { return }
        marks.removeAll { $0.key == key }
        if let offset {
            marks.insert(Mark(key: key, offset: offset), at: 0)
            if marks.count > 64 { marks.removeLast() }
        }
        save?(marks)
    }

    private func canResume(_ seconds: Double, duration: Double) -> Bool {
        seconds >= 1 && seconds < duration - min(3, duration * 0.1)
    }

    private func movieKey(_ url: URL, media: ReaderPost.Media?) -> String {
        if let id = media?.mediaID { return "v." + Self.digest("media:" + id) }
        return movieKey(media?.movieURL ?? url)
    }

    func movieTime(_ url: URL, duration: Double, media: ReaderPost.Media? = nil) -> Double {
        let key = movieKey(url, media: media)
        // Older versions saved the selected MP4 path. Migrate once, including alternate bitrates.
        if let media, !marks.contains(where: { $0.key == key }) {
            let paths = Set(([url] + media.variants.map(\.url)).map(movieKey))
            if let old = marks.first(where: { paths.contains($0.key) }) {
                marks.removeAll { paths.contains($0.key) }
                put(old.offset, for: key)
            }
        }
        guard duration.isFinite, duration > 0,
              let seconds = marks.first(where: { $0.key == key })?.offset,
              canResume(seconds, duration: duration) else { return 0 }
        return seconds
    }

    func rememberMovie(_ url: URL, seconds: Double, duration: Double, media: ReaderPost.Media? = nil) {
        guard duration.isFinite, duration > 0, seconds.isFinite, seconds >= 0 else { return }
        put(canResume(seconds, duration: duration) ? seconds : nil, for: movieKey(url, media: media))
    }
}
