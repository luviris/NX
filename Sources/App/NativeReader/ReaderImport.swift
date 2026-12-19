import Foundation

/// Offline text records. IDs are namespaced, so a file cannot overwrite sample posts.
struct ReaderImport: Codable, Sendable {
    let id: String
    let name: String
    let handle: String
    let text: String
    let publishedAt: Date

    var post: ReaderPost {
        ReaderPost(id: "file:" + id, author: .init(name: name, handle: handle),
                   publishedAt: publishedAt, text: text)
    }

    enum Failure: LocalizedError {
        case size, format, duplicate

        var errorDescription: String? {
            switch self {
            case .size: return "单个文件和本地导入内容总量各限 2 MB，最多保留 2,000 条帖子。"
            case .format: return "请选择非空的 JSON 数组，核对每条帖子的字段和日期格式。"
            case .duplicate: return "帖子 ID 重复，未修改已有内容。"
            }
        }
    }

    static func read(_ url: URL) async throws -> [Self] {
        try await Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            return try decode(file.read(upToCount: limit + 1) ?? Data())
        }.value
    }

    static let limit = 2 * 1024 * 1024

    static func decode(_ data: Data) throws -> [Self] {
        guard data.count <= limit else { throw Failure.size }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let rows = try? decoder.decode([Self].self, from: data), !rows.isEmpty else { throw Failure.format }
        guard rows.count <= 2000 else { throw Failure.size }
        var ids = Set<String>()
        for item in rows {
            let fields = [item.id, item.name, item.handle, item.text]
            guard !fields.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  item.id.utf8.count <= 128, item.name.count <= 80, item.handle.count <= 64,
                  item.text.count <= 10000 else { throw Failure.format }
            guard ids.insert(item.id).inserted else { throw Failure.duplicate }
        }
        return rows
    }
}
