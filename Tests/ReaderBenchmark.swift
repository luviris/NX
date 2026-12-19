import Foundation
@main struct ReaderBench {
    @MainActor static func main() async throws {
        let url = URL(fileURLWithPath: "build/\(UUID().uuidString)-bench.sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        var first = [Double](), pages = [Double](), resume = [Double](), search = [Double]()
        func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
        for i in 0...20 {
            let account = "trial-\(i)"
            let t1 = now()
            let samples = ReaderSamples(delay: 0)
            let reader = ReaderStore(source: samples, account: account, database: try ReaderDatabase(url: url))
            await reader.start()
            let t2 = now()
            while reader.timeline.next != nil && reader.timeline.failure == nil { await reader.more() }
            precondition(reader.timeline.entries.count == 1024)
            let t3 = now()
            let restored = ReaderStore(source: ReaderSamples(delay: 0), account: account, database: try ReaderDatabase(url: url))
            let t4 = now()
            precondition(restored.timeline.entries.count == 1024)
            let hits = restored.search("手记")
            let t5 = now()
            precondition(hits.count == 1000)
            if i > 0 {
                first.append(t2 - t1)
                pages.append(t3 - t2)
                resume.append(t4 - t3)
                search.append(t5 - t4)
            }
        }
        func stats(_ label: String, _ list: [Double]) {
            let values = list.sorted()
            print(label, String(format: "median %.2f, p95 %.2f ms",(values[9]+values[10])/2,values[18]))
        }
        stats("first", first)
        stats("pages", pages)
        stats("restored", resume)
        stats("search", search)
    }
}
