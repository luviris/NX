import Foundation

/// Stable queue target. No OAuth tokens or signed upload URLs are stored here.
struct GoogleDriveDestination: Codable, Hashable, Sendable {
    let bindingID: UUID
    let clientID: String
    let folderName: String
    var folderID: String?

    var displayFolder: String { folderName.isEmpty ? "我的云端硬盘" : folderName }
}

/// A single folder lookup/create per binding, client and trimmed folder name.
/// Only a complete, successful search with no matches permits a write.
@MainActor
final class DriveFolderResolver {
    typealias Transport = @MainActor (URLRequest) async throws -> (Int, Data)

    private final class Flight {
        let task: Task<String, Error>
        var waiters = Set<UUID>()
        init(_ task: Task<String, Error>) { self.task = task }
    }
    private var flights: [GoogleDriveDestination: Flight] = [:]

    enum Failure: LocalizedError {
        case lookup(status: Int? = nil), create(status: Int)

        var httpStatus: Int? {
            switch self {
            case .lookup(let status): return status
            case .create(let status): return status
            }
        }

        var errorDescription: String? {
            switch self {
            case .lookup: return "无法核实云盘目录，已停止创建。请检查网络和目录后重试。"
            case .create: return "无法确认云盘目录是否已创建，请检查云盘后重试。"
            }
        }
    }

    func resolve(_ target: GoogleDriveDestination, cachedID: String,
                 send: @escaping Transport) async throws -> String {
        try Task.checkCancellation()
        if let pinned = target.folderID { return pinned }
        let flight: Flight
        if let existing = flights[target] {
            flight = existing
        } else {
            flight = Flight(Task { @MainActor in
                try await Self.lookup(name: target.folderName, cachedID: cachedID, send: send)
            })
            flights[target] = flight
        }
        let waiter = UUID()
        flight.waiters.insert(waiter)
        defer { release(waiter, target: target) }
        return try await withTaskCancellationHandler {
            let result = await flight.task.result
            try Task.checkCancellation()
            return try result.get()
        } onCancel: {
            Task { @MainActor in self.release(waiter, target: target) }
        }
    }

    private func release(_ waiter: UUID, target: GoogleDriveDestination) {
        guard let flight = flights[target], flight.waiters.remove(waiter) != nil,
              flight.waiters.isEmpty else { return }
        flights.removeValue(forKey: target)
        flight.task.cancel()
    }

    private struct Folder: Decodable { let id: String; let trashed: Bool? }
    private struct Page: Decodable {
        let files: [Folder]
        let incompleteSearch: Bool?
        let nextPageToken: String?
    }

    private static func lookup(name: String, cachedID: String, send: Transport) async throws -> String {
        guard let endpoint = URL(string: "https://www.googleapis.com/drive/v3/files") else {
            throw Failure.lookup()
        }
        let decoder = JSONDecoder()
        try Task.checkCancellation()
        if !cachedID.isEmpty {
            let url = endpoint.appendingPathComponent(cachedID).appending(queryItems: [
                URLQueryItem(name: "fields", value: "id,trashed")
            ])
            let (status, data) = try await send(URLRequest(url: url))
            if status != 404 {
                guard status == 200, let folder = try? decoder.decode(Folder.self, from: data),
                      folder.id == cachedID, let trashed = folder.trashed else { throw Failure.lookup(status: status) }
                if !trashed { return folder.id }
            }
        }
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let mime = "application/vnd.google-apps.folder"
        let query = "name='\(escaped)' and 'root' in parents and mimeType='\(mime)' and trashed=false"
        var seen = Set<String>()
        var token: String?
        repeat {
            try Task.checkCancellation()
            guard seen.count < 10, seen.insert(token ?? "").inserted else { throw Failure.lookup() }
            var args = [URLQueryItem(name: "q", value: query),
                        URLQueryItem(name: "fields", value: "nextPageToken,incompleteSearch,files(id)"),
                        URLQueryItem(name: "pageSize", value: "100")]
            if let token { args.append(URLQueryItem(name: "pageToken", value: token)) }
            let (status, data) = try await send(URLRequest(url: endpoint.appending(queryItems: args)))
            guard status == 200, let page = try? decoder.decode(Page.self, from: data),
                  page.incompleteSearch != true else { throw Failure.lookup(status: status) }
            if let first = page.files.first {
                guard !first.id.isEmpty else { throw Failure.lookup() }
                return first.id
            }
            token = page.nextPageToken
        } while token?.isEmpty == false

        try Task.checkCancellation()
        var create = URLRequest(url: endpoint.appending(queryItems: [URLQueryItem(name: "fields", value: "id")]))
        create.httpMethod = "POST"
        create.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        create.httpBody = try JSONEncoder().encode(["name": name, "mimeType": mime])
        let (status, data) = try await send(create)
        guard [200, 201].contains(status), let folder = try? decoder.decode(Folder.self, from: data),
              !folder.id.isEmpty else { throw Failure.create(status: status) }
        return folder.id
    }
}
