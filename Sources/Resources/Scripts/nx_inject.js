(function () {
  const host = window.location.hostname.toLowerCase();
  if (host !== "x.com" && host !== "twitter.com" && !host.endsWith(".x.com") && !host.endsWith(".twitter.com")) return;
  if (window.__nxInjected) return;
  window.__nxInjected = true;

  const documentID = window.crypto && typeof window.crypto.randomUUID === "function"
    ? window.crypto.randomUUID()
    : Date.now().toString(36) + "-" + Math.random().toString(36).slice(2);
  const TWEET_SELECTOR = 'article[data-testid="tweet"]';

  const STATE = {
    configVersion: 1,
    config: {
      hidePromoted: true,
      hideUpsell: true,
      useNativeVideoPlayer: true,
      videoQuality: "autoFast",
      enableVideoPrewarm: true,
      resumeTimelineVideoProgress: true,
      blockVideoCardRedirects: true,
      inlineTranslation: true,
      useNativeImageViewer: true,
      hideWebBottomNav: true,
      preferFollowingTab: false,
      hideGrok: false,
      hideViewCounts: false,
      fontScale: 1.0,
      lineSpacing: 1.45,
      accentHex: "#1d9bf0",
      targetLanguage: "简体中文",
      recordHomeSnapshots: false,
      rules: []
    },
    didAutoSelectFollowing: false,
    compiledRules: [],
    lastConfigSignature: "",
    lastFontCSS: null,
    lastFeatureCSS: null,
    themeInitialized: false,
    layerObserver: null,
    layerRoot: null,
    promoTimers: [],
    homeLane: "unknown",
    homeBatches: new Map(),
    homeSerial: 0,
    requestByLane: new Map(),
    priorLaneKeys: new Set(),
    homeEpoch: 0,
    confirmedHome: false,
    attemptedDialogs: new WeakMap(),
    observedContainers: new WeakMap(),
    containerOwners: new WeakMap(),
    articlesByID: new Map(),
    // Exact media maps populated from X GraphQL/API JSON responses:
    // tweetId -> { mp4: string|null, hls: string|null }
    tweetVideos: new Map(),
    // poster media token -> { mp4: string|null, hls: string|null }
    posterVideos: new Map(),
    // tweetId -> { url: string, title: string } harvested from unified_card / card bindings
    tweetExternalLinks: new Map(),
    // Promoted/Ad tweet rest_ids harvested directly from X GraphQL timeline JSON (immune to DOM obfuscation)
    promotedTweetIds: new Set(),
    inlineTranslations: new Map(),
    translationForBox: new WeakMap(),
    translationSeq: 0,
    translationPage: window.location.href,
    enhancedTweets: new WeakMap(),
    photoLinks: new WeakMap(),
    spaEnrichmentTimers: [],
    lastReportedSPAURL: "",
    lastVideoTapAt: 0,
    lastDetailExternalKey: "",
    lastPrewarmedURL: "",
    lastPrewarmSource: "",
    lastPrewarmAt: 0,
    playIntent: null,
    playSeq: 0,
    lastPlay: null,
    routeSeq: 0,
    loggedInHandle: "",
    viewportPrewarmTimer: null,
    viewportObserver: null,
    prewarmCandidate: null,
    visibleVideoTweets: new Map(),
    observedVideoTweets: new WeakSet(),
    graphqlTweetsById: new Map(),
    currentHomeTop15: [],
    lastHomeFeedSignature: "",
    pageBootAt: window.performance?.now?.() ?? Date.now()
  };

  // JS offsets count UTF-16 units. Never cut through an emoji, combining
  // sequence or non-BMP character when exporting a preview to WebKit.
  let graphemes;
  function textPrefix(text, limit) {
    if (text.length <= limit) return text;
    if (typeof Intl.Segmenter === "function") {
      graphemes ||= new Intl.Segmenter(undefined, { granularity: "grapheme" });
      const last = graphemes.segment(text).containing(limit);
      if (last) return text.slice(0, last.index);
    }
    // Older engines may lack Segmenter. Preserve combining marks, skin tones,
    // regional pairs, tag flags and complete ZWJ chains in the fallback as well.
    let end = 0;
    for (const match of text.matchAll(/(?:\p{Regional_Indicator}{2}|.)[\p{M}\p{Emoji_Modifier}\u{E0020}-\u{E007F}]*(?:\u200D.[\p{M}\p{Emoji_Modifier}\u{E0020}-\u{E007F}]*)*/gsu)) {
      if (match.index + match[0].length > limit) break;
      end = match.index + match[0].length;
    }
    return text.slice(0, end);
  }

  function postMessage(payload) {
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.nx) {
        window.webkit.messageHandlers.nx.postMessage({
          ...payload, documentID, routeSeq: STATE.routeSeq
        });
      }
    } catch (_) {}
  }

  function isDirectVideoURL(url) {
    if (!url || typeof url !== "string") return false;
    if (url.startsWith("blob:") || url.startsWith("data:")) return false;
    return /\.m3u8(\?|$|#)/i.test(url) || /\.mp4(\?|$|#)/i.test(url);
  }

  function extractPosterToken(url) {
    if (!url || typeof url !== "string") return null;
    // Matches twimg video thumbs & stream paths e.g. /ext_tw_video_thumb/123456789/..., /ext_tw_video/123456789/...
    const idMatch = url.match(/(?:ext_tw_video(?:_thumb)?|amplify_video(?:_thumb)?|tweet_video(?:_thumb)?)\/(\d+)/i);
    if (idMatch && idMatch[1]) return idMatch[1];
    const gifMatch = url.match(/\/tweet_video(?:_thumb)?\/([A-Za-z0-9_-]{6,})/i);
    if (gifMatch && gifMatch[1]) return gifMatch[1];
    const fileMatch = url.match(/\/([A-Za-z0-9_-]{8,})\.(?:jpg|jpeg|png|webp)/i);
    return fileMatch ? fileMatch[1] : null;
  }

  function isPlayableFullMP4(url) {
    if (!url || typeof url !== "string") return false;
    if (url.startsWith("blob:") || url.startsWith("data:")) return false;
    if (!/\.mp4(\?|$|#)/i.test(url)) return false;
    // Reject CMAF/fMP4 initialization headers, HLS fragments, and audio-only tracks
    if (/(?:\/init\.mp4|\/mp4a\/|\/pl\/|\/seg|chunk|\.m4s)/i.test(url)) return false;
    return true;
  }

  function isMasterHLSPlaylist(url) {
    if (!url || typeof url !== "string") return false;
    if (url.startsWith("blob:") || url.startsWith("data:")) return false;
    if (!/\.m3u8(\?|$|#)/i.test(url)) return false;
    // Reject single-track media sub-playlists (video-only or audio-only); require master playlist
    if (/\/(?:avc1|mp4a|hev1|hvc1|vp9|av01)\//i.test(url)) return false;
    return true;
  }

  function recordSniffedVideoURL(url) {
    if (!url || typeof url !== "string" || !/video\.twimg\.com/i.test(url)) return;
    const isMP4 = isPlayableFullMP4(url);
    const isHLS = !isMP4 && isMasterHLSPlaylist(url);
    if (!isMP4 && !isHLS) return;
    const token = extractPosterToken(url);
    if (!token) return;
    const existing = STATE.posterVideos.get(token);
    // Never overwrite authoritative GraphQL video_info variants with sniffed requests
    if (existing && existing.fromGraphQL) return;
    const entry = existing || { mp4: null, hls: null, urls: [], fromGraphQL: false };
    if (isMP4 && !entry.mp4) {
      entry.mp4 = url;
    } else if (isHLS && !entry.hls) {
      entry.hls = url;
    }
    entry.urls = [entry.mp4, entry.hls].filter(Boolean);
    STATE.posterVideos.set(token, entry);
  }

  function storeTweetExternalLink(tweetId, url, title) {
    if (!tweetId || !url || typeof url !== "string") return;
    if (!/^https?:\/\//i.test(url)) return;
    const key = String(tweetId);
    if (!STATE.tweetExternalLinks.has(key)) {
      STATE.tweetExternalLinks.set(key, {
        url: url,
        title: (title && String(title).trim()) || "跳转网页"
      });
      while (STATE.tweetExternalLinks.size > 400) {
        const oldestKey = STATE.tweetExternalLinks.keys().next().value;
        STATE.tweetExternalLinks.delete(oldestKey);
      }
    }
  }

  function inferResolutionHeight(url, bitrate) {
    if (typeof url === "string") {
      const m = url.match(/\/(\d{2,4})x(\d{2,4})\//);
      if (m && m[1] && m[2]) {
        const w = Number(m[1]);
        const h = Number(m[2]);
        if (w > 0 && h > 0) return Math.min(w, h);
      }
    }
    const br = Number(bitrate) || 0;
    if (br >= 4000000) return 1080;
    if (br >= 1500000) return 720;
    if (br >= 700000) return 480;
    if (br > 0) return 360;
    return 0;
  }

  function formatQualityLabel(shortEdge, bitrate) {
    if (shortEdge >= 1000) return "1080p";
    if (shortEdge >= 680) return "720p";
    if (shortEdge >= 460) return "480p";
    if (shortEdge >= 320) return "360p";
    if (shortEdge > 0) return `${shortEdge}p`;
    const br = Number(bitrate) || 0;
    if (br > 0) return `${Math.max(1, Math.round(br / 1000))}k`;
    return "标清";
  }

  function pickBestFromVariants(variants) {
    if (!Array.isArray(variants) || variants.length === 0) return null;
    const mp4s = variants
      .filter((v) => v && v.url && (/mp4/i.test(v.content_type || "") || isPlayableFullMP4(v.url)) && isPlayableFullMP4(v.url))
      .sort((a, b) => {
        // Prefer widely hardware-decoded H.264/avc1 over AV1/VP9, then highest bitrate
        const aCompat = /av01|vp9/i.test(a.url) ? 0 : 1;
        const bCompat = /av01|vp9/i.test(b.url) ? 0 : 1;
        if (aCompat !== bCompat) return bCompat - aCompat;
        return (Number(b.bitrate) || 0) - (Number(a.bitrate) || 0);
      });
    const hls = variants.find((v) => v && v.url && (/mpegurl/i.test(v.content_type || "") || /\.m3u8/i.test(v.url)));
    if (!mp4s.length && !hls) return null;

    // Build deduplicated full-playback quality options (e.g. 1080p, 720p, 480p, 360p, HLS)
    const options = [];
    const seenLabels = new Set();
    const seenURLs = new Set();
    for (const m of mp4s) {
      if (seenURLs.has(m.url)) continue;
      const shortEdge = inferResolutionHeight(m.url, m.bitrate);
      const label = formatQualityLabel(shortEdge, m.bitrate);
      if (seenLabels.has(label)) continue;
      seenLabels.add(label);
      seenURLs.add(m.url);
      options.push({
        label: label,
        url: m.url,
        bitrate: Number(m.bitrate) || 0,
        shortEdge: shortEdge,
        isHLS: false
      });
    }
    if (hls && hls.url && !seenURLs.has(hls.url)) {
      options.unshift({
        label: "HLS 自动",
        url: hls.url,
        bitrate: 0,
        shortEdge: 0,
        isHLS: true
      });
    }

    const urls = options.map((o) => o.url);
    return {
      mp4: mp4s.length ? mp4s[0].url : null,
      hls: hls ? hls.url : null,
      urls: urls,
      options: options,
      fromGraphQL: true
    };
  }

  function storeVideoEntry(tweetId, posterUrl, mediaId, entry) {
    if (!entry || (!entry.mp4 && !entry.hls)) return;
    if (tweetId) {
      const key = String(tweetId);
      const list = STATE.tweetVideos.get(key) || [];
      entry.mediaKey = String(mediaId || extractPosterToken(posterUrl) || "");
      const old = entry.mediaKey ? list.findIndex(item => item.mediaKey === entry.mediaKey) : -1;
      const alreadyExists = list.some((item) => item.mp4 === entry.mp4 && item.hls === entry.hls);
      if (!alreadyExists) {
        if (old >= 0) list[old] = entry;
        else list.push(entry);
        STATE.tweetVideos.set(key, list);
        markTweetMetadataDirty(key);
      }
      if (STATE.tweetVideos.size > 400) {
        const oldestKey = STATE.tweetVideos.keys().next().value;
        STATE.tweetVideos.delete(oldestKey);
      }
    }
    const token = extractPosterToken(posterUrl);
    if (token) {
      STATE.posterVideos.set(token, entry);
    }
    if (mediaId && /^\d{8,}$/.test(String(mediaId))) {
      STATE.posterVideos.set(String(mediaId), entry);
    }
    const pending = STATE.playIntent;
    if (pending && pending.owner === String(tweetId)) Promise.resolve().then(() => {
      if (STATE.playIntent === pending) pending.check();
    });
    while (STATE.posterVideos.size > 600) {
      const oldestKey = STATE.posterVideos.keys().next().value;
      STATE.posterVideos.delete(oldestKey);
    }
  }

  function hasRealPromotedMetadata(meta) {
    if (!meta || typeof meta !== "object" || Array.isArray(meta)) return false;
    if (meta.impressionId || meta.advertiser_results || meta.disclosureType || meta.experimentValues) {
      return true;
    }
    return Object.keys(meta).length > 0;
  }

  function harvestVideosFromJSON(root) {
    if (!root || typeof root !== "object") return;
    const stack = [{ node: root, tweetId: null, isPromoted: false }];
    let visited = 0;
    const MAX_NODES = 22000;

    while (stack.length > 0 && visited < MAX_NODES) {
      visited++;
      const current = stack.pop();
      const obj = current.node;
      if (!obj || typeof obj !== "object") continue;

      let tid = current.tweetId;
      let isPromoted = current.isPromoted;
      if (!Array.isArray(obj)) {
        if (
          hasRealPromotedMetadata(obj.promotedMetadata) ||
          hasRealPromotedMetadata(obj.promoted_metadata) ||
          (typeof obj.entryId === "string" && /^promoted[-_]tweet/i.test(obj.entryId))
        ) {
          isPromoted = true;
        }

        if (typeof obj.rest_id === "string" && /^\d{10,}$/.test(obj.rest_id) && (obj.legacy || obj.core || obj.tweet || obj.details)) {
          tid = obj.rest_id;
          if (isPromoted && !STATE.promotedTweetIds.has(tid)) {
            STATE.promotedTweetIds.add(tid);
            markTweetMetadataDirty(tid);
          }
        } else if (typeof obj.id_str === "string" && /^\d{10,}$/.test(obj.id_str) && (obj.extended_entities || obj.entities || obj.full_text)) {
          tid = obj.id_str;
          if (isPromoted && !STATE.promotedTweetIds.has(tid)) {
            STATE.promotedTweetIds.add(tid);
            markTweetMetadataDirty(tid);
          }
        }

        if (obj.video_info && Array.isArray(obj.video_info.variants)) {
          const entry = pickBestFromVariants(obj.video_info.variants);
          if (entry) {
            const mediaTweetId = obj.source_status_id_str || tid;
            const poster = obj.media_url_https || obj.media_url || "";
            const mediaId = obj.id_str || "";
            entry.preview = poster;
            entry.duration = Number(obj.video_info.duration_millis || 0) / 1000;
            storeVideoEntry(mediaTweetId, poster, mediaId, entry);
            if (tid && mediaTweetId && String(tid) !== String(mediaTweetId)) {
              storeVideoEntry(tid, poster, mediaId, entry);
            }
          }
        }

        // Harvest direct stream URLs from legacy player / promo_video_website / video_website cards
        if (tid && obj.binding_values && (Array.isArray(obj.binding_values) || typeof obj.binding_values === "object")) {
          let bmap = null;
          if (Array.isArray(obj.binding_values)) {
            bmap = {};
            for (let bi = 0; bi < obj.binding_values.length; bi++) {
              const b = obj.binding_values[bi];
              if (b && typeof b.key === "string" && b.value && typeof b.value === "object") {
                bmap[b.key] = b.value;
              }
            }
          } else {
            bmap = obj.binding_values;
          }
          const rawStream =
            (bmap.player_stream_url && bmap.player_stream_url.string_value) ||
            (bmap.stream_url && bmap.stream_url.string_value) ||
            (bmap.hls_url && bmap.hls_url.string_value) ||
            (bmap.video_url && bmap.video_url.string_value) ||
            "";
          const rawCT = ((bmap.player_stream_content_type && bmap.player_stream_content_type.string_value) || "").toLowerCase();
          if (
            typeof rawStream === "string" &&
            /^https:\/\//i.test(rawStream) &&
            !rawCT.includes("text/html") &&
            (isPlayableFullMP4(rawStream) || isMasterHLSPlaylist(rawStream) || /mpegurl|video\/mp4|video\/quicktime/i.test(rawCT))
          ) {
            const isHLS = /mpegurl/i.test(rawCT) || /\.m3u8(\?|$|#)/i.test(rawStream);
            const variant = { url: rawStream, content_type: isHLS ? "application/x-mpegURL" : "video/mp4", bitrate: 0 };
            const entry = pickBestFromVariants([variant]);
            if (entry) {
              const poster =
                (bmap.player_image_large && bmap.player_image_large.image_value && bmap.player_image_large.image_value.url) ||
                (bmap.player_image_original && bmap.player_image_original.image_value && bmap.player_image_original.image_value.url) ||
                (bmap.player_image && bmap.player_image.image_value && bmap.player_image.image_value.url) ||
                (bmap.thumbnail_image_large && bmap.thumbnail_image_large.image_value && bmap.thumbnail_image_large.image_value.url) ||
                "";
              const durVal = Number(
                (bmap.content_duration_seconds && (bmap.content_duration_seconds.integer_value || bmap.content_duration_seconds.string_value)) ||
                (bmap.media_duration && (bmap.media_duration.integer_value || bmap.media_duration.string_value)) ||
                0
              );
              const mediaId =
                (bmap.amplify_content_id && bmap.amplify_content_id.string_value) ||
                (bmap.content_id && bmap.content_id.string_value) ||
                "";
              entry.preview = poster;
              entry.duration = Number.isFinite(durVal) && durVal > 0 ? (durVal > 86400 ? durVal / 1000 : durVal) : 0;
              storeVideoEntry(tid, poster, mediaId, entry);
            }
          }
        }

        // Parse stringified unified_card JSON (used by X video-website cards & ad video cards!)
        if (
          typeof obj.string_value === "string" &&
          obj.string_value.length > 20 &&
          obj.string_value.charCodeAt(0) === 123 &&
          (obj.string_value.includes("video_info") || obj.string_value.includes("destination_objects"))
        ) {
          try {
            stack.push({ node: JSON.parse(obj.string_value), tweetId: tid, isPromoted: isPromoted });
          } catch (_) {}
        }

        // Capture external webpage URL from unified_card destination_objects or card binding_values
        if (tid && obj.url_data && typeof obj.url_data.url === "string") {
          storeTweetExternalLink(tid, obj.url_data.url, obj.url_data.vanity || obj.url_data.url);
        }
        if (
          tid &&
          (obj.key === "website_dest_url" || obj.key === "website_url" || obj.key === "card_url") &&
          obj.value &&
          typeof obj.value.string_value === "string"
        ) {
          storeTweetExternalLink(tid, obj.value.string_value, obj.value.string_value);
        }

        const keys = Object.keys(obj);
        for (let i = 0; i < keys.length; i++) {
          const val = obj[keys[i]];
          if (val && typeof val === "object") {
            stack.push({ node: val, tweetId: tid, isPromoted: isPromoted });
          }
        }
      } else {
        for (let i = 0; i < obj.length; i++) {
          const val = obj[i];
          if (val && typeof val === "object") {
            stack.push({ node: val, tweetId: tid, isPromoted: isPromoted });
          }
        }
      }
    }

    if (STATE.promotedTweetIds.size > 800) {
      let excess = STATE.promotedTweetIds.size - 600;
      for (const id of STATE.promotedTweetIds) {
        STATE.promotedTweetIds.delete(id);
        if (--excess <= 0) break;
      }
    }
  }

  function isHomeTimelineGraphQLEndpoint(url) {
    if (!url || typeof url !== "string") return false;
    return /\/(?:i\/api\/)?graphql\/[^/]+\/(?:HomeTimeline|HomeLatestTimeline)\b/i.test(url);
  }

  function hasTimelineCursor(url, body) {
    if (typeof url === "string" && /(?:%22cursor%22|"cursor"|[?&]cursor=[^&]+)/i.test(url)) return true;
    if (typeof body === "string" && /"cursor"\s*:\s*"[^"]+"/i.test(body)) return true;
    return false;
  }

  function isXMediaTimelineEndpoint(url) {
    if (!url || typeof url !== "string") return false;
    // Observe only read-only GraphQL timeline/tweet endpoints; never touch auth, card, or mutation endpoints
    return /\/(?:i\/api\/)?graphql\/[^/]+\/(?:HomeTimeline|HomeLatestTimeline|TweetDetail|TweetResultByRestId|UserTweets|UserTweetsAndReplies|UserMedia|UserHighlightsTweets|SearchTimeline|Bookmarks|BookmarkFolderTimeline|ListLatestTweetsTimeline|CommunityTweetsTimeline|Likes|ExplorePage|GenericTimelineById|TopicLandingPage)/i.test(
      url
    );
  }

  function upgradeAvatarURL(url) {
    if (!url || typeof url !== "string") return "";
    return url.replace("_normal.", "_bigger.");
  }

  function formatThumbnailURL(url) {
    if (!url || typeof url !== "string") return "";
    try {
      const tu = new URL(url);
      if (tu.hostname === "pbs.twimg.com" && tu.pathname.includes("/media/") && !tu.searchParams.has("name")) {
        tu.searchParams.set("name", "small");
      }
      return tu.toString();
    } catch (_) {
      return url;
    }
  }

  function extractUserDisplayFromGraphQL(tweetObj) {
    const u = tweetObj && tweetObj.core && tweetObj.core.user_results && tweetObj.core.user_results.result;
    if (!u) return { name: "", handle: "", avatar: "" };
    const core = u.core || {};
    const leg = u.legacy || {};
    const name = String(core.name || leg.name || "").trim();
    const handle = String(core.screen_name || leg.screen_name || "").trim();
    const avatar = upgradeAvatarURL(String((u.avatar && u.avatar.image_url) || leg.profile_image_url_https || "").trim());
    return { name, handle, avatar };
  }

  function buildSnapshotItemFromGraphQLTweet(rawResult) {
    if (!rawResult || typeof rawResult !== "object") return null;
    let res = rawResult.tweet || rawResult;
    if (!res || res.__typename === "TweetTombstone" || res.__typename === "TweetUnavailable") return null;

    let retweetBy = "";
    let target = res;
    if (res.legacy && res.legacy.retweeted_status_result && res.legacy.retweeted_status_result.result) {
      let inner = res.legacy.retweeted_status_result.result;
      if (inner && inner.tweet) inner = inner.tweet;
      if (inner && inner.rest_id) {
        const outerUser = extractUserDisplayFromGraphQL(res);
        retweetBy = outerUser.name || (outerUser.handle ? `@${outerUser.handle}` : "转推");
        target = inner;
      }
    }

    const restId = String(target.rest_id || (target.legacy && target.legacy.id_str) || "");
    if (!/^\d{6,}$/.test(restId)) return null;

    if (STATE.config.reader?.automatic && isHomeTimelineRoute()) {
      if (rawResult.tweet || res !== target) publicPosts.delete(restId);
      else noteVisibility(target);
    }
    const user = extractUserDisplayFromGraphQL(target);
    const screenName = user.handle || "i";
    const url = `https://x.com/${screenName}/status/${restId}`;

    const noteText =
      target.note_tweet &&
      target.note_tweet.note_tweet_results &&
      target.note_tweet.note_tweet_results.result &&
      target.note_tweet.note_tweet_results.result.text;
    let rawText = String(noteText || (target.legacy && target.legacy.full_text) || "");
    rawText = rawText
      .replace(/&amp;/g, "&")
      .replace(/&lt;/g, "<")
      .replace(/&gt;/g, ">")
      .replace(/\s+/g, " ")
      .trim();

    const mediaList =
      (target.legacy && target.legacy.extended_entities && target.legacy.extended_entities.media) ||
      (target.legacy && target.legacy.entities && target.legacy.entities.media) ||
      [];
    let cleanText = rawText;
    if (mediaList.length > 0) {
      cleanText = cleanText.replace(/\s*https:\/\/t\.co\/[A-Za-z0-9]+\s*$/g, "").trim();
    }

    const mediaThumbs = [];
    let isVideo = false;
    let isGif = false;
    let videoDurationSec = 0;
    let videoStreamUrl = "";

    for (let mIdx = 0; mIdx < mediaList.length && mediaThumbs.length < 20; mIdx++) {
      const m = mediaList[mIdx];
      if (!m || typeof m !== "object") continue;
      const thumb = formatThumbnailURL(String(m.media_url_https || m.media_url || ""));
      if (thumb && !mediaThumbs.includes(thumb)) {
        mediaThumbs.push(thumb);
      }
      if (m.type === "video" || m.type === "animated_gif") {
        isVideo = true;
        if (m.type === "animated_gif") isGif = true;
        if (m.video_info) {
          const durMs = Number(m.video_info.duration_millis) || 0;
          if (durMs > 0) videoDurationSec = Math.max(1, Math.round(durMs / 1000));
          const picked = pickBestFromVariants(m.video_info.variants);
          if (picked && !videoStreamUrl) {
            videoStreamUrl = picked.hls || picked.mp4 || "";
          }
        }
      }
    }

    // Fallback card preview image when tweet has a link card with thumbnail
    if (mediaThumbs.length === 0 && target.card && target.card.legacy && Array.isArray(target.card.legacy.binding_values)) {
      const bvs = target.card.legacy.binding_values;
      for (let b = 0; b < bvs.length; b++) {
        const kv = bvs[b];
        if (!kv || !kv.value || !kv.value.image_value || !kv.value.image_value.url) continue;
        if (/thumbnail_image|summary_photo_image|photo_image_full_size/i.test(kv.key || "")) {
          mediaThumbs.push(kv.value.image_value.url);
          break;
        }
      }
    }

    const snippet = textPrefix(cleanText, 260);

    let authorLabel = "";
    if (user.name && user.handle) {
      authorLabel = `${user.name} @${user.handle}`;
    } else if (user.handle) {
      authorLabel = `@${user.handle}`;
    } else if (user.name) {
      authorLabel = user.name;
    }
    authorLabel = textPrefix(authorLabel, 52);

    const item = {
      url: url,
      title: authorLabel || textPrefix(snippet, 50) || url,
      subtitle: snippet,
      authorName: user.name,
      authorHandle: user.handle,
      authorAvatarUrl: user.avatar,
      mediaThumbUrls: mediaThumbs,
      isVideo: isVideo,
      isGif: isGif,
      videoDurationSec: videoDurationSec,
      videoStreamUrl: mediaList.filter(m => m?.video_info).length > 1 ? "" : videoStreamUrl,
      retweetBy: retweetBy
    };
    STATE.graphqlTweetsById.set(restId, item);
    if (STATE.graphqlTweetsById.size > 320) {
      const oldestKey = STATE.graphqlTweetsById.keys().next().value;
      STATE.graphqlTweetsById.delete(oldestKey);
    }
    return item;
  }

  function extractTopHomeTweetsFromJSON(root, limit) {
    const maxCount = limit || 15;
    if (!root || typeof root !== "object") return [];

    let instructions =
      (root.data &&
        root.data.home &&
        root.data.home.home_timeline_urt &&
        root.data.home.home_timeline_urt.instructions) ||
      null;

    // Fallback search in case X renames the top wrapper key
    if (!Array.isArray(instructions)) {
      const queue = [root];
      let steps = 0;
      while (queue.length && steps < 400) {
        steps++;
        const cur = queue.shift();
        if (!cur || typeof cur !== "object") continue;
        if (Array.isArray(cur.instructions)) {
          instructions = cur.instructions;
          break;
        }
        const keys = Object.keys(cur);
        for (let i = 0; i < keys.length; i++) {
          const v = cur[keys[i]];
          if (v && typeof v === "object") queue.push(v);
        }
      }
    }

    if (!Array.isArray(instructions)) return [];

    const out = [];
    const seenUrls = new Set();

    const pushTweetResult = (rawResult) => {
      if (out.length >= maxCount) return;
      const item = buildSnapshotItemFromGraphQLTweet(rawResult);
      if (!item || seenUrls.has(item.url)) return;
      seenUrls.add(item.url);
      out.push(item);
    };

    for (let i = 0; i < instructions.length && out.length < maxCount; i++) {
      const inst = instructions[i];
      if (!inst || typeof inst !== "object") continue;

      const entries = [];
      if (Array.isArray(inst.entries)) {
        for (let j = 0; j < inst.entries.length; j++) entries.push(inst.entries[j]);
      } else if (inst.entry && typeof inst.entry === "object") {
        entries.push(inst.entry);
      }

      for (let j = 0; j < entries.length && out.length < maxCount; j++) {
        const entry = entries[j];
        if (!entry || typeof entry !== "object") continue;
        const entryId = String(entry.entryId || "").toLowerCase();
        if (
          entryId.startsWith("promoted") ||
          entryId.includes("promoted-tweet") ||
          entryId.startsWith("cursor-") ||
          entryId.startsWith("who-to-follow") ||
          entryId.startsWith("message-")
        ) {
          continue;
        }

        const content = entry.content;
        if (!content || typeof content !== "object") continue;

        if (content.itemContent && typeof content.itemContent === "object") {
          const ic = content.itemContent;
          if (ic.promotedMetadata) continue;
          if (ic.tweet_results && ic.tweet_results.result) {
            pushTweetResult(ic.tweet_results.result);
          }
        } else if (Array.isArray(content.items)) {
          // Conversation module on Home: include non-promoted tweets inside
          for (let k = 0; k < content.items.length && out.length < maxCount; k++) {
            const sub = content.items[k];
            const subId = String((sub && sub.entryId) || "").toLowerCase();
            if (subId.includes("promoted")) continue;
            const ic = sub && sub.item && sub.item.itemContent;
            if (!ic || ic.promotedMetadata) continue;
            if (ic.tweet_results && ic.tweet_results.result) {
              pushTweetResult(ic.tweet_results.result);
            }
          }
        }
      }
    }

    return out;
  }

  function homeKey(row) {
    return row.url.match(/\/status\/(\d+)/)?.[1] || row.url;
  }

  function homeSelection() {
    const selected = document.querySelector?.('[role="tablist"] [role="tab"][aria-selected="true"]');
    const label = (selected?.textContent || "").trim().toLowerCase();
    if (["following","正在关注","跟隨中","正在關注","フォロー中","팔로잉"].includes(label)) return "following";
    if (["for you","为你推荐","為你推薦","おすすめ","추천"].includes(label)) return "forYou";
    return "unknown";
  }

  function selectHomeLane(lane = homeSelection()) {
    if (lane === STATE.homeLane) return;
    if (pendingRestore && lane !== "unknown" && lane !== pendingRestore.lane) cancelCardRestore();
    if (STATE.currentHomeTop15.length && STATE.homeLane !== "unknown") {
      STATE.homeBatches.set(STATE.homeLane, { rows: STATE.currentHomeTop15, confirmed: STATE.confirmedHome });
    }
    STATE.priorLaneKeys = new Set(STATE.currentHomeTop15.map(homeKey));
    const prior = STATE.homeBatches.get(lane);
    STATE.homeLane = lane;
    STATE.homeSerial++;
    STATE.currentHomeTop15 = prior?.rows || [];
    STATE.confirmedHome = !!prior?.confirmed;
    STATE.lastHomeFeedSignature = "";
    postMessage({type:"homeLane", lane, epoch:STATE.homeEpoch});
    if (prior) emitHomeFeedLoadedIfChanged(prior.rows, true, prior.fresh ? "replace" : "restore");
    if (prior) prior.fresh = false;
  }

  function emitHomeFeedLoadedIfChanged(items, force, source = "enrich") {
    if (!STATE.config.recordHomeSnapshots || !Array.isArray(items) || !items.length) return;
    const capped = items.slice(0, 15);
    const sig = JSON.stringify(capped);
    if (!force && sig === STATE.lastHomeFeedSignature) return;
    STATE.lastHomeFeedSignature = sig;
    postMessage({type:"homeFeedLoaded", items:capped, lane:STATE.homeLane, source,
      epoch:STATE.homeEpoch, serial:STATE.homeSerial});
  }

  function hasClearCacheInstruction(root) {
    try {
      const insts =
        root &&
        root.data &&
        root.data.home &&
        root.data.home.home_timeline_urt &&
        root.data.home.home_timeline_urt.instructions;
      if (!Array.isArray(insts)) return false;
      return insts.some((inst) => inst && (inst.type === "TimelineClearCache" || inst.type === "TimelineReplaceEntry"));
    } catch (_) {
      return false;
    }
  }

  function resolveURLString(input) {
    try {
      if (typeof input === "string") return input;
      if (input && typeof input.url === "string") return input.url;
      if (input && typeof input.href === "string") return input.href;
      if (input && typeof input.toString === "function") return String(input);
    } catch (_) {}
    return "";
  }

  function isTopHomeRequest(url, body) {
    return !hasTimelineCursor(url, body) || (typeof body === "string" && /"(?:ptr|pull_to_refresh)"/i.test(body));
  }

  function notifyHomeTimelineRefreshed(address = "", isTop = true) {
    if (!STATE.config.recordHomeSnapshots || !isHomeTimelineRoute()) return null;
    selectHomeLane();
    const lane = /\/HomeLatestTimeline\b/i.test(address) ? "following"
      : /\/HomeTimeline\b/i.test(address) ? "forYou" : STATE.homeLane;
    if (isTop) STATE.requestByLane.set(lane, ++STATE.homeSerial);
    return { lane, serial:STATE.requestByLane.get(lane) || 0, epoch:STATE.homeEpoch, route:STATE.routeSeq };
  }

  function handleHomeTimelineJSONResponse(parsed, isTopReq, token) {
    if (!STATE.config.recordHomeSnapshots || !isHomeTimelineRoute()) return;
    selectHomeLane();
    if (token && (token.epoch !== STATE.homeEpoch || token.route !== STATE.routeSeq ||
        token.serial !== (STATE.requestByLane.get(token.lane) || 0))) return;
    const extracted = extractTopHomeTweetsFromJSON(parsed, 15);
    if (!extracted.length) return;
    if (token && token.lane !== STATE.homeLane) {
      if (isTopReq && token.lane !== "unknown") {
        STATE.homeBatches.set(token.lane, {rows:extracted.slice(0,15), confirmed:true, fresh:true});
      }
      return;
    }
    const prev = STATE.currentHomeTop15;
    const atTop = isTopReq === true;
    if (!atTop && (!prev.length || prev.length >= 15)) return;
    const seen = new Set();
    const next = [];
    // A short new batch cannot borrow rows from an unrelated or unknown feed.
    const overlaps = prev.some(p => extracted.some(n => homeKey(n) === homeKey(p)));
    const incremental = atTop && token && token.lane !== "unknown" && overlaps && !hasClearCacheInstruction(parsed);
    const rows = !atTop ? prev.concat(extracted) : incremental ? extracted.concat(prev) : extracted;
    for (const row of rows) {
      const key = homeKey(row);
      if (seen.has(key)) continue;
      seen.add(key);
      next.push(row);
      if (next.length === 15) break;
    }
    STATE.confirmedHome = true;
    STATE.currentHomeTop15 = next;
    emitHomeFeedLoadedIfChanged(next, atTop, atTop ? "replace" : "enrich");
  }

  function cacheTweetsFromAnyGraphQL(root) {
    if (!root || typeof root !== "object") return;
    const stack = [root];
    let visited = 0;
    let cachedCount = 0;
    const MAX_NODES = 10000;
    while (stack.length > 0 && visited < MAX_NODES && cachedCount < 40) {
      visited++;
      const cur = stack.pop();
      if (!cur || typeof cur !== "object") continue;
      if (Array.isArray(cur)) {
        for (let i = 0; i < cur.length; i++) {
          const v = cur[i];
          if (v && typeof v === "object") stack.push(v);
        }
        continue;
      }
      if (cur.tweet_results && cur.tweet_results.result) {
        if (buildSnapshotItemFromGraphQLTweet(cur.tweet_results.result)) {
          cachedCount++;
        }
      } else if (cur.tweetResult && cur.tweetResult.result) {
        if (buildSnapshotItemFromGraphQLTweet(cur.tweetResult.result)) {
          cachedCount++;
        }
      }
      const keys = Object.keys(cur);
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        if (k === "tweet_results" || k === "tweetResult") continue;
        const v = cur[k];
        if (v && typeof v === "object") stack.push(v);
      }
    }
  }

  function handleGraphQLParsedObject(reqUrl, parsed, isTopReq, needsVideoWalk, token, topicPath) {
    if (!parsed || typeof parsed !== "object") return;
    // X can cache a completed tab even if we have already switched away.
    // Keep the ID mapping for a later visit, without updating another route.
    if (topicPath) rememberExploreTitles(topicPath, parsed, token?.route);
    if (token && token.route !== STATE.routeSeq) return;
    if (parsed.data == null && Array.isArray(parsed.errors) && parsed.errors.length > 0) {
      reportWebFailure(reqUrl, 0, token, "service", parsed.errors[0]?.code);
    }
    const isHome = isHomeTimelineGraphQLEndpoint(reqUrl) || (isHomeTimelineRoute() && !!(parsed.data && parsed.data.home));
    if (isHome && !token && STATE.config.reader?.automatic && isHomeTimelineRoute()) cacheTweetsFromAnyGraphQL(parsed);
    if (isHome && token) {
      handleHomeTimelineJSONResponse(parsed, isTopReq, token);
    } else if (/\/(?:TweetDetail|TweetResultByRestId|UserTweets|SearchTimeline|Bookmarks|Likes|ListLatestTweetsTimeline)\b/i.test(reqUrl)) {
      cacheTweetsFromAnyGraphQL(parsed);
      // If currently viewing a tweet detail page, immediately enrich its Browsing History entry
      const statusMatch = (window.location.pathname || "").match(/\/status\/(\d+)/);
      if (statusMatch && statusMatch[1] && STATE.graphqlTweetsById.has(statusMatch[1])) {
        const meta = buildRichPageVisitMeta();
        if (meta && meta.url) {
          postMessage(Object.assign({ type: "spaNavigation", enrichmentOnly: true }, meta));
        }
      }
    }
    if (needsVideoWalk) {
      harvestVideosFromJSON(parsed);
    }
  }

  // Only emit bounded status codes and fixed failure categories. Never forward the response.
  let diagnosticRoute = -1, diagnosticCount = 0;
  function canDiagnosePage() {
    return STATE.config.diagnostics && isXSite &&
      /^\/(?:$|home(?:\/|$)|explore(?:\/|$)|settings(?:\/|$)|i\/flow\/uls_|[^/]+\/status\/\d+)/.test(window.location.pathname);
  }
  function canDiagnoseAPI(url) {
    if (!canDiagnosePage()) return false;
    try {
      const target = new URL(url, window.location.href);
      return /^https:\/\/(?:(?:www|api|m|mobile)\.)?(?:x|twitter)\.com$/.test(target.origin) &&
        /^\/(?:i\/api|graphql|1\.1|2)\//.test(target.pathname);
    } catch (_) { return false; }
  }
  function reportWebFailure(url, status, token, kind = "http", code) {
    if (token?.route !== STATE.routeSeq || !canDiagnoseAPI(url)) return;
    if (status !== 0 && !(Number.isInteger(status) && status >= 400 && status <= 599)) return;
    if (diagnosticRoute !== token.route) { diagnosticRoute = token.route; diagnosticCount = 0; }
    if (diagnosticCount >= 8) return;
    diagnosticCount++;
    if (kind === "service") {
      const message = {type:"webServiceError"};
      if (Number.isInteger(code) && code > 0 && code <= 9999) message.code = code;
      postMessage(message);
    } else if (kind === "decode") {
      postMessage({type:"webDecode"});
    } else {
      postMessage({type:"webFailure", status});
    }
  }

  function handleGraphQLResponseText(reqUrl, txt, isTopReq, token, topicPath) {
    if (!txt || typeof txt !== "string") return;
    const isHome = isHomeTimelineGraphQLEndpoint(reqUrl) || (isHomeTimelineRoute() && txt.includes('"home_timeline_urt"'));
    const isDetailOrFeed = /\/(?:TweetDetail|TweetResultByRestId|UserTweets|SearchTimeline|SearchByRawQuery|Bookmarks|Likes|ListLatestTweetsTimeline)\b/i.test(reqUrl);
    const needsVideoWalk =
      txt.includes("video_info") ||
      txt.includes("unified_card") ||
      txt.includes("player_stream_url") ||
      txt.includes("promotedMetadata") ||
      txt.includes("promoted-tweet");
    if (!topicPath && !isHome && !isDetailOrFeed && !needsVideoWalk) return;

    // Defer JSON parsing slightly so X's React paints first without main-thread contention
    setTimeout(() => {
      try {
        let parsed;
        try { parsed = JSON.parse(txt); }
        catch (_) { reportWebFailure(reqUrl, 0, token, "decode"); return; }
        handleGraphQLParsedObject(reqUrl, parsed, isTopReq, needsVideoWalk, token, topicPath);
      } catch (_) {}
    }, topicPath ? 0 : 60);
  }

  // Observe X's timeline/tweet/card JSON API responses in-memory to map exact highest-bitrate MP4 & top-15 Home snapshots
  const origFetch = window.fetch;
  if (typeof origFetch === "function") {
    window.fetch = function (input, init) {
      let reqUrl = "";
      let reqBody = "";
      try {
        reqUrl = resolveURLString(input);
        if (init && typeof init.body === "string") reqBody = init.body;
      } catch (_) {}
      recordSniffedVideoURL(reqUrl);
      const isHomeEndpoint = isHomeTimelineGraphQLEndpoint(reqUrl);
      const isTopReq = isTopHomeRequest(reqUrl, reqBody);
      const token = isHomeEndpoint ? notifyHomeTimelineRefreshed(reqUrl, isTopReq) :
        { lane:STATE.homeLane, serial:STATE.requestByLane.get(STATE.homeLane) || 0, epoch:STATE.homeEpoch, route:STATE.routeSeq };
      const promise = origFetch.apply(this, arguments);
      const parseResponse = isHomeEndpoint || isXMediaTimelineEndpoint(reqUrl) || /\/graphql\//i.test(reqUrl);
      if (parseResponse || canDiagnoseAPI(reqUrl)) {
        promise
          .then((resp) => {
            try {
              if (!resp?.ok) { reportWebFailure(reqUrl, resp?.status, token); return; }
              if (!parseResponse || resp.bodyUsed) return;
              const ct = (resp.headers && resp.headers.get("content-type")) || "";
              if (!ct.includes("json")) return;
              const cloned = resp.clone();
              cloned
                .text()
                .then((txt) => handleGraphQLResponseText(reqUrl, txt, isTopReq, token))
                .catch(() => {});
            } catch (_) {}
          })
          .catch(error => {
            if (error?.name !== "AbortError") reportWebFailure(reqUrl, 0, token);
          });
      }
      return promise;
    };
  }

  const isXSite = /^https:\/\/(?:(?:www|m|mobile)\.)?(?:x|twitter)\.com$/.test(window.location.origin);
  // X returned only pagination cursors for these three Chinese Explore feeds.
  // Keep X's own request, rendering and UI language. Scope the content locale
  // to this read only, including when a request object is opened again.
  const exploreTopics = new Map([
    ["/explore/tabs/news", "新闻"],
    ["/explore/tabs/sports", "体育"],
    ["/explore/tabs/entertainment", "娱乐"]
  ]);
  const exploreRequests = new WeakMap();
  const sportsPath = "/explore/tabs/sports";
  const sportsKey = "nx-sports-retry-until";
  let emptySportsRoute = null;
  function sportsAlternate() {
    try {
      const remaining = Number(window.sessionStorage.getItem(sportsKey)) - Date.now();
      return remaining > 0 && remaining <= 600000;
    } catch (_) { return false; }
  }
  // Only retry an empty first page when X also renders its missing-page state.
  // X issues its own request on reload. The tab-local deadline prevents loops.
  function recoverSports(path) {
    if (reportedDraft || window.navigator?.onLine === false ||
        path !== sportsPath || emptySportsRoute !== STATE.routeSeq || sportsAlternate() ||
        document.hidden || window.location.search || window.location.hash ||
        document.querySelector('main [data-testid="trend"], main article, [role="dialog"], textarea, [contenteditable="true"]')) return false;
    emptySportsRoute = null;
    try {
      window.sessionStorage.setItem(sportsKey, String(Date.now() + 600000));
      if (!sportsAlternate()) return false;
      window.location.replace(window.location.href);
      return true;
    } catch (_) { return false; }
  }
  function isExploreTopicRequest(method, url) {
    if (!isXSite || !exploreTopics.has(window.location.pathname) || !/^GET$/i.test(method)) return false;
    const dest = new URL(url, window.location.href);
    return !dest.username && !dest.password &&
      (dest.origin === window.location.origin || /^https:\/\/(?:api\.)?(?:x|twitter)\.com$/.test(dest.origin)) &&
      /^\/(?:i\/api\/)?graphql\/[^/]+\/GenericTimelineById$/.test(dest.pathname);
  }

  const origXHROpen = XMLHttpRequest.prototype.open;
  const origXHRHeader = XMLHttpRequest.prototype.setRequestHeader;
  const origXHRSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function (method, url) {
    exploreRequests.delete(this);
    try {
      this.__nxURL = resolveURLString(url);
      if (isExploreTopicRequest(method, this.__nxURL)) exploreRequests.set(this, { path: window.location.pathname });
      recordSniffedVideoURL(this.__nxURL);
    } catch (_) {}
    return origXHROpen.apply(this, arguments);
  };
  XMLHttpRequest.prototype.setRequestHeader = function (name, value) {
    const topic = exploreRequests.get(this);
    if (topic && topic.path === window.location.pathname &&
        /^x-twitter-client-language$/i.test(name) && /^zh(?:-cn|-tw)?$/i.test(value)) {
      topic.localize = true;
      return origXHRHeader.call(this, name, topic.path === sportsPath && sportsAlternate() ? "ja" : "en");
    }
    return origXHRHeader.apply(this, arguments);
  };
  XMLHttpRequest.prototype.send = function (body) {
    try {
      const topic = exploreRequests.get(this);
      const topicPath = topic?.localize ? topic.path : null;
      const url = this.__nxURL || "";
      const bodyStr = typeof body === "string" ? body : "";
      const isHomeEndpoint = isHomeTimelineGraphQLEndpoint(url);
      const isTopReq = isTopHomeRequest(url, bodyStr);
      const token = isHomeEndpoint ? notifyHomeTimelineRefreshed(url, isTopReq) :
        { lane:STATE.homeLane, serial:STATE.requestByLane.get(STATE.homeLane) || 0, epoch:STATE.homeEpoch, route:STATE.routeSeq };
      if (canDiagnoseAPI(url)) {
        let aborted = false;
        const abort = () => { aborted = true; };
        this.addEventListener("abort", abort, {once:true});
        this.addEventListener("loadend", function () {
          this.removeEventListener("abort", abort);
          if (!aborted && this.__nxURL === url && (!this.status || this.status >= 400)) {
            reportWebFailure(url, this.status, token);
          }
        }, {once:true});
      }
      if (isHomeEndpoint || isXMediaTimelineEndpoint(url) || /\/graphql\//i.test(url)) {
        this.addEventListener("load", function () {
          try {
            if (this.__nxURL !== url || this.status >= 400) return;
            if (this.responseType === "" || this.responseType === "text") {
              handleGraphQLResponseText(url, this.responseText, isTopReq, token, topicPath);
            } else if (this.responseType === "json" && this.response && typeof this.response === "object") {
              const obj = this.response;
              setTimeout(() => {
                try {
                  handleGraphQLParsedObject(url, obj, isTopReq, true, token, topicPath);
                } catch (_) {}
              }, topicPath ? 0 : 60);
            } else if (this.responseType === "arraybuffer" && this.response && typeof TextDecoder === "function") {
              const decoded = new TextDecoder("utf-8").decode(this.response);
              handleGraphQLResponseText(url, decoded, isTopReq, token, topicPath);
            }
          } catch (_) {}
        }, { once: true });
      }
    } catch (_) {}
    return origXHRSend.apply(this, arguments);
  };

  // Match X's own rendered story name to its public ID. Only the ID leaves
  // the page, and each result belongs to one story and navigation.
  const exploreNames = new Map();
  const titleTranslations = new Map();
  const renderedTitles = new WeakMap();
  const skippedTitles = new Set();
  let pendingTitles = null;
  let titleLanguage = "";

  function rememberExploreTitles(path, response, route) {
    if (!exploreTopics.has(path) || !response.data) return;
    const names = exploreNames.get(path) || new Map();
    const stack = [response.data];
    let visited = 0, cursors = 0, entries = 0;
    while (stack.length && ++visited <= 10000) {
      const item = stack.pop();
      if (typeof item.entryId === "string") {
        if (item.content?.entryType === "TimelineTimelineCursor" || /^cursor-/.test(item.entryId)) cursors++;
        else entries++;
      }
      if (item.itemType === "TimelineTrend" && item.is_ai_trend === true) {
        const name = item.name;
        const link = item.trend_url?.url || item.trend_metadata?.url?.url;
        const story = /^twitter:\/\/trending\/([0-9]{8,24})(?:[?#].*)?$/.exec(link || "")?.[1];
        if (story && typeof name === "string" && name.length <= 300 && !/[\r\n]/.test(name) &&
            (/[\u3040-\u30ff]/.test(name) || (/[A-Za-z]/.test(name) && !/[\u3400-\u9fff]/.test(name)))) {
          names.delete(name.trim());
          names.set(name.trim(), story);
        }
        continue;
      }
      for (const child of Object.values(item)) {
        if (child && typeof child === "object") stack.push(child);
      }
    }
    while (names.size > 60) names.delete(names.keys().next().value);
    exploreNames.set(path, names);
    if (window.location.pathname === path) {
      scheduleExploreTitles();
      if (path === sportsPath && route === STATE.routeSeq) {
        emptySportsRoute = !response.errors?.length && !stack.length && cursors >= 2 && !entries && !names.size ? route : null;
        if (emptySportsRoute !== null) syncMissingPageLink();
      }
    }
  }

  let titleFramePending = false;
  function scheduleExploreTitles() {
    if (titleFramePending || document.hidden || !exploreNames.has(window.location.pathname)) return;
    titleFramePending = true;
    // X may mount cards either before or after its XHR load listener.
    const sync = () => {
      titleFramePending = false;
      if (!document.hidden) syncExploreTitles();
    };
    if (window.requestAnimationFrame) window.requestAnimationFrame(sync);
    else queueMicrotask(sync);
  }

  // Only rewrite the complete time/category/count subtitle of an Explore card.
  // Unknown formats, standalone labels and post text remain as supplied by X.
  function exploreSubtitle(input, language) {
    const jp = /^(速報|トレンド|今話題|(?:\d+)(?:秒|分|時間|日|週間|か月|年)前)\s*·\s*(スポーツ|その他|ニュース|エンターテインメント)\s*·\s*([\d,]+)件のポスト$/.exec(input);
    if (jp) {
      const time = jp[1].replace(/(\d+)(秒|分|時間|日|週間|か月|年)前/, (_, n, unit) =>
        n + " " + ({秒:"seconds",分:"minutes",時間:"hours",日:"days",週間:"weeks",か月:"months",年:"years"})[unit] + " ago");
      const category = {スポーツ:"Sports",その他:"Other",ニュース:"News",エンターテインメント:"Entertainment"}[jp[2]];
      input = (/^\d/.test(time) ? time : "Trending now") + " · " + category + " · " + jp[3] + " posts";
    }
    const match = /^(Trending now|Just now|(\d+) (second|minute|hour|day|week|month|year)s? ago)\s*·\s*(News|Sports|Entertainment|Other)\s*·\s*(\d{1,3}(?:,\d{3})+|\d+(?:\.\d+)?)([KMB]?) posts?$/i.exec(input);
    if (!match) return null;
    const tw = language === "zh-tw";
    const units = { second:"秒", minute:tw?"分鐘":"分钟", hour:tw?"小時":"小时",
                    day:"天", week:tw?"週":"周", month:tw?"個月":"个月", year:"年" };
    const categories = { news:tw?"新聞":"新闻", sports:tw?"體育":"体育", entertainment:tw?"娛樂":"娱乐", other:"其他" };
    const time = match[2] ? match[2] + units[match[3].toLowerCase()] + "前" :
      /^Trending/i.test(match[1]) ? (tw?"正在熱議":"正在热议") : (tw?"剛剛":"刚刚");
    const count = Number(match[5].replace(/,/g, "")) * ({K:1e3,M:1e6,B:1e9}[match[6].toUpperCase()] || 1);
    if (!Number.isSafeInteger(Math.round(count))) return null;
    const compact = count >= 1e8 ? Number((count / 1e8).toFixed(2)) + (tw?"億":"亿") :
      count >= 1e4 ? Number((count / 1e4).toFixed(2)) + (tw?"萬":"万") : Math.round(count);
    return time + " · " + categories[match[4].toLowerCase()] + " · " + compact + (tw?" 則貼文":" 条帖子");
  }

  function syncExploreTitles() {
    const path = window.location.pathname;
    const names = exploreNames.get(path);
    if (!names) return;
    const language = STATE.config.exploreTitleLanguage || "";
    if (language !== titleLanguage) {
      titleLanguage = language;
      titleTranslations.clear();
      skippedTitles.clear();
      pendingTitles = null;
    }
    const needed = new Set();
    for (const span of document.querySelectorAll('main [data-testid="trend"] div[dir] > span, main [data-testid="trend"] span[dir] > span')) {
      const node = span.firstChild;
      if (span.childNodes.length !== 1 || node?.nodeType !== 3) continue;
      const saved = renderedTitles.get(node);
      const original = saved && node.data === saved.text ? saved.original : node.data;
      const name = original.trim();
      const story = names.get(name);
      const subtitle = !story && language && name.includes("·") ? exploreSubtitle(name, language) : null;
      if (!story && !subtitle && !saved) continue;
      if (titleTranslations.get(story)?.expires <= Date.now()) titleTranslations.delete(story);
      const text = subtitle || titleTranslations.get(story)?.text || original;
      if (node.data !== text) {
        node.data = text;
        if (text === original) renderedTitles.delete(node);
        else renderedTitles.set(node, { original, text });
      }
      if (story && language && !titleTranslations.has(story) && !skippedTitles.has(story) && needed.size < 8) {
        needed.add(story);
      }
    }
    if (!needed.size || pendingTitles || document.hidden) return;
    const id = "titles_" + documentID + "_" + ++STATE.translationSeq;
    pendingTitles = { id, path, needed };
    postMessage({ type: "loadExploreTitles", requestId: id, path, stories: [...needed] });
  }

  window.__nxExploreTitle = function (id, story, title) {
    const batch = pendingTitles;
    if (!batch || batch.id !== id || batch.path !== window.location.pathname || !batch.needed.delete(story)) return;
    if (!batch.needed.size) pendingTitles = null;
    if (typeof title === "string" && title.trim() && title.length <= 600) {
      titleTranslations.set(story, {text:title.trim(), expires:Date.now()+600000});
    } else {
      skippedTitles.add(story);
      if (skippedTitles.size > 120) skippedTitles.delete(skippedTitles.values().next().value);
    }
    while (titleTranslations.size > 120) titleTranslations.delete(titleTranslations.keys().next().value);
    syncExploreTitles();
  };

  // Block programmatic window.open popups triggered by video-card taps
  const origWindowOpen = window.open;
  if (typeof origWindowOpen === "function") {
    window.open = function (url) {
      if (Date.now() - STATE.lastVideoTapAt < 450) {
        return null;
      }
      return origWindowOpen.apply(this, arguments);
    };
  }

  function extractTweetPermalinkAndAuthor(article) {
    let permalink = window.location.href;
    let author = "";
    let authorName = "";
    let authorHandle = "";
    let authorAvatarUrl = "";
    let mediaThumbUrls = [];
    let isVideo = false;
    let isGif = false;
    let videoStreamUrl = "";

    if (article) {
      const timeEl = article.querySelector("time");
      const timeLink = timeEl && timeEl.closest("a[href]");
      if (timeLink && timeLink.href && timeLink.href.includes("/status/")) {
        permalink = timeLink.href;
      } else {
        const statusA = article.querySelector('a[href*="/status/"]');
        if (statusA && statusA.href) permalink = statusA.href;
      }

      const userNameEl = article.querySelector('[data-testid="User-Name"]');
      if (userNameEl) {
        const raw = (userNameEl.textContent || "").trim().replace(/\s+/g, " ");
        author = textPrefix(raw.split("·")[0].trim(), 52);
        const handleMatch = author.match(/@([A-Za-z0-9_]{1,30})/);
        if (handleMatch && handleMatch[1]) {
          authorHandle = handleMatch[1];
          authorName = author.slice(0, handleMatch.index).trim();
        } else {
          authorName = author;
        }
      }

      const avatarImg =
        article.querySelector('[data-testid="Tweet-User-Avatar"] img[src*="profile_images"]') ||
        article.querySelector('img[src*="pbs.twimg.com/profile_images/"]');
      if (avatarImg && avatarImg.src) {
        authorAvatarUrl = upgradeAvatarURL(avatarImg.src);
      }

      const photoImgs = article.querySelectorAll('[data-testid="tweetPhoto"] img[src*="pbs.twimg.com/media/"]');
      for (let i = 0; i < photoImgs.length && mediaThumbUrls.length < 20; i++) {
        const src = photoImgs[i] && photoImgs[i].src;
        if (src && belongsToTweet(photoImgs[i], article) && !mediaThumbUrls.includes(src)) {
          mediaThumbUrls.push(formatThumbnailURL(src));
        }
      }

      const localVideos = Array.from(article.querySelectorAll("video")).filter(v => belongsToTweet(v, article));
      const videoEl = localVideos[0];
      const videoNode = article.querySelector('[data-testid="videoPlayer"], [data-testid="videoComponent"], video');
      if (videoNode) {
        isVideo = true;
        const matched = typeof resolveExactVideoForTweet === "function" ? resolveExactVideoForTweet(article, videoEl) : null;
        if (matched && matched.url) {
          if (localVideos.length === 1 && (STATE.tweetVideos.get(extractTweetID(article)) || []).length <= 1) videoStreamUrl = matched.url;
        }
        if (typeof isGIFMedia === "function" && isGIFMedia(videoNode, videoEl, matched)) {
          isGif = true;
        }
        const poster = (videoEl && videoEl.getAttribute("poster")) || "";
        if (poster && /^https?:\/\//i.test(poster) && !mediaThumbUrls.includes(poster)) {
          mediaThumbUrls.unshift(poster);
          if (mediaThumbUrls.length > 20) mediaThumbUrls = mediaThumbUrls.slice(0, 20);
        } else if (mediaThumbUrls.length === 0) {
          const thumbImg = videoNode.querySelector('img[src*="twimg.com"]');
          if (thumbImg && thumbImg.src) {
            mediaThumbUrls.push(thumbImg.src);
          }
        }
      }
    }
    return {
      permalink,
      author,
      authorName,
      authorHandle,
      authorAvatarUrl,
      mediaThumbUrls,
      isVideo,
      isGif,
      videoStreamUrl
    };
  }

  function buildRichPageVisitMeta() {
    const href = window.location.href;
    const path = window.location.pathname || "";
    const statusMatch = path.match(/\/status\/(\d+)/);
    if (statusMatch && statusMatch[1]) {
      const cached = STATE.graphqlTweetsById.get(statusMatch[1]) || null;
      const focal = typeof findFocalDetailTweet === "function" ? findFocalDetailTweet(statusMatch[1]) : null;
      if (focal) {
        const meta = extractTweetPermalinkAndAuthor(focal);
        const textEl = focal.querySelector('[data-testid="tweetText"]');
        const snippet = textEl ? textPrefix((textEl.textContent || "").trim().replace(/\s+/g, " "), 260) : "";
        if (meta.author || snippet || meta.mediaThumbUrls.length > 0 || cached) {
          return {
            url: href,
            title: meta.author || (cached && cached.title) || textPrefix(snippet, 50) || document.title || href,
            subtitle: snippet || (cached && cached.subtitle) || "",
            authorName: meta.authorName || (cached && cached.authorName) || "",
            authorHandle: meta.authorHandle || (cached && cached.authorHandle) || "",
            authorAvatarUrl: meta.authorAvatarUrl || (cached && cached.authorAvatarUrl) || "",
            mediaThumbUrls: meta.mediaThumbUrls.length ? meta.mediaThumbUrls : ((cached && cached.mediaThumbUrls) || []),
            isVideo: meta.isVideo || !!(cached && cached.isVideo),
            isGif: meta.isGif || !!(cached && cached.isGif),
            videoDurationSec: (cached && cached.videoDurationSec) || 0,
            videoStreamUrl: meta.videoStreamUrl || (cached && cached.videoStreamUrl) || "",
            retweetBy: (cached && cached.retweetBy) || ""
          };
        }
      } else if (cached) {
        return Object.assign({}, cached, { url: href });
      }
    }
    // Profile page enrichment
    const segs = path.split("/").filter(Boolean);
    if (segs.length === 1 && !/^(?:home|explore|notifications|messages|search|settings|compose|i|login)$/i.test(segs[0])) {
      const userHeader = document.querySelector('[data-testid="UserName"]');
      const avatarImg = document.querySelector(`[data-testid="UserAvatar-Container-${segs[0]}"] img, [data-testid^="UserAvatar-Container-"] img[src*="profile_images"]`);
      const bioEl = document.querySelector('[data-testid="UserDescription"]');
      if (userHeader) {
        const txt = textPrefix((userHeader.textContent || "").trim().replace(/\s+/g, " "), 60);
        const displayName = txt.replace(new RegExp(`@${segs[0]}`, "i"), "").trim();
        const bio = bioEl ? textPrefix((bioEl.textContent || "").trim().replace(/\s+/g, " "), 140) : "";
        if (txt) {
          return {
            url: href,
            title: displayName || txt,
            subtitle: bio || `@${segs[0]}`,
            authorName: displayName || txt,
            authorHandle: segs[0],
            authorAvatarUrl: avatarImg && avatarImg.src ? upgradeAvatarURL(avatarImg.src) : "",
            mediaThumbUrls: [],
            isVideo: false,
            isGif: false,
            videoStreamUrl: ""
          };
        }
      }
    }
    return {
      url: href,
      title: document.title || href,
      subtitle: "",
      authorName: "",
      authorHandle: "",
      authorAvatarUrl: "",
      mediaThumbUrls: [],
      isVideo: false,
      isGif: false,
      videoStreamUrl: ""
    };
  }

  // SPA navigation tracking for accurate local browsing history (immediate + delayed rich metadata enrichment)
  function reportCurrentPageVisit(force) {
    try {
      const meta = buildRichPageVisitMeta();
      if (!meta || !meta.url) return;
      if (force || meta.url !== STATE.lastReportedSPAURL) {
        STATE.lastReportedSPAURL = meta.url;
        postMessage(Object.assign({ type: "spaNavigation" }, meta));
      }
    } catch (_) {}
  }

  // X's mobile drawer still points to the retired Follow People route.
  // Let the drawer finish closing, then replace just that history entry.
  function repairFollowRoute(initial = false) {
    if (!isXSite || !/^\/i\/follow_people\/?$/.test(window.location.pathname)) return false;
    const url = window.location.href;
    const replace = () => {
      if (window.location.href !== url) return;
      const target = "/i/connect_people" + window.location.search + window.location.hash;
      try {
        origReplaceState.call(history, history.state, "", target);
        if (!initial) window.dispatchEvent(new PopStateEvent("popstate", { state: history.state }));
      } catch (_) {
        window.location.replace(target);
      }
    };
    if (initial) replace();
    else queueMicrotask(replace);
    return true;
  }

  function notifySPANavigation() {
    if (repairFollowRoute()) return;
    const url = window.location.href;
    if (STATE.translationPage !== url) {
      pendingTitles = null;
      skippedTitles.clear();
      pendingPost = null;
      STATE.homeSerial++;
      STATE.routeSeq++;
      beginReadingMeasurement();
      waitingForFirstBatch = isHomeTimelineRoute() || /\/status\/\d+\/?$/.test(window.location.pathname);
      // Only the transition scan has a short deadline. Keep coalescing
      // unrelated DOM churn (video and counters) in the normal batch.
      if (waitingForFirstBatch) prioritizeNextScan();
      cancelPlayIntent();
      STATE.lastPlay = null;
      delete window.__nxPlayInlineOnce;
      postMessage({ type: "routeChanged" });
      reconcileDrafts(true, true);
      cancelCardRestore();
      STATE.translationPage = url;
      for (const [requestId, entry] of STATE.inlineTranslations) {
        cancelInlineTranslation(requestId);
        entry.box.remove();
      }
      scheduleScan();
    }
    STATE.spaEnrichmentTimers.forEach(clearTimeout);
    syncDetailExternalLink();
    schedulePromoBurstSweeps();
    reportCurrentPageVisit(false);
    STATE.spaEnrichmentTimers = [450, 1200, 2200].map((delay) => setTimeout(() => {
      if (window.location.href !== url) return;
      if (delay === 450) syncDetailExternalLink();
      const meta = buildRichPageVisitMeta();
      if (meta.url === url && (meta.subtitle || meta.mediaThumbUrls.length || meta.authorAvatarUrl || (delay !== 2200 && meta.title && meta.title !== "X"))) {
        const signature = JSON.stringify(meta);
        if (signature !== STATE.lastSPAEnrichment) {
          STATE.lastSPAEnrichment = signature;
          postMessage(Object.assign({ type: "spaNavigation", enrichmentOnly: true }, meta));
        }
      }
    }, delay));
  }

  const historyProto = (typeof History !== "undefined" && History.prototype) ? History.prototype : history;
  const origPushState = historyProto.pushState;
  if (typeof origPushState === "function") {
    historyProto.pushState = function () {
      // Capture the visible card before X swaps the timeline for a detail view.
      // Store no post text and never alter X's own history.state.
      if (isHomeTimelineRoute() || listLane()) {
        returnAnchor = null;
        try {
          const target = new URL(arguments[2], window.location.href);
          if (target.origin === window.location.origin && /\/status\/\d+(?:\/|$)/.test(target.pathname)) {
            returnAnchor = rememberHomeAnchor();
          }
        } catch (_) {}
      }
      const res = origPushState.apply(this, arguments);
      notifySPANavigation();
      return res;
    };
  }
  const origReplaceState = historyProto.replaceState;
  if (typeof origReplaceState === "function") {
    historyProto.replaceState = function () {
      const res = origReplaceState.apply(this, arguments);
      notifySPANavigation();
      return res;
    };
  }
  window.addEventListener("popstate", () => {
    notifySPANavigation();
    if (!returnAnchor || returnAnchor.href !== window.location.href) return;
    const anchor = returnAnchor;
    returnAnchor = null;
    restoreCard(anchor, true);
  });
  // Also cover a direct load before the site's router starts.
  if (document.readyState === "loading") repairFollowRoute(true);

  function extractTweetID(article) {
    if (!article) return null;
    // Prefer the tweet's timestamp link: /<user>/status/<id>
    const timeEl = article.querySelector("time");
    if (timeEl && timeEl.parentElement && timeEl.parentElement.tagName === "A") {
      const m = (timeEl.parentElement.getAttribute("href") || "").match(/\/status\/(\d+)/);
      if (m && m[1]) return m[1];
    }
    const links = article.querySelectorAll('a[href*="/status/"]');
    for (const a of links) {
      const m = (a.getAttribute("href") || "").match(/\/status\/(\d+)/);
      if (m && m[1]) return m[1];
    }
    // Fallback to current page URL if viewing a single tweet detail page
    const pageMatch = window.location.pathname.match(/\/status\/(\d+)/);
    return pageMatch ? pageMatch[1] : null;
  }

  function extractNearestTweetID(article, videoEl) {
    // Walk upward from videoEl first so a video inside a Quote Tweet resolves the quoted tweet's status ID
    if (videoEl) {
      let node = videoEl.parentElement;
      while (node && node !== article) {
        const statusLink = node.querySelector('a[href*="/status/"]');
        if (statusLink) {
          const m = (statusLink.getAttribute("href") || "").match(/\/status\/(\d+)/);
          if (m && m[1]) return m[1];
        }
        node = node.parentElement;
      }
    }
    return extractTweetID(article);
  }

  function buildVideoMatchFromEntry(entry) {
    if (!entry) return null;
    const pref = STATE.config.videoQuality || "autoFast";
    const options = Array.isArray(entry.options) && entry.options.length
      ? entry.options
      : [entry.hls, entry.mp4].filter(Boolean).map((u) => ({
          label: /\.m3u8(\?|$|#)/i.test(u) ? "HLS 自动" : "原画 MP4",
          url: u,
          bitrate: 0,
          shortEdge: 0,
          isHLS: /\.m3u8(\?|$|#)/i.test(u)
        }));
    if (!options.length) return null;

    const mp4Options = options.filter((o) => !o.isHLS);
    const hlsOption = options.find((o) => o.isHLS) || null;
    let chosen = options[0];

    if (pref === "mp4Direct" && mp4Options.length) {
      // Explicit fixed progressive MP4 highest quality
      chosen = mp4Options[0];
    } else if (hlsOption) {
      // Edge-cached HLS (.m3u8) with 2s keyframe segments gives fastest first frame & instant scrubbing;
      // full-playback quality ceiling (720p+ / uncapped / 480p) is enforced natively via preferredPeakBitRate
      chosen = hlsOption;
    } else if (pref === "dataSaver" && mp4Options.length) {
      const saverPool = mp4Options.filter((o) => o.shortEdge > 0 && o.shortEdge <= 500);
      chosen = saverPool.length ? saverPool[0] : mp4Options[mp4Options.length - 1];
    } else if (pref === "autoFast" && mp4Options.length) {
      const fastPool = mp4Options.filter((o) => (o.shortEdge > 0 ? o.shortEdge <= 760 : o.bitrate <= 3000000));
      chosen = fastPool.length ? fastPool[0] : mp4Options[mp4Options.length - 1];
    } else if (mp4Options.length) {
      chosen = mp4Options[0];
    }

    const fallbackUrls = options.map((o) => o.url).filter((u) => u !== chosen.url);
    const downloadUrl = (mp4Options.length ? mp4Options[0].url : entry.mp4) || chosen.url;
    return {
      url: chosen.url,
      fallbackUrls: fallbackUrls,
      qualityOptions: options.map((o) => ({
        label: o.label,
        url: o.url,
        bitrate: o.bitrate || 0,
        isHLS: !!o.isHLS
      })),
      downloadUrl: downloadUrl,
      isMP4: !chosen.isHLS
    };
  }

  function resolveExactVideoForTweet(article, videoEl, cover = "", container = null) {
    if (cover === null) return null; // Multiple distinct posters in this container.
    const token = extractPosterToken(videoEl?.getAttribute("poster") || cover);
    const directToken = extractPosterToken(videoEl?.currentSrc || videoEl?.src);
    if (token && directToken && token !== directToken) return null;
    if (token && STATE.posterVideos.has(token)) {
      const match = buildVideoMatchFromEntry(STATE.posterVideos.get(token));
      if (match) return match;
    }

    if (videoEl) {
      // Direct non-blob src on the video element itself (full playable MP4 or master HLS only)
      const directCandidates = [videoEl.currentSrc, videoEl.src];
      const sources = videoEl.querySelectorAll("source");
      for (const s of sources) directCandidates.push(s.src);
      for (const c of directCandidates) {
        const sourceToken = extractPosterToken(c);
        if (token && sourceToken && sourceToken !== token) continue;
        if (isPlayableFullMP4(c) || isMasterHLSPlaylist(c)) {
          return { url: c, fallbackUrls: [], isMP4: /\.mp4(\?|$|#)/i.test(c) };
        }
      }
    }

    // Never assume that metadata arrived in visual order or that item zero was tapped.
    const tweetId = extractNearestTweetID(article, videoEl || container);
    const list = STATE.tweetVideos.get(tweetId) || [];
    if (list.length === 1 && article && (videoEl || !cover)) {
      const videos = Array.from(article.querySelectorAll("video"));
      const players = article.querySelectorAll('[data-testid="videoPlayer"]');
      const components = article.querySelectorAll('[data-testid="videoComponent"]');
      if (videos.length <= 1 && players.length <= 1 && components.length <= 1 &&
          (videoEl ? videos[0] === videoEl : !videos.length) && (!token || token === list[0].mediaKey)) {
        const match = buildVideoMatchFromEntry(list[0]);
        if (match) return match;
      }
    }

    // Resource timing can also identify an exact poster match.
    if (token && typeof performance !== "undefined" && typeof performance.getEntriesByType === "function") {
      try {
        const entries = performance.getEntriesByType("resource");
        let hlsCandidate = null;
        for (let i = entries.length - 1; i >= 0; i--) {
          const name = entries[i] && entries[i].name;
          if (!name || !name.includes("video.twimg.com") || extractPosterToken(name) !== token) continue;
          if (isPlayableFullMP4(name)) {
            return { url: name, fallbackUrls: hlsCandidate ? [hlsCandidate] : [], isMP4: true };
          }
          if (!hlsCandidate && isMasterHLSPlaylist(name)) hlsCandidate = name;
        }
        if (hlsCandidate) return { url: hlsCandidate, fallbackUrls: [], isMP4: false };
      } catch (_) {}
    }

    // Never fall back to another unrelated tweet's video stream!
    return null;
  }

  const ICONS = {
    translate: `<svg viewBox="0 0 24 24" width="13" height="13" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m5 8 6 6"/><path d="m4 14 6-6 2-3"/><path d="M2 5h12"/><path d="M7 2h1"/><path d="m22 22-5-10-5 10"/><path d="M14 18h6"/></svg>`,
    shield: `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z"/></svg>`
  };

  function detectDarkTheme() {
    try {
      const bg = getComputedStyle(document.body).backgroundColor || "";
      const m = bg.match(/\d+/g);
      if (m && m.length >= 3) {
        const lum = 0.299 * Number(m[0]) + 0.587 * Number(m[1]) + 0.114 * Number(m[2]);
        return lum < 128;
      }
    } catch (_) {}
    return window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches;
  }

  function syncThemeVariables() {
    const root = document.documentElement;
    if (!root) return;
    const isDark = detectDarkTheme();
    const accent = STATE.config.accentHex || "#1d9bf0";
    root.style.setProperty("--nx-accent", accent);
    root.style.setProperty("--nx-muted", isDark ? "#71767b" : "#536471");
    root.style.setProperty("--nx-surface", isDark ? "rgba(255, 255, 255, 0.05)" : "rgba(15, 20, 25, 0.035)");
    root.style.setProperty("--nx-border", isDark ? "rgba(255, 255, 255, 0.13)" : "rgba(15, 20, 25, 0.11)");
    root.style.setProperty("--nx-text", isDark ? "#e7e9ea" : "#0f1419");
    root.style.setProperty("--nx-hover", isDark ? "rgba(255, 255, 255, 0.08)" : "rgba(15, 20, 25, 0.06)");
  }

  function injectPreconnectHints() {
    if (document.getElementById("nx-preconnect-abs")) return;
    const head = document.head || document.documentElement;
    if (!head) return;
    const origins = [
      ["nx-preconnect-abs", "https://abs.twimg.com"],
      ["nx-preconnect-pbs", "https://pbs.twimg.com"],
      ...(STATE.config.enableVideoPrewarm ? [["nx-preconnect-vid", "https://video.twimg.com"]] : [])
    ];
    for (const [id, href] of origins) {
      const link = document.createElement("link");
      link.id = id;
      link.rel = "preconnect";
      link.href = href;
      link.crossOrigin = "anonymous";
      head.appendChild(link);
    }
  }

  function injectStyles(forceThemeSync) {
    if (forceThemeSync || !STATE.themeInitialized) {
      syncThemeVariables();
      STATE.themeInitialized = true;
    }
    if (document.getElementById("nx-style")) return;
    const style = document.createElement("style");
    style.id = "nx-style";
    style.textContent = `
      /* Native iOS X visual refinements */
      body {
        font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif !important;
        -webkit-font-smoothing: antialiased;
      }
      /* Official X-style clean inline "翻译推文" link tucked subtly right under foreign tweet text */
      .nx-translate-link {
        appearance: none;
        display: inline-block;
        margin-top: 5px;
        margin-bottom: 1px;
        padding: 2px 0;
        border: none;
        background: transparent;
        color: var(--nx-accent, #1d9bf0);
        font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
        font-size: 13px;
        font-weight: 400;
        line-height: 1.3;
        cursor: pointer;
        -webkit-tap-highlight-color: transparent;
      }
      .nx-translate-link:active {
        opacity: 0.6;
      }
      .nx-collapsed-banner {
        display: flex;
        align-items: center;
        justify-content: space-between;
        padding: 9px 14px;
        margin: 6px 14px;
        border-radius: 12px;
        border: 0.5px solid var(--nx-border, rgba(128,128,128,0.16));
        background: var(--nx-surface, rgba(128,128,128,0.06));
        color: var(--nx-muted, #71767b);
        font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
        font-size: 12.5px;
        cursor: pointer;
      }
      /* Refined inline translation card */
      .nx-inline-translation {
        margin-top: 8px;
        padding: 10px 12px;
        border-radius: 12px;
        border: 0.5px solid var(--nx-border, rgba(128,128,128,0.16));
        border-left: 2.5px solid var(--nx-accent, #1d9bf0);
        background: var(--nx-surface, rgba(128, 128, 128, 0.05));
        color: var(--nx-text, inherit);
        font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
        font-size: 14.5px;
        line-height: 1.5;
        white-space: pre-wrap;
        word-break: break-word;
      }
      .nx-inline-translation-header {
        display: flex;
        align-items: center;
        justify-content: space-between;
        font-size: 11.5px;
        color: var(--nx-muted, #71767b);
        margin-bottom: 4px;
        font-weight: 500;
      }
      .nx-inline-translation-badge {
        display: inline-flex;
        align-items: center;
        gap: 4px;
        color: var(--nx-accent, #1d9bf0);
        font-weight: 600;
      }
      .nx-inline-translation-actions {
        display: inline-flex;
        gap: 12px;
      }
      .nx-inline-link-btn {
        background: none;
        border: none;
        color: var(--nx-muted, #71767b);
        font-size: 11.5px;
        font-weight: 500;
        padding: 0;
        cursor: pointer;
      }
      .nx-inline-link-btn:active {
        color: var(--nx-accent, #1d9bf0);
      }
      .nx-hidden,
      [data-nx-promo-hidden="1"],
      [data-nx-hidden="1"] {
        display: none !important;
        visibility: hidden !important;
        pointer-events: none !important;
      }
      .nx-web-nav-hidden {
        height: 0 !important;
        min-height: 0 !important;
        max-height: 0 !important;
        overflow: hidden !important;
        opacity: 0 !important;
        pointer-events: none !important;
        border: none !important;
      }
    `;
    (document.head || document.documentElement).appendChild(style);
  }

  function applyDynamicFeatureStyles() {
    let style = document.getElementById("nx-feature-style");
    if (!style) {
      style = document.createElement("style");
      style.id = "nx-feature-style";
      (document.head || document.documentElement).appendChild(style);
    }

    const cssParts = [];

    if (STATE.config.hideUpsell && !isAuthOrLoginRoute()) {
      cssParts.push(`
        [data-testid="appUpsell"],
        [data-testid="premiumUpsell"],
        [data-testid="inlinePrompt"],
        [data-testid="xMigrationBottomBar"] {
          display: none !important;
        }
      `);
    }

    if (STATE.config.hideGrok) {
      cssParts.push(`
        a[href="/i/grok"],
        a[href^="/i/grok"],
        [data-testid="GrokDrawer"],
        button[aria-label*="Grok"],
        [aria-label="Grok"] {
          display: none !important;
        }
      `);
    }

    if (STATE.config.hideViewCounts) {
      cssParts.push(`
        article[data-testid="tweet"] a[href*="/analytics"] {
          display: none !important;
        }
      `);
    }

    if (STATE.config.hideWebBottomNav && !isAuthOrLoginRoute()) {
      cssParts.push(`
        body {
          padding-bottom: 84px !important;
        }
        /* Keep X's mobile Compose FAB cleanly lifted above our 49pt native tab bar */
        a[data-testid="FloatingActionButtons_Tweet_Button"] {
          bottom: 92px !important;
        }
      `);
    }

    const nextCSS = cssParts.join("\n");
    if (STATE.lastFeatureCSS !== nextCSS) {
      STATE.lastFeatureCSS = nextCSS;
      style.textContent = nextCSS;
    }
  }

  function syncWebBottomNavVisibility() {
    const shouldHide = !!STATE.config.hideWebBottomNav && !isAuthOrLoginRoute();
    const candidates = document.querySelectorAll('[data-testid="BottomBar"], header nav[role="navigation"], nav[aria-label="Primary"]');
    for (const el of candidates) {
      if (el.dataset.nxWasBottomNav === "1") {
        const hasHidden = el.classList.contains("nx-web-nav-hidden");
        if (shouldHide && !hasHidden) el.classList.add("nx-web-nav-hidden");
        else if (!shouldHide && hasHidden) el.classList.remove("nx-web-nav-hidden");
        continue;
      }
      if (el.dataset.nxNotBottomNav === "1") continue;
      // Only target the mobile bottom bar that hosts X's primary tab links
      const hasHomeLink = !!el.querySelector('a[href="/home"], a[data-testid="AppTabBar_Home_Link"]');
      if (!hasHomeLink) {
        el.dataset.nxNotBottomNav = "1";
        continue;
      }
      const rect = el.getBoundingClientRect();
      if (rect.bottom >= window.innerHeight - 12) {
        el.dataset.nxWasBottomNav = "1";
        if (shouldHide) el.classList.add("nx-web-nav-hidden");
        else el.classList.remove("nx-web-nav-hidden");
      }
    }
  }

  function maybeSwitchToFollowingTab() {
    if (!STATE.config.preferFollowingTab || STATE.didAutoSelectFollowing) return;
    if (window.location.pathname !== "/home") return;
    const tabs = document.querySelectorAll('[role="tablist"] [role="tab"]');
    if (tabs.length < 2) return;
    for (const tab of tabs) {
      const txt = (tab.textContent || "").trim().toLowerCase();
      if (txt === "following" || txt === "正在关注" || txt === "跟隨中" || txt === "フォロー中" || txt === "팔로잉") {
        STATE.didAutoSelectFollowing = true;
        if (tab.getAttribute("aria-selected") !== "true") {
          tab.click();
        }
        return;
      }
    }
  }

  function detectAndSyncLoggedInHandle() {
    let found = "";
    const profileLink = document.querySelector('a[data-testid="AppTabBar_Profile_Link"]');
    if (profileLink) {
      const href = (profileLink.getAttribute("href") || "").trim();
      const m = href.match(/^\/([A-Za-z0-9_]{1,30})$/);
      if (m && m[1]) found = m[1];
    }
    if (!found) {
      const headerAvatar =
        document.querySelector('header [data-testid^="UserAvatar-Container-"]') ||
        document.querySelector('[data-testid="DashButton_ProfileIcon_Link"] [data-testid^="UserAvatar-Container-"]');
      if (headerAvatar) {
        const tid = headerAvatar.getAttribute("data-testid") || "";
        const handle = tid.replace("UserAvatar-Container-", "").trim();
        if (handle && handle !== "unknown" && /^[A-Za-z0-9_]{1,30}$/.test(handle)) {
          found = handle;
        }
      }
    }
    if (found && found.toLowerCase() !== STATE.loggedInHandle.toLowerCase()) {
      STATE.loggedInHandle = found;
      postMessage({ type: "loggedInHandle", handle: found });
    }
    return STATE.loggedInHandle;
  }

  // A direct navigation can stall on the boot logo. Use X's existing router
  // only for same-origin posts opened from an already mounted timeline.
  let pendingPost = null;
  window.__nxOpenPost = function (target, originURL) {
    if (document.hidden || window.location.href !== originURL ||
        !/^\/(?:home|explore|notifications|i\/bookmarks)?$/.test(window.location.pathname) ||
        document.querySelector('[role="dialog"], [role="alertdialog"], textarea, [contenteditable="true"]')) return false;
    const previous = document.querySelector('main article');
    if (!previous) return false;
    try {
      const next = new URL(target);
      const match = next.pathname.match(/^\/[A-Za-z0-9_]+\/status\/([0-9]+)\/?$/);
      if (!match || next.origin !== window.location.origin || next.username || next.password) return false;
      const event = new PopStateEvent("popstate", {state: null});
      const prior = new WeakRef(previous);
      history.pushState(null, "", next.href);
      pendingPost = {href: next.href, id: match[1], prior};
      window.dispatchEvent(event);
      return true;
    } catch (_) {
      return false;
    }
  };

  // The combined app/content selector can fail before it shows any options.
  // Offer X's own display-language page without changing the account or feed.
  const languageFlow = "/i/flow/uls_content_and_app_language_selector";
  let languageLink = null;

  function retryButton(visible = () => true) {
    return Array.from(document.querySelectorAll('button,[role="button"]')).find(el =>
      /^(Retry|Try again|重试|重試|再试一次|再試一次)$/i.test((el.textContent || "").trim()) && visible(el));
  }

  function syncDisplayLanguageLink() {
    const path = window.location.pathname;
    let anchor;
    if (path === "/settings/languages") {
      anchor = document.querySelector('a[href^="' + languageFlow + '"]');
    } else if (path === languageFlow) {
      // Never insert a shortcut into a working selector or any other flow.
      anchor = document.querySelector('[data-testid="error-detail"]') ||
        retryButton();
    }
    if (anchor && languageLink?.isConnected && anchor.nextElementSibling === languageLink) return;
    languageLink?.remove();
    languageLink = null;
    if (!anchor) return;
    languageLink = addRouteLink(anchor, path, "/settings/language", "更改 X 显示语言", "nx-display-language", path === languageFlow);
  }

  function addRouteLink(anchor, path, target, label, className, replace = false) {
    const link = document.createElement("a");
    link.href = target;
    link.textContent = label;
    link.className = className;
    link.style.cssText = "display:flex;align-items:center;justify-content:center;min-height:44px;margin:12px 16px;padding:0 16px;border:1px solid currentColor;border-radius:24px;color:#1684cc;font-size:15px;font-weight:600;text-decoration:none";
    link.addEventListener("click", event => {
      if (event.defaultPrevented || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      event.preventDefault();
      event.stopPropagation();
      if (window.location.pathname !== path || !link.isConnected ||
          document.querySelector('textarea,[contenteditable="true"]')) return;
      try {
        const change = new PopStateEvent("popstate", {state:null});
        if (replace) history.replaceState(null, "", target);
        else history.pushState(null, "", target);
        window.dispatchEvent(change);
      } catch (_) {
        window.location.assign(target);
      }
    });
    anchor.after(link);
    return link;
  }

  // Retain a manual search option only if X explicitly reports a missing topic.
  let missingPageLink = null;

  function syncMissingPageLink() {
    const path = window.location.pathname;
    const topic = exploreTopics.get(path);
    const anchor = topic && document.querySelector('main [data-testid="error-detail"]');
    const missing = anchor && !anchor.closest('article,[role="dialog"]') &&
      /该页面不存在|該頁面不存在|這個頁面不存在|this page doesn[’']t exist/i.test(anchor.textContent);
    if (missing && recoverSports(path)) return;
    const target = missing && "/search?q=" + encodeURIComponent(topic);
    if (target && missingPageLink?.isConnected && anchor.nextElementSibling === missingPageLink &&
        missingPageLink.getAttribute("href") === target) return;
    missingPageLink?.remove();
    missingPageLink = target ? addRouteLink(anchor, path, target, "搜索「" + topic + "」", "nx-missing-page-link") : null;
  }

  window.__nxNavigateTab = function (path) {
    try {
      if (path === "/__profile__") {
        const directProfile = document.querySelector('a[data-testid="AppTabBar_Profile_Link"]');
        if (directProfile) {
          directProfile.click();
          return true;
        }
        const handle = detectAndSyncLoggedInHandle();
        if (handle) {
          window.location.href = "https://x.com/" + encodeURIComponent(handle);
          return true;
        }
        const drawerTrigger = document.querySelector('[data-testid="DashButton_ProfileIcon_Link"]');
        if (drawerTrigger) {
          drawerTrigger.click();
          return true;
        }
        postMessage({
          type: "toast",
          text: "暂未获取到个人主页地址，请先在首页点击左上角头像",
          isError: false
        });
        return true;
      }

      if (path === "/compose/post") {
        const composeBtn = document.querySelector('a[data-testid="SideNav_NewTweet_Button"], a[href="/compose/post"], a[href="/compose/tweet"]');
        if (composeBtn) {
          composeBtn.click();
          return true;
        }
        window.location.href = "https://x.com/compose/post";
        return true;
      }

      const testIdMap = {
        "/home": "AppTabBar_Home_Link",
        "/explore": "AppTabBar_Explore_Link",
        "/notifications": "AppTabBar_Notifications_Link",
        "/messages": "AppTabBar_DirectMessage_Link"
      };
      const tid = testIdMap[path];
      let target = tid ? document.querySelector(`a[data-testid="${tid}"]`) : null;
      if (!target && path === "/i/lists") {
        target = document.querySelector('a[href$="/lists"], a[href="/i/lists"]');
      }
      if (!target) {
        target = document.querySelector(`a[href="${path}"]`);
      }
      if (target) {
        target.click();
        return true;
      }
      window.location.href = "https://x.com" + path;
      return false;
    } catch (_) {
      if (path && path.startsWith("/") && !path.startsWith("/__")) {
        window.location.href = "https://x.com" + path;
      }
      return false;
    }
  };

  window.__nxScrollToTop = function () {
    try {
      window.scrollTo({ top: 0, behavior: "smooth" });
    } catch (_) {
      window.scrollTo(0, 0);
    }
  };

  function applyFontScale() {
    let style = document.getElementById("nx-font-style");
    if (!style) {
      style = document.createElement("style");
      style.id = "nx-font-style";
      (document.head || document.documentElement).appendChild(style);
    }
    const scale = Math.max(0.8, Math.min(1.5, Number(STATE.config.fontScale) || 1.0));
    const lineSpacing = Math.max(1.15, Math.min(1.9, Number(STATE.config.lineSpacing) || 1.45));
    const px = (15 * scale).toFixed(1);
    const trPx = (14.5 * scale).toFixed(1);
    const nextFontCSS =
      Math.abs(scale - 1.0) < 0.01 && Math.abs(lineSpacing - 1.45) < 0.02
        ? ""
        : `
        [data-testid="tweetText"] { font-size: ${px}px !important; line-height: ${lineSpacing.toFixed(2)} !important; }
        .nx-inline-translation { font-size: ${trPx}px !important; line-height: ${lineSpacing.toFixed(2)} !important; }
      `;
    if (STATE.lastFontCSS !== nextFontCSS) {
      STATE.lastFontCSS = nextFontCSS;
      style.textContent = nextFontCSS;
    }
  }

  // Public timeline eligibility is positive-only. A missing privacy flag is not a public post.
  const publicPosts = new Map(), autoSeen = new Set();
  const readerTimers = new Map(), readerWatch = new WeakMap();
  let readerObserver, muteExpiry;
  function noteVisibility(target) {
    const id = String(target?.rest_id || target?.legacy?.id_str || "");
    if (!id) return;
    const user = target?.core?.user_results?.result;
    const flag = user?.privacy?.protected ?? user?.legacy?.protected;
    const allowed = flag === false && !target.community_results && !target.community && !target.trusted_friends_info_result &&
      !target.limitedActionResults && !target.exclusive_tweet_results && !target.quoted_status_result &&
      !target.legacy?.retweeted_status_result && !target.legacy?.is_quote_status;
    if (!allowed) { publicPosts.delete(id); return; }
    const raw = target?.note_tweet?.note_tweet_results?.result?.text || target?.legacy?.full_text;
    if (typeof raw !== "string" || !raw.trim() || raw.length > 4500) { publicPosts.delete(id); return; }
    publicPosts.set(id,raw.trim().replace(/\s+/g," "));
    if (publicPosts.size > 300) publicPosts.delete(publicPosts.keys().next().value);
    markTweetMetadataDirty(id);
  }

  function readerPolicy(detail, r, now = Date.now()) {
    if (!r || !detail.home) return "";
    if (detail.author && (!detail.until || now < detail.until) &&
        (r.mutedHandles || "").toLowerCase().split(/[\s,，]+/).some(v => v.replace(/^@/,"") === detail.author)) return "已静音作者";
    if (r.language && detail.lang && detail.lang !== "und" && r.language !== detail.lang) return "语言筛选";
    if (r.feed === "original" && detail.repost) return "转帖";
    if (r.feed === "media" && !detail.media) return "仅看媒体";
    if (r.feed === "video" && !detail.video) return "仅看视频";
    if (r.feed === "text" && detail.media) return "仅看文字";
    return "";
  }

  function configureReading() {
    const r = STATE.config.reader || {};
    const root = document.head || document.documentElement;
    if (!root || !document.createElement) return;
    let sheet = document.getElementById("nx-reading");
    if (!sheet) {
      sheet = document.createElement("style");
      sheet.id = "nx-reading";
      root.appendChild(sheet);
    }
    const gap = Math.max(0,Math.min(28,Number(r.spacing ?? 10)));
    const css = [
      r.black ? 'html,body,body #react-root,body [data-testid="primaryColumn"],body [data-testid="cellInnerDiv"],body article[data-testid="tweet"]{background-color:#000!important;color:#eee!important} body [data-testid="tweetText"],body [data-testid="User-Name"]{color:#eee!important}' : '',
      r.serif ? 'article [data-testid="tweetText"]{font-family:Georgia,"Songti SC",serif!important}' : '',
      r.hideCounts ? 'article [role="group"] [data-testid="app-text-transition-container"]{display:none!important}' : '',
      r.compact || gap !== 10 ? 'article[data-testid="tweet"]{padding-block:'+(r.compact ? 4 : gap)+'px!important}' : '',
      !r.roundMedia ? 'article [data-testid="tweetPhoto"],article [data-testid="videoPlayer"]{border-radius:0!important}' : '',
      '.nx-reader-shortcut{border:0;background:transparent;color:var(--nx-accent,#1d9bf0);font:inherit;font-size:14px;min-height:44px;padding:6px 9px;cursor:pointer}'
    ].join("\n");
    if (sheet.textContent !== css) sheet.textContent = css;
    clearTimeout(muteExpiry);
    const ms = (STATE.config.mutedEnds || 0)*1000 - Date.now();
    if (ms > 0) muteExpiry = setTimeout(() => { STATE.configVersion++; scheduleScan(); }, Math.min(ms+100,2147483647));
    if (!r.automatic) publicPosts.clear();
  }

  function stopReader(article) {
    clearTimeout(readerTimers.get(article));
    readerTimers.delete(article);
    if (readerWatch.has(article)) readerObserver?.unobserve(article);
    readerWatch.delete(article);
  }

  function readerReady(article, watch) {
    if (readerWatch.get(article) !== watch || !article.isConnected || document.hidden ||
        !isHomeTimelineRoute() || watch.route !== STATE.routeSeq || extractTweetID(article) !== watch.id ||
        article.closest(".nx-hidden") || article.closest('[role="dialog"]')) return;
    const conf = STATE.config.reader || {};
    const textEl = firstOwnedTweetElement(article,'[data-testid="tweetText"]');
    const text = (textEl?.textContent || "").trim();
    const lang = (textEl?.getAttribute("lang") || "").toLowerCase().split("-")[0];
    if (!conf.automatic || !STATE.config.inlineTranslation || !textEl || !text || lang !== conf.autoLanguage ||
        text.length > 4000 || !shouldShowTranslateButton(text) || autoSeen.has(watch.id) ||
        article.querySelector(".nx-inline-translation") || article.querySelector('[data-testid="tweet-text-show-more-link"]')) return;
    const raw = publicPosts.get(watch.id);
    if (!raw || raw.replace(/\s*https:\/\/t\.co\/\w+\s*$/,"").trim() !== text.replace(/\s+/g," ")) return;
    if (STATE.inlineTranslations.size >= 2) {
      if (++watch.retries < 10) readerTimers.set(article,setTimeout(() => readerReady(article,watch),600));
      return;
    }
    autoSeen.add(watch.id);
    if (autoSeen.size > 500) autoSeen.delete(autoSeen.keys().next().value);
    triggerInlineTranslation(article,textEl,text,true,lang);
  }

  function watchReading(article, id, reason) {
    const r = STATE.config.reader;
    if (!id || !isHomeTimelineRoute() || reason || !r || !r.automatic ||
        typeof IntersectionObserver !== "function") { stopReader(article); return; }
    const version = [STATE.routeSeq, STATE.configVersion, id, publicPosts.has(id)].join(":");
    if (readerWatch.get(article)?.version === version) return;
    stopReader(article);
    if (!readerObserver) readerObserver = new IntersectionObserver(entries => {
      for (const e of entries) {
        const a = e.target, watch = readerWatch.get(a);
        if (!watch) continue;
        clearTimeout(readerTimers.get(a));
        readerTimers.delete(a);
        if (!e.isIntersecting || e.intersectionRatio < 0.45) {
          continue;
        }
        if (STATE.config.reader.automatic)
          readerTimers.set(a,setTimeout(() => readerReady(a,watch),800));
      }
    },{threshold:[0,0.45]});
    readerWatch.set(article,{id, version, route:STATE.routeSeq, retries:0});
    readerObserver.observe(article);
  }

  function readerShortcut(article, textEl, id, text) {
    const action = STATE.config.reader?.quickAction;
    const old = firstOwnedTweetElement(article,".nx-reader-shortcut");
    const tag = [action,id,text].join("|");
    if (old?.nxTag === tag) return;
    old?.remove();
    if (!id || !textEl || !["later","copy","translate"].includes(action)) return;
    const button = document.createElement("button");
    button.type = "button";
    button.className = "nx-reader-shortcut";
    button.nxTag = tag;
    button.textContent = {later:"稍后看 ±",copy:"复制链接",translate:"翻译"}[action];
    button.addEventListener("click", e => {
      e.preventDefault(); e.stopPropagation();
      if (!article.isConnected || extractTweetID(article) !== id || !button.isConnected) return;
      const url = "https://x.com/i/status/"+id;
      if (action === "copy") postMessage({type:"copyPost",url});
      else if (action === "later") postMessage({type:"later",url,title:textPrefix(text, 80)});
      else triggerInlineTranslation(article,textEl,text);
    });
    textEl.insertAdjacentElement("afterend",button);
  }

  function listLane() {
    const m = (window.location.pathname || "").match(/^\/i\/lists\/([0-9]{1,24})\/?$/);
    return m ? "list/" + m[1] : "";
  }
  window.__nxJumpBack = (id, offset, lane) => {
    const list = listLane();
    if (list ? lane !== list : (!isHomeTimelineRoute() || lane !== STATE.homeLane || lane !== homeSelection())) return false;
    for (const article of STATE.articlesByID.get(id) || []) {
      if (!article.isConnected || extractTweetID(article) !== id || article.closest(".nx-hidden")) continue;
      window.scrollBy(0, Math.round(article.getBoundingClientRect().top - offset));
      return true;
    }
    return false;
  };

  function compileRules() {
    const out = [];
    for (const r of STATE.config.rules || []) {
      if (!r.pattern) continue;
      if (r.isRegex) {
        try {
          out.push({ regex: new RegExp(r.pattern, "i"), mode: r.mode, label: r.pattern });
        } catch (_) {}
      } else {
        out.push({ keyword: r.pattern.toLowerCase(), mode: r.mode, label: r.pattern });
      }
    }
    STATE.compiledRules = out;
  }

  const PROMOTED_LABELS = new Set([
    "ad", "promoted", "sponsored", "advertisement",
    "广告", "推广", "推廣", "赞助", "贊助",
    "プロモーション", "広告", "광고",
    "publicité", "sponsorisé", "anuncio", "promocionado", "anzeige", "gesponsert"
  ]);

  function isPromotedTweet(article) {
    if (!article) return false;

    // Never hide the focal tweet when the user explicitly opened a tweet detail page (/status/<id>)
    const tid = extractTweetID(article);
    try {
      const statusMatch = (window.location.pathname || "").match(/\/status\/(\d+)/);
      if (statusMatch && statusMatch[1] && tid && String(tid) === String(statusMatch[1])) {
        return false;
      }
    } catch (_) {}

    // 1. Exact GraphQL promotedMetadata match (100% immune to DOM badge obfuscation,
    //    and NEVER confuses organic video / video-website-card tweets with paid ads!)
    if (tid && STATE.promotedTweetIds.has(tid)) {
      return true;
    }

    // NOTE: Do NOT check [data-testid="placementTracking"] here!
    // On X Web, normal organic video tweets and video-website-card tweets wrap <video> inside
    // [data-testid="placementTracking"], so checking it falsely hid regular video tweets.

    // 2. Strict Promoted / Ad / 广告 disclosure badge scan (excluding text, author, cards, and media)
    const spans = article.querySelectorAll("span");
    for (let i = 0; i < spans.length; i++) {
      const sp = spans[i];
      if (sp.childElementCount > 0) continue;
      if (
        sp.closest(
          '[data-testid="tweetText"], [data-testid="User-Name"], [data-testid="card.wrapper"], [data-testid="videoPlayer"], [data-testid="videoComponent"], [data-testid="tweetPhoto"]'
        )
      ) {
        continue;
      }
      // Skip spans inside quoted tweet cards so a quoted tweet never hides the parent tweet
      const closestLink = sp.closest('[role="link"]');
      if (closestLink && closestLink !== article && closestLink.querySelector('[data-testid="tweetText"]')) {
        continue;
      }
      const t = (sp.textContent || "").trim().toLowerCase();
      if (!t || t.length > 36) continue;
      if (
        PROMOTED_LABELS.has(t) ||
        t.startsWith("promoted by ") ||
        t.startsWith("sponsored by ") ||
        /^由.+推广$/.test(t) ||
        /^由.+推廣$/.test(t)
      ) {
        return true;
      }
    }
    return false;
  }

  function isAuthOrLoginRoute() {
    try {
      return /^\/(?:i\/flow|login|account|logout|oauth)/i.test(window.location.pathname || "");
    } catch (_) {
      return false;
    }
  }

  // An intact document can still be an error page. Classify the requested
  // content separately from deciding whether it is safe to reload a document.
  window.__nxPageOutcome = () => {
    if (!isXSite || document.hidden || !document.body) return "unknown";
    const path = window.location.pathname.replace(/\/$/, "") || "/";
    const post = path.match(/^\/[\w]+\/status\/(\d+)$/);
    let selector;
    switch (path) {
      case "/": case "/home": selector = 'main article[data-testid="tweet"]'; break;
      case "/settings/languages": selector = 'a[href^="' + languageFlow + '"]'; break;
      case languageFlow:
        selector = '[role="dialog"] [role="checkbox"], main [role="checkbox"], main input[type="checkbox"], [role="dialog"] input[type="checkbox"], [data-testid="cellInnerDiv"] [role="radio"]';
        break;
      case "/i/flow/setup_profile":
        selector = 'input[type="file"], [data-testid="fileInput"], [data-testid="UserAvatar-Container"]'; break;
      case "/settings/download_your_data":
        selector = '[data-testid="requestArchiveButton"]'; break;
      case "/i/flow/verify_account_ownership": break;
      default:
        if (path === "/explore" || exploreTopics.has(path)) selector = 'main [data-testid="trend"], main article[data-testid="tweet"]';
        else if (!post) return "unknown";
    }
    const visible = el => {
      if (!el || !el.isConnected || el.closest?.('[aria-hidden="true"],.nx-hidden')) return false;
      const box = el.getBoundingClientRect();
      if (box.width <= 0 || box.height <= 0) return false;
      const style = window.getComputedStyle?.(el);
      return style?.visibility !== "hidden" && style?.opacity !== "0";
    };
    const has = query => Array.from(document.querySelectorAll(query)).some(visible);
    if (post ? visible(findFocalDetailTweet(post[1])) : selector && has(selector)) return "content";
    if (has('[data-testid="error-detail"], [data-testid="retryButton"]') || retryButton(visible)) return "error";
    const errorAlert = Array.from(document.querySelectorAll('[role="alert"]')).some(el =>
      visible(el) && /something went wrong|try reloading|出错了|出現錯誤|加载失败|載入失敗/i.test(el.textContent || ""));
    if (errorAlert) return "error";
    if (path === "/i/flow/verify_account_ownership" || path === "/settings/download_your_data") {
      return has('main input[type="password"], [role="dialog"] input, main a[href*="verify_account_ownership"], input[autocomplete="one-time-code"], [data-testid="ocfEnterTextTextInput"], [data-testid="ocfSelectTextListNextButton"]')
        ? "verification" : "pending";
    }
    if ((path === "/" || path === "/home") && has('a[href^="/i/flow/login"]')) return "unknown";
    if ((path === "/home" || path === "/" || path.startsWith("/explore")) &&
        has('main [data-testid="emptyState"],main [data-testid="empty_state_header_text"]')) return "emptyList";
    return "pending";
  };

  // Called only by the native page watchdog. Do not send page text to the app.
  window.__nxPageHealth = () => {
    const body = document.body;
    if (!body || reportedDraft || document.hidden || isAuthOrLoginRoute() ||
        document.querySelector('textarea, input:not([type="hidden"]), [contenteditable="true"], [role="dialog"], [role="alertdialog"]')) {
      return "protected";
    }
    const visible = el => {
      if (!el || !isElementVisible(el)) return false;
      const rect = el.getBoundingClientRect();
      return rect.height > 0 && rect.width > 0;
    };
    // If the site ignored popstate, the old timeline can still be mounted
    // under the new URL. Require two native checks before a normal load.
    if (pendingPost) {
      const previous = pendingPost.prior.deref();
      if (pendingPost.href === window.location.href && previous &&
          previous === document.querySelector('main article') && !findFocalDetailTweet(pendingPost.id)) {
        return Array.from(body.querySelectorAll('form, iframe')).some(visible) ? "protected" : "stale";
      }
      pendingPost = null;
    }
    if (body.querySelector('article, video, canvas')) return "ready";
    if (body.querySelector('[data-testid="error-detail"],[data-testid="retryButton"]')) return "error";
    if (body.querySelector('[data-testid="emptyState"],[data-testid="empty_state_header_text"]')) return "ready";
    if (body.querySelector('[role="alert"]')) return "protected";
    const splash = body.querySelector('#placeholder, [data-testid="splashScreen"]');
    // X leaves a hidden form and iframe in its boot document. Only ignore these
    // helpers when the splash itself is visible and there are no editable fields.
    if (visible(splash)) {
      return Array.from(body.querySelectorAll('form, iframe')).some(visible) ? "protected" : "splash";
    }
    if (body.querySelector('form, iframe')) return "protected";
    // A real empty timeline or the login UI must never be treated as a blank page.
    if (body.querySelector('nav, main, a[href], button, [role="button"]')) return "ready";
    const text = (body.innerText || "").trim();
    if (text && text !== "X") return "ready";
    if (Array.from(body.querySelectorAll("img")).some(visible)) return "ready";
    return body.querySelector('svg, [role="progressbar"], [aria-busy="true"]') ? "splash" : "empty";
  };

  function isProtectedInteractiveDialog(dialog) {
    if (!dialog) return true;
    // Never dismiss X's left account sidebar drawer, navigation menus, or media lightboxes
    if (
      dialog.matches('[data-testid="drawer"], [role="menu"], [role="listbox"]') ||
      dialog.closest('[data-testid="drawer"]') ||
      dialog.querySelector(
        '[data-testid="drawer"], nav, [role="navigation"], [role="menu"], [role="listbox"], a[href="/settings"], a[href="/i/bookmarks"], a[href="/logout"], [data-testid="AccountSwitcher_AddAccount_Button"], [data-testid="SideNav_AccountSwitcher_Button"], [data-testid="AppTabBar_Profile_Link"], [data-testid="swipe-to-dismiss"], video, img[src*="pbs.twimg.com/media/"]'
      )
    ) {
      return true;
    }
    // Never dismiss dialogs with text inputs, composers, or account/destructive confirmations
    if (
      dialog.querySelector(
        '[data-testid="tweetTextarea_0"], [contenteditable="true"], textarea, input[type="password"], input[type="email"], input[type="tel"], input[name="text"], input[type="search"]'
      )
    ) {
      return true;
    }
    const txt = (dialog.textContent || "").toLowerCase();
    if (
      /\b(?:delete post|delete tweet|log out|discard post|unfollow @|block @|mute @|report post)\b/.test(txt) ||
      /(?:删除帖子|删除推文|退出登录|放弃草稿|取消关注|屏蔽 @|举报帖子)/.test(txt)
    ) {
      return true;
    }
    return false;
  }

  function isAdOrUpsellDialog(dialog) {
    if (!dialog || isProtectedInteractiveDialog(dialog)) return false;

    if (dialog.querySelector('[data-testid="appUpsell"], [data-testid="premiumUpsell"], [data-testid="xMigrationBottomBar"]')) {
      return true;
    }

    const links = dialog.querySelectorAll("a[href]");
    for (const a of links) {
      const href = (a.getAttribute("href") || "").toLowerCase();
      if (
        href.includes("/i/premium") ||
        href.includes("/i/verified") ||
        href.includes("/i/subscribe") ||
        href.includes("/i/grok") ||
        href.includes("x.com/download") ||
        href.includes("twitter.com/download") ||
        href.includes("apps.apple.com") ||
        href.includes("itunes.apple.com") ||
        href.includes("play.google.com") ||
        href.includes("onelink.me") ||
        href.includes("smart.link") ||
        href.startsWith("twitter://") ||
        href.startsWith("x://")
      ) {
        return true;
      }
    }

    const txt = (dialog.textContent || "").toLowerCase().replace(/\s+/g, " ").trim();
    if (!txt) return false;

    const patterns = [
      // App install / Open in X app prompts
      /open in (?:the )?(?:x )?app/,
      /open (?:the )?x app/,
      /get the (?:x )?app/,
      /download (?:the )?x app/,
      /switch to (?:the )?app/,
      /better in (?:the )?app/,
      /use (?:the )?(?:x )?app/,
      /continue in (?:the )?(?:app|browser)/,
      /explore x in the app/,
      /在.*应用中打开/,
      /在\s*x\s*中打开/,
      /打开\s*x?\s*应用/,
      /打开\s*x(?:\s|$)/,
      /获取\s*x?\s*应用/,
      /下载\s*x?\s*应用/,
      /在\s*x\s*中查看/,
      /使用\s*x?\s*应用/,
      /前往应用/,
      /继续使用网页版/,
      /继续浏览网页/,
      /在浏览器中继续/,
      /アプリで開く/,
      // X Premium / SuperGrok / Verification / Discount / Promo modals
      /subscribe to premium/,
      /upgrade to premium/,
      /upgrade now/,
      /try premium/,
      /x premium/,
      /supergrok/,
      /get verified/,
      /premium\+/,
      /unlock .*premium/,
      /limited[- ]time offer/,
      /\d+%\s*off/,
      /free trial/,
      /fewer ads/,
      /no ads/,
      /订阅\s*premium/,
      /升级.*premium/,
      /开通\s*premium/,
      /立即升级/,
      /立即订阅/,
      /订阅会员/,
      /x\s*会员/,
      /蓝标/,
      /获取认证/,
      /限时优惠/,
      /免费试用/,
      /无广告/,
      /更少广告/,
      /try grok/,
      /体验\s*grok/,
      /超级\s*grok/,
      // Notification & Cookie nags
      /turn on notifications/,
      /enable notifications/,
      /开启通知/,
      /打开通知/,
      /refuse non-essential cookies/,
      /accept all cookies/,
      /did someone say.*cookies/,
      /接受所有\s*cookie/,
      /拒绝非必要/,
      // Explicit promoted/ad modal
      /\bpromoted\b/,
      /\bsponsored\b/,
      /(?:^|\s)ad(?:\s|$)/,
      /(?:^|\s)广告(?:\s|$)/,
      /(?:^|\s)推广(?:\s|$)/,
      /(?:^|\s)赞助(?:\s|$)/
    ];

    return patterns.some((re) => re.test(txt));
  }

  function isElementVisible(el) {
    if (!el || !document.contains(el)) return false;
    if (el.dataset.nxHidden === "1" || el.classList.contains("nx-hidden")) return false;
    const style = window.getComputedStyle(el);
    if (!style || style.display === "none" || style.visibility === "hidden" || style.opacity === "0") {
      return false;
    }
    return true;
  }

  function unlockBodyScrollIfNoVisibleModal() {
    const visibleDialogs = Array.from(
      document.querySelectorAll('#layers [role="dialog"], #layers [data-testid="sheetDialog"], #layers [aria-modal="true"], [role="alertdialog"]')
    ).filter(isElementVisible);
    if (visibleDialogs.length === 0) {
      if (document.documentElement) {
        if (document.documentElement.style.overflow === "hidden") document.documentElement.style.overflow = "";
        if (document.documentElement.style.overscrollBehavior === "none") document.documentElement.style.overscrollBehavior = "";
      }
      if (document.body) {
        if (document.body.style.overflow === "hidden") document.body.style.overflow = "";
        if (document.body.style.position === "fixed") document.body.style.position = "";
      }
      const masks = document.querySelectorAll('#layers [data-testid="mask"]');
      masks.forEach((m) => {
        const layer = m.closest("#layers > div");
        if (
          !layer ||
          !Array.from(
            layer.querySelectorAll('[role="dialog"], [data-testid="sheetDialog"], [aria-modal="true"], [data-testid="drawer"]')
          ).some(isElementVisible)
        ) {
          m.dataset.nxHidden = "1";
          m.classList.add("nx-hidden");
        }
      });
    }
  }

  function findDialogCloseButton(dialog) {
    // 1. Text-based decline / close / continue-in-browser buttons
    const buttons = Array.from(dialog.querySelectorAll('button, [role="button"]'));
    const declineRe = /^(?:not now|no thanks|maybe later|skip|dismiss|close|cancel|continue in browser|refuse non-essential cookies|reject all|以后再说|暂不|不用了|跳过|关闭|取消|继续使用网页版|继续浏览|继续浏览网页|在浏览器中继续|拒绝|拒绝非必要)$/i;
    for (const btn of buttons) {
      const label = (btn.textContent || "").trim();
      if (label && declineRe.test(label)) {
        return btn;
      }
    }

    // 2. Explicit close testid or aria-label
    const ariaBtn = dialog.querySelector(
      '[data-testid="app-bar-close"], button[aria-label*="Close" i], button[aria-label*="Dismiss" i], button[aria-label*="关闭"], button[aria-label*="關閉"], button[aria-label*="閉じる"], button[aria-label*="닫기"], [role="button"][aria-label*="Close" i], [role="button"][aria-label*="关闭"]'
    );
    if (ariaBtn) return ariaBtn;

    // 3. Unlabeled SVG "X" close button commonly used in X's promo/ad modals
    const dialogRect = dialog.getBoundingClientRect ? dialog.getBoundingClientRect() : null;
    for (const btn of buttons) {
      const text = (btn.textContent || "").trim();
      if (text.length > 0) continue;
      const path = btn.querySelector("svg path");
      if (!path) continue;
      const d = (path.getAttribute("d") || "").trim();
      // Standard X cross-mark SVG path prefixes used across X web
      if (/^M10\.59\s+12|^M13\.414\s+12|^M18\.244|^M6\.09\s+6\.09/i.test(d)) {
        return btn;
      }
      // Small icon-only button tucked in the top header band of the dialog
      if (dialogRect && dialogRect.height > 100) {
        const r = btn.getBoundingClientRect();
        if (r.width > 0 && r.width <= 52 && r.height <= 52 && r.top - dialogRect.top <= 68) {
          return btn;
        }
      }
    }
    return null;
  }

  function dismissPromoDialog(dialog) {
    if (!dialog || isProtectedInteractiveDialog(dialog) || dialog.contains(document.activeElement)) return;
    const fingerprint = (dialog.textContent || "").trim().slice(0, 160);
    if (STATE.attemptedDialogs.get(dialog) === fingerprint) return;
    const close = findDialogCloseButton(dialog);
    if (!close || close.disabled) return;
    STATE.attemptedDialogs.set(dialog, fingerprint);
    // Never send a document-wide Escape or hide a recycled parent layer.
    close.click();
    setTimeout(() => {
      if (!dialog.isConnected || !isElementVisible(dialog)) unlockBodyScrollIfNoVisibleModal();
    }, 180);
  }

  function dismissPromoDialogs() {
    if (!STATE.config.hideUpsell || isAuthOrLoginRoute()) return;

    const candidates = new Set();
    document
      .querySelectorAll('#layers [role="dialog"], #layers [data-testid="sheetDialog"], #layers [data-testid="confirmationSheetDialog"], #layers [aria-modal="true"], [role="alertdialog"]')
      .forEach((el) => candidates.add(el));

    // Also inspect direct #layers > div overlays that omit role="dialog" (common on X mobile web app-upsell & ad sheets)
    const layersRoot = document.getElementById("layers");
    if (layersRoot) {
      Array.from(layersRoot.children).forEach((child) => {
        if (child.nodeType !== 1 || child.dataset.nxHidden === "1") return;
        if (child.querySelector('[data-testid="mask"], [data-testid="appUpsell"], [data-testid="premiumUpsell"], [data-testid="xMigrationBottomBar"]')) {
          candidates.add(child);
        }
      });
    }

    for (const dialog of candidates) {
      if (dialog.dataset.nxHidden === "1") continue;
      if (isAdOrUpsellDialog(dialog)) {
        dismissPromoDialog(dialog);
      }
    }
    unlockBodyScrollIfNoVisibleModal();
  }

  function hideInlineAdCellsAndUpsells(root = document) {
    if (isAuthOrLoginRoute()) return;

    // Include the root itself for recycled timeline cells. Promo visibility is
    // independent of reader filters, so clearing it never unfolds a muted tweet.
    const find = selector => {
      const children = root.querySelectorAll(selector);
      return root !== document && root.matches(selector) ? [root, ...children] : children;
    };
    for (const el of find('[data-nx-promo-hidden="1"]')) delete el.dataset.nxPromoHidden;
    if (STATE.config.hideUpsell) {

      // Hide bottom/top "Open in app" & Premium upsell bars
      const bars = find('[data-testid="BottomBar"], [data-testid="xMigrationBottomBar"]');
      for (const el of bars) {
        if (el.dataset.nxHidden === "1") continue;
        if (el.querySelector('a[href="/home"], nav')) continue;
        const txt = (el.textContent || "").toLowerCase();
        if (
          txt.includes("open in app") ||
          txt.includes("open app") ||
          txt.includes("get the app") ||
          txt.includes("在应用中打开") ||
          txt.includes("在 x 中打开") ||
          txt.includes("打开应用") ||
          txt.includes("获取应用") ||
          txt.includes("下载") ||
          txt.includes("premium") ||
          el.querySelector('a[href*="apps.apple.com"], a[href*="x.com/download"], a[href*="/i/premium"]')
        ) {
          el.dataset.nxPromoHidden = "1";
        }
      }

      // Hide inline upsell/prompt cards (Premium banner, app upsell, etc.)
      const prompts = find('[data-testid="inlinePrompt"], [data-testid="appUpsell"], [data-testid="premiumUpsell"], aside[aria-label*="Premium"], aside[aria-label*="Subscribe"]');
      for (const p of prompts) {
        const cell = p.closest('[data-testid="cellInnerDiv"]') || p;
        cell.dataset.nxPromoHidden = "1";
      }
    }

    if (STATE.config.hidePromoted) {
      // Hide promoted accounts in "Who to follow" & promoted trends in Explore/Search (O(new nodes))
      const promoTargets = find('[data-testid="UserCell"], [data-testid="trend"]');
      for (const node of promoTargets) {
        const cell = node.closest('[data-testid="cellInnerDiv"]') || node;
        if (cell.dataset.nxHidden === "1" || cell.classList.contains("nx-hidden")) continue;
        const spans = node.querySelectorAll("span");
        for (let i = 0; i < spans.length; i++) {
          const t = (spans[i].textContent || "").trim().toLowerCase();
          if (PROMOTED_LABELS.has(t) || t.startsWith("promoted by ") || /^由.+推广$/.test(t)) {
            cell.dataset.nxPromoHidden = "1";
            break;
          }
        }
      }

      // Hide standalone Premium / Subscribe promo cells injected into timeline (O(new nodes))
      const cells = find('[data-testid="cellInnerDiv"]');
      for (const cell of cells) {
        if (cell.dataset.nxHidden === "1" || cell.classList.contains("nx-hidden")) continue;
        if (cell.querySelector('article[data-testid="tweet"]')) continue;
        if (cell.querySelector('a[href*="/i/premium_sign_up"], a[href*="/i/verified-choose"]')) {
          cell.dataset.nxPromoHidden = "1";
        }
      }
    }
  }

  function escapeHTML(str) {
    return String(str)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function applyBlockRulesToTweet(article, promoted, text, reason) {
    const cell = article.closest('[data-testid="cellInnerDiv"]') || article;
    const oldOwn = STATE.readerBanners?.get(article);
    if (oldOwn && (!reason || promoted || oldOwn.dataset.nxRule !== reason)) {
      oldOwn.remove(); STATE.readerBanners.delete(article);
    }
    if (promoted) {
      cell.dataset.nxHidden = "1";
      cell.classList.add("nx-hidden");
      return;
    }
    if (article.dataset.nxUserExpanded === "1") return;

    let matched = null;
    for (const rule of STATE.compiledRules) {
      if (rule.regex) {
        if (rule.regex.test(text)) {
          matched = rule;
          break;
        }
      } else if (rule.keyword && text.includes(rule.keyword)) {
        matched = rule;
        break;
      }
    }

    if (!matched && reason) matched = { label:reason, mode:"collapse" };
    if (!matched) {
      delete cell.dataset.nxHidden;
      delete article.dataset.nxHidden;
      cell.classList.remove("nx-hidden");
      article.classList.remove("nx-hidden");
      const oldBanner = cell.querySelector(".nx-collapsed-banner");
      if (oldBanner) oldBanner.remove();
      return;
    }

    if (matched.mode === "hide") {
      cell.dataset.nxHidden = "1";
      cell.classList.add("nx-hidden");
      const previousBanner = STATE.readerBanners?.get(article) || cell.querySelector(".nx-collapsed-banner");
      if (previousBanner) previousBanner.remove();
    } else {
      delete cell.dataset.nxHidden;
      cell.classList.remove("nx-hidden");
      article.dataset.nxHidden = "1";
      article.classList.add("nx-hidden");
      const previousBanner = STATE.readerBanners?.get(article) || cell.querySelector(".nx-collapsed-banner");
      if (previousBanner && previousBanner.dataset.nxRule !== matched.label) previousBanner.remove();
      if (!previousBanner || !previousBanner.isConnected) {
        const banner = document.createElement("div");
        banner.className = "nx-collapsed-banner";
        banner.dataset.nxRule = matched.label;
        banner.innerHTML = `<span>已折叠匹配「${escapeHTML(matched.label)}」的推文</span><span>点击展开</span>`;
        banner.addEventListener("click", (e) => {
          e.stopPropagation();
          article.dataset.nxUserExpanded = "1";
          delete article.dataset.nxHidden;
          article.classList.remove("nx-hidden");
          banner.remove();
        });
        (STATE.readerBanners ||= new WeakMap()).set(article,banner);
        banner.setAttribute("role","button");
        banner.tabIndex = 0;
        banner.addEventListener("keydown", e => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); banner.click(); } });
        if (article === cell) article.parentElement?.insertBefore(banner, article);
        else cell.insertBefore(banner, cell.firstChild);
      }
    }
  }

  function isSmallVideoControlTap(target) {
    if (!target || typeof target.closest !== "function") return false;
    return !!target.closest(
      'button[aria-label*="Mute"], button[aria-label*="Unmute"], button[aria-label*="Audio"], button[aria-label*="静音"], button[aria-label*="取消静音"], button[aria-label*="Caption"], button[aria-label*="字幕"], button[aria-label*="Settings"], button[aria-label*="设置"]'
    );
  }

  function isVideoCardElement(cardEl, article) {
    if (!cardEl) return false;
    if (cardEl.querySelector('video, [data-testid="videoPlayer"], [data-testid="videoComponent"], [data-testid="previewInterstitial"], [data-testid="playButton"], [aria-label*="Play"], [aria-label*="播放"]')) {
      return true;
    }
    if (article) {
      const tid = extractNearestTweetID(article, cardEl);
      if (tid && STATE.tweetVideos.has(tid)) return true;
    }
    return false;
  }

  function findVideoTapContext(target) {
    if (!target || typeof target.closest !== "function") return null;
    if (target.closest(".nx-translate-link, .nx-reader-shortcut, .nx-inline-translation, .nx-collapsed-banner")) return null;

    const article = target.closest('article[data-testid="tweet"]');
    const directContainer =
      target.closest('[data-testid="videoPlayer"]') ||
      target.closest('[data-testid="videoComponent"]') ||
      target.closest('[data-testid="previewInterstitial"]') ||
      (target.tagName === "VIDEO" ? target.parentElement : null);

    const cardEl = target.closest('[data-testid="card.wrapper"]');
    const videoCard = cardEl ? isVideoCardElement(cardEl, article) : false;

    if (directContainer) {
      return {
        container: directContainer,
        article: article,
        cardEl: cardEl,
        isVideoCard: videoCard
      };
    }

    if (cardEl && videoCard) {
      return {
        container: cardEl,
        article: article,
        cardEl: cardEl,
        isVideoCard: true
      };
    }

    return null;
  }

  function markVideoTapInteraction() {
    STATE.lastVideoTapAt = Date.now();
    postMessage({ type: "videoTapGuard" });
  }

  function prewarmVideoURL(url, source = "viewport") {
    if (!url || !canPrewarmFromViewport()) return;
    // A touch can promote (or start) a preload even when scroll preloads are disabled on cellular.
    if (url === STATE.lastPrewarmedURL && Date.now() - STATE.lastPrewarmAt < 1200 &&
        !(source === "touch" && STATE.lastPrewarmSource === "viewport")) return;
    STATE.lastPrewarmAt = Date.now();
    STATE.lastPrewarmedURL = url;
    STATE.lastPrewarmSource = source;
    postMessage({
      type: "prewarmVideo",
      source,
      url: url,
      referer: window.location.href
    });
  }

  function pauseAllWebVideos() {
    try {
      const vids = document.querySelectorAll("video");
      for (let i = 0; i < vids.length; i++) {
        try { vids[i].pause(); } catch (_) {}
      }
    } catch (_) {}
  }

  function cancelPlayIntent() {
    const old = STATE.playIntent;
    if (old) {
      clearInterval(old.timer);
      STATE.playIntent = null;
    }
  }

  // X mounts only the active <video> in some carousels. A sibling can be just a
  // poster and a play button. Only inspect the tapped tile, never the whole tweet.
  function videoTileCover(container) {
    let cover = "";
    for (const node of container.querySelectorAll('img, [style*="background-image"]')) {
      const url = node.currentSrc || node.src || node.style?.backgroundImage?.match(/url\(["']?([^"')]+)/i)?.[1];
      if (!/^https:\/\/pbs\.twimg\.com\/(?:ext_tw|amplify|tweet)_video_thumb\//i.test(url || "")) continue;
      if (cover && extractPosterToken(cover) !== extractPosterToken(url)) return null;
      cover = url;
    }
    return cover;
  }

  function requestVideo(ctx, videoEl, title, cover) {
    const owner = extractNearestTweetID(ctx.article, videoEl || ctx.container);
    const path = window.location.href;
    const container = ctx.container;
    const poster = videoEl?.getAttribute("poster") || cover;
    const token = extractPosterToken(poster);
    const sameTap = tap => tap?.container === container && tap.owner === owner &&
      tap.node === videoEl && tap.poster === poster;
    if (sameTap(STATE.lastPlay) && Date.now() - STATE.lastPlay.at < 450) return;
    if (sameTap(STATE.playIntent)) return;
    cancelPlayIntent();
    delete window.__nxPlayInlineOnce;
    const id = ++STATE.playSeq;
    const intent = { container, owner, poster, node: videoEl, id, timer: null, attempts: 0, started: Date.now() };
    STATE.playIntent = intent;
    postMessage({type: "videoIntent", id});
    const readCover = live => live?.getAttribute("poster") || (videoEl ? "" : videoTileCover(container));
    const stillSelected = (live, currentCover) => {
      if (path !== window.location.href || container.isConnected === false ||
          ctx.article?.isConnected === false || live?.isConnected === false ||
          (live && container.contains && !container.contains(live)) ||
          (owner && owner !== extractNearestTweetID(ctx.article, live || container))) return false;
      if (!poster || currentCover === poster) return true;
      // A new thumbnail size may change the URL without changing the clip.
      return !!token && extractPosterToken(currentCover || live?.currentSrc || live?.src) === token;
    };
    intent.check = () => {
      if (STATE.playIntent !== intent) return;
      if (!intent.node && container.querySelectorAll("video").length > 1) {
        cancelPlayIntent();
        return;
      }
      const live = intent.node || container.querySelector("video");
      const currentCover = readCover(live);
      if (!stillSelected(live, currentCover)) {
        cancelPlayIntent();
        return;
      }
      intent.node = live;
      if (tryLaunchNativeVideo(ctx, live, title, id, currentCover)) {
        STATE.lastPlay = {container, owner, poster, node:live, at: Date.now()};
        cancelPlayIntent();
      }
    };
    intent.check();
    if (STATE.playIntent !== intent) return;
    if (videoEl) {
      videoEl.controls = true;
      videoEl.setAttribute("playsinline", "");
    }
    intent.timer = setInterval(() => {
      intent.check();
      if (STATE.playIntent !== intent) return;
      if (++intent.attempts === 3) postMessage({type:"toast", text:"正在确认视频…"});
      // Allow an identified poster extra time for late metadata on slow networks.
      // If an inline player is available, offer it without further delay.
      if (intent.attempts >= (token && !intent.node ? 24 : 12)) {
        cancelPlayIntent();
        if (intent.node) window.__nxPlayInlineOnce = playInline;
        const payload = {type:"videoTimeout", id, inline: !!intent.node};
        if (STATE.config.diagnostics) {
          // Describe only the match evidence. Never send media identifiers for diagnostics.
          const key = extractPosterToken(readCover(intent.node));
          const direct = extractPosterToken(intent.node?.currentSrc || intent.node?.src);
          const clips = STATE.tweetVideos.get(owner) || [];
          if (key && direct && key !== direct) payload.reason = "conflict";
          else if (!clips.length && !STATE.posterVideos.has(key)) payload.reason = "missing";
          else if (clips.length > 1) payload.reason = "multiple";
          else payload.reason = "stream";
        }
        postMessage(payload);
      }
    }, 150);
    function playInline(requested) {
      const live = intent.node;
      if (requested !== id || STATE.playSeq !== id || !live?.isConnected ||
          !stillSelected(live, readCover(live))) return false;
      live.controls = true;
      delete window.__nxPlayInlineOnce;
      live.play().catch(() => postMessage({type:"toast", text:"网页播放失败，请重试", isError:true}));
      return true;
    }
  }

  // Keep the selected segment separate from the post's first attached video.
  function selectedClip(article, el, choice, match, tile) {
    const post = extractTweetPermalinkAndAuthor(article);
    const owner = extractNearestTweetID(article, el || tile?.container);
    const poster = el?.getAttribute("poster") || choice?.preview || tile?.cover || "";
    const key = extractPosterToken(match.url) || extractPosterToken(poster) || choice?.mediaKey || "";
    const known = STATE.tweetVideos.get(owner) || [];
    const entry = choice || (key && STATE.posterVideos.get(key)) || known.find(v =>
      v.mp4 === match.url || v.hls === match.url || v.options?.some(o => o.url === match.url));
    const cover = poster || entry?.preview || "";
    const length = Number(el?.duration) || Number(entry?.duration) || 0;
    const original = (post.permalink || "").match(/\/status\/(\d+)/)?.[1];
    const quoted = !!owner && owner !== original;
    return {
      tweetUrl: quoted ? "https://x.com/i/status/" + owner : post.permalink,
      author: quoted ? "" : post.author, authorName: quoted ? "" : post.authorName,
      authorHandle: quoted ? "" : post.authorHandle, authorAvatarUrl: quoted ? "" : post.authorAvatarUrl,
      mediaThumbUrls: /^https?:\/\//i.test(cover) ? [cover] : [],
      attachedPhotos: quoted ? [] : (post.mediaThumbUrls || []).filter(s => /^https:\/\/pbs\.twimg\.com\/media\//i.test(s) && s !== cover),
      mediaID: String(entry?.mediaKey || key).slice(0,128),
      videoStreamUrl: match.url, isVideo:true, isGif:false,
      videoDurationSec: Number.isFinite(length) && length > 0 ? Math.floor(length) : 0
    };
  }

  function tryLaunchNativeVideo(ctx, videoEl, title, intentID, cover) {
    const matched = resolveExactVideoForTweet(ctx.article, videoEl, cover, ctx.container);
    if (matched && matched.url) {
      let startTime = 0;
      if (videoEl && STATE.config.resumeTimelineVideoProgress) {
        try {
          const ct = Number(videoEl.currentTime) || 0;
          const dur = Number(videoEl.duration) || 0;
          if (ct > 1.2 && (!dur || ct < dur - 2.0)) {
            startTime = ct;
          }
        } catch (_) {}
      }
      // Pause all WebView videos immediately so X's MSE player doesn't compete for bandwidth with AVPlayer
      pauseAllWebVideos();
      const meta = selectedClip(ctx.article, videoEl, null, matched, {container: ctx.container, cover});
      postMessage({
        ...meta, type:"playVideo", intentID, lookupMS:Date.now() - (STATE.playIntent?.started || Date.now()),
        url:matched.url, fallbackUrls:matched.fallbackUrls || [], qualityOptions:matched.qualityOptions || [],
        downloadUrl:matched.downloadUrl || matched.url, startTime, referer:window.location.href,
        title: title || "视频播放"
      });
      return true;
    }
    return false;
  }

  // X sometimes mounts several players in the same wrapper. A tap on the
  // overlay belongs only to a single hit-tested video, never to DOM index zero.
  function videoAtTap(container, event) {
    if (event.target.tagName === "VIDEO") return event.target;
    const videos = container.querySelectorAll("video");
    const point = event.changedTouches?.[0] || event;
    if (videos.length <= 1) {
      const video = videos[0] || container.querySelector("video");
      if (video && Number.isFinite(point.clientX) && Number.isFinite(point.clientY) && video.getBoundingClientRect) {
        const r = video.getBoundingClientRect();
        // A carousel can keep one mounted sibling behind a different poster.
        if (r.width && r.height && (point.clientX < r.left || point.clientX >= r.right ||
            point.clientY < r.top || point.clientY >= r.bottom)) return undefined;
      }
      return video;
    }
    const hits = Array.from(videos).filter(video => {
      if (!video.isConnected || !Number.isFinite(point.clientX) || !Number.isFinite(point.clientY)) return false;
      const rect = video.getBoundingClientRect();
      return point.clientX >= rect.left && point.clientX < rect.right && point.clientY >= rect.top && point.clientY < rect.bottom;
    });
    return hits.length === 1 ? hits[0] : undefined;
  }

  function handleGlobalVideoPointer(e) {
    if (isAuthOrLoginRoute()) return;
    if (isSmallVideoControlTap(e.target)) return;
    const ctx = findVideoTapContext(e.target);
    if (!ctx) return;
    // Touch-down prewarm (80-150ms head start before click fires!)
    if (canPrewarmFromViewport()) {
      const videoEl = videoAtTap(ctx.container, e);
      if (videoEl === undefined) return;
      const matched = resolveExactVideoForTweet(ctx.article, videoEl, videoEl ? "" : videoTileCover(ctx.container), ctx.container);
      if (matched && matched.url && !isGIFMedia(ctx.container, videoEl, matched)) {
        prewarmVideoURL(matched.url, "touch");
      }
    }
  }

  function isGIFMedia(container, videoEl, matched) {
    if (matched && matched.url && /\/tweet_video\//i.test(matched.url)) return true;
    if (videoEl) {
      const poster = videoEl.getAttribute("poster") || "";
      const src = videoEl.currentSrc || videoEl.src || "";
      if (/\/tweet_video(?:_thumb)?\//i.test(poster) || /\/tweet_video\//i.test(src)) return true;
    }
    if (container) {
      if (container.querySelector('[aria-label="GIF"], [data-testid="gifBadge"]')) return true;
      const badges = container.querySelectorAll("span");
      for (let i = 0; i < badges.length; i++) {
        if ((badges[i].textContent || "").trim() === "GIF") return true;
      }
    }
    return false;
  }

  function handleGlobalVideoClick(e) {
    if (isAuthOrLoginRoute()) return;
    if (isSmallVideoControlTap(e.target)) return;
    const ctx = findVideoTapContext(e.target);
    if (!ctx) return;

    const videoEl = videoAtTap(ctx.container, e);
    if (videoEl === undefined) {
      if (ctx.isVideoCard && STATE.config.blockVideoCardRedirects) {
        markVideoTapInteraction();
        e.preventDefault();
        e.stopPropagation();
      }
      return;
    }
    const tweetTextEl = ctx.article ? ctx.article.querySelector('[data-testid="tweetText"]') : null;
    const title = tweetTextEl ? textPrefix((tweetTextEl.textContent || "").trim(), 50) : "视频播放";

    // Keep short looping GIF memes playing smoothly inline instead of popping up fullscreen player
    const cover = videoEl ? "" : videoTileCover(ctx.container);
    const preMatched = resolveExactVideoForTweet(ctx.article, videoEl, cover, ctx.container);
    if (isGIFMedia(ctx.container, videoEl, preMatched)) {
      return;
    }

    if (STATE.config.useNativeVideoPlayer) {
      markVideoTapInteraction();
      // An unmounted inline player needs X's original click to create its video.
      // Continue blocking links and cards so they cannot redirect the tap.
      if (videoEl || preMatched || !ctx.article || ctx.cardEl || e.target.closest("a[href]")) {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
      }

      requestVideo(ctx, videoEl, title, cover);
      return;
    }

    // Even when default native video player is OFF, never allow video cards to hijack taps to external ad webpages
    if (STATE.config.blockVideoCardRedirects && ctx.isVideoCard) {
      markVideoTapInteraction();
      const link = e.target && typeof e.target.closest === "function" ? e.target.closest("a[href]") : null;
      if (link) {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
      }
      if (videoEl) {
        try {
          videoEl.controls = true;
          videoEl.setAttribute("controls", "");
          videoEl.setAttribute("playsinline", "");
          videoEl.play().catch(() => {});
        } catch (_) {}
      }
    }
  }

  window.addEventListener("pagehide", () => {
    cancelPlayIntent();
    delete window.__nxPlayInlineOnce;
    STATE.lastPlay = null;
    clearTimeout(anchorTimer);
    cancelViewportPrewarm();
    cancelPromoSweeps();
  });
  window.addEventListener("touchstart", handleGlobalVideoPointer, true);
  window.addEventListener("pointerdown", handleGlobalVideoPointer, true);
  window.addEventListener("click", handleGlobalVideoClick, true);

  function isExternalWebHref(href) {
    if (!href || typeof href !== "string") return false;
    try {
      const u = new URL(href, window.location.origin);
      if (u.protocol !== "http:" && u.protocol !== "https:") return false;
      const h = u.hostname.toLowerCase();
      if (h === "t.co") return true;
      if (h === "x.com" || h.endsWith(".x.com") || h === "twitter.com" || h.endsWith(".twitter.com")) {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  function findFocalDetailTweet(statusId) {
    const articles = Array.from(document.querySelectorAll('article[data-testid="tweet"]'));
    if (!articles.length) return null;
    for (const art of articles) {
      const link = art.querySelector(
        `a[href*="/status/${statusId}/analytics"],a[href*="/status/${statusId}/likes"],` +
        `a[href*="/status/${statusId}/retweets"],a[href*="/status/${statusId}/quotes"]`);
      if (link && belongsToTweet(link, art)) return art;
    }
    // On X detail pages, the focal tweet's timestamp link matches /status/<statusId>
    for (const art of articles) {
      const timeEl = art.querySelector("time");
      const timeLink = timeEl && timeEl.closest("a[href]");
      if (timeLink && belongsToTweet(timeLink, art) &&
          (timeLink.getAttribute("href") || "").match(/\/status\/(\d+)/)?.[1] === statusId) {
        return art;
      }
    }
    return null;
  }

  window.__nxReadingExcerpt = function () {
    const id = window.location.pathname.match(/\/status\/(\d+)/)?.[1];
    if (!id || document.querySelector('[role="dialog"]')) return "";
    const main = findFocalDetailTweet(id);
    if (!main) return "";
    const results = [];
    const visited = new Set();
    for (const article of [main, ...document.querySelectorAll(TWEET_SELECTOR)]) {
      if (results.length >= 12 || article.closest(".nx-hidden") || isPromotedTweet(article)) continue;
      const tid = extractTweetID(article);
      if (!tid || visited.has(tid)) continue;
      const text = (firstOwnedTweetElement(article,'[data-testid="tweetText"]')?.textContent || "").trim();
      if (!text) continue;
      visited.add(tid);
      results.push((article === main ? "原帖" : "页面帖子 "+results.length) + "\n" + text);
    }
    return textPrefix(results.join("\n\n"), 10000);
  };

  window.__nxExtractDetailPageVideos = function () {
    try {
      const m = (window.location.pathname || "").match(/\/status\/(\d+)/);
      if (!m || !m[1]) return [];
      const statusId = m[1];
      const focal = findFocalDetailTweet(statusId);
      const cached = STATE.graphqlTweetsById.get(statusId) || null;
      const domMeta = focal ? extractTweetPermalinkAndAuthor(focal) : null;
      const authorHandle = (cached && cached.authorHandle) || (domMeta && domMeta.authorHandle) || "";
      const textEl = focal ? focal.querySelector('[data-testid="tweetText"]') : null;
      const title = (textEl ? (textEl.textContent || "").trim() : "") || (cached && cached.subtitle) || "";

      const results = [];
      const seenPrimary = new Set();

      const pushCandidate = (primaryUrl, fallbackUrls, preview = "", duration = 0) => {
        if (!primaryUrl || typeof primaryUrl !== "string") return;
        const keys = [primaryUrl, ...(fallbackUrls || [])].filter(Boolean)
          .map(url => extractPosterToken(url) || url);
        if (keys.some(key => seenPrimary.has(key))) return;
        for (const key of keys) seenPrimary.add(key);
        results.push({
          url: primaryUrl, preview, duration: Number.isFinite(duration) ? Math.max(0, Math.floor(duration)) : 0,
          fallbackUrls: Array.isArray(fallbackUrls) ? fallbackUrls.filter((u) => u && u !== primaryUrl) : [],
          tweetId: statusId,
          authorHandle: authorHandle,
          title: textPrefix(title, 60),
          referer: window.location.href
        });
      };

      // 1. Authoritative GraphQL video_info variants for this exact focal tweet ID (supports multi-video tweets!)
      if (STATE.tweetVideos.has(statusId)) {
        const list = STATE.tweetVideos.get(statusId) || [];
        for (let i = 0; i < list.length; i++) {
          const entry = list[i];
          const matched = buildVideoMatchFromEntry(entry);
          if (matched) {
            const preferredDownload = matched.downloadUrl || matched.url;
            const fallbacks = [matched.url].concat(matched.fallbackUrls || []);
            pushCandidate(preferredDownload, fallbacks, entry.preview, entry.duration);
          }
        }
      }

      // 2. Only independent videos owned by this post. A partial cache can miss later videos.
      if (focal) {
        const videoEls = focal.querySelectorAll("video");
        for (let i = 0; i < videoEls.length; i++) {
          if (!belongsToTweet(videoEls[i], focal) || extractNearestTweetID(focal, videoEls[i]) !== statusId) continue;
          const matched = resolveExactVideoForTweet(focal, videoEls[i]);
          if (matched && (matched.downloadUrl || matched.url)) {
            const preferredDownload = matched.downloadUrl || matched.url;
            const fallbacks = [matched.url].concat(matched.fallbackUrls || []);
            pushCandidate(preferredDownload, fallbacks,
              videoEls[i].getAttribute("poster"), videoEls[i].duration);
          }
        }
      }

      // 3. Cached GraphQL stream URL fallback
      if (!focal && results.length === 0 && cached && cached.videoStreamUrl) {
        pushCandidate(cached.videoStreamUrl, []);
      }

      return results;
    } catch (_) {
      return [];
    }
  };

  function syncDetailExternalLink() {
    const m = (window.location.pathname || "").match(/\/status\/(\d+)/);
    if (!m || !m[1]) {
      if (STATE.lastDetailExternalKey !== "") {
        STATE.lastDetailExternalKey = "";
        postMessage({ type: "detailExternalLink", url: null, title: null });
      }
      return;
    }

    const statusId = m[1];
    let foundUrl = null;
    let foundTitle = null;

    // 1. Exact destination URL harvested from unified_card JSON
    if (STATE.tweetExternalLinks.has(statusId)) {
      const entry = STATE.tweetExternalLinks.get(statusId);
      foundUrl = entry.url;
      foundTitle = entry.title;
    }

    // 2. Fallback to focal tweet card link or external t.co link in tweet text
    const focal = findFocalDetailTweet(statusId);
    if (!foundUrl && focal) {
      const cardLinks = focal.querySelectorAll('[data-testid="card.wrapper"] a[href]');
      for (const a of cardLinks) {
        if (isExternalWebHref(a.href)) {
          foundUrl = a.href;
          foundTitle = textPrefix((a.textContent || "").trim(), 40) || "跳转网页";
          break;
        }
      }
    }
    if (!foundUrl && focal) {
      const textLinks = focal.querySelectorAll('[data-testid="tweetText"] a[href]');
      for (const a of textLinks) {
        if (isExternalWebHref(a.href)) {
          foundUrl = a.href;
          foundTitle = textPrefix((a.textContent || "").trim(), 40) || "跳转网页";
          break;
        }
      }
    }

    const key = foundUrl ? `${statusId}|${foundUrl}` : "";
    if (key !== STATE.lastDetailExternalKey) {
      STATE.lastDetailExternalKey = key;
      postMessage({
        type: "detailExternalLink",
        url: foundUrl,
        title: foundTitle
      });
    }
  }

  function cancelInlineTranslation(requestId) {
    const entry = STATE.inlineTranslations.get(requestId);
    if (!entry) return;
    STATE.inlineTranslations.delete(requestId);
    STATE.translationForBox.delete(entry.box);
    postMessage({ type: "cancelInlineTranslation", requestId });
  }

  function getInlineTranslationBox(requestId) {
    const entry = STATE.inlineTranslations.get(requestId);
    if (!entry) return null;
    if (!entry.box.isConnected || entry.page !== window.location.href) {
      cancelInlineTranslation(requestId);
      return null;
    }
    return entry.box;
  }

  function triggerInlineTranslation(article, textEl, originalText, automatic = false, language = "") {
    const existing = article.querySelector(".nx-inline-translation");
    if (existing && STATE.translationForBox.has(existing)) return;
    if (existing && existing.dataset.nxState === "done") {
      existing.classList.toggle("nx-hidden");
      return;
    }

    const reqId = "tr_" + documentID + "_" + ++STATE.translationSeq;
    let box = existing;
    if (!box) {
      box = document.createElement("div");
      box.className = "nx-inline-translation";
      textEl.insertAdjacentElement("afterend", box);
    }
    box.dataset.nxState = "loading";
    box.classList.remove("nx-hidden");
    box.innerHTML = `<div class="nx-inline-translation-header"><span>✦ 翻译</span></div><div class="nx-inline-translation-body">正在翻译…</div>`;
    STATE.inlineTranslations.set(reqId, { box, page: window.location.href, originalText });
    STATE.translationForBox.set(box, reqId);

    postMessage({
      type: "translateInline", automatic, language,
      requestId: reqId,
      text: originalText
    });
  }

  window.__nxSkipAutomatic = id => {
    const entry = STATE.inlineTranslations.get(id);
    if (!entry) return;
    STATE.inlineTranslations.delete(id);
    STATE.translationForBox.delete(entry.box);
    entry.box.remove();
  };

  window.__nxStreamTranslation = function (requestId, partialText, providerLabel) {
    const box = getInlineTranslationBox(requestId);
    if (!box) return;
    box.dataset.nxState = "streaming";
    let body = box.querySelector(".nx-inline-translation-body");
    if (!body) {
      box.innerHTML = `<div class="nx-inline-translation-header"><span>✦ ${escapeHTML(providerLabel || "翻译")} · 生成中…</span></div><div class="nx-inline-translation-body"></div>`;
      body = box.querySelector(".nx-inline-translation-body");
    }
    if (body) {
      body.textContent = partialText;
    }
  };

  window.__nxReceiveTranslation = function (requestId, translatedText, errorMessage, providerLabel) {
    const box = getInlineTranslationBox(requestId);
    if (!box) return;
    const entry = STATE.inlineTranslations.get(requestId);
    STATE.inlineTranslations.delete(requestId);
    STATE.translationForBox.delete(box);

    if (errorMessage) {
      box.dataset.nxState = "error";
      box.innerHTML = `<div class="nx-inline-translation-header"><span>✦ 翻译失败</span></div><div class="nx-inline-translation-body" style="color:#f4212e;">${escapeHTML(errorMessage)}</div>`;
      if (providerLabel === "谷歌翻译" || providerLabel === "微软必应翻译") {
        const options = document.createElement("button");
        options.type = "button";
        options.className = "nx-inline-link-btn";
        options.textContent = "网页版与重试选项";
        options.addEventListener("click", event => {
          event.preventDefault();
          event.stopPropagation();
          if (event.isTrusted && box.isConnected && entry.page === window.location.href) {
            postMessage({type: "translate", text: entry.originalText});
          }
        });
        box.appendChild(options);
      }
      return;
    }

    box.dataset.nxState = "done";
    const header = document.createElement("div");
    header.className = "nx-inline-translation-header";
    header.innerHTML = `<span class="nx-inline-translation-badge">${ICONS.translate}<span>${escapeHTML(providerLabel || "翻译")}</span></span>`;

    const actions = document.createElement("span");
    actions.className = "nx-inline-translation-actions";

    const copyBtn = document.createElement("button");
    copyBtn.type = "button";
    copyBtn.className = "nx-inline-link-btn";
    copyBtn.textContent = "复制";
    copyBtn.addEventListener("click", (e) => {
      e.preventDefault();
      e.stopPropagation();
      postMessage({ type: "copyText", text: translatedText });
      copyBtn.textContent = "已复制";
      setTimeout(() => { copyBtn.textContent = "复制"; }, 1500);
    });

    const hideBtn = document.createElement("button");
    hideBtn.type = "button";
    hideBtn.className = "nx-inline-link-btn";
    hideBtn.textContent = "收起";
    hideBtn.addEventListener("click", (e) => {
      e.preventDefault();
      e.stopPropagation();
      box.classList.add("nx-hidden");
    });

    actions.appendChild(copyBtn);
    actions.appendChild(hideBtn);
    header.appendChild(actions);

    const body = document.createElement("div");
    body.className = "nx-inline-translation-body";
    body.textContent = translatedText;

    box.innerHTML = "";
    box.appendChild(header);
    box.appendChild(body);
  };

  function shouldShowTranslateButton(rawText) {
    if (!rawText) return false;
    const targetLang = String(STATE.config.targetLanguage || "");
    if (!/中文|Chinese/i.test(targetLang)) return true;
    // Strip @mentions, #hashtags, URLs, digits, whitespace & punctuation to evaluate actual prose language
    const stripped = rawText
      .replace(/https?:\/\/\S+/g, "")
      .replace(/[@#][\w\u4e00-\u9fff]+/g, "")
      .replace(/[\s\d\p{P}\p{S}]+/gu, "");
    if (stripped.length < 4) return false;
    const hanMatches = stripped.match(/[\u4e00-\u9fff]/g);
    const hanCount = hanMatches ? hanMatches.length : 0;
    // If >= 65% of letters are already Han characters (and no Japanese Kana), skip redundant translate button
    const hasKana = /[\u3040-\u30ff]/.test(stripped);
    if (!hasKana && hanCount >= 4 && hanCount / stripped.length >= 0.65) {
      return false;
    }
    return true;
  }

  function tweetTextForFilter(article) {
    // Retain original card text, including quoted tweets and link previews, but not our own UI.
    const walker = document.createTreeWalker(article, NodeFilter.SHOW_TEXT);
    const pieces = [];
    while (walker.nextNode()) {
      const textNode = walker.currentNode;
      if (!isNXDecoration(textNode)) pieces.push(textNode.nodeValue || "");
    }
    return pieces.join("").toLowerCase();
  }

  function belongsToTweet(node, article) {
    return !!node && node.closest(TWEET_SELECTOR) === article;
  }

  function firstOwnedTweetElement(article, selector, first = article.querySelector(selector)) {
    if (!first || belongsToTweet(first, article)) return first;
    for (const node of article.querySelectorAll(selector)) {
      if (belongsToTweet(node, article)) return node;
    }
    return null;
  }

  function tweetPhotoImages(article) {
    return Array.from(article.querySelectorAll('[data-testid="tweetPhoto"] img')).filter(
      (img) => img.src && img.src.includes("pbs.twimg.com/media/")
    );
  }

  function originalTweetPhotoURL(img) {
    try {
      const u = new URL(img.src);
      u.searchParams.set("name", "orig");
      return u.toString();
    } catch (_) {
      return img.src;
    }
  }

  // The native detail picker requests these rows explicitly. Never attach controls to a tweet:
  // the website may lay out the article's direct children as horizontal flex items.
  function detailMediaRows() {
    const id = window.location.pathname.match(/\/status\/(\d+)\/?$/)?.[1];
    if (!id || document.querySelector?.('[role="dialog"]')) return [];
    const article = findFocalDetailTweet(id);
    if (!article?.isConnected || extractTweetID(article) !== id || article.closest?.(".nx-hidden")) return [];
    const rows = [];
    const title = textPrefix((firstOwnedTweetElement(article, '[data-testid="tweetText"]')?.textContent || "").trim(), 50);
    const key = (...parts) => JSON.stringify([documentID, STATE.routeSeq, id, ...parts]);
    const owns = el => belongsToTweet(el, article) && extractNearestTweetID(article, el) === id;
    const videos = Array.from(article.querySelectorAll("video")).filter(owns);
    const known = STATE.tweetVideos.get(id) || [];
    const seen = new Set();
    const addVideo = (el, candidate, matched) => {
      if (!matched?.url) return;
      const preview = el?.getAttribute("poster") || candidate?.preview || "";
      // A shared poster alone does not prove that two different streams are the same clip.
      const mediaKey = extractPosterToken(matched.url) || candidate?.mediaKey;
      const identities = [matched.url, matched.downloadUrl, mediaKey].filter(Boolean);
      if (identities.some(value => seen.has(value))) return;
      identities.forEach(value => seen.add(value));
      const gif = isGIFMedia(el?.closest('[data-testid="videoPlayer"]'), el, matched);
      const kind = gif ? "gif" : "video";
      const length = Number(el?.duration || candidate?.duration);
      const seconds = Number.isFinite(length) && length > 0 ? Math.floor(length) : 0;
      const token = key(kind, preview, matched.url, matched.downloadUrl || "");
      rows.push({ token, kind, preview, seconds, run() {
        if (gif) {
          postMessage({type:"saveVideo", url:matched.downloadUrl || matched.url,
            fallbackUrls:matched.fallbackUrls || [], referer:window.location.href, title:title || "动图"});
          return;
        }
        const meta = selectedClip(article, el, candidate, matched);
        cancelPlayIntent();
        const intentID = ++STATE.playSeq;
        postMessage({type:"videoIntent", id:intentID});
        pauseAllWebVideos();
        postMessage({...meta, type:"playVideo", intentID, url:matched.url,
          fallbackUrls:matched.fallbackUrls || [], qualityOptions:matched.qualityOptions || [],
          downloadUrl:matched.downloadUrl || matched.url, startTime:0,
          referer:window.location.href, title:title || "视频播放"});
      }});
    };
    for (const el of videos) addVideo(el, null, resolveExactVideoForTweet(article, el));
    for (const item of known) addVideo(null, item, buildVideoMatchFromEntry(item));
    const photos = tweetPhotoImages(article).filter(owns);
    const urls = Array.from(new Set(photos.map(originalTweetPhotoURL)));
    if (urls.length) {
      rows.push({token:key("photos", urls), kind:"photos", preview:photos[0].src, count:urls.length,
        run() { postMessage({type:"saveImages", urls}); }});
    }
    return rows;
  }

  window.__nxDetailMedia = () => detailMediaRows().map(({run, ...row}) => row);
  window.__nxChooseDetailMedia = token => {
    // Re-resolve the selected media after dismissal. A replaced node or reordered list
    // must never turn a tap into an action on an unrelated video.
    const match = detailMediaRows().find(row => row.token === token);
    if (!match) return false;
    match.run();
    return true;
  };

  function unindexArticle(article) {
    stopReader(article);
    stopObservingTweet(article);
    STATE.readerBanners?.get(article)?.remove();
    STATE.readerBanners?.delete(article);
    const id = STATE.enhancedTweets.get(article)?.tweetId;
    const group = STATE.articlesByID.get(id);
    if (!group) return;
    group.delete(article);
    if (!group.size) STATE.articlesByID.delete(id);
  }

  let textIssueRoute = -1, reportedTextKinds = 0;
  function checkSourceText(text) {
    if (!canDiagnosePage() || !text) return;
    if (textIssueRoute !== STATE.routeSeq) {
      textIssueRoute = STATE.routeSeq;
      reportedTextKinds = 0;
    }
    // A source replacement marker is not a missing font. No guessing, changing
    // text or forwarding character samples. The Unicode regex skips valid pairs.
    if (!(reportedTextKinds & 1) && text.includes("\uFFFD")) {
      reportedTextKinds |= 1;
      postMessage({type:"textIssue", invalid:false});
    }
    if (!(reportedTextKinds & 2) && /[\uD800-\uDFFF]/u.test(text)) {
      reportedTextKinds |= 2;
      postMessage({type:"textIssue", invalid:true});
    }
  }

  function enhanceTweet(article) {
    const previous = STATE.enhancedTweets.get(article);
    const tweetId = extractTweetID(article);
    const textEl = article.querySelector('[data-testid="tweetText"]');
    const tweetText = textEl ? (textEl.textContent || "").trim() : "";
    if (previous?.tweetId !== tweetId) unindexArticle(article);
    if (tweetId) {
      if (!STATE.articlesByID.has(tweetId)) STATE.articlesByID.set(tweetId, new Set());
      STATE.articlesByID.get(tweetId).add(article);
    }
    const changedTweet = !!previous && previous.tweetId !== tweetId;
    const changedText = !!previous && previous.tweetText !== tweetText;
    if (!previous || changedText || changedTweet) checkSourceText(tweetText);
    const targetLanguage = STATE.config.targetLanguage;
    const changedLanguage = !!previous && previous.targetLanguage !== targetLanguage;
    if (changedTweet || (previous && previous.ruleVersion !== STATE.configVersion)) {
      delete article.dataset.nxUserExpanded;
    }
    if (changedTweet || changedText || changedLanguage) {
      const previousTranslation = article.querySelector(".nx-inline-translation");
      if (previousTranslation) {
        const requestId = STATE.translationForBox.get(previousTranslation);
        if (requestId) cancelInlineTranslation(requestId);
        previousTranslation.remove();
      }
      const previousButton = article.querySelector(".nx-translate-link");
      if (previousButton) previousButton.remove();
    }

    const promoted = STATE.config.hidePromoted && isPromotedTweet(article);
    const pref = STATE.config.reader || {};
    const filterText = STATE.compiledRules.length ? (pref.bodyOnly ? tweetText.toLowerCase() : tweetTextForFilter(article)) : "";
    const atHome = isHomeTimelineRoute();
    const watching = !!(pref.mutedHandles || pref.language || (pref.feed && pref.feed !== "all"));
    const video = watching && !!(article.querySelector('video,[data-testid="videoPlayer"]') || STATE.tweetVideos.has(tweetId));
    const reason = watching ? readerPolicy({
      home:atHome, video, until: (STATE.config.mutedEnds||0)*1000,
      media:video || !!article.querySelector('[data-testid="tweetPhoto"]'),
      repost:!!article.querySelector('[data-testid="socialContext"] a[href]'),
      author:(article.querySelector("time")?.closest("a")?.getAttribute("href") || "").match(/\/([a-z0-9_]+)\/status\//i)?.[1]?.toLowerCase(),
      lang:(textEl?.getAttribute("lang") || "").split("-")[0].toLowerCase()
    }, pref) : "";
    if (!previous || changedTweet || previous.ruleVersion !== STATE.configVersion ||
        previous.filterText !== filterText || previous.promoted !== promoted || previous.reason !== reason) {
      applyBlockRulesToTweet(article, promoted, filterText, reason);
    }
    if (atHome) {
      watchReading(article,tweetId,reason || promoted);
    } else {
      stopReader(article);
    }

    const entry = { tweetId, tweetText, targetLanguage, filterText, promoted, reason, ruleVersion: STATE.configVersion };
    STATE.enhancedTweets.set(article, entry);

    const actionGroup = article.querySelector('[role="group"]');
    // Clean up old controls on a reused page. No replacements or reserved space.
    for (const legacy of article.querySelectorAll(".nx-action-slot, .nx-media-menu")) {
      if (belongsToTweet(legacy, article)) legacy.remove();
    }
    if (!actionGroup || !actionGroup.parentElement) return;
    readerShortcut(article,textEl,tweetId,tweetText);
    const shouldTranslate = pref.quickAction !== "translate" && textEl && shouldShowTranslateButton(tweetText);
    const oldTranslateButton = article.querySelector(".nx-translate-link");
    if (!shouldTranslate && oldTranslateButton) oldTranslateButton.remove();

    // Restore the button if React replaced it or remove it if the target language changed.
    if (shouldTranslate && !oldTranslateButton) {
      const trBtn = document.createElement("button");
      trBtn.type = "button";
      trBtn.className = "nx-translate-link";
      trBtn.textContent = "翻译推文";
      trBtn.addEventListener("click", (e) => {
        e.preventDefault();
        e.stopPropagation();
        if (STATE.config.inlineTranslation) {
          triggerInlineTranslation(article, textEl, tweetText);
        } else {
          postMessage({ type: "translate", text: tweetText });
        }
      });
      textEl.insertAdjacentElement("afterend", trBtn);
    }

    // Keep native image taps independent of the detail picker.
    const photoImgs = tweetPhotoImages(article);
    const origUrls = photoImgs.map(originalTweetPhotoURL);
    if (photoImgs.length > 0) {
      photoImgs.forEach((img, index) => {
        const photoContainer = img.closest('[data-testid="tweetPhoto"]') || img;
        const alreadyBound = STATE.photoLinks.has(photoContainer);
        STATE.photoLinks.set(photoContainer, { urls: origUrls, index });
        if (alreadyBound) return;
        photoContainer.addEventListener(
          "click",
          (e) => {
            if (!STATE.config.useNativeImageViewer) return;
            const target = STATE.photoLinks.get(photoContainer);
            if (!target || !target.urls.length) return;
            e.preventDefault();
            e.stopPropagation();
            e.stopImmediatePropagation();
            postMessage({ type: "openImages", urls: target.urls, index: target.index });
          },
          true
        );
      });
    }

    // Resolve media and inspect GIF badges only after a visible tile settles.
    const videoNode = STATE.config.enableVideoPrewarm && STATE.config.useNativeVideoPlayer &&
      article.querySelector('[data-testid="videoPlayer"], [data-testid="videoComponent"], video');
    if (videoNode && belongsToTweet(videoNode, article)) observeTweetForViewportPrewarm(article, videoNode);
    else stopObservingTweet(article);
  }

  const PREWARM_THRESHOLD = 0.65;
  let lastScrollY = window.scrollY || 0, scrollDirection = 0;

  function canPrewarmFromViewport() {
    return STATE.config.enableVideoPrewarm && STATE.config.useNativeVideoPlayer && !document.hidden;
  }

  function cancelViewportPrewarm() {
    if (STATE.viewportPrewarmTimer !== null) clearTimeout(STATE.viewportPrewarmTimer);
    STATE.viewportPrewarmTimer = null;
    STATE.prewarmCandidate = null;
  }

  function updateViewportPrewarm() {
    let candidate = null;
    let bestScore = 0;
    if (canPrewarmFromViewport()) {
      for (const [article, {ratio, center}] of STATE.visibleVideoTweets) {
        if (!article.isConnected) {
          STATE.visibleVideoTweets.delete(article);
          continue;
        }
        // Prefer an equally visible tile ahead in the direction of travel.
        // The bounds come from IntersectionObserver, never force a layout on scroll.
        const ahead = (center - window.scrollY - window.innerHeight / 2) * scrollDirection > 0;
        const score = ratio + (ahead ? 0.1 : 0);
        if (score > bestScore) {
          bestScore = score;
          candidate = article;
        }
      }
    }
    if (candidate === STATE.prewarmCandidate && STATE.viewportPrewarmTimer !== null) return;
    cancelViewportPrewarm();
    if (!candidate) return;
    STATE.prewarmCandidate = candidate;
    const route = STATE.routeSeq;
    const tweetID = STATE.enhancedTweets.get(candidate)?.tweetId;
    STATE.viewportPrewarmTimer = setTimeout(() => {
      cancelViewportPrewarm();
      if (!canPrewarmFromViewport() || !candidate.isConnected || route !== STATE.routeSeq ||
          (tweetID && tweetID !== extractTweetID(candidate)) ||
          (STATE.visibleVideoTweets.get(candidate)?.ratio || 0) < PREWARM_THRESHOLD) return;
      const rect = (STATE.observedContainers.get(candidate) || candidate).getBoundingClientRect();
      const visibleWidth = Math.max(0, Math.min(rect.right, window.innerWidth) - Math.max(rect.left, 0));
      const visibleHeight = Math.max(0, Math.min(rect.bottom, window.innerHeight) - Math.max(rect.top, 0));
      if (visibleWidth * visibleHeight < rect.width * rect.height * PREWARM_THRESHOLD ||
          !rect.width || !rect.height) return;
      const container = STATE.observedContainers.get(candidate) || candidate;
      if (container.tagName !== "VIDEO" && container.querySelectorAll("video").length > 1) return;
      const videoEl = container.tagName === "VIDEO" ? container : container.querySelector("video");
      if (videoEl && !belongsToTweet(videoEl, candidate)) return;
      const matched = resolveExactVideoForTweet(candidate, videoEl, videoEl ? "" : videoTileCover(container));
      if (matched && matched.url && !isGIFMedia(container, videoEl, matched)) {
        prewarmVideoURL(matched.url);
      }
    }, 350);
  }

  function ensureViewportObserver() {
    if (STATE.viewportObserver || typeof IntersectionObserver !== "function") return;
    STATE.viewportObserver = new IntersectionObserver((entries) => {
      for (const { target: node, isIntersecting, intersectionRatio, boundingClientRect: rect } of entries) {
        const target = STATE.containerOwners.get(node);
        if (!target) continue;
        if (STATE.observedVideoTweets.has(target) && isIntersecting && intersectionRatio >= PREWARM_THRESHOLD) {
          STATE.visibleVideoTweets.set(target, {ratio: intersectionRatio, center: rect.top + rect.height / 2 + window.scrollY});
        } else {
          STATE.visibleVideoTweets.delete(target);
        }
      }
      updateViewportPrewarm();
    }, { threshold: [PREWARM_THRESHOLD, 0.85, 1] });
  }

  function isHomeTimelineRoute() {
    try {
      const p = (window.location.pathname || "").toLowerCase();
      return p === "/" || p === "/home";
    } catch (_) {
      return false;
    }
  }

  function extractHomeTweetSnapshotItem(article) {
    if (!article || !document.contains(article)) return null;
    const cell = article.closest('[data-testid="cellInnerDiv"]') || article;
    if (cell.dataset.nxPromoHidden === "1" || cell.classList.contains("nx-hidden") || article.classList.contains("nx-hidden")) return null;
    if (STATE.config.hidePromoted && isPromotedTweet(article)) return null;

    const meta = extractTweetPermalinkAndAuthor(article);
    if (!meta.permalink || !/\/status\/\d+/.test(meta.permalink)) return null;

    let cleanUrl = meta.permalink;
    try {
      const u = new URL(meta.permalink, window.location.origin);
      const m = u.pathname.match(/^(\/[^/]+\/status\/\d+)/);
      if (m && m[1]) {
        cleanUrl = "https://x.com" + m[1];
      }
    } catch (_) {}

    const textEl = article.querySelector('[data-testid="tweetText"]');
    const snippet = textEl ? textPrefix((textEl.textContent || "").trim().replace(/\s+/g, " "), 260) : "";

    const author = (meta.author || "").trim();
    const title = author || textPrefix(snippet, 50) || cleanUrl;
    return {
      url: cleanUrl,
      title: title,
      subtitle: snippet,
      authorName: meta.authorName,
      authorHandle: meta.authorHandle,
      authorAvatarUrl: meta.authorAvatarUrl,
      mediaThumbUrls: meta.mediaThumbUrls,
      isVideo: meta.isVideo,
      isGif: meta.isGif,
      videoDurationSec: 0,
      videoStreamUrl: meta.videoStreamUrl,
      retweetBy: ""
    };
  }

  function captureHomeTopTweetsFromDOM(limit) {
    const maxCount = limit || 15;
    if (!STATE.config.recordHomeSnapshots || !isHomeTimelineRoute()) return [];
    const articles = document.querySelectorAll(TWEET_SELECTOR);
    const list = [];
    for (const article of articles) {
      const rect = article.getBoundingClientRect();
      if (rect.height >= 20) list.push({ top: rect.top, article });
    }
    list.sort((a, b) => a.top - b.top);
    const seen = new Set();
    const out = [];
    for (let i = 0; i < list.length && out.length < maxCount; i++) {
      const it = extractHomeTweetSnapshotItem(list[i].article);
      if (it && !seen.has(it.url)) {
        seen.add(it.url);
        out.push(it);
      }
    }
    return out;
  }

  function enrichItemWithGraphQLCache(item) {
    if (!item || !item.url) return item;
    const m = item.url.match(/\/status\/(\d+)/);
    const cached = m && m[1] ? STATE.graphqlTweetsById.get(m[1]) : null;
    if (!cached) return item;
    return {
      url: item.url,
      title: cached.title || item.title,
      subtitle: item.subtitle || cached.subtitle || "",
      authorName: cached.authorName || item.authorName || "",
      authorHandle: cached.authorHandle || item.authorHandle || "",
      authorAvatarUrl: cached.authorAvatarUrl || item.authorAvatarUrl || "",
      mediaThumbUrls: (cached.mediaThumbUrls && cached.mediaThumbUrls.length) ? cached.mediaThumbUrls : (item.mediaThumbUrls || []),
      isVideo: !!(cached.isVideo || item.isVideo),
      isGif: !!(cached.isGif || item.isGif),
      videoDurationSec: cached.videoDurationSec || item.videoDurationSec || 0,
      videoStreamUrl: cached.videoStreamUrl || item.videoStreamUrl || "",
      retweetBy: cached.retweetBy || item.retweetBy || ""
    };
  }

  function syncHomeFeedFromDOM(forceEmit) {
    if (!STATE.config.recordHomeSnapshots || !isHomeTimelineRoute()) return;
    const scrollY = window.scrollY || document.documentElement.scrollTop || 0;
    if (!forceEmit && scrollY >= 200 && STATE.currentHomeTop15.length >= 15) return;
    selectHomeLane();
    const prev = STATE.currentHomeTop15;
    if (scrollY >= 200 && (prev.length >= 15 || !prev.length) && !forceEmit) return;
    const dom = captureHomeTopTweetsFromDOM(15).map(enrichItemWithGraphQLCache);
    if (!dom.length) return;
    if (STATE.priorLaneKeys.has(homeKey(dom[0])) && !prev.some(row => homeKey(row) === homeKey(dom[0]))) return;
    if (STATE.confirmedHome && prev.length && !prev.some(row => homeKey(row) === homeKey(dom[0]))) return;
    const byKey = new Map(dom.map(row => [homeKey(row), row]));
    const next = prev.map(row => {
      const patch = byKey.get(homeKey(row));
      if (!patch) return row;
      byKey.delete(homeKey(row));
      const merged = {...row};
      for (const [field, value] of Object.entries(patch)) {
        if (value && (!Array.isArray(value) || value.length)) merged[field] = value;
      }
      return merged;
    });
    const overlap = byKey.size < dom.length;
    // A partial DOM redraw must never evict a confirmed batch.
    let replacement = false;
    if (!prev.length || (dom.length === 15 && scrollY < 200 && !overlap)) {
      next.splice(0, next.length, ...dom);
      replacement = dom.length === 15;
    } else if (overlap && next.length < 15) {
      next.push(...byKey.values());
    }
    STATE.currentHomeTop15 = next.slice(0, 15);
    emitHomeFeedLoadedIfChanged(STATE.currentHomeTop15, forceEmit, replacement ? "replace" : "dom");
  }

  // Only sample one visible card. The native side persists positions for home and pinned lists.
  let anchorTimer = null, returnAnchor = null, interaction = 0, restoreTimer = null;
  function rememberHomeAnchor() {
    const list = listLane();
    if (STATE.config.reader?.rememberPosition === false || !STATE.config.recordHomeSnapshots || document.hidden ||
        (!list && (!isHomeTimelineRoute() || STATE.homeLane === "unknown" || homeSelection() !== STATE.homeLane))) return;
    const node = document.elementFromPoint?.(window.innerWidth / 2, window.innerHeight * 0.35);
    const article = node?.closest?.(TWEET_SELECTOR);
    if (!article || !article.isConnected) return;
    const id = extractTweetID(article);
    const offset = Math.round(article.getBoundingClientRect().top);
    if (id && Number.isFinite(offset) && Math.abs(offset) <= 4000) {
      const anchor = {id, offset, lane:list || STATE.homeLane, epoch:STATE.homeEpoch};
      postMessage({type:list ? "listAnchor" : "homeAnchor", ...anchor});
      return {...anchor, href:window.location.href};
    }
  }
  window.addEventListener("scroll", () => {
    const delta = window.scrollY - lastScrollY;
    if (Math.abs(delta) >= 12) {
      lastScrollY = window.scrollY;
      const direction = Math.sign(delta);
      if (scrollDirection !== direction) {
        scrollDirection = direction;
        if (STATE.visibleVideoTweets.size > 1) updateViewportPrewarm();
      }
    }
    clearTimeout(anchorTimer);
    if (STATE.config.recordHomeSnapshots && (isHomeTimelineRoute() || listLane())) {
      anchorTimer = setTimeout(rememberHomeAnchor, 250);
    }
  }, {passive:true});
  for (const event of ["pointerdown","touchstart","wheel","keydown","input"]) {
    window.addEventListener(event, () => {
      interaction++;
      cancelCardRestore();
    }, {capture:true, passive:true});
  }
  // Wait for the existing tweet index. A fixed polling window missed cards
  // mounted after 1.44s. Stop all work on user input, a new route or expiry.
  let pendingRestore = null;
  function cancelCardRestore() {
    clearTimeout(restoreTimer);
    restoreTimer = null;
    if (pendingRestore) {
      clearTimeout(pendingRestore.expiry);
      pendingRestore = null;
    }
  }
  function resumeCardRestore() {
    const target = pendingRestore;
    if (target && !target.settling && STATE.articlesByID.has(target.id)) target.attempt();
  }
  function restoreCard({id, offset, lane, epoch}, returning) {
    cancelCardRestore();
    const route = STATE.routeSeq, started = interaction, deadline = Date.now() + 4500;
    let corrections = 0, probes = 0;
    const generation = STATE.config.timingGeneration;
    const measure = STATE.config.timings ? clockMS() : null;
    function finish(matched) {
      const elapsed = measure !== null && STATE.config.timings && generation === STATE.config.timingGeneration
        ? clockMS() - measure : null;
      if (STATE.config.diagnostics || elapsed !== null) postMessage({type:"readingRestore", matched, elapsed, generation});
      cancelCardRestore();
    }
    const target = {id, lane, attempt, settling:returning, expiry:setTimeout(() => {
      if (pendingRestore !== target) return;
      finish(false);
    }, 4500)};
    pendingRestore = target;
    function attempt() {
      if (pendingRestore !== target) return;
      clearTimeout(restoreTimer);
      restoreTimer = null;
      target.settling = false;
      if (Date.now() >= deadline || route !== STATE.routeSeq || started !== interaction || document.hidden ||
          STATE.config.reader?.rememberPosition === false || !STATE.config.recordHomeSnapshots ||
          epoch !== STATE.homeEpoch || lane === "unknown" || !Number.isFinite(offset) ||
          document.querySelector?.('[role="dialog"],textarea:focus,[contenteditable="true"]:focus')) return cancelCardRestore();
      const list = listLane();
      if (list ? list !== lane : !isHomeTimelineRoute() || lane.startsWith("list/")) return cancelCardRestore();
      const selected = list || homeSelection();
      if (selected !== "unknown" && selected !== lane) return cancelCardRestore();
      if (list || (lane === STATE.homeLane && selected === lane)) {
        for (const article of STATE.articlesByID.get(id) || []) {
          if (!article.isConnected || extractTweetID(article) !== id || article.closest?.(".nx-hidden")) continue;
          const rect = article.getBoundingClientRect();
          if (rect.height <= 0) continue;
          const delta = rect.top - offset;
          // If the early check is already aligned, reserve the last correction
          // for an image that settles later. Never scroll more than twice.
          if (corrections === 1 && Math.abs(delta) <= 3 && !target.late && deadline - Date.now() > 850) {
            target.late = target.settling = true;
            restoreTimer = setTimeout(attempt, 800);
            return;
          }
          if (Math.abs(delta) > 3) window.scrollBy(0, delta);
          if (++corrections === 2 || deadline - Date.now() <= 350) {
            return finish(Math.abs(article.getBoundingClientRect().top - offset) <= 3);
          }
          // A final layout pass compensates for delayed image sizing.
          target.settling = true;
          restoreTimer = setTimeout(attempt, 320);
          return;
        }
      }
      // One extra layout pass covers an indexed card whose height is still zero.
      // Later mounts resume from scanPage rather than repeatedly polling the DOM.
      if (++probes < 2) restoreTimer = setTimeout(attempt, 160);
    }
    if (returning) restoreTimer = setTimeout(attempt, 48);
    else attempt();
  }
  window.__nxRestoreHome = (id, offset, lane, epoch) => {
    if (!interaction) restoreCard({id, offset, lane, epoch}, false);
  };

  // Drop historical metadata under OS pressure. Retain mounted posts and
  // exact video mappings, including the clip currently being opened.
  window.__nxTrimReadingCache = () => {
    for (const map of [STATE.graphqlTweetsById, STATE.tweetExternalLinks, publicPosts]) {
      for (const key of map.keys()) {
        if (map.size <= 60) break;
        if (!STATE.articlesByID.has(key)) map.delete(key);
      }
    }
  };

  window.__nxSyncHomeNow = function () {
    try {
      if (isHomeTimelineRoute()) {
        syncHomeFeedFromDOM(true);
      } else {
        const meta = buildRichPageVisitMeta();
        if (meta && meta.url && (meta.subtitle || (meta.mediaThumbUrls && meta.mediaThumbUrls.length) || (meta.title && meta.title !== "X"))) {
          postMessage(Object.assign({ type: "spaNavigation", enrichmentOnly: true }, meta));
        }
      }
    } catch (_) {}
  };

  window.__nxCaptureHomeTopTweets = function () {
    if (!STATE.config.recordHomeSnapshots || !isHomeTimelineRoute()) return [];
    syncHomeFeedFromDOM(false);
    return STATE.currentHomeTop15.slice(0, 15);
  };

  function resetHomeBatches() {
    cancelCardRestore();
    returnAnchor = null;
    STATE.homeBatches.clear();
    STATE.requestByLane.clear();
    STATE.priorLaneKeys.clear();
    STATE.homeSerial++;
    STATE.currentHomeTop15 = [];
    STATE.confirmedHome = false;
    STATE.lastHomeFeedSignature = "";
  }

  function observeTweetForViewportPrewarm(article, target) {
    if (STATE.observedContainers.get(article) === target) return;
    stopObservingTweet(article);
    ensureViewportObserver();
    if (STATE.viewportObserver) {
      STATE.observedVideoTweets.add(article);
      STATE.observedContainers.set(article, target);
      STATE.containerOwners.set(target, article);
      STATE.viewportObserver.observe(target);
    }
  }

  function stopObservingTweet(article) {
    if (!STATE.observedVideoTweets.delete(article)) return;
    const target = STATE.observedContainers.get(article) || article;
    STATE.viewportObserver.unobserve(target);
    STATE.containerOwners.delete(target);
    STATE.observedContainers.delete(article);
    STATE.visibleVideoTweets.delete(article);
    if (STATE.prewarmCandidate === article) updateViewportPrewarm();
  }

  function ensureLayersObserver() {
    const root = document.getElementById("layers");
    if (root === STATE.layerRoot) return;
    STATE.layerObserver?.disconnect();
    STATE.layerObserver = null;
    STATE.layerRoot = root;
    if (!root) return;
    let timer = null;
    STATE.layerObserver = new MutationObserver(() => {
      if (timer || !STATE.config.hideUpsell) return;
      timer = setTimeout(() => {
        timer = null;
        if (STATE.layerRoot === root && root.isConnected) dismissPromoDialogs();
      }, 25);
    });
    STATE.layerObserver.observe(root, { childList: true, subtree: true, characterData: true });
  }

  function cancelPromoSweeps() {
    STATE.promoTimers.forEach(clearTimeout);
    STATE.promoTimers = [];
  }

  function schedulePromoBurstSweeps() {
    cancelPromoSweeps();
    if (!STATE.config.hideUpsell || isAuthOrLoginRoute()) return;
    const route = STATE.routeSeq;
    STATE.promoTimers = [60, 260, 750, 1600].map(ms => setTimeout(() => {
      if (route !== STATE.routeSeq || document.hidden) return;
      ensureLayersObserver();
      dismissPromoDialogs();
    }, ms));
  }

  const clockMS = () => window.performance?.now?.() ?? Date.now();
  let readingMeasurement = null;
  function stopReadingMeasurement() {
    if (readingMeasurement) clearTimeout(readingMeasurement.timeout);
    readingMeasurement = null;
  }
  function beginReadingMeasurement(start = clockMS()) {
    stopReadingMeasurement();
    if (!STATE.config.timings || document.hidden || !isXSite) return;
    const id = window.location.pathname.match(/^\/[\w]+\/status\/(\d+)\/?$/)?.[1];
    if (!id && !isHomeTimelineRoute()) return;
    const metric = id ? "detail" : "card";
    const current = {metric, id, start, route:STATE.routeSeq};
    readingMeasurement = current;
    current.timeout = setTimeout(() => {
      if (current !== readingMeasurement) return;
      if (STATE.config.timings && !document.hidden && current.route === STATE.routeSeq) {
        postMessage({type:"readingTiming", metric, failed:true, generation:STATE.config.timingGeneration});
      }
      stopReadingMeasurement();
    }, 15000);
  }
  function measureReadingReady(tweets) {
    const entry = readingMeasurement;
    if (!entry || document.hidden || entry.route !== STATE.routeSeq || !STATE.config.timings) return;
    const candidates = entry.id ? [findFocalDetailTweet(entry.id)] : tweets;
    for (const article of candidates) {
      if (!article?.isConnected || !article.querySelector('[role="group"]') ||
          article.closest?.('.nx-hidden,[aria-hidden="true"]') || !extractTweetID(article)) continue;
      const rect = article.getBoundingClientRect();
      if (rect.width <= 0 || rect.height <= 0) continue;
      if (!entry.id && (rect.bottom <= 0 || rect.top >= window.innerHeight)) continue;
      const elapsed = clockMS() - entry.start;
      stopReadingMeasurement();
      postMessage({type:"readingTiming", metric:entry.metric, failed:elapsed >= 15000, elapsed, generation:STATE.config.timingGeneration});
      return;
    }
  }

  function scanPage(forceStyleSync, dirtyTweets = null, dirtyIDs = null, tweetsRemoved = false, regions = null) {
    const scanStart = STATE.config.timings ? clockMS() : null;
    if (languageLink || window.location.pathname === "/settings/languages" || window.location.pathname === languageFlow) {
      syncDisplayLanguageLink();
    }
    if (missingPageLink || exploreTopics.has(window.location.pathname)) {
      syncMissingPageLink();
      syncExploreTitles();
    }
    if (isAuthOrLoginRoute()) return;
    try {
      ensureLayersObserver();
      injectStyles(!!forceStyleSync);
      if (forceStyleSync) {
        applyFontScale();
        applyDynamicFeatureStyles();
      }
      if (!regions || regions.navigation) {
        syncWebBottomNavVisibility();
        maybeSwitchToFollowingTab();
        detectAndSyncLoggedInHandle();
      }
      if (!regions || regions.dialogs) dismissPromoDialogs();
      if (!regions) hideInlineAdCellsAndUpsells();
      else for (const root of regions.promo) {
        if (root.isConnected) hideInlineAdCellsAndUpsells(root);
      }
      const tweets = dirtyTweets || new Set(document.querySelectorAll(TWEET_SELECTOR));
      if (tweets.size) waitingForFirstBatch = false;
      if (dirtyTweets && dirtyIDs?.size) {
        for (const id of dirtyIDs) {
          for (const article of STATE.articlesByID.get(id) || []) {
            if (article.isConnected && extractTweetID(article) === id) tweets.add(article);
          }
        }
      }
      for (const article of tweets) {
        if (article.isConnected) enhanceTweet(article);
      }
      if (isHomeTimelineRoute() && STATE.config.recordHomeSnapshots) {
        const structural = !regions || regions.timeline || tweetsRemoved;
        if (structural || (tweets.size && (STATE.currentHomeTop15.length < 15 ||
            Array.from(tweets).some(t => STATE.currentHomeTop15.some(row =>
              homeKey(row) === STATE.enhancedTweets.get(t)?.tweetId))))) {
          syncHomeFeedFromDOM(false);
        }
      }
      resumeCardRestore();
      if (!regions || regions.timeline || tweetsRemoved || tweets.size || dirtyIDs?.size) syncDetailExternalLink();
      if (readingMeasurement && tweets.size) measureReadingReady(tweets);
      if (scanStart !== null) {
        STATE.samples = STATE.samples || [];
        STATE.samples.push(clockMS() - scanStart);
        if (STATE.samples.length >= 20) postMessage({type:"scanSamples", values:STATE.samples.splice(0), generation:STATE.config.timingGeneration});
      }
    } catch (_) {}
  }

  const NAV_AREA = 'header,nav,[role="tablist"],[data-testid="BottomBar"],[data-testid="AppTabBar_Profile_Link"],[data-testid="DashButton_ProfileIcon_Link"]';
  const DIALOG_AREA = '#layers,[role="alertdialog"]';
  const PROMO_AREA = '[data-testid="cellInnerDiv"],[data-testid="UserCell"],[data-testid="trend"],[data-testid="BottomBar"],[data-testid="xMigrationBottomBar"],[data-nx-promo-hidden="1"]';
  const newRegions = () => ({ promo:new Set(), navigation:false, dialogs:false, timeline:false });
  let pendingRegions = newRegions();

  function noteRegion(element, subtree) {
    if (!element?.isConnected) return;
    const areas = pendingRegions;
    if (!areas.navigation && (element.closest(NAV_AREA) || (subtree && element.querySelector(NAV_AREA)))) areas.navigation = true;
    if (!areas.dialogs && (element.matches(DIALOG_AREA) || element.closest('[role="alertdialog"]') ||
        (subtree && element.querySelector(DIALOG_AREA)))) areas.dialogs = true;
    // A changed node inside a cell must invalidate the whole cell, but a
    // childList mutation on the timeline root must never rescan its siblings.
    const cell = element.closest('[data-testid="cellInnerDiv"]') || element.closest(PROMO_AREA);
    if (cell || subtree || element.matches('[data-testid="inlinePrompt"],[data-testid="appUpsell"],[data-testid="premiumUpsell"],aside')) {
      areas.promo.add(cell || element);
    }
  }

  let scanTimer = null;
  let fullTweetScanPending = false;
  let removedTweetsPending = false;
  let pendingTweets = new Set();
  let pendingTweetIDs = new Set();
  const NX_DECORATIONS = ".nx-reader-shortcut, .nx-translate-link, .nx-inline-translation, .nx-collapsed-banner, style[id^='nx-'], link[id^='nx-']";

  function markTweetMetadataDirty(id) {
    pendingTweetIDs.add(id);
    queueScan();
  }

  function nodeElement(node) {
    return node.nodeType === 1 ? node : node.parentElement;
  }

  function isNXDecoration(node) {
    const element = nodeElement(node);
    return !!element && !!element.closest(NX_DECORATIONS);
  }

  function addTweetsFrom(element) {
    if (!element || !element.isConnected) return;
    if (element.matches(TWEET_SELECTOR)) {
      pendingTweets.add(element);
      pendingRegions.timeline = true;
    }
    element.querySelectorAll(TWEET_SELECTOR).forEach(tweet => {
      pendingTweets.add(tweet);
      pendingRegions.timeline = true;
    });
  }

  function handleRemovedTree(element) {
    if (!element || element.nodeType !== 1 || element.isConnected) return;
    const translationID = STATE.translationForBox.get(element);
    if (translationID) cancelInlineTranslation(translationID);
    if (element.matches(TWEET_SELECTOR)) {
      removedTweetsPending = true;
      unindexArticle(element);
    }
    for (const article of element.querySelectorAll(TWEET_SELECTOR)) {
      removedTweetsPending = true;
      unindexArticle(article);
    }
  }

  function scheduleScan(records) {
    if (draftEditors.size) reconcileDrafts();
    if (!records) {
      fullTweetScanPending = true;
      pendingTweets.clear();
      pendingTweetIDs.clear();
      pendingRegions = newRegions();
      queueScan();
      return;
    }
    let changed = false, titlesDirty = false;
    for (const record of records) {
      if (isNXDecoration(record.target)) continue;
      const element = nodeElement(record.target);
      // Video clocks update repeatedly. Only ignore text-only clock mutations;
      // a new source, poster, caption, tweet or link must still invalidate the tile.
      if ((record.type === "characterData" ||
          (record.type === "childList" && record.addedNodes.length === 1 &&
           record.addedNodes[0].nodeType === 3 && Array.from(record.removedNodes).every(n => n.nodeType === 3))) &&
          /^\s*(?:\d+:)?\d{1,2}:\d{2}\s*$/.test(record.type === "characterData" ?
            record.target.nodeValue : record.addedNodes[0].nodeValue) &&
          element?.closest('[data-testid="videoPlayer"], [data-testid="videoComponent"]')) continue;
      const tweet = element?.closest(TWEET_SELECTOR);
      if (!tweet && !titlesDirty && exploreTopics.has(window.location.pathname) &&
          (record.type === "childList" || element?.closest('[data-testid="trend"]'))) titlesDirty = true;
      if (record.attributeName === "aria-selected" && isHomeTimelineRoute() && STATE.config.recordHomeSnapshots) {
        selectHomeLane();
        pendingRegions.timeline = true;
      }
      if (record.type === "childList") {
        for (const node of record.removedNodes) handleRemovedTree(node);
        const nodes = [...record.addedNodes, ...record.removedNodes];
        if (!nodes.some((node) => !isNXDecoration(node))) continue;
        for (const node of record.addedNodes) {
          if (node.nodeType !== 1 || isNXDecoration(node)) continue;
          if (!fullTweetScanPending) addTweetsFrom(node);
          // The old editor may have been removed in an earlier mutation batch.
          if (!tweet && !draftEditors.size &&
              (node.matches(draftFieldSelector) || node.querySelector?.(draftFieldSelector))) {
            reconcileDrafts(true);
          }
          if (!tweet && !fullTweetScanPending) noteRegion(node, true);
        }
      }
      changed = true;
      if (fullTweetScanPending) continue;
      if (tweet) {
        pendingTweets.add(tweet);
        if (record.attributeName === "href" || record.attributeName === "data-testid") pendingRegions.timeline = true;
      } else {
        noteRegion(element, false);
      }
    }
    if (!changed) return;
    if (titlesDirty) scheduleExploreTitles();
    if (pendingTweets.size && (waitingForFirstBatch ||
        (pendingRestore && !pendingRestore.settling &&
          Array.from(pendingTweets).some(t => t.isConnected && extractTweetID(t) === pendingRestore.id)))) {
      prioritizeNextScan();
    }
    if (STATE.inlineTranslations.size) {
      for (const [requestId, entry] of STATE.inlineTranslations) {
        if (!entry.box.isConnected) cancelInlineTranslation(requestId);
      }
    }
    queueScan();
  }

  let waitingForFirstBatch = false, priorityScan = false;
  function prioritizeNextScan() {
    if (priorityScan) return;
    priorityScan = true;
    clearTimeout(scanTimer);
    scanTimer = null;
  }

  function queueScan() {
    if (document.hidden) {
      fullTweetScanPending = true;
      pendingTweets.clear();
      pendingTweetIDs.clear();
      pendingRegions = newRegions();
      return;
    }
    if (scanTimer !== null) return;
    scanTimer = setTimeout(() => {
      scanTimer = null;
      priorityScan = false;
      if (document.hidden) { queueScan(); return; }
      const tweets = fullTweetScanPending ? null : pendingTweets;
      const ids = pendingTweetIDs;
      const removed = removedTweetsPending;
      fullTweetScanPending = false;
      removedTweetsPending = false;
      pendingTweets = new Set();
      pendingTweetIDs = new Set();
      const regions = pendingRegions;
      pendingRegions = newRegions();
      scanPage(false, tweets, ids, removed, tweets ? regions : null);
    }, priorityScan ? 32 : 240);
  }

  window.__nxUpdateConfig = function (jsonString) {
    try {
      const raw = typeof jsonString === "string" ? jsonString : JSON.stringify(jsonString);
      if (raw === STATE.lastConfigSignature) return;
      STATE.lastConfigSignature = raw;
      const parsed = typeof jsonString === "string" ? JSON.parse(jsonString) : jsonString;
      if (parsed.timings !== undefined && (parsed.timings !== STATE.config.timings ||
          parsed.timingGeneration !== STATE.config.timingGeneration)) {
        stopReadingMeasurement();
        STATE.samples = [];
        const timingOnly = Object.keys(parsed).every(k => k === "timings" || k === "timingGeneration" ||
          JSON.stringify(parsed[k]) === JSON.stringify(STATE.config[k]));
        if (timingOnly) { Object.assign(STATE.config, parsed); return; }
      }
      STATE.config = Object.assign({}, STATE.config, parsed);
      STATE.configVersion += 1;
      if (STATE.homeEpoch !== (parsed.homeEpoch || 0) || !STATE.config.recordHomeSnapshots) {
        STATE.homeEpoch = parsed.homeEpoch || 0;
        resetHomeBatches();
      }
      if (!STATE.config.recordHomeSnapshots || STATE.config.reader?.rememberPosition === false) {
        returnAnchor = null;
        cancelCardRestore();
      }
      if (!STATE.config.hideUpsell) cancelPromoSweeps();
      STATE.lastPrewarmedURL = "";
      compileRules();
      configureReading();
      if (!canPrewarmFromViewport()) cancelViewportPrewarm();
      else updateViewportPrewarm();
      scanPage(true);
    } catch (_) {}
  };

  // The native side needs one bit, never the contents of an editor. Keep
  // separate owners so an empty search field cannot release a pending reply.
  const draftFieldSelector = 'textarea,[contenteditable="true"],[contenteditable="plaintext-only"]';
  const editorSelector = draftFieldSelector + ',input';
  const draftEditors = new Set(), composing = new WeakSet();
  let reportedDraft = false;
  function editorActive(editor) {
    if (editor.tagName === "INPUT" && /^(hidden|button|submit|reset|checkbox|radio|range|color|image)$/i.test(editor.type)) return false;
    return editor.isConnected !== false &&
      (composing.has(editor) || !!(editor.value ?? editor.textContent ?? "").length ||
       !!editor.querySelector?.('img,video,[data-mention-id]'));
  }
  function reconcileDrafts(rescan = false, force = false) {
    for (const editor of draftEditors) {
      if (!editorActive(editor)) {
        draftEditors.delete(editor);
        rescan = true;
      }
    }
    // A framework can replace a textarea without firing another input event.
    if (rescan) {
      for (const editor of document.querySelectorAll(draftFieldSelector)) {
        if (editorActive(editor)) draftEditors.add(editor);
      }
    }
    const active = draftEditors.size > 0;
    if (active !== reportedDraft || force) {
      reportedDraft = active;
      postMessage({type:"draftState", active});
    }
  }
  function trackEditor(event) {
    const editor = event.target?.closest?.(editorSelector);
    if (!editor) return;
    if (event.type === "compositionstart" || event.isComposing) composing.add(editor);
    if (event.type === "compositionend") composing.delete(editor);
    if (editorActive(editor)) draftEditors.add(editor);
    reconcileDrafts();
  }
  function installDraftTracking() {
    for (const type of ["input","compositionstart","compositionend"]) {
      document.addEventListener(type, event => trackEditor({
        target:event.target, type, isComposing:event.isComposing
      }), true);
    }
    document.addEventListener("reset", () => queueMicrotask(() => reconcileDrafts(true)), true);
    reconcileDrafts(true);
  }

  function boot() {
    waitingForFirstBatch = isHomeTimelineRoute() || /\/status\/\d+\/?$/.test(window.location.pathname);
    injectPreconnectHints();
    compileRules();
    configureReading();
    scanPage(true);
    notifySPANavigation();
    try {
      const mq = window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)");
      if (mq && typeof mq.addEventListener === "function") {
        mq.addEventListener("change", () => syncThemeVariables());
      }
    } catch (_) {}
    document.addEventListener("visibilitychange", () => {
      if (document.hidden) {
        cancelCardRestore();
        stopReadingMeasurement();
      }
      updateViewportPrewarm();
      if (!document.hidden && fullTweetScanPending) queueScan();
    });
    installDraftTracking();
    const observer = new MutationObserver(scheduleScan);
    observer.observe(document.documentElement || document.body, {
      childList: true,
      characterData: true,
      attributes: true,
      attributeFilter: ["src", "poster", "href", "data-testid", "aria-selected"],
      subtree: true
    });
  }

  if (window.__nxInitialConfig) {
    Object.assign(STATE.config, window.__nxInitialConfig);
    STATE.homeEpoch = STATE.config.homeEpoch || 0;
    STATE.lastConfigSignature = JSON.stringify(window.__nxInitialConfig);
    delete window.__nxInitialConfig;
  }
  beginReadingMeasurement(STATE.pageBootAt);
  try { injectPreconnectHints(); } catch (_) {}

  window.addEventListener("pageshow", event => {
    if (event.persisted) {
      postMessage({type:"documentStarted"});
      reconcileDrafts(true, true);
      notifySPANavigation();
      syncHomeFeedFromDOM(true);
    }
  });
  postMessage({type:"documentStarted"});
  if (canDiagnosePage()) {
    const status = window.performance?.getEntriesByType?.("navigation")?.[0]?.responseStatus;
    if (Number.isInteger(status) && status >= 400 && status <= 599) {
      postMessage({type:"webFailure", document:true, status});
    }
  }
  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", boot, { once: true });
  } else {
    boot();
  }
})();
