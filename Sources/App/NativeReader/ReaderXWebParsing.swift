import Foundation

enum ReaderXWebParsing {
    private typealias Object = [String: Any]

    private static func object(_ root: Object, _ keys: String...) -> Object? {
        keys.reduce(Optional(root)) { $0?[$1] as? Object }
    }

    static func user(from payload: [String: Any]) throws -> (String, ReaderPost.Author, ReaderProfileDetails) {
        guard let result = object(payload, "data", "user", "result")
            ?? object(payload, "data", "user_result_by_screen_name", "result"),
              let id = result["rest_id"] as? String, !id.isEmpty else {
            throw ReaderFailure.unavailable
        }
        let core = result["core"] as? Object ?? [:]
        let legacy = result["legacy"] as? Object ?? [:]
        func field(_ value: Any?) -> String? {
            guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            return decodeEntities(text)
        }
        func count(_ group: String, _ key: String, legacy old: String) -> Int? {
            for raw in [object(result, group)?[key], legacy[old]] {
                if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { continue }
                if let value = raw as? Int, value >= 0 { return value }
                if let text = raw as? String, let value = Int(text), value >= 0 { return value }
            }
            return nil
        }
        guard let handle = field(core["screen_name"]) ?? field(legacy["screen_name"]) else {
            throw ReaderFailure.unavailable
        }
        let verified = parseVerificationBadge(result)
        let isProtected = (legacy["protected"] as? Bool) ?? (object(result, "privacy")?["protected"] as? Bool) ?? false
        let relationship = object(result, "relationship_perspectives")
        let isFollowing = (relationship?["following"] as? Bool) ?? (legacy["following"] as? Bool)
        let followedBy = (relationship?["followed_by"] as? Bool) ?? (legacy["followed_by"] as? Bool)
        let author = ReaderPost.Author(name: field(core["name"]) ?? field(legacy["name"]) ?? handle,
                                       handle: handle, avatarURL: avatarURL(result),
                                       verified: verified, isProtected: isProtected, userID: id)
        let date = parseDate(field(core["created_at"]) ?? field(legacy["created_at"]))
        let bioEntities = object(result, "profile_bio", "entities", "description")
            ?? object(result, "profile_bio", "entities") ?? object(legacy, "entities", "description")
        var links = [String: URL]()
        for entity in bioEntities?["urls"] as? [Object] ?? [] {
            guard let key = field(entity["url"]), key.hasPrefix("https://t.co/"),
                  let raw = field(entity["expanded_url"]), let url = URL(string: raw),
                  url.scheme == "https", url.host?.isEmpty == false,
                  url.user == nil, url.password == nil else { continue }
            links[key] = url
        }
        let details = ReaderProfileDetails(
            bannerURL: profileImageURL(object(result, "banner")?["image_url"])
                ?? profileImageURL(legacy["profile_banner_url"]),
            bio: field(object(result, "profile_bio")?["description"]) ?? field(legacy["description"]),
            bioLinks: links,
            location: field(object(result, "location")?["location"]) ?? field(legacy["location"]),
            joined: date.timeIntervalSince1970 > 0 ? date : nil,
            following: count("relationship_counts", "following", legacy: "friends_count"),
            followers: count("relationship_counts", "followers", legacy: "followers_count"),
            posts: count("tweet_counts", "tweets", legacy: "statuses_count"),
            isFollowing: isFollowing,
            followedBy: followedBy,
            isProtected: isProtected,
            verified: verified
        )
        return (id, author, details)
    }

    private static func parseVerificationBadge(_ user: Object?) -> ReaderPost.Author.VerificationBadge? {
        guard let user else { return nil }
        let legacy = user["legacy"] as? Object
        let verification = user["verification"] as? Object
        let vType = ((verification?["verified_type"] as? String)
            ?? (legacy?["verified_type"] as? String)
            ?? (user["verified_type"] as? String))?.lowercased() ?? ""
        if vType == "business" { return .gold }
        if vType == "government" { return .gray }
        let isBlue = (user["is_blue_verified"] as? Bool) == true
            || (verification?["verified"] as? Bool) == true
            || (legacy?["verified"] as? Bool) == true
        return isBlue ? .blue : nil
    }

    static func lists(from payload: [String: Any]) -> [ReaderListSummary] {
        var found = [ReaderListSummary]()
        var seen = Set<String>()
        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                if let listObj = dict["list"] as? [String: Any],
                   let id = (listObj["id_str"] as? String) ?? (listObj["id"] as? String),
                   ReaderMutation.validID(id),
                   let name = (listObj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty,
                   seen.insert(id).inserted {
                    let desc = (listObj["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let members = listObj["member_count"] as? Int ?? 0
                    let isPrivate = (listObj["mode"] as? String)?.lowercased() == "private"
                    found.append(ReaderListSummary(
                        id: id,
                        name: decodeEntities(name),
                        description: desc?.isEmpty == false ? decodeEntities(desc!) : nil,
                        memberCount: max(0, members),
                        isPrivate: isPrivate
                    ))
                }
                for value in dict.values { walk(value) }
            } else if let array = node as? [Any] {
                for item in array { walk(item) }
            }
        }
        walk(payload)
        return found
    }

    static func trends(from payload: [String: Any]) -> [ReaderTrend] {
        var found = [ReaderTrend]()
        var seen = Set<String>()
        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                if let name = (dict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty,
                   (dict["trend_metadata"] != nil || dict["trendMetadata"] != nil || dict["itemType"] as? String == "TimelineTrend" || dict["__typename"] as? String == "TimelineTrend") {
                    let key = name.lowercased()
                    if seen.insert(key).inserted {
                        let meta = (dict["trend_metadata"] as? [String: Any]) ?? (dict["trendMetadata"] as? [String: Any])
                        let domain = (meta?["domain_context"] as? String) ?? (meta?["domainContext"] as? String)
                        let metaDesc = (meta?["meta_description"] as? String) ?? (meta?["metaDescription"] as? String)
                            ?? (dict["social_context"] as? [String: Any])?["text"] as? String
                        let query = ((meta?["url"] as? [String: Any])?["url"] as? String)
                            .flatMap { URLComponents(string: $0)?.queryItems?.first(where: { $0.name == "q" })?.value }
                            ?? name
                        found.append(ReaderTrend(
                            id: key,
                            name: decodeEntities(name),
                            query: decodeEntities(query),
                            category: domain.map(decodeEntities),
                            tweetCountText: metaDesc.map(decodeEntities)
                        ))
                    }
                }
                for value in dict.values { walk(value) }
            } else if let array = node as? [Any] {
                for item in array { walk(item) }
            }
        }
        walk(payload)
        return found
    }

    static func userList(from payload: [String: Any]) throws -> ReaderSectionPage {
        let timeline = object(payload, "data", "user", "result", "timeline", "timeline")
            ?? object(payload, "data", "user", "result", "timeline_v2", "timeline")
        guard let instructions = timeline?["instructions"] as? [Object] else {
            throw ReaderFailure.malformed
        }
        var accounts = [ReaderPost.Author]()
        var seen = Set<String>()
        var nextCursor: String?
        for instruction in instructions {
            let entries = instruction["entries"] as? [Object] ?? []
            for entry in entries {
                guard let content = entry["content"] as? Object else { continue }
                let entryID = entry["entryId"] as? String ?? ""
                let cType = ((content["cursorType"] as? String) ?? (content["cursor_type"] as? String))?.lowercased() ?? ""
                if cType == "bottom" || entryID.hasPrefix("cursor-bottom"),
                   let val = content["value"] as? String, !val.isEmpty {
                    nextCursor = (val == "0" || val.hasPrefix("0|")) ? nil : val
                    continue
                }
                if let itemContent = content["itemContent"] as? Object,
                   let userResult = object(itemContent, "user_results", "result") {
                    let core = userResult["core"] as? Object
                    let legacy = userResult["legacy"] as? Object
                    let handle = (core?["screen_name"] as? String) ?? (legacy?["screen_name"] as? String) ?? ""
                    guard !handle.isEmpty, seen.insert(handle.lowercased()).inserted else { continue }
                    let name = (core?["name"] as? String) ?? (legacy?["name"] as? String) ?? handle
                    let isProt = (legacy?["protected"] as? Bool) ?? false
                    accounts.append(ReaderPost.Author(
                        name: decodeEntities(name),
                        handle: handle,
                        avatarURL: avatarURL(userResult),
                        verified: parseVerificationBadge(userResult),
                        isProtected: isProt,
                        userID: userResult["rest_id"] as? String
                    ))
                }
            }
        }
        return ReaderSectionPage(accounts: accounts, next: nextCursor)
    }

    private static func profileImageURL(_ candidate: Any?) -> URL? {
        guard let raw = candidate as? String, let url = URL(string: raw),
              url.scheme == "https", url.host?.lowercased() == "pbs.twimg.com",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }

    static func avatarURL(_ user: [String: Any]) -> URL? {
        let legacy = user["legacy"] as? Object
        let avatar = user["avatar"] as? Object
        for candidate in [avatar?["image_url"], legacy?["profile_image_url_https"], user["profile_image_url_https"]] {
            if let url = profileImageURL(candidate) { return url }
        }
        return nil
    }

    static func section(from payload: [String: Any], section: ReaderSection) throws -> ReaderPage {
        try sectionWithPendingVMAPs(from: payload, section: section).page
    }

    static func sectionWithPendingVMAPs(
        from payload: [String: Any],
        section: ReaderSection
    ) throws -> (page: ReaderPage, pendingVMAPs: [String: PendingCardVMAP]) {
        let timeline: Object?
        switch section {
        case .media: return try homePageWithPendingVMAPs(from: payload)
        case .search:
            timeline = object(payload, "data", "search_by_raw_query", "search_timeline", "timeline")
        case .profile:
            timeline = object(payload, "data", "user", "result", "timeline", "timeline")
                ?? object(payload, "data", "user", "result", "timeline_v2", "timeline")
        case .bookmarks:
            timeline = object(payload, "data", "bookmark_timeline_v2", "timeline")
                ?? object(payload, "data", "bookmark_timeline", "timeline")
        case .bookmarkSearch:
            timeline = object(payload, "data", "search_by_raw_query", "bookmarks_search_timeline", "timeline")
                ?? object(payload, "data", "bookmark_search_timeline", "timeline")
                ?? object(payload, "data", "bookmark_timeline_v2", "timeline")
        case .list:
            timeline = object(payload, "data", "list", "tweets_timeline", "timeline")
        case .notifications, .accounts, .explore, .followers, .following: throw ReaderFailure.malformed
        }
        guard let instructions = timeline?["instructions"] as? [Object] else { throw ReaderFailure.malformed }
        return pageWithPendingVMAPs(from: instructions)
    }

    static func notifications(from data: Data) throws -> ReaderSectionPage {
        guard let root = try JSONSerialization.jsonObject(with: data) as? Object,
              let global = root["globalObjects"] as? Object,
              let instructions = object(root, "timeline")?["instructions"] as? [Object] else {
            throw ReaderFailure.malformed
        }
        let messages = global["notifications"] as? [String: Object] ?? [:]
        let tweets = global["tweets"] as? [String: Object] ?? [:]
        let users = global["users"] as? [String: Object] ?? [:]
        var page = ReaderSectionPage()
        var recorded = Set<String>()
        func author(_ userID: String?) -> ReaderPost.Author? {
            guard let userID, let user = users[userID],
                  let handle = user["screen_name"] as? String, !handle.isEmpty else { return nil }
            return .init(name: user["name"] as? String ?? handle, handle: handle, avatarURL: avatarURL(user))
        }
        func validPostID(_ value: Any?) -> String? {
            guard let id = value as? String, ReaderMutation.validID(id) else { return nil }
            return id
        }
        func appendNotice(_ id: String) {
            guard let note = messages[id], let text = object(note, "message")?["text"] as? String,
                  !text.isEmpty, recorded.insert(id).inserted else { return }
            let aggregate = object(note, "template", "aggregateUserActionsV1")
            let target = (aggregate?["targetObjects"] as? [Object])?.first
            let postID = target.flatMap { validPostID(object($0, "tweet")?["id"]) }
            let sender = (aggregate?["fromUsers"] as? [Object])?.first
            let who = sender.flatMap { author(object($0, "user")?["id"] as? String) }
            let icon = object(note, "icon")?["id"] as? String
            let kind: ReaderNotice.Kind
            switch icon?.lowercased() {
            case "heart", "favorite", "like": kind = .like
            case "retweet", "repost": kind = .repost
            case "person", "follow": kind = .follow
            case "reply": kind = .reply
            case "mention": kind = .mention
            case "quote": kind = .quote
            default: kind = postID == nil ? .update : .post
            }
            let preview = postID.flatMap { tweets[$0]?["full_text"] as? String }
            page.notices.append(ReaderNotice(id: id, text: decodeEntities(text), postID: postID,
                kind: kind, author: who, date: milliseconds(note["timestampMs"]), preview: preview.map(decodeEntities)))
        }
        for instruction in instructions {
            let entries = object(instruction, "addEntries")?["entries"] as? [Object] ?? []
            for entry in entries {
                guard let content = entry["content"] as? Object else { continue }
                if let cursor = object(content, "operation", "cursor"),
                   cursor["cursorType"] as? String == "Bottom" {
                    page.next = cursor["value"] as? String
                }
                guard let item = object(content, "item", "content") else { continue }
                if let id = object(item, "notification")?["id"] as? String { appendNotice(id) }
                if let id = validPostID(object(item, "tweet")?["id"]), let tweet = tweets[id],
                   let text = tweet["full_text"] as? String, !text.isEmpty,
                   recorded.insert("tweet-" + id).inserted {
                    let who = author(tweet["user_id_str"] as? String)
                    let date = parseDate(tweet["created_at"] as? String)
                    let kind: ReaderNotice.Kind
                    if validPostID(tweet["in_reply_to_status_id_str"]) != nil { kind = .reply }
                    else if validPostID(tweet["quoted_status_id_str"]) != nil { kind = .quote }
                    // The notification feed can contain suggested posts without any interaction.
                    else { kind = .post }
                    page.notices.append(ReaderNotice(id: "tweet-" + id, text: decodeEntities(text), postID: id,
                        kind: kind, author: who, date: date.timeIntervalSince1970 > 0 ? date : nil))
                }
            }
        }
        for key in messages.keys.sorted(by: {
            let lhs = milliseconds(messages[$0]?["timestampMs"]) ?? .distantPast
            let rhs = milliseconds(messages[$1]?["timestampMs"]) ?? .distantPast
            return lhs == rhs ? $0 < $1 : lhs > rhs
        }) { appendNotice(key) }
        if !messages.isEmpty && page.notices.isEmpty { throw ReaderFailure.malformed }
        return page
    }

    struct PendingCardVMAP: Sendable {
        let url: URL
        let artwork: String
        let description: String
        let aspectRatio: Double?
        let duration: Int?
        let mediaID: String?
    }

    private struct ParsedTweet {
        let entryID: String
        let post: ReaderPost
        let sharedBy: String?
        let references: [ReaderPost]
        let pendingVMAPs: [String: PendingCardVMAP]
    }

    static func homePage(from payload: [String: Any]) throws -> ReaderPage {
        try homePageWithPendingVMAPs(from: payload).page
    }

    static func homePageWithPendingVMAPs(
        from payload: [String: Any]
    ) throws -> (page: ReaderPage, pendingVMAPs: [String: PendingCardVMAP]) {
        guard let data = payload["data"] as? [String: Any] else { throw ReaderFailure.malformed }
        let instructions: [[String: Any]]?
        if let home = data["home"] as? [String: Any],
           let timeline = home["home_timeline_urt"] as? [String: Any],
           let value = timeline["instructions"] as? [[String: Any]] {
            instructions = value
        } else if let latest = data["home_latest_timeline"] as? [String: Any],
                  let value = latest["instructions"] as? [[String: Any]] {
            instructions = value
        } else if let latest = data["home_latest_timeline"] as? [String: Any],
                  let timeline = latest["timeline"] as? [String: Any],
                  let value = timeline["instructions"] as? [[String: Any]] {
            instructions = value
        } else {
            instructions = nil
        }
        guard let instructions else { throw ReaderFailure.malformed }
        return pageWithPendingVMAPs(from: instructions)
    }

    private static func pageWithPendingVMAPs(
        from instructions: [Object]
    ) -> (page: ReaderPage, pendingVMAPs: [String: PendingCardVMAP]) {
        let collected = collectTweets(from: instructions)
        var posts = Dictionary(collected.tweets.map { ($0.post.id, $0.post) },
                               uniquingKeysWith: { first, _ in first })
        for reference in collected.references where posts[reference.id] == nil {
            posts[reference.id] = reference
        }
        var seen = Set<String>()
        var entries = [ReaderEntry]()
        for tweet in collected.tweets where seen.insert(tweet.entryID).inserted {
            entries.append(ReaderEntry(id: tweet.entryID, postID: tweet.post.id, sharedBy: tweet.sharedBy))
        }
        return (
            ReaderPage(entries: entries, posts: Array(posts.values), next: collected.next, top: collected.top),
            collected.pendingVMAPs
        )
    }

    static func thread(from payload: [String: Any], postID: String) throws -> ReaderThread {
        try threadWithPendingVMAPs(from: payload, postID: postID).thread
    }

    static func threadWithPendingVMAPs(
        from payload: [String: Any],
        postID: String
    ) throws -> (thread: ReaderThread, pendingVMAPs: [String: PendingCardVMAP]) {
        let instructions = try threadInstructions(from: payload)
        let collected = collectTweets(from: instructions)
        // The response can interleave recommendations, siblings and actual descendants.
        // A position before or after the focal post does not establish a relationship.
        var seen = Set<String>()
        let posts = collected.tweets.map(\.post).filter { seen.insert($0.id).inserted }
        let index = Dictionary(posts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let focal = index[postID] else { throw ReaderFailure.malformed }
        var chain: Set = [postID]
        var ancestors = [ReaderPost]()
        var parentID = focal.replyToID
        while let id = parentID, let parent = index[id], chain.insert(id).inserted {
            ancestors.append(parent)
            parentID = parent.replyToID
        }
        var children = [String: [String]]()
        for post in posts where !chain.contains(post.id) {
            if let id = post.replyToID { children[id, default: []].append(post.id) }
        }
        var descendants = Set<String>()
        var pending = children[postID] ?? []
        while let id = pending.popLast() {
            if descendants.insert(id).inserted { pending += children[id] ?? [] }
        }
        let replies = posts.filter { descendants.contains($0.id) }
        let other = posts.filter { !chain.contains($0.id) && !descendants.contains($0.id) }
        let references = collected.references.filter { seen.insert($0.id).inserted }
        return (
            ReaderThread(post: focal, ancestors: ancestors.reversed(), replies: replies,
                         otherPosts: other, references: references,
                         next: collected.next ?? collected.showMore),
            collected.pendingVMAPs
        )
    }

    static func threadPage(from payload: [String: Any], postID: String) throws -> ReaderThreadPage {
        try threadPageWithPendingVMAPs(from: payload, postID: postID).page
    }

    static func threadPageWithPendingVMAPs(
        from payload: [String: Any],
        postID: String
    ) throws -> (page: ReaderThreadPage, pendingVMAPs: [String: PendingCardVMAP]) {
        let instructions = try threadInstructions(from: payload)
        let collected = collectTweets(from: instructions)
        var seen = Set<String>()
        let posts = collected.tweets.map(\.post).filter { seen.insert($0.id).inserted }
        let references = collected.references.filter { seen.insert($0.id).inserted }
        return (
            ReaderThreadPage(posts: posts, references: references,
                             next: collected.next ?? collected.showMore),
            collected.pendingVMAPs
        )
    }

    private static func threadInstructions(from payload: [String: Any]) throws -> [[String: Any]] {
        guard let data = payload["data"] as? [String: Any] else { throw ReaderFailure.malformed }
        if let thread = data["threaded_conversation_with_injections_v2"] as? [String: Any],
           let value = thread["instructions"] as? [[String: Any]] {
            return value
        }
        if let thread = data["threaded_conversation_with_injections"] as? [String: Any],
           let value = thread["instructions"] as? [[String: Any]] {
            return value
        }
        throw ReaderFailure.malformed
    }

    private static func collectTweets(
        from instructions: [[String: Any]]
        ) -> (tweets: [ParsedTweet], references: [ReaderPost], next: String?, top: String?, showMore: String?, pendingVMAPs: [String: PendingCardVMAP]) {
        var tweets = [ParsedTweet]()
        var references = [ReaderPost]()
        var pendingVMAPs = [String: PendingCardVMAP]()
        var next: String?
        var top: String?
        var showMore: String?

        func append(_ raw: [String: Any], pinned: Bool = false) {
            guard var parsed = parseTweet(raw) else { return }
            if pinned {
                var p = parsed.post
                p.isPinned = true
                parsed = ParsedTweet(entryID: parsed.entryID, post: p, sharedBy: parsed.sharedBy,
                                     references: parsed.references, pendingVMAPs: parsed.pendingVMAPs)
            }
            tweets.append(parsed)
            references.append(contentsOf: parsed.references)
            for (postID, vmap) in parsed.pendingVMAPs where pendingVMAPs[postID] == nil {
                pendingVMAPs[postID] = vmap
            }
        }

        func captureCursor(_ cursorObject: [String: Any], entryID: String) -> Bool {
            let type = cursorObject["entryType"] as? String ?? cursorObject["__typename"] as? String ?? ""
            guard type == "TimelineTimelineCursor" || entryID.hasPrefix("cursor-") else { return false }
            guard let value = cursorObject["value"] as? String, !value.isEmpty else { return true }
            // Current timelines send `cursor_type` and no entryId; older ones send `cursorType`.
            let cursorType = ((cursorObject["cursor_type"] as? String)
                ?? (cursorObject["cursorType"] as? String))?.lowercased() ?? ""
            if cursorType == "top" || entryID.hasPrefix("cursor-top") { top = value }
            else if cursorType == "bottom" || entryID.hasPrefix("cursor-bottom") { next = value }
            else if cursorType == "showmorethreads" || cursorType == "showmorethreadsprompt"
                        || cursorType == "showmore" || entryID.hasPrefix("cursor-showmore") {
                showMore = value
            }
            return true
        }

        func isPromoted(_ itemContent: [String: Any], entryID: String) -> Bool {
            if entryID.hasPrefix("promoted-") || entryID.hasPrefix("promotedTweet-") { return true }
            return itemContent["promotedMetadata"] != nil || itemContent["promoted_metadata"] != nil
        }

        func consume(_ content: [String: Any], entryID: String, pinned: Bool = false) {
            if captureCursor(content, entryID: entryID) { return }
            if let itemContent = content["itemContent"] as? [String: Any] {
                if captureCursor(itemContent, entryID: entryID) { return }
                if isPromoted(itemContent, entryID: entryID) { return }
                if let results = itemContent["tweet_results"] as? [String: Any],
                   let raw = results["result"] as? [String: Any] {
                    append(raw, pinned: pinned)
                }
            }
            if let items = content["items"] as? [[String: Any]] {
                for sub in items {
                    let subID = sub["entryId"] as? String ?? ""
                    guard let item = sub["item"] as? [String: Any],
                          let itemContent = item["itemContent"] as? [String: Any] else { continue }
                    if isPromoted(itemContent, entryID: subID) { continue }
                    if let results = itemContent["tweet_results"] as? [String: Any],
                       let raw = results["result"] as? [String: Any] {
                        append(raw)
                    } else if let cursorType = ((itemContent["cursor_type"] as? String)
                        ?? (itemContent["cursorType"] as? String))?.lowercased(),
                              cursorType == "showmorethreads" || cursorType == "showmorethreadsprompt" {
                        _ = captureCursor(itemContent, entryID: subID)
                    }
                }
            }
        }

        for instruction in instructions {
            let isPinnedInstruction = (instruction["type"] as? String) == "TimelinePinEntry"
            if let entry = instruction["entry"] as? Object, let content = entry["content"] as? Object {
                consume(content, entryID: entry["entryId"] as? String ?? "", pinned: isPinnedInstruction)
            }
            if let entries = instruction["entries"] as? [[String: Any]] {
                for entry in entries {
                    guard let content = entry["content"] as? [String: Any] else { continue }
                    consume(content, entryID: entry["entryId"] as? String ?? "")
                }
            }
            if let moduleItems = instruction["moduleItems"] as? [[String: Any]] {
                for sub in moduleItems {
                    let subID = sub["entryId"] as? String ?? ""
                    guard let item = sub["item"] as? [String: Any],
                          let itemContent = item["itemContent"] as? [String: Any] else { continue }
                    if let results = itemContent["tweet_results"] as? [String: Any],
                       let raw = results["result"] as? [String: Any] {
                        append(raw)
                    } else if let cursorType = ((itemContent["cursor_type"] as? String)
                        ?? (itemContent["cursorType"] as? String))?.lowercased(),
                              cursorType == "showmorethreads" || cursorType == "showmorethreadsprompt" {
                        _ = captureCursor(itemContent, entryID: subID)
                    }
                }
            }
        }
        return (tweets, references, next, top, showMore, pendingVMAPs)
    }

    private static func parseTweet(_ raw: [String: Any], depth: Int = 0) -> ParsedTweet? {
        guard depth <= 2 else { return nil }
        let node: [String: Any]
        if let inner = raw["tweet"] as? [String: Any] {
            node = inner
        } else {
            node = raw
        }
        let legacy = node["legacy"] as? Object ?? [:]
        guard !legacy.isEmpty || node["details"] is Object,
              let id = (node["rest_id"] as? String) ?? (legacy["id_str"] as? String),
              !id.isEmpty else { return nil }
        let author = parseAuthor(node)

        if depth < 1,
           let retweet = (node["retweeted_status_result"] as? [String: Any])
            ?? (node["retweeted_status_results"] as? [String: Any])
            ?? (legacy["retweeted_status_result"] as? [String: Any])
            ?? (legacy["retweeted_status_results"] as? [String: Any]),
           let innerRaw = retweet["result"] as? [String: Any],
           let inner = parseTweet(innerRaw, depth: depth + 1) {
            return ParsedTweet(entryID: id, post: inner.post,
                               sharedBy: author?.name ?? inner.sharedBy ?? "其他用户",
                               references: inner.references,
                               pendingVMAPs: inner.pendingVMAPs)
        }
        guard let author else { return nil }

        // Some search results retain only language and conversation ID in legacy.
        let details = node["details"] as? Object
        let counts = node["counts"] as? Object ?? [:]
        let perspective = node["perspective"] as? Object ?? [:]
        var text = details?["full_text"] as? String ?? legacy["full_text"] as? String ?? ""
        var isLongForm = false
        let baseEntities = legacy["entities"] as? Object
        var entities = baseEntities ?? [:]
        if let urls = node["url_entities"] as? [Object], !urls.isEmpty { entities["urls"] = urls }
        if let note = node["note_tweet"] as? [String: Any],
           let result = note["note_tweet_results"] as? [String: Any],
           let object = result["result"] as? [String: Any],
           let long = object["text"] as? String, !long.isEmpty {
            text = long
            isLongForm = true
            entities = object["entity_set"] as? Object ?? entities
        }
        let relayMediaItems = (node["media_entities2"] as? [Object])
            ?? (node["media_entities"] as? [Object])
            ?? []
        let directMedia = parseMedia(from: node, legacy: legacy)
        let placeholders = baseEntities?["media"] as? [Object] ?? []
        let initialMissingMedia = directMedia.isEmpty && !placeholders.isEmpty
        // Display offsets refer to the original, encoded text. Keep it intact for copying and search.
        var visibleText: String?
        if !isLongForm, let details, text == details["full_text"] as? String {
            if initialMissingMedia,
               let suffix = mediaSuffix(text, id: id, details: details, placeholders: placeholders, entities: entities) {
                visibleText = decodeEntities(String(text[..<suffix]))
            } else if !directMedia.isEmpty, !relayMediaItems.isEmpty,
                      let suffix = relayMediaSuffix(text, id: id, details: details, mediaItems: relayMediaItems,
                                                    placeholders: placeholders, entities: entities) {
                visibleText = decodeEntities(String(text[..<suffix]))
            }
        }
        text = decodeEntities(text)

        var references = [ReaderPost]()
        var pendingVMAPs = [String: PendingCardVMAP]()
        var quotedID: String?
        let quoteContainer = (node["quoted_status_result"] as? [String: Any])
            ?? (node["quoted_tweet_results"] as? [String: Any])
            ?? (legacy["quoted_status_result"] as? [String: Any])
            ?? (legacy["quoted_tweet_results"] as? [String: Any])
        if depth < 1, let quoteRaw = quoteContainer?["result"] as? [String: Any],
           let quote = parseTweet(quoteRaw, depth: depth + 1) {
            quotedID = quote.post.id
            references.append(quote.post)
            references.append(contentsOf: quote.references)
            for (postID, vmap) in quote.pendingVMAPs where pendingVMAPs[postID] == nil {
                pendingVMAPs[postID] = vmap
            }
        }

        var display = presentation(visibleText ?? text, entities: entities, legacy: legacy,
                                   relayMedia: relayMediaItems, media: directMedia, quote: quotedID)
        let parsedCard = parseCard(from: node, legacy: legacy, links: display.links)
        if !parsedCard.cardShortURLs.isEmpty,
           (parsedCard.linkCard != nil || !parsedCard.media.isEmpty),
           parsedCard.cardShortURLs.contains(where: { display.text.contains($0) }) {
            display = presentation(visibleText ?? text, entities: entities, legacy: legacy,
                                   relayMedia: relayMediaItems, media: directMedia, quote: quotedID,
                                   extraAttachments: Set(parsedCard.cardShortURLs))
        }
        let media = mergeMedia(primary: directMedia, supplementary: parsedCard.media)
        if media.isEmpty, let vmap = parsedCard.vmapRequest {
            pendingVMAPs[id] = vmap
        }
        let missingMedia = media.isEmpty && !placeholders.isEmpty
        let article = parseArticle(from: node, links: display.links)
        let communityNote = parseCommunityNote(from: node)
        var filteredLinks = display.links
        if let cardURL = parsedCard.linkCard?.url {
            filteredLinks.removeAll { normalizedLinkKey($0) == normalizedLinkKey(cardURL) }
        }
        if let articleURL = article?.url {
            filteredLinks.removeAll { normalizedLinkKey($0) == normalizedLinkKey(articleURL) }
        }
        let post = ReaderPost(
            id: id,
            author: author,
            publishedAt: milliseconds(details?["created_at_ms"]) ?? parseDate(legacy["created_at"] as? String),
            text: text,
            media: media,
            quotedID: quotedID,
            replyCount: counts["reply_count"] as? Int ?? legacy["reply_count"] as? Int,
            replyToID: object(node, "reply_to_results")?["rest_id"] as? String
                ?? legacy["in_reply_to_status_id_str"] as? String,
            liked: perspective["favorited"] as? Bool ?? legacy["favorited"] as? Bool,
            bookmarked: perspective["bookmarked"] as? Bool ?? legacy["bookmarked"] as? Bool,
            likeCount: counts["favorite_count"] as? Int ?? legacy["favorite_count"] as? Int,
            repostCount: counts["retweet_count"] as? Int ?? legacy["retweet_count"] as? Int,
            reposted: perspective["retweeted"] as? Bool ?? legacy["retweeted"] as? Bool,
            displayText: display.text == text ? nil : display.text,
            links: filteredLinks,
            hasUnloadedMedia: missingMedia,
            isLongForm: isLongForm,
            linkCard: article == nil ? parsedCard.linkCard : nil,
            poll: parsedCard.poll,
            communityNote: communityNote,
            article: article,
            languageCode: (legacy["lang"] as? String) ?? (details?["lang"] as? String)
        )
        return ParsedTweet(entryID: id, post: post, sharedBy: nil, references: references, pendingVMAPs: pendingVMAPs)
    }

    private static func parseAuthor(_ node: [String: Any]) -> ReaderPost.Author? {
        let user = ((node["core"] as? [String: Any])?["user_results"] as? [String: Any])?["result"] as? [String: Any]
        let core = user?["core"] as? [String: Any]
        let legacy = user?["legacy"] as? [String: Any]
        let fallback = (node["legacy"] as? [String: Any])?["user"] as? [String: Any]
        let name = core?["name"] as? String ?? legacy?["name"] as? String ?? fallback?["name"] as? String ?? ""
        let handle = core?["screen_name"] as? String
            ?? legacy?["screen_name"] as? String
            ?? fallback?["screen_name"] as? String
            ?? ""
        guard !name.isEmpty || !handle.isEmpty else { return nil }
        let isProtected = (legacy?["protected"] as? Bool) ?? ((user?["privacy"] as? [String: Any])?["protected"] as? Bool) ?? false
        let userID = (user?["rest_id"] as? String) ?? (fallback?["id_str"] as? String)
        return ReaderPost.Author(name: name.isEmpty ? handle : name, handle: handle.isEmpty ? name : handle,
                                 avatarURL: avatarURL(user ?? [:]) ?? avatarURL(fallback ?? [:]),
                                 verified: parseVerificationBadge(user),
                                 isProtected: isProtected,
                                 userID: userID)
    }

    // Compact results may identify the post's media without giving its t.co token. Only collapse
    // one trailing token outside the declared body, with a matching attachment and no external URL.
    private static func mediaSuffix(_ text: String, id: String, details: Object, placeholders: [Object],
                                    entities: Object) -> String.Index? {
        guard let bounds = details["display_text_range"] as? [NSNumber], bounds.count == 2,
              bounds.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() }),
              let start = bounds[0] as? Int, let end = bounds[1] as? Int, start >= 0, end >= start,
              let range = ReaderShortLink.ranges(in: text).last,
              text[range.upperBound...].allSatisfy(\.isWhitespace) else { return nil }
        let prefix = text[..<range.lowerBound]
        let last = prefix.lastIndex(where: { !$0.isWhitespace })
        let body = prefix[..<(last.map { text.index(after: $0) } ?? text.startIndex)]
        guard end == body.unicodeScalars.count || end == body.utf16.count else { return nil }
        let token = String(text[range])
        let urls = entities["urls"] as? [Object] ?? []
        guard !urls.contains(where: { $0["url"] as? String == token }) else { return nil }
        for item in placeholders {
            if let key = item["url"] as? String, key != token { continue }
            guard let raw = item["expanded_url"] as? String, let url = URL(string: raw),
                  url.scheme == "https", let host = url.host?.lowercased(),
                  ["x.com", "twitter.com", "www.twitter.com", "www.x.com"].contains(host) else { continue }
            let path = Array(url.pathComponents.suffix(4))
            if path.count == 4, path[0] == "status", path[1] == id,
               ["photo", "video"].contains(path[2]), let index = Int(path[3]), index > 0 {
                return body.endIndex
            }
        }
        return nil
    }

    /// Strip a trailing media short link in Relay `x-web` search results (`media_entities2`),
    /// where `media` was already resolved from Relay entities and `url` is typically omitted.
    private static func relayMediaSuffix(_ text: String, id: String, details: Object, mediaItems: [Object],
                                         placeholders: [Object], entities: Object) -> String.Index? {
        if let matched = mediaSuffix(text, id: id, details: details,
                                     placeholders: placeholders + mediaItems, entities: entities) {
            return matched
        }
        guard let range = ReaderShortLink.ranges(in: text).last,
              text[range.upperBound...].allSatisfy(\.isWhitespace) else { return nil }
        let prefix = text[..<range.lowerBound]
        let token = String(text[range])
        let urls = entities["urls"] as? [Object] ?? []
        guard !urls.contains(where: { $0["url"] as? String == token }) else { return nil }
        let last = prefix.lastIndex(where: { !$0.isWhitespace })
        let body = prefix[..<(last.map { text.index(after: $0) } ?? text.startIndex)]

        let tokenScalarStart = text[..<range.lowerBound].unicodeScalars.count
        let tokenScalarEnd = text[..<range.upperBound].unicodeScalars.count
        let tokenUTF16Start = text[..<range.lowerBound].utf16.count
        let tokenUTF16End = text[..<range.upperBound].utf16.count
        for item in mediaItems {
            if let key = item["url"] as? String, key == token { return body.endIndex }
            if let indices = item["indices"] as? [NSNumber], indices.count == 2,
               indices.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() }),
               let start = indices[0] as? Int, let end = indices[1] as? Int,
               (start == tokenScalarStart && end == tokenScalarEnd)
                || (start == tokenUTF16Start && end == tokenUTF16End) {
                return body.endIndex
            }
        }
        if let bounds = details["display_text_range"] as? [NSNumber], bounds.count == 2,
           bounds.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() }),
           let start = bounds[0] as? Int, let end = bounds[1] as? Int, start >= 0, end >= start,
           end == body.unicodeScalars.count || end == body.utf16.count {
            return body.endIndex
        }
        return nil
    }

    // Only hide a short link when the same attachment or a tappable link is rendered.
    private static func presentation(_ text: String, entities: Object?, legacy: Object,
                                     relayMedia: [Object] = [], media: [ReaderPost.Media],
                                     quote: String?, extraAttachments: Set<String> = []) -> (text: String, links: [URL]) {
        guard text.contains("t.co/") else { return (text, []) }
        var attachments = extraAttachments
        var allMediaItems = [[Object]]()
        for name in ["extended_entities", "entities"] {
            if let items = (legacy[name] as? Object)?["media"] as? [Object] {
                allMediaItems.append(items)
            }
        }
        if !relayMedia.isEmpty {
            allMediaItems.append(relayMedia)
        }
        for items in allMediaItems {
            for item in items {
                guard let key = item["url"] as? String,
                      let image = item["media_url_https"] as? String ?? item["media_url"] as? String,
                      media.contains(where: { $0.artwork == image }) else { continue }
                attachments.insert(key)
            }
        }
        if quote != nil, let key = (legacy["quoted_status_permalink"] as? Object)?["url"] as? String {
            attachments.insert(key)
        }
        var destinations = [String: URL]()
        for entity in entities?["urls"] as? [Object] ?? [] {
            guard let key = entity["url"] as? String, let raw = entity["expanded_url"] as? String,
                  let url = URL(string: raw), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil else { continue }
            if let quote, ["x.com", "twitter.com", "www.twitter.com", "www.x.com"].contains(host),
               url.path.hasSuffix("/status/" + quote) {
                attachments.insert(key)
            } else { destinations[key] = url }
        }
        var links = [URL]()
        var fragments = [String]()
        var end = text.endIndex
        var hasFollowingText = false
        for range in ReaderShortLink.ranges(in: text).reversed() {
            let key = String(text[range])
            let tail = text[range.upperBound..<end]
            fragments.append(String(tail))
            hasFollowingText = hasFollowingText || tail.contains { !$0.isWhitespace }
            if !attachments.contains(key) {
                if let url = destinations[key] {
                    links.append(url)
                    if hasFollowingText { fragments.append(url.host ?? key) }
                } else {
                    fragments.append(key)
                    hasFollowingText = true
                }
            }
            end = range.lowerBound
        }
        fragments.append(String(text[..<end]))
        let body = fragments.reversed().joined().trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<URL>()
        return (body, links.reversed().filter { seen.insert($0).inserted })
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() { return num.intValue }
        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Int(trimmed) { return value }
            if let doubleVal = Double(trimmed), doubleVal.isFinite {
                return Int(exactly: doubleVal.rounded())
            }
        }
        return nil
    }

    private static func isHLSURL(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path.hasSuffix(".m3u8") || path.hasSuffix(".m3u") || path.contains(".m3u8/")
    }

    private static func isDirectVideoURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ["mp4", "mov", "m4v"].contains(ext) { return true }
        let path = url.path.lowercased()
        return path.contains(".mp4/") || path.contains(".mov/") || path.contains(".m4v/")
    }

    private static func isHardwareFriendlyMP4(_ url: URL) -> Bool {
        let lower = url.absoluteString.lowercased()
        return !lower.contains("/av01/") && !lower.contains("/vp9/") && !lower.contains("av01.")
    }

    private static func videoVariants(_ raw: [Object]) -> [ReaderPost.Media.Variant] {
        var seen = Set<URL>()
        return raw.compactMap { entry -> ReaderPost.Media.Variant? in
            guard let address = entry["url"] as? String, let url = ReaderPost.Media.secureURL(address) else {
                return nil
            }
            let mime = (entry["content_type"] as? String)?.lowercased().split(separator: ";").first.map(String.init)
            let adaptive: Bool
            if let mime, !mime.isEmpty {
                let isM3U = mime == "application/x-mpegurl" || mime == "application/vnd.apple.mpegurl" || mime == "audio/mpegurl"
                let isMP4 = mime == "video/mp4" || mime == "video/quicktime" || mime == "video/x-m4v"
                guard isM3U || isMP4 else { return nil }
                adaptive = isM3U
            } else if isHLSURL(url) {
                adaptive = true
            } else if isDirectVideoURL(url) {
                adaptive = false
            } else {
                return nil
            }
            let rate = intValue(entry["bit_rate"]) ?? intValue(entry["bitrate"]) ?? 0
            return .init(url: url, bitrate: rate > 0 ? rate : nil, adaptive: adaptive)
        }.sorted {
            if $0.adaptive != $1.adaptive { return $0.adaptive }
            if !$0.adaptive {
                let lhsCompat = isHardwareFriendlyMP4($0.url)
                let rhsCompat = isHardwareFriendlyMP4($1.url)
                if lhsCompat != rhsCompat { return lhsCompat }
            }
            return ($0.bitrate ?? 0) > ($1.bitrate ?? 0)
        }.filter { seen.insert($0.url).inserted }
    }

    private static func mergeMedia(primary: [ReaderPost.Media], supplementary: [ReaderPost.Media]) -> [ReaderPost.Media] {
        guard !supplementary.isEmpty else { return primary }
        if primary.isEmpty { return supplementary }
        var merged = primary
        for item in supplementary {
            let duplicate = merged.contains { existing in
                if let lhsID = existing.mediaID, let rhsID = item.mediaID, !lhsID.isEmpty, lhsID == rhsID {
                    return true
                }
                if let lhsMovie = existing.movie, let rhsMovie = item.movie, lhsMovie == rhsMovie {
                    return true
                }
                if !existing.artwork.isEmpty && existing.artwork == item.artwork && existing.movie != nil && item.movie != nil {
                    return true
                }
                return false
            }
            if !duplicate {
                merged.append(item)
            }
        }
        return merged
    }

    private static func parseMedia(from node: [String: Any], legacy: [String: Any]) -> [ReaderPost.Media] {
        let candidates: [[[String: Any]]?] = [
            (legacy["extended_entities"] as? [String: Any])?["media"] as? [[String: Any]],
            node["media_entities2"] as? [[String: Any]],
            node["media_entities"] as? [[String: Any]],
            (legacy["entities"] as? [String: Any])?["media"] as? [[String: Any]]
        ]
        for items in candidates {
            guard let items, !items.isEmpty else { continue }
            let parsed = parseMediaItems(items)
            if !parsed.isEmpty { return parsed }
        }
        return []
    }

    private static func parseMediaItems(_ items: [[String: Any]]) -> [ReaderPost.Media] {
        items.compactMap { item in
            let artwork = item["media_url_https"] as? String ?? item["media_url"] as? String ?? ""
            let description = item["ext_alt_text"] as? String ?? ""
            let type = (item["type"] as? String ?? "").lowercased()
            var choices = [ReaderPost.Media.Variant]()
            if type == "video" || type == "animated_gif" || item["video_info"] != nil || item["ext_playlists"] != nil {
                if let info = item["video_info"] as? [String: Any],
                   let variants = info["variants"] as? [[String: Any]] {
                    choices = videoVariants(variants)
                }
                if choices.isEmpty, let playlists = item["ext_playlists"] as? [[String: Any]] {
                    var seen = Set<URL>()
                    choices = playlists.compactMap { entry -> ReaderPost.Media.Variant? in
                        guard let raw = entry["value"] as? String,
                              let url = ReaderPost.Media.secureURL(raw),
                              url.path.lowercased().contains(".m3u8") || url.absoluteString.lowercased().contains("m3u8"),
                              seen.insert(url).inserted else { return nil }
                        return .init(url: url, bitrate: nil, adaptive: true)
                    }
                }
            }
            let movie = choices.first?.url.absoluteString
            guard !artwork.isEmpty || movie != nil else { return nil }
            let original = item["original_info"] as? Object
            let dimensions = (item["video_info"] as? Object)?["aspect_ratio"] as? [Any]
            let dimW = dimensions.flatMap { $0.count >= 2 ? intValue($0[0]) : nil }
            let dimH = dimensions.flatMap { $0.count >= 2 ? intValue($0[1]) : nil }
            let width = intValue(original?["width"]) ?? dimW ?? 0
            let height = intValue(original?["height"]) ?? dimH ?? 0
            let duration = intValue((item["video_info"] as? Object)?["duration_millis"])
            let mediaID = (item["id_str"] as? String) ?? (item["media_key"] as? String)
            let isGIF = type == "animated_gif"
            let warning = sensitiveMediaLabel(item)
            return ReaderPost.Media(artwork: artwork, description: description, movie: movie,
                                    aspectRatio: width > 0 && height > 0 ? Double(width) / Double(height) : nil,
                                    duration: isGIF ? nil : duration.map { max(1, $0 / 1000) },
                                    mediaID: mediaID?.isEmpty == false ? mediaID : nil,
                                    variants: choices,
                                    isAnimatedGIF: isGIF,
                                    sensitiveWarning: warning)
        }
    }

    private static func sensitiveMediaLabel(_ item: Object) -> String? {
        guard let warning = item["sensitive_media_warning"] as? Object else { return nil }
        let adult = (warning["adult_content"] as? Bool) == true
        let graphic = (warning["graphic_violence"] as? Bool) == true
        let other = (warning["other"] as? Bool) == true
        guard adult || graphic || other else { return nil }
        if adult && graphic { return "可能包含成人或敏感画面" }
        if adult { return "可能包含成人内容" }
        if graphic { return "可能包含敏感画面" }
        return "可能包含敏感内容"
    }

    private static func normalizedLinkKey(_ url: URL) -> String {
        var value = url.absoluteString.lowercased()
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    private static func safeWebURL(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    private struct ParsedCardResult {
        var linkCard: ReaderPost.LinkCard? = nil
        var poll: ReaderPost.Poll? = nil
        var media: [ReaderPost.Media] = []
        var vmapRequest: PendingCardVMAP? = nil
        var cardShortURLs: [String] = []
    }

    private static func safeVMAPURL(_ raw: String?) -> URL? {
        guard let url = safeWebURL(raw),
              url.scheme?.lowercased() == "https",
              url.port == nil,
              let host = url.host?.lowercased(),
              host == "amp.twimg.com" || host == "video.twimg.com" || host.hasSuffix(".twimg.com") else {
            return nil
        }
        return url
    }

    private final class VMAPXMLDelegate: NSObject, XMLParserDelegate {
        var variantEntries = [Object]()
        private var insideMediaFile = false
        private var currentMediaFileText = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = (elementName.split(separator: ":").last.map(String.init) ?? elementName).lowercased()
            if local == "videovariant" {
                if let url = attributeDict["url"]?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                    var entry: Object = ["url": url]
                    if let ct = attributeDict["content_type"] ?? attributeDict["contentType"] {
                        entry["content_type"] = ct
                    }
                    if let br = attributeDict["bit_rate"] ?? attributeDict["bitrate"] {
                        entry["bit_rate"] = br
                    }
                    variantEntries.append(entry)
                }
            } else if local == "mediafile" {
                insideMediaFile = true
                currentMediaFileText = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if insideMediaFile { currentMediaFileText += string }
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if insideMediaFile, let text = String(data: CDATABlock, encoding: .utf8) {
                currentMediaFileText += text
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let local = (elementName.split(separator: ":").last.map(String.init) ?? elementName).lowercased()
            if local == "mediafile" {
                let raw = currentMediaFileText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty {
                    variantEntries.append(["url": raw])
                }
                insideMediaFile = false
                currentMediaFileText = ""
            }
        }
    }

    static func vmapVariants(from data: Data) -> [ReaderPost.Media.Variant] {
        guard !data.isEmpty, data.count <= 2 * 1024 * 1024 else { return [] }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        let delegate = VMAPXMLDelegate()
        parser.delegate = delegate
        _ = parser.parse()
        return videoVariants(delegate.variantEntries)
    }

    private static func normalizedCardBindings(from card: Object, cardLegacy: Object) -> [String: Object] {
        var bindings = [String: Object]()
        if let bindingList = (cardLegacy["binding_values"] as? [Object]) ?? (card["binding_values"] as? [Object]) {
            for item in bindingList {
                if let key = item["key"] as? String, let val = item["value"] as? Object {
                    bindings[key] = val
                }
            }
        } else if let bindingMap = (cardLegacy["binding_values"] as? [String: Object]) ?? (card["binding_values"] as? [String: Object]) {
            bindings = bindingMap
        }
        return bindings
    }

    private static func parseCard(
        from node: Object,
        legacy tweetLegacy: Object,
        links: [URL]
    ) -> ParsedCardResult {
        let rawCard = (node["card"] as? Object)
            ?? object(node, "card_results", "result")
            ?? (tweetLegacy["card"] as? Object)
        guard let card = rawCard else { return ParsedCardResult() }
        let legacy = (card["legacy"] as? Object) ?? card
        let name = (legacy["name"] as? String ?? card["name"] as? String ?? "").lowercased()
        let bindings = normalizedCardBindings(from: card, cardLegacy: legacy)

        func stringValue(_ key: String) -> String? {
            guard let raw = (bindings[key]?["string_value"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { return nil }
            return decodeEntities(raw)
        }
        func numberValue(_ key: String) -> Int? {
            if let entry = bindings[key] {
                if let num = intValue(entry["integer_value"]) ?? intValue(entry["number_value"]) ?? intValue(entry["string_value"]) {
                    return num
                }
            }
            return nil
        }
        func boolValue(_ key: String) -> Bool? {
            if let value = bindings[key]?["boolean_value"] as? Bool { return value }
            if let str = bindings[key]?["string_value"] as? String {
                if str.lowercased() == "true" { return true }
                if str.lowercased() == "false" { return false }
            }
            return nil
        }
        func imageDetail(_ keys: [String]) -> (url: URL, width: Int?, height: Int?)? {
            for key in keys {
                guard let image = bindings[key]?["image_value"] as? Object,
                      let url = profileImageURL(image["url"]) else { continue }
                return (url, intValue(image["width"]), intValue(image["height"]))
            }
            return nil
        }

        let cardShortURLs: [String] = [
            card["rest_id"] as? String,
            card["url"] as? String,
            legacy["url"] as? String,
            stringValue("card_url")
        ].compactMap { raw -> String? in
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let parsed = URL(string: trimmed),
                  parsed.host?.lowercased() == "t.co" else { return nil }
            return trimmed
        }

        if name.contains("poll") {
            guard !bindings.isEmpty else { return ParsedCardResult() }
            var choices = [ReaderPost.Poll.Choice]()
            for idx in 1...4 {
                guard let label = stringValue("choice\(idx)_label") else { continue }
                let count = Int(stringValue("choice\(idx)_count") ?? "0") ?? 0
                choices.append(.init(id: idx, label: label, count: max(0, count)))
            }
            guard choices.count >= 2 else { return ParsedCardResult() }
            let isFinal = boolValue("counts_are_final") ?? false
            let endsAt = parseISO8601(stringValue("end_datetime_utc"))
            let selected = stringValue("selected_choice").flatMap(Int.init)
            let candidateURIs = [
                card["rest_id"] as? String,
                card["url"] as? String,
                legacy["url"] as? String,
                stringValue("card_url")
            ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let cardURI = candidateURIs.first(where: { $0.hasPrefix("card://") }) ?? candidateURIs.first
            let rawCardName = legacy["name"] as? String
            return ParsedCardResult(
                poll: ReaderPost.Poll(choices: choices, isFinal: isFinal, endsAt: endsAt, selectedChoice: selected,
                                      cardURI: cardURI, cardName: rawCardName)
            )
        }

        // Unified card (either in binding_values["unified_card"], direct object on card/legacy, or JSON string binding)
        var unifiedObject: Object? = (card["unified_card"] as? Object) ?? (legacy["unified_card"] as? Object)
        if unifiedObject == nil,
           let rawJSON = stringValue("unified_card"),
           let data = rawJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? Object {
            unifiedObject = parsed
        }
        if unifiedObject == nil {
            for key in bindings.keys.sorted() {
                guard let raw = bindings[key]?["string_value"] as? String,
                      raw.first == "{",
                      raw.contains("media_entities") && raw.contains("component_objects"),
                      let data = raw.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data) as? Object else { continue }
                unifiedObject = parsed
                break
            }
        }
        if let unifiedObject {
            var result = parseUnifiedCard(unifiedObject, fallbackLinks: links)
            result.cardShortURLs = cardShortURLs
            return result
        }

        guard !bindings.isEmpty else { return ParsedCardResult() }

        let largeKeys = ["player_image_x_large", "player_image_large", "player_image_original", "player_image",
                         "summary_photo_image_large", "photo_image_full_size_large",
                         "summary_photo_image_x_large", "summary_photo_image"]
        let smallKeys = ["thumbnail_image_large", "thumbnail_image_original", "thumbnail_image"]
        let largeImageDetail = imageDetail(largeKeys)
        let resolvedImageDetail = largeImageDetail ?? imageDetail(smallKeys)
        let isLarge = name.contains("large_image") || largeImageDetail != nil

        // Extract playable video streams embedded directly in card bindings or legacy media_entities.
        var cardMedia = [ReaderPost.Media]()
        if let rawMediaMap = (legacy["media_entities"] as? [String: Object]) ?? (card["media_entities"] as? [String: Object]) {
            let items = rawMediaMap.keys.sorted().compactMap { rawMediaMap[$0] }
            cardMedia = parseMediaItems(items).filter { $0.movie != nil }
        }
        if cardMedia.isEmpty {
            for key in bindings.keys.sorted() {
                guard let raw = bindings[key]?["string_value"] as? String,
                      raw.first == "{",
                      raw.contains("video_info"),
                      let data = raw.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data) as? Object else { continue }
                let extracted = extractVideosFromArbitraryCardObject(parsed)
                if !extracted.isEmpty {
                    cardMedia = extracted
                    break
                }
            }
        }

        let posterWidth = numberValue("player_width") ?? resolvedImageDetail?.width ?? 0
        let posterHeight = numberValue("player_height") ?? resolvedImageDetail?.height ?? 0
        let posterAspect: Double? = (posterWidth > 0 && posterHeight > 0) ? Double(posterWidth) / Double(posterHeight) : nil
        let rawDuration = numberValue("content_duration_seconds")
            ?? numberValue("media_duration")
            ?? numberValue("duration_seconds")
        let normalizedDuration: Int? = rawDuration.flatMap { value -> Int? in
            guard value > 0 else { return nil }
            return value > 86_400 ? max(1, value / 1000) : value
        }
        let cardMediaID = stringValue("amplify_content_id")
            ?? stringValue("content_id")
            ?? (card["rest_id"] as? String)

        if cardMedia.isEmpty {
            let streamContentType = (stringValue("player_stream_content_type") ?? "").lowercased()
            let streamCandidates = ["player_stream_url", "stream_url", "hls_url", "video_url"]
            for streamKey in streamCandidates {
                guard let rawStream = stringValue(streamKey),
                      let streamURL = ReaderPost.Media.secureURL(rawStream) else { continue }
                let isHTML = streamContentType.contains("text/html")
                let ctAdaptive = streamContentType.contains("mpegurl")
                let ctVideo = streamContentType.contains("video/mp4")
                    || streamContentType.contains("video/quicktime")
                    || streamContentType.contains("video/x-m4v")
                let urlAdaptive = isHLSURL(streamURL)
                let urlDirect = isDirectVideoURL(streamURL)
                guard !isHTML, ctAdaptive || ctVideo || urlAdaptive || urlDirect else { continue }
                let adaptive = ctAdaptive || urlAdaptive
                let variant = ReaderPost.Media.Variant(url: streamURL, bitrate: nil, adaptive: adaptive)
                let item = ReaderPost.Media(
                    artwork: resolvedImageDetail?.url.absoluteString ?? "",
                    description: stringValue("title") ?? stringValue("website_title") ?? "",
                    movie: streamURL.absoluteString,
                    aspectRatio: posterAspect,
                    duration: normalizedDuration,
                    mediaID: cardMediaID,
                    variants: [variant],
                    isAnimatedGIF: false,
                    sensitiveWarning: nil
                )
                cardMedia = [item]
                break
            }
        }

        var vmapRequest: PendingCardVMAP? = nil
        if cardMedia.isEmpty,
           let vmapURL = safeVMAPURL(stringValue("amplify_url_vmap") ?? stringValue("vmap_url")) {
            vmapRequest = PendingCardVMAP(
                url: vmapURL,
                artwork: resolvedImageDetail?.url.absoluteString ?? "",
                description: stringValue("title") ?? stringValue("website_title") ?? "",
                aspectRatio: posterAspect,
                duration: normalizedDuration,
                mediaID: cardMediaID
            )
        }

        let playerEmbedURL = safeWebURL(stringValue("player_url"))
        let candidateRawURLs = [
            stringValue("website_dest_url"),
            stringValue("website_url"),
            stringValue("card_url")
        ]
        let nonShortURL = candidateRawURLs.compactMap(safeWebURL).first(where: { $0.host?.lowercased() != "t.co" })
        let fallbackRawURL = candidateRawURLs.compactMap(safeWebURL).first
        let resolvedURL = nonShortURL ?? links.first ?? fallbackRawURL ?? playerEmbedURL

        let isVideoCard = !cardMedia.isEmpty
            || vmapRequest != nil
            || playerEmbedURL != nil
            || name.contains("player")
            || name.contains("video")
            || name.contains("amplify")
            || name.contains("broadcast")

        let domain = resolvedURL.map { url in
            stringValue("vanity_url") ?? stringValue("domain") ?? url.host ?? url.absoluteString
        }
        let title = stringValue("title")
            ?? stringValue("website_title")
            ?? ((cardMedia.isEmpty && vmapRequest == nil) ? nil : domain)

        var linkCard: ReaderPost.LinkCard? = nil
        if let url = resolvedURL, let title, let domain {
            let description = stringValue("description") ?? stringValue("website_shortened_url")
            let showThumbnail = cardMedia.isEmpty
            linkCard = ReaderPost.LinkCard(
                url: url,
                title: title,
                description: description,
                domain: domain,
                imageURL: showThumbnail ? resolvedImageDetail?.url : nil,
                largeImage: showThumbnail && isLarge,
                isVideoCard: isVideoCard
            )
        }

        return ParsedCardResult(
            linkCard: linkCard,
            media: cardMedia,
            vmapRequest: vmapRequest,
            cardShortURLs: cardShortURLs
        )
    }

    private static func extractVideosFromArbitraryCardObject(_ root: Object) -> [ReaderPost.Media] {
        var rawItems = [Object]()
        var stack: [Any] = [root]
        var visited = 0
        while let current = stack.popLast(), visited < 500 {
            visited += 1
            if let dict = current as? Object {
                if dict["video_info"] is Object || dict["ext_playlists"] is [Object] {
                    rawItems.append(dict)
                    continue
                }
                for key in dict.keys.sorted().reversed() {
                    if let child = dict[key], child is Object || child is [Any] {
                        stack.append(child)
                    }
                }
            } else if let array = current as? [Any] {
                for child in array.reversed() where child is Object || child is [Any] {
                    stack.append(child)
                }
            }
        }
        return parseMediaItems(rawItems).filter { $0.movie != nil }
    }

    private static func parseUnifiedCard(_ unified: Object, fallbackLinks: [URL]) -> ParsedCardResult {
        let components = unified["component_objects"] as? [String: Object] ?? [:]
        let destinations = unified["destination_objects"] as? [String: Object] ?? [:]
        let mediaEntities = unified["media_entities"] as? [String: Object] ?? [:]

        // Build deterministic display order from unified_card layout / components before dictionary iteration.
        var orderedComponentKeys = [String]()
        var seenComponentKeys = Set<String>()
        func addComponentKey(_ key: String) {
            if components[key] != nil, seenComponentKeys.insert(key).inserted {
                orderedComponentKeys.append(key)
            }
        }
        if let topComponents = unified["components"] as? [String] {
            topComponents.forEach(addComponentKey)
        }
        if let layoutData = object(unified, "layout", "data") {
            if let layoutComponents = layoutData["components"] as? [String] {
                layoutComponents.forEach(addComponentKey)
            }
            if let slides = layoutData["slides"] as? [[String]] {
                for slide in slides { slide.forEach(addComponentKey) }
            }
        }
        for key in components.keys.sorted() {
            addComponentKey(key)
        }

        var title: String?
        var subtitle: String?
        var buttonFallbackTitle: String?
        var destinationID: String?
        var orderedMediaIDs = [String]()
        var seenMediaIDs = Set<String>()
        func addMediaID(_ id: String?) {
            guard let id, !id.isEmpty, mediaEntities[id] != nil, seenMediaIDs.insert(id).inserted else { return }
            orderedMediaIDs.append(id)
        }

        for key in orderedComponentKeys {
            guard let component = components[key] else { continue }
            let type = (component["type"] as? String ?? "").lowercased()
            let data = component["data"] as? Object ?? [:]
            if type == "details" || type == "app_store_details" {
                if title == nil, let t = (data["title"] as? Object)?["content"] as? String, !t.isEmpty {
                    title = decodeEntities(t)
                }
                if subtitle == nil, let s = (data["subtitle"] as? Object)?["content"] as? String, !s.isEmpty {
                    subtitle = decodeEntities(s)
                }
                if destinationID == nil { destinationID = data["destination"] as? String }
            } else if type == "media" {
                addMediaID(data["id"] as? String)
                if destinationID == nil { destinationID = data["destination"] as? String }
            } else if type == "swipeable_media" {
                if let list = data["media_list"] as? [Object] {
                    for entry in list {
                        addMediaID(entry["id"] as? String)
                        if destinationID == nil { destinationID = entry["destination"] as? String }
                    }
                }
            } else if type == "button_group" {
                if let buttons = data["buttons"] as? [Object] {
                    for btn in buttons {
                        if destinationID == nil { destinationID = btn["destination"] as? String }
                        if buttonFallbackTitle == nil {
                            let label = ((btn["text"] as? Object)?["content"] as? String)
                                ?? (btn["content"] as? String)
                            if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                                buttonFallbackTitle = decodeEntities(label)
                            }
                        }
                    }
                }
            }
        }

        var orderedDestinationKeys = [String]()
        if let destinationID, destinations[destinationID] != nil {
            orderedDestinationKeys.append(destinationID)
        }
        for key in destinations.keys.sorted() where key != destinationID {
            orderedDestinationKeys.append(key)
        }

        var destinationURL: URL?
        var vanity: String?
        for key in orderedDestinationKeys {
            guard let dest = destinations[key], let data = dest["data"] as? Object else { continue }
            addMediaID(data["media_id"] as? String)
            if destinationURL == nil, let urlData = data["url_data"] as? Object,
               let url = safeWebURL(urlData["url"] as? String) {
                destinationURL = url
                vanity = (urlData["vanity"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        for key in mediaEntities.keys.sorted() {
            addMediaID(key)
        }

        // Extract all playable videos / animated GIFs from unified_card media_entities so they play natively!
        let orderedEntities = orderedMediaIDs.compactMap { mediaEntities[$0] }
        let cardVideos = parseMediaItems(orderedEntities).filter { $0.movie != nil }

        let resolvedURL = destinationURL ?? fallbackLinks.first
        let domain = resolvedURL.map { url in
            (vanity?.isEmpty == false ? vanity! : nil) ?? url.host ?? url.absoluteString
        }

        if !cardVideos.isEmpty {
            let linkCard: ReaderPost.LinkCard?
            if let url = resolvedURL, let domain {
                let resolvedTitle = title ?? buttonFallbackTitle ?? domain
                linkCard = ReaderPost.LinkCard(
                    url: url,
                    title: resolvedTitle,
                    description: subtitle,
                    domain: domain,
                    imageURL: nil,
                    largeImage: false,
                    isVideoCard: true
                )
            } else {
                linkCard = nil
            }
            return ParsedCardResult(linkCard: linkCard, media: cardVideos)
        }

        guard let title, let url = resolvedURL, let domain else {
            return ParsedCardResult()
        }
        var imageURL: URL?
        if let firstEntity = orderedEntities.first {
            imageURL = profileImageURL(firstEntity["media_url_https"])
        }
        let unifiedType = (unified["type"] as? String ?? "").lowercased()
        let isVideoHint = unifiedType.contains("video")
        return ParsedCardResult(
            linkCard: ReaderPost.LinkCard(
                url: url,
                title: title,
                description: subtitle,
                domain: domain,
                imageURL: imageURL,
                largeImage: imageURL != nil,
                isVideoCard: isVideoHint
            )
        )
    }

    private static func parseCommunityNote(from node: Object) -> ReaderPost.CommunityNote? {
        guard let pivot = node["birdwatch_pivot"] as? Object else { return nil }
        let body = ((pivot["subtitle"] as? Object)?["text"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !body.isEmpty else { return nil }
        let rawTitle = (pivot["title"] as? String ?? pivot["shorttitle"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = rawTitle.isEmpty ? "读者添加了背景信息" : decodeEntities(rawTitle)
        return ReaderPost.CommunityNote(title: title, body: decodeEntities(body))
    }

    private static func parseArticle(from node: Object, links: [URL]) -> ReaderPost.Article? {
        guard let result = object(node, "article", "article_results", "result") else { return nil }
        guard let rawTitle = (result["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawTitle.isEmpty else { return nil }
        let preview = (result["preview_text"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let coverURL = profileImageURL(object(result, "cover_media", "media_info")?["original_img_url"])
        let restID = result["rest_id"] as? String
        let articleLink = links.first(where: { $0.path.contains("/article") })
            ?? restID.flatMap { ReaderMutation.validID($0) ? URL(string: "https://x.com/i/article/\($0)") : nil }
        return ReaderPost.Article(
            title: decodeEntities(rawTitle),
            preview: preview?.isEmpty == false ? decodeEntities(preview!) : nil,
            coverURL: coverURL,
            url: articleLink
        )
    }

    private static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    private static func decodeEntities(_ value: String) -> String {
        value.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
    }

    private static func milliseconds(_ value: Any?) -> Date? {
        let raw = value as? String ?? (value as? NSNumber)?.stringValue
        guard let raw, let ms = Int64(raw), (1_000_000_000_000...9_999_999_999_999).contains(ms) else {
            return nil
        }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    private static func parseDate(_ value: String?) -> Date {
        guard let value else { return Date(timeIntervalSince1970: 0) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM dd HH:mm:ss Z yyyy"
        return formatter.date(from: value) ?? Date(timeIntervalSince1970: 0)
    }
}
