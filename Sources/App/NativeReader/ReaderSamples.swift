import Foundation

/// Fictional content. No account store, file download, or network dependency.
actor ReaderSamples: ReaderSource {
    nonisolated let posts: [String: ReaderPost]
    nonisolated let order: [String]
    nonisolated let parents: [String: String]
    private let replies: [String: [ReaderPost]]
    private let delay: UInt64
    private var failNextPage = false

    init(now: Date = Date(), delay: UInt64 = 240_000_000) {
        self.delay = delay
        let lu = ReaderPost.Author(name: "陆一舟", handle: "yizhou")
        let yu = ReaderPost.Author(name: "小屿", handle: "isle")
        let su = ReaderPost.Author(name: "苏禾", handle: "suhe")
        let qi = ReaderPost.Author(name: "七号放映室", handle: "frame07")
        let lin = ReaderPost.Author(name: "林间电台", handle: "woodradio")
        let yan = ReaderPost.Author(name: "言川", handle: "yanchuan")
        var index = [String: ReaderPost]()
        var responses = [String: [ReaderPost]]()
        var links = [String: String]()
        let descriptions = ["日出时分，帆船驶过群山之间的湖面", "紫色晚霞下的帆船",
                            "薄雾和青绿色的山谷", "弯月照亮深蓝色的湖面",
                            "夕阳染红了岸边的松林", "飞鸟掠过湖面，一艘小船正驶向远处"]
        func add(_ key: Int, _ author: ReaderPost.Author, _ text: String,
                 images: [Int] = [], quote: Int? = nil, video: Bool = false,
                 comments: [(ReaderPost.Author, String)] = []) {
            let id = String(key)
            let age = key > 24 ? (28 - key) * 25 : (24 - key) * 480 + 120
            let date = now.addingTimeInterval(-Double(age))
            let media = images.map {
                ReaderPost.Media(artwork: "lake\($0)", description: descriptions[$0],
                                 movie: video ? "crossing" : nil)
            }
            index[id] = ReaderPost(id: id, author: author, publishedAt: date, text: text,
                                   media: media, quotedID: quote.map(String.init), replyCount: comments.count)
            for (offset, comment) in comments.enumerated() {
                let reply = ReaderPost(id: "\(key)-\(offset)", author: comment.0,
                                       publishedAt: date.addingTimeInterval(Double(offset+1) * 30),
                                       text: comment.1, replyToID: id)
                index[reply.id] = reply
                responses[id, default: []].append(reply)
                links[reply.id] = id
            }
        }
        add(27, lin, "沿着湖边又走了一圈，采到了很清楚的桨声。晚上把这一段剪进片尾。")
        add(26, yan, "第一班渡船开走之后，栈桥上就只剩下鸬鹚了。")
        add(25, su, "新试了一版暖色。把橙色留给岸边的树，湖水看起来就有了温度。", images: [4])
        add(24, lu, "清晨六点的湖。画到最后，还是给那艘小船添了一面橘色的帆。", images: [0],
            comments: [(yu, "橘色很妙，一眼就能看到它。"), (su, "远处那层雾是怎么画的？"),
                       (lu, "山一层层往远处画，每一层都多混一点天空的颜色。")])
        // Include a nested conversation and a reply that can be opened independently.
        let followup = ReaderPost(id: "24-1-0", author: lu,
                                  publishedAt: now.addingTimeInterval(-20),
                                  text: "还可以把最远的山用干净的水轻轻洗一遍，等纸干了再画树。", replyToID: "24-1")
        responses["24-1"] = [followup]
        responses["24"]?[1].replyCount = 1
        index["24-1"]?.replyCount = 1
        index[followup.id] = followup
        links[followup.id] = "24-1"
        add(23, yu, "出门的时候忘了带耳机，结果在路口听完了一整首萨克斯。吹完的人鞠了个躬，骑上车去上班了。",
            comments: [(yan, "今天的开场曲有了。")])
        add(22, su, "同一片水面，从傍晚画到入夜。你更喜欢哪一张？", images: [1, 3],
            comments: [(qi, "第二张，月亮旁边留的空白很舒服。"), (yu, "我投晚霞一票。")])
        add(21, qi, "把这段湖面做成了六秒的小动画，试着让船和水走不同的速度。", images: [5], video: true,
            comments: [(lu, "看到飞鸟了！")])
        add(20, lin, "想给这幅画配上一点码头的风声。", quote: 24)
        add(19, yan, "沿着老铁道走了一下午。\n\n从站台出来，往北是一条两旁长满梧桐的小路。旧的候车室改成了阅览室，墙上的钟还在走，借书卡背面印着一张很小的时刻表。\n\n管理员说，有人每周都坐同一班公交过来，在靠窗的位子读一小时，再坐原路的车回去。\n\n我挑了本地图集。翻到这座城的时候，窗外刚好有一辆运木头的货车经过。")
        add(18, yu, "书店收银台上有个小纸盒，写着「请留一句话给下一位读者」。我抽到的是「第三排的窗边有猫」。")
        add(17, lu, "把风景拆成四种光线。", images: [2, 0, 4, 1])
        add(16, qi, "今天学到的剪辑技巧，先把画面关掉，只听声音来找切点。")
        add(15, su, "这个周末想试着只用两支笔出门。", quote: 12)
        add(14, lin, "收音笔在外套里误开了半小时。剪掉脚步声之后，还有一段很近的风铃。")
        add(13, yu, "我也去了这家阅览室，窗边的位置确实很好。", quote: 19)
        add(12, lu, "出门写生越带越少，今天只用了蓝色和赭石。")
        add(11, yan, "寄出的明信片终于到了。它走了十七天，比我多绕了三个城市。")
        add(10, su, "把湖岸画成绿色以后，像是刚下完一场雨。", images: [2])
        add(9, qi, "老电影院的字幕机还留着，放映员说每一次换片都得重新对焦。")
        add(8, lin, "把昨天的雨声放慢一半，听起来像有人在远处炒豆子。")
        add(7, yu, "散步的时候，特意走了一趟地图上没有名字的巷子。尽头是一家修伞铺。")
        add(6, yan, "从北岸看过去，山和倒影几乎重叠。", images: [3])
        add(5, qi, "短片的最后一帧，决定留给散场后慢慢亮起来的灯。")
        add(4, lu, "速写本最后一页被咖啡洇出一个圈，正好画成太阳。")
        add(3, su, "画水面的时候，留白比上色难多了。")
        add(2, yan, "周三的旧书市搬到桥下了。记得从东边下楼梯。")
        add(1, lin, "今天的录音从一声很轻的开门声开始。")
        // A stable, separately named archive for long-list and restoration testing.
        var ids = (1...27).reversed().map(String.init)
        let authors = [lu, yu, su, qi, lin, yan]
        let places = ["南岸", "旧码头", "芦苇荡", "白塔", "渡口", "山脚", "石桥", "栈道", "旧车站", "北坡"]
        let moments = ["天刚亮", "雨停了", "午后起风", "云层散开", "夜幕降临", "潮水退去", "路灯亮起", "雾慢慢散去"]
        let notes = ["有一只灰鹭正沿着岸边散步。", "我在这里坐了半个小时，等水面慢慢静下来。",
                     "对岸有人在试音，声音隔着水传得很远。", "路边的小店今天开得很早。",
                     "这次带了素描本，画下两艘并排靠岸的船。", "树影刚好盖住了整条小路。"]
        for i in 0..<1000 {
            let id = "walk-\(i + 1)"
            let author = authors[(i + i / 10) % authors.count]
            let text = "\(places[i % 10])手记 · \(1000 - i)\n\(moments[(i / 10) % 8])，\(notes[(i / 80 + i) % 6])"
            let image = (i / 5) % descriptions.count
            let media = i % 5 == 0 ? [ReaderPost.Media(artwork: "lake\(image)", description: descriptions[image])] : []
            index[id] = ReaderPost(id: id, author: author,
                                   publishedAt: now.addingTimeInterval(-Double(24 + i) * 480 - 120),
                                   text: text, media: media, quotedID: i % 17 == 0 ? "22" : nil)
            ids.append(id)
        }
        order = ids
        posts = index
        replies = responses
        parents = links
    }

    func simulateNextPageFailure() { failNextPage = true }

    func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
        try await Task.sleep(nanoseconds: delay)
        switch request {
        case .initial:
            return page(3..<11)
        case .newer(let first, _):
            guard let start = order.firstIndex(of: first), start <= 3 else { throw ReaderFailure.malformed }
            return page(max(0, start - 1)..<(start + 1))
        case .older(let cursor):
            if failNextPage {
                failNextPage = false
                throw ReaderFailure.sample
            }
            guard let i = order.firstIndex(of: cursor), i >= 11 else { throw ReaderFailure.invalidCursor }
            return page((i - 1)..<min(i + (i < 27 ? 8 : 40), order.count))
        }
    }

    nonisolated func restore(_ window: ReaderWindow) -> ReaderPage? {
        guard let start = order.firstIndex(of: window.newest), start <= 3,
              let end = order.firstIndex(of: window.oldest), end >= 10 else { return nil }
        return page(start..<(end + 1))
    }

    private nonisolated func page(_ range: Range<Int>) -> ReaderPage {
        let entries = order[range].map { ReaderEntry(id: $0, postID: $0) }
        let batch = entries.compactMap { posts[$0.postID] }
        let quotes = batch.compactMap { $0.quotedID.flatMap { posts[$0] } }
        let next = range.upperBound < order.count ? order[range.upperBound] : nil
        return ReaderPage(entries: entries, posts: batch + quotes, next: next)
    }

    func thread(account: String, postID: String) async throws -> ReaderThread {
        try await Task.sleep(nanoseconds: delay)
        guard let post = posts[postID] else { throw ReaderFailure.unavailable }
        var ancestors = [ReaderPost]()
        var parent = parents[postID]
        while let id = parent, let item = posts[id] {
            ancestors.insert(item, at: 0)
            parent = parents[id]
        }
        return ReaderThread(post: post, ancestors: ancestors,
                            replies: replies[postID] ?? [],
                            references: [post.quotedID.flatMap { posts[$0] }].compactMap { $0 })
    }
}
