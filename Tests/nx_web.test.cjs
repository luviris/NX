// 只用可信的本地 NX 源码。只读文件，在内存中接入测试，输出 JSON。
const vm = require('node:vm');
const fs = require('node:fs');
const assert = require('node:assert/strict');
const path = require('node:path');
const raw = fs.readFileSync(path.join(__dirname, '../Sources/Resources/Scripts/nx_inject.js'), 'utf8');
const end = raw.lastIndexOf('})();');
assert.ok(end > 0, '页面脚本的闭包结构已变，请更新测试入口');

const src = raw.slice(0, end) + `
  window.probe = {
    s: STATE, reportWebFailure, handleGraphQLParsedObject, checkSourceText,
    beginReadingMeasurement, measureReadingReady, stopReadingMeasurement,
    restoreIfMounted() { resumeCardRestore(); },
    syncLanguage: syncDisplayLanguageLink,
    syncMissing: syncMissingPageLink,
    rememberExploreTitles, syncExploreTitles, exploreNames, textPrefix, exploreSubtitle,
    viewport: updateViewportPrewarm,
    scan: scheduleScan, scanPromos: hideInlineAdCellsAndUpsells,
    isolateScan(count) {
      injectStyles = () => {};
      enhanceTweet = t => { count.cards++; STATE.enhancedTweets.set(t,{tweetId:t.id}); };
      syncWebBottomNavVisibility = () => { count.nav++; };
      maybeSwitchToFollowingTab = detectAndSyncLoggedInHandle = () => {};
      dismissPromoDialogs = () => { count.dialogs++; };
      syncHomeFeedFromDOM = () => { count.snapshots++; };
    },
    click: handleGlobalVideoClick, pointer: handleGlobalVideoPointer,
    enhance: enhanceTweet, triggerInlineTranslation,
    policy: readerPolicy, vis: noteVisibility, pub: publicPosts,
    match: resolveExactVideoForTweet, selected: selectedClip,
    before: notifyHomeTimelineRefreshed,
    response: handleHomeTimelineJSONResponse,
    fromDOM: syncHomeFeedFromDOM,
    emit: emitHomeFeedLoadedIfChanged,
    isTop: isTopHomeRequest,
    attach: ensureLayersObserver,
    warm: prewarmVideoURL, store: storeVideoEntry,
    nav: notifySPANavigation, lane: selectHomeLane, reset: resetHomeBatches,
    mockBatch() {
      // S 组直接供应已提取的卡片，跳过站点数据结构和真实页面布局。
      extractTopHomeTweetsFromJSON = packet => packet.items;
      hasClearCacheInstruction = packet => !!packet.clear;
      captureHomeTopTweetsFromDOM = () => window.domRows;
      enrichItemWithGraphQLCache = item => item;
    },
    bootForTimers() {
      // D2 只统计启动和导航产生的定时任务。
      scanPage = () => {};
      reportCurrentPageVisit = () => {};
      syncDetailExternalLink = () => {};
      buildRichPageVisitMeta = () => ({});
      boot();
    }
  };
})();`;

// 每个场景单独新建页面。没有网络实现，不读本机登录状态。
function setup(initialURL = 'https://x.com/home', legacy = false) {
  const sent = [], observed = [];
  const microtasks = [], writes = [];
  const events = {};
  const intervals = new Map(), delayed = new Map();
  let seq = 0, time = 10000;
  const win = {
    location: {},
    addEventListener(name, fn) { events[name] = fn; },
    dispatchEvent(event) { events[event.type]?.(event); },
    scrollY: 0,
    webkit: { messageHandlers: { nx: { postMessage(p) { sent.push(p); } } } }
  };
  function navigate(target) {
    const url = new URL(target, win.location.href);
    for (const key of ['origin','hostname','href','pathname','search','hash']) win.location[key] = url[key];
  }
  navigate(initialURL);
  const history = {
    state: null,
    pushState(state, _, target) { writes.push(['push',target]); this.state = state; navigate(target); },
    replaceState(state, _, target) { writes.push(['replace',target]); this.state = state; navigate(target); }
  };
  const doc = {
    readyState: 'loading',
    documentElement: { scrollTop: 0 },
    getElementById(id) {
      if (id === 'layers') return win.overlay;
      return id === 'nx-preconnect-abs' ? {} : null;
    },
    querySelectorAll() { return []; },
    addEventListener() {}
  };
  const ctx = {
    window: win, document: doc, history, URL,
    XMLHttpRequest: class {
      open() { this.headers = []; this.listeners = {}; }
      addEventListener(type, fn) { this.listeners[type] = fn; }
      removeEventListener(type) { delete this.listeners[type]; }
      send() {}
      setRequestHeader(name, value) { this.headers.push([name, value]); }
    },
    queueMicrotask(fn) { microtasks.push(fn); },
    PopStateEvent: class { constructor(type, init) { this.type = type; this.state = init.state; } },
    Date: class extends Date { static now() { return time; } },
    MutationObserver: class {
      observe(node) { observed.push(node); }
      disconnect() {}
    },
    setTimeout(fn, ms) { delayed.set(++seq, {fn, ms}); return seq; },
    clearTimeout(id) { delayed.delete(id); },
    setInterval(fn, ms) { intervals.set(++seq, {fn, ms}); return seq; },
    clearInterval(id) { intervals.delete(id); }
  };
  if (legacy) ctx.Intl = {};
  vm.runInNewContext(src, ctx, { timeout: 2000 });
  const api = win.probe;
  api.s.config.recordHomeSnapshots = true;
  api.mockBatch();
  sent.length = 0;
  return {
    ...api, win, doc, sent, intervals, delayed, observed, events, history, writes, navigate,
    xhr: () => new ctx.XMLHttpRequest(),
    flush() { for (const fn of microtasks.splice(0)) fn(); },
    advance(ms) { time += ms; },
    msgs(type) { return sent.filter(x => x.type === type); },
    tick() { for (const o of [...intervals.values()]) o.fn(); }
  };
}

const rows = (tag, n) => Array.from({ length: n }, (_, i) => ({ url: tag + (i + 1) }));
function titleFixture() {
  const a = setup('https://x.com/explore/tabs/news');
  const labels = ['First story', 'Second story', '3 hours ago', '普通中文', 'A regular trend', 'First story'];
  const spans = labels.map(data => ({childNodes:[{}], firstChild:{nodeType:3,data}}));
  a.doc.querySelectorAll = q => q.includes('data-testid="trend"') ? spans : [];
  a.s.config.exploreTitleLanguage = 'zh-cn';
  a.rememberExploreTitles(a.win.location.pathname, {data:{entries:[
    ...['First story','Second story','普通中文','Missing from DOM'].map((name,i) => ({
      itemType:'TimelineTrend',is_ai_trend:true,name,trend_url:{url:'twitter://trending/12345678'+i}
    })),
    {itemType:'TimelineTrend',is_ai_trend:false,name:'A regular trend'},
    {itemType:'TimelineTweet',name:'3 hours ago',is_ai_trend:true}
  ]}});
  return {...a, spans, labels, batches:() => a.msgs('loadExploreTitles'),
    output:() => spans.map(s => s.firstChild.data)};
}
function makePost(id, count = 1) {
  const link = {
    href: 'https://x.com/fixture/status/' + id,
    tagName: 'A',
    getAttribute() { return '/fixture/status/' + id; }
  };
  const article = {
    isConnected: true,
    querySelector(q) {
      if (q === 'time') return { parentElement: link, closest() { return link; } };
      if (q === 'video' || q.includes('videoPlayer')) return videos[0];
      if (q.includes('/analytics')) return null;
      if (q.includes('/status/')) return link;
      return null;
    },
    querySelectorAll(q) { return q === 'video' ? videos : []; }
  };
  link.closest = () => article;
  const videos = Array.from({ length: count }, () => ({
    tagName: 'VIDEO', isConnected: true, src: '', currentSrc: '',
    getAttribute() { return ''; }, setAttribute() {},
    play() { return Promise.resolve(); }, pause() {},
    querySelector() { return null; }, querySelectorAll() { return []; }
  }));
  for (const v of videos) {
    const box = {
      isConnected: true, parentElement: article,
      querySelector(q) { return q === 'video' ? v : null; },
      querySelectorAll() { return []; }
    };
    v.parentElement = box;
    v.closest = q => {
      if (q === 'article[data-testid="tweet"]') return article;
      return q === '[data-testid="videoPlayer"]' ? box : null;
    };
  }
  return {
    article, videos,
    event: (i = 0) => ({
      target: videos[i],
      preventDefault() {}, stopPropagation() {}, stopImmediatePropagation() {}
    })
  };
}

const results = {};
const first = 'https://example.test/one.mp4';
const second = 'https://example.test/two.mp4';
const thumb = id => 'https://pbs.twimg.com/ext_tw_video_thumb/' + id + '/pu/img/preview.jpg';

// A carousel can show two poster tiles while only the first has a mounted player.
function makeVideoTile(post, images, card = false) {
  const tile = {
    isConnected: true, parentElement: post.article, video: null,
    querySelector(q) { return q === 'video' ? this.video : null; },
    querySelectorAll(q) { return q.includes('img') ? images : []; }
  };
  const event = {
    target: { closest(q) {
      if (q === 'article[data-testid="tweet"]') return post.article;
      if (q === '[data-testid="videoPlayer"]') return tile;
      if (card && q === '[data-testid="card.wrapper"]') return tile;
      return null;
    }},
    prevented: false, preventDefault() { this.prevented = true; },
    stopPropagation() {}, stopImmediatePropagation() {}
  };
  return {tile, event};
}

// 首页快照
{
  const a = setup();
  a.s.currentHomeTop15 = rows('A', 15);
  a.advance(3000);
  a.before();
  results.S1 = {
    messagesBeforeOutcome: a.msgs('homeTimelineRefreshed').length,
    archivedCount: a.sent[0]?.snapshotTweets?.length,
    remainingInPage: a.s.currentHomeTop15.length
  };
}
{
  function merge(clear) {
    const a = setup();
    a.s.currentHomeTop15 = rows('A', 15);
    a.response({items: rows('B', 4), clear}, true);
    return a.s.currentHomeTop15.map(x => x.url).join(' ');
  }
  results.S2 = { noClear: merge(false), withClear: merge(true) };
}
{
  const a = setup();
  a.s.currentHomeTop15 = rows('A', 15);
  a.win.domRows = rows('B', 4);
  a.advance(3000);
  a.fromDOM(false);
  results.S3 = {
    oldCount: a.msgs('homeTimelineRefreshed')[0]?.snapshotTweets.length,
    pageCount: a.s.currentHomeTop15.length
  };
}
{
  const a = setup();
  const body = JSON.stringify({cursor: 'synthetic-page-2'});
  results.S4 = [0, 449, 450, 900].map(y => {
    a.win.scrollY = y;
    return [y, a.isTop('', body)];
  });
}
{
  const a = setup();
  a.emit([{url:'A1', title:'old', mediaThumbUrls:['old-image']}], false);
  a.emit([{
    url:'A1', title:'new', mediaThumbUrls:['new-image'], videoStreamUrl:'new-video'
  }], false);
  results.S5 = { emits: a.sent.length, lastTitle: a.sent.at(-1)?.items[0].title };
}

// 媒体点击、时序与预热
{
  const a = setup(), post = makePost(1);
  a.click(post.event());
  a.click(post.event());
  const pending = a.intervals.size;
  post.videos[0].src = first;
  a.tick();
  results.V1 = {
    pending, plays: a.msgs('playVideo').map(x => x.url), remaining: a.intervals.size
  };
}
{
  const a = setup(), one = makePost(1), two = makePost(2);
  a.click(one.event());
  two.videos[0].src = second;
  a.click(two.event());
  one.article.isConnected = false;
  one.videos[0].isConnected = false;
  one.videos[0].parentElement.isConnected = false;
  one.videos[0].src = first;
  a.tick();
  results.V2 = a.msgs('playVideo').map(x => x.url);
}
{
  const a = setup(), post = makePost(1);
  a.click(post.event());
  const ms = [...a.intervals.values()][0]?.ms ?? 150;
  for (let i = 0; i < 12; i++) { a.advance(ms); a.tick(); }
  results.V3 = {
    ms: 12 * ms, remaining: a.intervals.size,
    plays: a.msgs('playVideo').length, toasts: a.msgs('toast').length,
    messages: a.sent.map(x => x.type)
  };
}
{
  const a = setup(), post = makePost(1, 2);
  a.s.tweetVideos.set('1', [{mp4: first}]);
  const v = results.V4 = {};
  v.incomplete = a.match(post.article, post.videos[1])?.url;
  a.click(post.event(1));
  v.playWhenPartial = a.msgs('playVideo').at(-1)?.url;
  a.s.tweetVideos.get('1').push({mp4: second});
  v.both = a.match(post.article, post.videos[1])?.url;
  a.click(post.event(1));
  v.playWhenFull = a.msgs('playVideo').at(-1)?.url;
}
{
  const a = setup();
  a.warm('https://example.test/a.mp4');
  a.advance(95000);
  a.warm('https://example.test/a.mp4');
  results.V5 = { prewarmMsgs: a.msgs('prewarmVideo').length };
}

// 专用监听与延时调度
{
  const a = setup();
  a.win.overlay = 'L1';
  a.attach();
  a.win.overlay = 'L2';
  a.attach();
  results.D1 = { roots: a.observed };
}
{
  const a = setup();
  a.bootForTimers();
  const count = () => [...a.delayed.values()]
    .filter(e => [60, 260, 750, 1600].includes(e.ms)).length;
  results.D2 = { scheduledOnBoot: count() };
  a.nav();
  a.nav();
  results.D2.afterTwoNavs = count();
}

assert.equal(results.S1.messagesBeforeOutcome, 0);
assert.equal(results.S1.remainingInPage, 15);
assert.equal(results.S2.noClear, 'B1 B2 B3 B4');
assert.equal(results.S2.withClear, results.S2.noClear);
assert.equal(results.S3.pageCount, 15);
assert.ok(results.S4.every(([, top]) => !top));
assert.deepEqual(results.S5, {emits: 2, lastTitle: 'new'});
assert.deepEqual(results.V1, {pending: 1, plays: [first], remaining: 0});
assert.deepEqual(results.V2, [second]);
assert.equal(results.V3.remaining, 0);
assert.equal(results.V3.plays, 0);
assert.ok(results.V3.messages.includes('videoTimeout'));
assert.equal(results.V4.playWhenPartial, undefined);
assert.equal(results.V4.playWhenFull, undefined); // array order alone is insufficient
assert.equal(results.V5.prewarmMsgs, 2);
assert.deepEqual(results.D1.roots, ['L1', 'L2']);
assert.deepEqual(results.D2, {scheduledOnBoot: 4, afterTwoNavs: 4});

const checks = [
  ['Performance • each route measures one visible target and ignores previous cards', () => {
    const a=setup(), make=id=>{
      const post=makePost(id).article, query=post.querySelector;
      post.querySelector=q=>q.includes('role="group"') ? {} : query(q);
      post.getBoundingClientRect=()=>({width:200,height:200,top:0,bottom:200});
      return post;
    };
    const home=make(10), detail=make(20);
    a.win.innerHeight=400;
    a.beginReadingMeasurement();
    a.measureReadingReady([home]);
    assert.equal(a.msgs('readingTiming').length,0);
    a.s.config.timings=true;
    a.bootForTimers();
    a.beginReadingMeasurement();
    a.advance(72);a.measureReadingReady([home]);a.measureReadingReady([home]);
    assert.deepEqual(a.msgs('readingTiming').map(x=>[x.metric,x.elapsed]),[['card',72]]);
    a.doc.querySelectorAll=q=>q.includes('article')?[home]:[];
    a.history.pushState(null,'','/fixture/status/20');
    a.advance(90);a.measureReadingReady([home]);
    assert.equal(a.msgs('readingTiming').length,1);
    a.doc.querySelectorAll=q=>q.includes('article')?[detail]:[];
    a.advance(15);a.measureReadingReady([detail]);
    assert.deepEqual(a.msgs('readingTiming').map(x=>[x.metric,x.elapsed]),[['card',72],['detail',105]]);
    assert.ok(!JSON.stringify(a.msgs('readingTiming')).includes('fixture'));
    a.history.replaceState(null,'','/home');
    assert.equal([...a.delayed.values()].filter(t=>t.ms===32).length,1);
    const timeout=[...a.delayed.values()].find(t=>t.ms===15000);
    timeout.fn();
    assert.equal(a.msgs('readingTiming').at(-1).failed,true);
    a.beginReadingMeasurement();a.stopReadingMeasurement();
    a.measureReadingReady([home]);
    assert.equal(a.msgs('readingTiming').length,3);
  }],
  ['Performance • clearing samples invalidates the old batch and pending timeout', () => {
    const a=setup();
    a.s.config.timings=true;
    a.s.config.timingGeneration=5;
    a.s.samples=[3,6];
    a.bootForTimers();
    a.beginReadingMeasurement();
    const oldTimeout=[...a.delayed.values()].find(t=>t.ms===15000);
    a.win.__nxUpdateConfig({timings:true,timingGeneration:6});
    assert.equal(a.s.samples.length,0);
    assert.ok(![...a.delayed.values()].includes(oldTimeout));
    oldTimeout.fn();
    assert.equal(a.msgs('readingTiming').length,0);
    a.beginReadingMeasurement();
    [...a.delayed.values()].find(t=>t.ms===15000).fn();
    assert.equal(a.msgs('readingTiming')[0].generation,6);
  }],
  ['Performance • memory pressure retains mounted cards and active media', () => {
    const a=setup();
    a.s.articlesByID.set('0',new Set([makePost(0).article]));
    for(let i=0;i<500;i++)a.s.graphqlTweetsById.set(String(i),{});
    a.s.tweetVideos.set('0',{mp4:'sample'});
    a.win.__nxTrimReadingCache();
    assert.equal(a.s.graphqlTweetsById.size,60);
    assert.ok(a.s.graphqlTweetsById.has('0')&&a.s.graphqlTweetsById.has('499'));
    assert.equal(a.s.tweetVideos.get('0').mp4,'sample');
  }],
  ['Draft • clearing another field, composition, editor replacement and explicit reset', () => {
    const a=setup(), listeners={}, reply={value:'sample-secret',isConnected:true}, search={value:'abc',isConnected:true};
    let fields=[reply,search];
    for (const el of fields) el.closest=()=>el;
    a.doc.querySelectorAll=q=>q.includes('textarea')?fields:[];
    a.doc.addEventListener=(key,fn)=>{listeners[key]=fn};
    a.bootForTimers();
    const events=()=>a.msgs('draftState').map(e=>e.active);
    listeners.input({target:reply});
    listeners.input({target:search});
    search.value='';
    listeners.input({target:search});
    assert.deepEqual(events(),[true]);
    const next={value:'sample-secret',isConnected:true};
    next.closest=()=>next;
    fields=[next]; reply.isConnected=false;
    a.scan([]);
    assert.deepEqual(events(),[true]);
    next.value='';
    listeners.reset({target:next});
    a.flush();
    assert.deepEqual(events(),[true,false]);
    listeners.compositionstart({target:next});
    listeners.input({target:next,isComposing:true});
    assert.deepEqual(events(),[true,false,true]);
    listeners.compositionend({target:next});
    a.flush();
    assert.deepEqual(events(),[true,false,true,false]);
    next.value='pasted';
    listeners.input({target:next,inputType:'insertFromPaste'});
    next.isConnected=false; fields=[];
    a.scan([]);
    assert.equal(events().at(-1),false);
    assert.ok(!JSON.stringify(a.sent).includes('sample-secret'));
    const checkbox={tagName:'INPUT',type:'checkbox',value:'on',closest:()=>checkbox};
    listeners.input({target:checkbox});
    assert.equal(events().at(-1),false);
    const mounted={nodeType:1,isConnected:true,value:'delayed',closest:()=>null,
      matches:sel=>sel.includes('textarea'),querySelector:()=>null,querySelectorAll:()=>[]};
    fields=[mounted];
    a.scan([{type:'childList',target:mounted,addedNodes:[mounted],removedNodes:[]}]);
    assert.equal(events().at(-1),true);
  }],
  ['Page • distinguish an error-only document, usable content, empty feed and unsafe verification', () => {
    const a=setup();
    const el={isConnected:true,getBoundingClientRect:()=>({width:80,height:60})};
    let marker='error-detail';
    const q=sel=>sel.includes(marker)?el:null;
    a.doc.body={querySelector:q,querySelectorAll:sel=>q(sel)?[el]:[]};
    a.doc.querySelector=q;
    a.doc.querySelectorAll=sel=>q(sel)?[el]:[];
    assert.equal(a.win.__nxPageHealth(),'error');
    assert.equal(a.win.__nxPageOutcome(),'error');
    marker='emptyState';
    assert.equal(a.win.__nxPageOutcome(),'emptyList');
    marker='article';
    assert.equal(a.win.__nxPageOutcome(),'content');
    marker='missing-target';
    assert.equal(a.win.__nxPageOutcome(),'pending');
    marker='role="alert"';
    el.textContent='Something went wrong';
    assert.equal(a.win.__nxPageOutcome(),'error');
    el.textContent='普通消息';
    assert.equal(a.win.__nxPageOutcome(),'pending');
    marker='button';
    el.textContent='重试';
    assert.equal(a.win.__nxPageOutcome(),'error');
    a.navigate('/i/flow/verify_account_ownership');
    marker='missing-target';
    assert.equal(a.win.__nxPageOutcome(),'pending');
    marker='one-time-code';
    assert.equal(a.win.__nxPageOutcome(),'verification');
    a.navigate('/settings/download_your_data');
    marker='password';
    assert.equal(a.win.__nxPageOutcome(),'verification');
    a.navigate('/i/flow/login');
    assert.equal(a.win.__nxPageOutcome(),'unknown');
  }],
  ['Page • six original entry types x 10 transitions, unrelated alert and stale article', () => {
    const a=setup(), article=makePost(123).article;
    const el={isConnected:true,getBoundingClientRect:()=>({width:80,height:60})};
    article.getBoundingClientRect=el.getBoundingClientRect;
    let marker;
    a.doc.querySelectorAll=sel=>sel.includes(marker)?[marker==='article'?article:el]:sel.includes('role="alert"')?[el]:[];
    a.doc.querySelector=sel=>a.doc.querySelectorAll(sel)[0] || null;
    a.doc.body=a.doc;
    for(let round=0;round<10;round++) {
      for(const [path,match] of [['/home','article'],['/a/status/123','article'],['/i/flow/uls_content_and_app_language_selector','checkbox'],
        ['/i/flow/setup_profile','file'],['/settings/download_your_data','requestArchiveButton'],['/explore/tabs/news','trend']]) {
        a.navigate(path);marker=match;
        assert.equal(a.win.__nxPageOutcome(),'content',path);
      }
      a.navigate('/a/status/124');marker='article';
      assert.notEqual(a.win.__nxPageOutcome(),'content');
    }
  }],
  ['Reading • post appears after previous retry window, user wins and position correction expires', () => {
    for(const mode of ['mounted','late','expired','touched','changed','disabled','missing','reused']) {
      const a=setup(), article=makePost(123).article, moves=[];
      let top=70, selection='Following';
      a.s.homeLane='following';
      a.doc.querySelector=q=>q.includes('tablist')?{textContent:selection}:null;
      a.doc.elementFromPoint=()=>({closest:()=>article});
      article.getBoundingClientRect=()=>({top,height:144});
      a.win.scrollBy=(_,dy)=>{moves.push(dy);top-=dy};
      a.bootForTimers();
      a.history.pushState(null,'','/fixture/status/123');
      a.navigate('/home');a.events.popstate();top=270;
      const run=ms=>{
        for(const [id,t] of [...a.delayed]) if (t.ms===ms) {a.delayed.delete(id);t.fn()}
      };
      run(48);
      for(let i=0;i<10;i++){a.advance(160);run(160)}
      if(mode==='expired')a.advance(5000);
      if(mode==='touched')a.events.touchstart();
      if(mode==='changed')selection='For you';
      if(mode==='disabled')a.s.config.recordHomeSnapshots=false;
      if(mode!=='missing')a.s.articlesByID.set('123',[mode==='reused'?makePost(456).article:article]);
      a.restoreIfMounted();
      const aligned = mode==='mounted'||mode==='late';
      if(aligned) {
        if(mode==='late')run(320);
        top+=86;run(mode==='late'?800:320);
        assert.equal(top,70);
        a.advance(6000);top+=50;a.restoreIfMounted();
      }
      assert.deepEqual(moves,aligned?[200,86]:[],mode);
    }
  }],
  ['L17 • Free web translator inline failure offers a manual sheet only on the same page', () => {
    for (const provider of ['谷歌翻译', '微软必应翻译']) {
      const a=setup(), text='Hello, world! 👩🏽‍💻', box={
        classList:{remove(){}},dataset:{},isConnected:true,appendChild(node){this.button=node;}
      };
      a.doc.createElement=()=>({addEventListener(name,fn){this[name]=fn;}});
      a.triggerInlineTranslation({querySelector:()=>box},{},text);
      const request=a.msgs('translateInline')[0];
      a.win.__nxReceiveTranslation(request.requestId,'','429',provider);
      const click={preventDefault(){},stopPropagation(){},isTrusted:false};
      box.button.click(click);
      assert.equal(a.msgs('translate').length,0);
      click.isTrusted=true;
      box.button.click(click);
      assert.deepEqual(a.msgs('translate').map(m=>m.text),[text]);
      a.navigate('/other');
      box.button.click(click);
      assert.equal(a.msgs('translate').length,1);
      assert.equal(a.s.inlineTranslations.size,0);
    }
  }],
  ['L14 • only a confirmed empty sports route may reload once, never a draft or failed request', () => {
    const a = setup('https://x.com/explore/tabs/sports'), path=a.win.location.pathname, storage = new Map();
    let reloads = 0, draft = false, missing = false;
    a.win.sessionStorage = {getItem:key => storage.get(key), setItem:(k,v) => storage.set(k,v)};
    a.win.location.replace = target => {assert.equal(target,a.win.location.href);reloads++};
    const error = {textContent:'该页面不存在',closest:()=>null,after(){}};
    a.doc.querySelector = q => q.includes('error-detail') ? (missing ? error : null) : (draft ? {} : null);
    a.doc.createElement = () => ({style:{},addEventListener(){},remove(){}});
    const empty = {data:{entries:[{entryId:'cursor-top'},{entryId:'cursor-bottom'}]}};
    const read = (data, route=a.s.routeSeq) => a.rememberExploreTitles(path,data,route);
    const lang = () => {
      const xhr=a.xhr();
      xhr.open('GET','/i/api/graphql/fixture/GenericTimelineById');
      xhr.setRequestHeader('X-Twitter-Client-Language','zh-cn');
      return xhr.headers[0][1];
    };
    read(empty);
    missing = true;
    read({...empty,errors:[{}]});
    read({data:[empty.data,{entryId:'entry-a'}]});
    read(empty,-1);
    draft = true;
    read(empty);
    assert.equal(reloads,0);
    assert.equal(lang(),'en');
    draft = false;
    a.win.navigator = {onLine:false};
    read(empty);
    assert.equal(reloads,0);
    a.win.navigator.onLine = true;
    read(empty);
    read(empty);
    assert.equal(reloads,1);
    assert.equal(lang(),'ja');
    assert.equal(a.exploreSubtitle('10時間前 · スポーツ · 43,649件のポスト','zh-cn'),'10小时前 · 体育 · 4.36万 条帖子');
    a.navigate('/explore/tabs/news');
    assert.equal(lang(),'en');
    a.advance(600001);
    a.navigate(path);
    assert.equal(lang(),'en');
  }],
  ['L15 • cached titles expire and refresh without changing the route', () => {
    const a = titleFixture();
    a.flush();
    for (const story of a.batches()[0].stories) a.win.__nxExploreTitle(a.batches()[0].requestId, story,'新标题');
    assert.equal(a.output()[0], '新标题');
    a.advance(600001);
    a.syncExploreTitles();
    assert.equal(a.batches().length,2);
    assert.equal(a.output()[0],'First story');
  }],
  ['L11 • Explore subtitles localize before the normal scan and restore verbatim', () => {
    const a = titleFixture();
    const lines = ['12 hours ago · News · 76K posts', '1 day ago · Other · 2.2M posts',
      '1 minute ago · Sports · 1,203 posts', 'Just now · Entertainment · 1 post', '3 hours ago · Science · 5 posts',
      'Trending now · Other · 626 posts'];
    a.spans.push(...lines.map(data => ({childNodes:[{}], firstChild:{nodeType:3,data}})));
    a.flush();
    assert.equal(a.batches().length,1);
    assert.deepEqual(a.output().slice(-6), ['12小时前 · 新闻 · 7.6万 条帖子','1天前 · 其他 · 220万 条帖子',
      '1分钟前 · 体育 · 1203 条帖子','刚刚 · 娱乐 · 1 条帖子',lines[4],'正在热议 · 其他 · 626 条帖子']);
    a.s.config.exploreTitleLanguage = 'zh-tw';
    a.syncExploreTitles();
    assert.equal(a.output().at(-6),'12小時前 · 新聞 · 7.6萬 則貼文');
    a.s.config.exploreTitleLanguage = '';
    a.syncExploreTitles();
    assert.deepEqual(a.output().slice(-6), lines);
  }],
  ['L12 • long Explore sessions cap mappings and retain the latest page', () => {
    const a = titleFixture(), path = a.win.location.pathname;
    for (let page=0; page<100; page++) {
      a.rememberExploreTitles(path,{data:{items:Array.from({length:20},(_,i) => ({
        itemType:'TimelineTrend', is_ai_trend:true, name:'Story '+page+'-'+i,
        trend_url:{url:'twitter://trending/'+(10000000+page*20+i)}
      }))}});
    }
    const names = a.exploreNames.get(path);
    assert.equal(names.size,60);
    assert.equal(names.get('Story 99-19'),'10001999');
    assert.equal(names.has('Story 0-0'),false);
    a.flush();
    assert.equal(a.batches().length,0);
  }],
  ['Text • source replacements and unpaired surrogates use separate, private signals', () => {
    const a = setup();
    a.s.config.diagnostics = true;
    a.checkSourceText('native 𠮷 👩🏽‍💻');
    assert.equal(a.sent.length, 0);
    for (let i = 0; i < 2; i++) {
      a.checkSourceText('private \uFFFD');
      a.checkSourceText('private \uD834');
    }
    assert.deepEqual(a.sent.map(m => [m.type, m.invalid]), [['textIssue',false],['textIssue',true]]);
    assert.ok(!JSON.stringify(a.sent).includes('private'));
    a.s.routeSeq++;
    a.checkSourceText('\uDC00');
    assert.equal(a.sent.length, 3);
  }],
  ['L13 • history, nicknames and previews keep whole emoji and non-BMP characters', () => {
    for (const a of [setup(), setup(undefined, true)])
    for (const symbol of ['👩🏽‍💻','🇨🇳','𠮷','e\u0301','👨‍👩‍👧‍👦']) {
      for (const n of [40,50,52,60,80,140,260]) {
        const prefix = 'x'.repeat(n-1);
        assert.equal(a.textPrefix(prefix+symbol+'end',n),prefix);
        assert.equal(a.textPrefix(prefix+symbol+'end',prefix.length+symbol.length),prefix+symbol);
      }
    }
  }],
  ['L8 • only rendered public story IDs are requested and the switch restores originals', () => {
    const a = titleFixture();
    a.syncExploreTitles();
    a.syncExploreTitles();
    assert.equal(a.batches().length,1);
    const [first] = a.batches();
    assert.deepEqual([...first.stories],['123456780','123456781']);
    assert.equal(JSON.stringify(first).includes('First story'),false);
    a.win.__nxExploreTitle(first.requestId,'123456781','第二条');
    a.win.__nxExploreTitle(first.requestId,'123456780','第一条');
    assert.deepEqual(a.output(),['第一条','第二条',...a.labels.slice(2,5),'第一条']);
    a.spans[1].firstChild.data = 'First story';
    a.syncExploreTitles();
    assert.equal(a.output()[1],'第一条');
    assert.equal(a.batches().length,1);
    a.s.config.exploreTitleLanguage = '';
    a.syncExploreTitles();
    assert.deepEqual(a.output(),['First story','First story',...a.labels.slice(2)]);
  }],
  ['L9 • late responses cannot rename reused cards or titles on the next tab', () => {
    const a = titleFixture();
    a.syncExploreTitles();
    const [first] = a.batches();
    a.spans[0].firstChild.data = 'A different story';
    a.win.__nxExploreTitle(first.requestId,'123456780','一');
    assert.equal(a.output()[0],'A different story');
    const b = titleFixture();
    b.syncExploreTitles();
    b.navigate('/explore/tabs/sports');
    b.win.__nxExploreTitle(b.batches()[0].requestId,'123456780','一');
    assert.deepEqual(b.output(),b.labels);
  }],
  ['L10 • missing titles and disabled localization preserve English without a request loop', () => {
    for (const result of ['',null,' '.repeat(601)]) {
      const a = titleFixture();
      a.syncExploreTitles();
      const batch = a.batches()[0];
      for (const id of batch.stories) a.win.__nxExploreTitle(batch.requestId,id,result);
      a.syncExploreTitles();
      assert.equal(a.batches().length,1);
      assert.deepEqual(a.output(),a.labels);
    }
    const b = titleFixture();
    b.s.config.exploreTitleLanguage = '';
    b.syncExploreTitles();
    assert.equal(b.batches().length,0);
  }],
  ['L1 • X display language is an optional same-site link and never saves an account preference', () => {
    const a = setup(), flow = '/i/flow/uls_content_and_app_language_selector';
    const changes = [];
    const anchor = { after(link) { this.nextElementSibling = link; link.isConnected = true; } };
    a.doc.createElement = tag => ({
      tag, style:{}, addEventListener(event,run) { this[event] = run; },
      remove() { this.isConnected = false; }
    });
    let failed = false;
    a.doc.querySelector = q => q.includes(flow) || (failed && q.includes('error-detail')) ? anchor : null;
    a.history.pushState = (_,__,path) => changes.push(['push',path]);
    a.history.replaceState = (_,__,path) => changes.push(['replace',path]);
    a.win.dispatchEvent = e => assert.equal(e.type,'popstate');
    const event = { preventDefault() {}, stopPropagation() {} };
    a.win.location.pathname='/settings/languages';
    a.syncLanguage();
    const link = anchor.nextElementSibling;
    assert.equal(link.href,'/settings/language');
    a.syncLanguage();
    assert.equal(anchor.nextElementSibling,link);
    assert.equal(changes.length,0);
    link.click(event);
    assert.deepEqual(changes,[['push','/settings/language']]);
    a.win.location.pathname=flow;
    a.syncLanguage();
    assert.equal(link.isConnected,false);
    failed=true;
    a.syncLanguage();
    const retry=anchor.nextElementSibling;
    retry.click(event);
    assert.deepEqual(changes.at(-1),['replace','/settings/language']);
    a.win.location.pathname='/i/flow/login';
    a.syncLanguage();
    assert.equal(retry.isConnected,false);
    retry.click(event);
    assert.equal(changes.length,2);
  }],
  ['L2 • unavailable categories offer only the current topic, after an explicit not-found error', () => {
    const a = setup(), changes = [];
    const error = {
      textContent:'Something went wrong', closest:() => null,
      after(link) { this.nextElementSibling = link; link.isConnected = true; }
    };
    a.doc.querySelector = q => q.includes('error-detail') ? error : null;
    a.doc.createElement = () => ({
      style:{}, getAttribute(name) { return this[name]; },
      addEventListener(event, run) { this[event] = run; },
      remove() { this.isConnected = false; }
    });
    a.history.pushState = (_,__,path) => changes.push(path);
    a.win.dispatchEvent = e => assert.equal(e.type,'popstate');
    const click = {preventDefault(){}, stopPropagation(){}};
    for (const [tab, term] of [['news','新闻'],['sports','体育'],['entertainment','娱乐']]) {
      a.win.location.pathname = '/explore/tabs/' + tab;
      error.textContent = '出错了。请尝试重新加载。';
      a.syncMissing();
      assert.ok(!error.nextElementSibling?.isConnected);
      error.textContent = '唔...该页面不存在。请尝试搜索别的内容。';
      a.syncMissing();
      const link = error.nextElementSibling;
      assert.equal(link.href, '/search?q=' + encodeURIComponent(term));
      a.syncMissing();
      assert.equal(link, error.nextElementSibling);
      assert.equal(changes.length,0);
      link.click(click);
      assert.equal(changes.pop(),link.href);
      a.win.location.pathname='/explore/tabs/trending';
      link.click(click);
      assert.equal(changes.length,0);
      a.syncMissing();
      assert.equal(link.isConnected,false);
    }
    a.win.location.pathname = '/i/follow_people';
    a.syncMissing();
    assert.equal(error.nextElementSibling.isConnected,false);
    a.win.location.pathname = '/explore/tabs/news';
    error.closest = () => ({});
    a.syncMissing();
    assert.equal(error.nextElementSibling.isConnected,false);
  }],
  ['L4 • Chinese Explore topics load on their original tabs without changing other headers or navigating', () => {
    const a = setup(), req = a.xhr();
    for (const tab of ['news','sports','entertainment']) {
      a.navigate('/explore/tabs/' + tab);
      for (const language of ['zh-cn', 'zh-TW', 'zh', 'ja', 'en', 'zh-Hant']) {
        req.open('GET', '/i/api/graphql/fixture/GenericTimelineById?variables=test');
        req.setRequestHeader('Accept-Language',language);
        req.setRequestHeader('X-Twitter-Client-Language',language);
        assert.deepEqual(req.headers, [
          ['Accept-Language', language],
          ['X-Twitter-Client-Language', ['zh-cn','zh-TW','zh'].includes(language) ? 'en' : language]
        ]);
      }
      assert.equal(a.win.location.pathname, '/explore/tabs/' + tab);
    }
    assert.deepEqual(a.writes, []);
  }],
  ['L5 • Explore compatibility ignores unrelated requests, other sites and reused or stale XHRs', () => {
    const a = setup('https://x.com/explore/tabs/news'), req = a.xhr();
    const timeline = '/graphql/id/GenericTimelineById';
    function language() {
      req.setRequestHeader('x-twitter-client-language','zh-cn');
      return req.headers.at(-1)[1];
    }
    req.open('get', 'https://api.x.com'+timeline);
    assert.equal(language(),'en');
    for (const url of [timeline+'Extra', '/graphql/id/ExplorePage', '/other'+timeline,
      '/graphql/id/HomeTimeline', 'https://x.com.example.test'+timeline, 'http://x.com'+timeline,
      'https://api.x.com:8443'+timeline, '//example.test'+timeline, 'https://not.a.url:bad']) {
      req.open('GET',url);
      assert.equal(language(),'zh-cn',url);
    }
    req.open('POST',timeline);
    assert.equal(language(),'zh-cn');
    req.open('GET',timeline);
    a.navigate('/explore/tabs/sports');
    assert.equal(language(),'zh-cn');
    for (const path of ['/explore/tabs/news/other','/explore/tabs/trending','/explore','/home','/settings/languages']) {
      a.navigate(path);
      req.open('GET',timeline);
      assert.equal(language(),'zh-cn',path);
    }
  }],
  ['L6 • drawer navigation replaces only the retired route, keeping history state and one back step', () => {
    const a = setup(), state = {key:'drawer'};
    a.bootForTimers();
    a.history.pushState(state,'','/i/follow_people?source=menu#top');
    a.flush();
    assert.deepEqual(a.writes, [
      ['push','/i/follow_people?source=menu#top'], ['replace','/i/connect_people?source=menu#top']
    ]);
    assert.equal(a.history.state, state);
    assert.equal(a.s.translationPage,'https://x.com/i/connect_people?source=menu#top');
    assert.equal(a.msgs('routeChanged').length, 1);
    a.navigate('/home');
    a.events.popstate();
    a.flush();
    assert.equal(a.win.location.pathname,'/home');
    assert.equal(a.writes.length,2);
  }],
  ['L7 • direct opens and history restores reach Connect, stale redirects and ordinary lists are untouched', () => {
    const a = setup('https://x.com/i/follow_people/');
    assert.deepEqual(a.writes, [['replace','/i/connect_people']]);
    a.bootForTimers();
    a.navigate('/i/follow_people');
    a.events.popstate();
    a.flush();
    assert.equal(a.win.location.pathname,'/i/connect_people');
    a.history.replaceState(null,'','/i/follow_people');
    a.navigate('/home');
    a.flush();
    assert.equal(a.win.location.pathname,'/home');
    for (const url of ['/user/following','/user/followers','/i/connect_people','/i/follow_people/more',
      '/home?link=/i/follow_people','https://help.x.com/i/follow_people','http://x.com/i/follow_people']) {
      const b = setup(new URL(url,'https://x.com').href);
      b.flush();
      assert.deepEqual(b.writes,[],url);
    }
  }],
  ['L16 • simulator emoji repair replaces only a mixed text run and skips recycled text', () => {
    const swift=fs.readFileSync(path.join(__dirname,'../Sources/App/Web/SimulatorWebFonts.swift'),'utf8');
    const script=swift.match(/WKUserScript\(source: #"""([\s\S]*?)"""#/)[1];
    const start=script.indexOf('const cache = new Map()');
    assert.ok(start>0);
    const glyphCode=script.slice(start,script.indexOf('function scanText', start));
    for (const recycled of [true,false]) {
      let replacement;
      const link = {textContent:'@user'};
      const parentElement = {isConnected:true, closest:q=>q.includes('tweetText') ? parentElement : null};
      const original = {data:'中文👩🏽‍💻!',parentElement,replaceWith:content=>{replacement=content.items}};
      parentElement.childNodes = [link,original];
      const document = {createElement:()=>({style:{}}),createDocumentFragment:()=>({
        items:[],append(x){this.items.push(x)}
      })};
      vm.runInNewContext('const window = {webkit:{messageHandlers:{nxGlyph:{postMessage:async()=> "png"}}}};'+glyphCode+'render(original); if(recycled) original.data="replacement"',{
        document,original,recycled
      },{microtaskMode:'afterEvaluate',timeout:1500,contextCodeGeneration:{strings:false,wasm:false}});
      if (recycled) assert.equal(replacement,undefined);
      else assert.deepEqual(replacement.map(x=>x.textContent||x),['中文','👩🏽‍💻','!']);
      assert.equal(parentElement.childNodes[0],link);
    }
  }],
  ['L3 • simulator font fallback reaches late nested components and leaves the feed alone', () => {
    const swift = fs.readFileSync(path.join(__dirname,'../Sources/App/Web/SimulatorWebFonts.swift'),'utf8');
    const script = swift.match(/WKUserScript\(source: #"""([\s\S]*?)"""#/)[1];
    const timers = new Map(), location = {hostname:'x.com', pathname:'/home'};
    let onChange, scans = 0;
    const inner = {adoptedStyleSheets:[], querySelectorAll:() => []};
    const host = {};
    const outer = {adoptedStyleSheets:['existing'], querySelectorAll:() => [host]};
    const document = {
      body:{}, head:{append(){}}, createElement:() => ({getContext:() => null}),
      querySelectorAll:() => { scans++; return [{shadowRoot:outer}]; }
    };
    vm.runInNewContext(script,{
      location, document,
      CSSStyleSheet:class { replaceSync(css) { this.css = css; } },
      MutationObserver:class { constructor(fn) { onChange = fn; } observe(){} },
      setTimeout(fn, ms) { timers.set(ms,fn); return ms; },
      clearTimeout(ms) { timers.delete(ms); }
    });
    onChange();
    assert.equal(timers.size,0);
    location.pathname = '/settings/direct_messages';
    onChange();
    const [first,late] = [...timers.keys()].sort((a,b) => a-b);
    timers.get(first)();
    assert.equal(outer.adoptedStyleSheets[0],'existing');
    assert.match(outer.adoptedStyleSheets[1].css,/PingFang SC/);
    assert.match(outer.adoptedStyleSheets[1].css,/"STIXGeneral","Apple Color Emoji"/, "math letters must precede the simulator emoji stub");
    host.shadowRoot = inner;
    timers.get(late)();
    assert.equal(inner.adoptedStyleSheets[0],outer.adoptedStyleSheets[1]);
    assert.equal(outer.adoptedStyleSheets.length,2);
    onChange();
    location.pathname = '/home';
    onChange();
    assert.equal(timers.size,0);
    assert.equal(scans,2);
  }],
  ['P3 • visible splash and blank pages are distinct from content, forms and login', () => {
    const {win,doc} = setup();
    doc.querySelector = () => null;
    doc.body = {innerText:'',querySelector:()=>null,querySelectorAll:()=>[]};
    assert.equal(win.__nxPageHealth(),'empty');
    const logo = {getBoundingClientRect:()=>({width:100,height:100}),dataset:{},classList:{contains:()=>false}};
    doc.contains = () => true;
    win.getComputedStyle = () => ({display:'block'});
    doc.body.querySelector = q => q.includes('#placeholder') ? logo : null;
    assert.equal(win.__nxPageHealth(),'splash');
    doc.body.querySelector = q => q.includes('article') ? {} : null;
    assert.equal(win.__nxPageHealth(),'ready');
    doc.body.querySelector = () => null;
    doc.body.innerText = '已加载正文';
    assert.equal(win.__nxPageHealth(),'ready');
    doc.querySelector = q => q.includes('textarea') ? {} : null;
    assert.equal(win.__nxPageHealth(),'protected');
    doc.querySelector = () => null;
    win.location.pathname = '/i/flow/login';
    assert.equal(win.__nxPageHealth(),'protected');
  }],
  ['P6 • hidden boot helpers allow recovery only on a visible splash without user input', () => {
    const {win,doc} = setup();
    const box = size => ({getBoundingClientRect:()=>({width:size,height:size}),dataset:{},classList:{contains:()=>false}});
    const hidden = box(0), shown = box(320);
    let splash = shown, frame = hidden, hasInput = false;
    doc.contains = () => true;
    win.getComputedStyle = () => ({display:'block'});
    doc.querySelector = q => (hasInput && q.includes('textarea')) || q.includes('iframe') ? hidden : null;
    doc.body = {
      innerText:'',
      querySelector:q=>q.includes('#placeholder') ? splash : q.includes('form') ? hidden : null,
      querySelectorAll:q=>q.includes('iframe') ? [hidden,frame] : []
    };
    assert.equal(win.__nxPageHealth(),'splash');
    frame = shown;
    assert.equal(win.__nxPageHealth(),'protected');
    frame = hidden;
    hasInput = true;
    assert.equal(win.__nxPageHealth(),'protected');
    hasInput = false;
    splash = hidden;
    assert.equal(win.__nxPageHealth(),'protected');
  }],
  ['P7 • the mounted timeline can open only a same-origin post and detects an ignored navigation', () => {
    const {win,doc,history} = setup();
    const source = win.location.href, target = 'https://x.com/author/status/42';
    win.location.origin = 'https://x.com';
    let first = {}, modal = false, events = 0;
    doc.querySelector = q => q === 'main article' ? first : modal && q.includes('dialog') ? {} : null;
    doc.body = {querySelector:q=>q.includes('article') ? first : null,querySelectorAll:()=>[]};
    win.dispatchEvent = e => {assert.equal(e.type,'popstate'); events++};
    history.pushState = (_,__,href) => {win.location = new URL(href)};
    assert.equal(win.__nxOpenPost('https://example.org/author/status/42',source),false);
    assert.equal(win.__nxOpenPost('https://x.com/compose/post',source),false);
    assert.equal(win.__nxOpenPost(target,source+'?old'),false);
    modal = true;
    assert.equal(win.__nxOpenPost(target,source),false);
    modal = false;
    assert.equal(win.__nxOpenPost(target,source),true);
    assert.equal(events,1);
    assert.equal(win.location.href,target);
    assert.equal(win.__nxPageHealth(),'stale');
    first = {};
    assert.equal(win.__nxPageHealth(),'ready');
  }],
  ['P4 • ticking clocks do not rescan cards, actual changes and reused sources do', () => {
    const a = setup(), tweet = {isConnected:true};
    const el = {nodeType:1,closest:q=>q.includes('article') ? tweet : q.includes('videoPlayer') ? {} : null};
    const clock = {nodeType:3,nodeValue:'1:10',parentElement:el};
    a.scan([{type:'characterData',target:clock},{type:'childList',target:el,addedNodes:[clock],removedNodes:[clock]}]);
    assert.equal(a.delayed.size,0);
    a.scan([{type:'attributes',attributeName:'poster',target:el}]);
    assert.equal(a.delayed.size,1);
    a.delayed.clear();
    const other = setup();
    other.scan([{type:'characterData',target:{...clock,nodeValue:'Updated title'}}]);
    assert.equal(other.delayed.size,1);
  }],
  ['P5 • background changes wait for a single foreground rescan', () => {
    const a = setup(), handlers = {};
    a.doc.addEventListener = (type,fn) => {handlers[type]=fn};
    a.bootForTimers();
    a.doc.hidden = true;
    for(let i=0;i<100;i++)a.scan();
    const pending = () => [...a.delayed.values()].filter(v=>v.ms===240).length;
    assert.equal(pending(),0);
    a.doc.hidden = false;
    handlers.visibilitychange();
    assert.equal(pending(),1);
  }],
  ['V18 • touch can promote a scroll preload, duplicate pointer events and hidden pages stay idle', () => {
    const a=setup();
    a.warm(first); a.warm(first,'touch'); a.warm(first,'touch');
    a.doc.hidden=true;
    a.warm(second);
    assert.deepEqual(a.msgs('prewarmVideo').map(p=>p.source),['viewport','touch']);
  }],
  ['V19 • direction breaks ties and a route change invalidates scheduled video work', () => {
    const a=setup(), up=makePost(1), down=makePost(2);
    a.win.innerWidth=400; a.win.innerHeight=800;
    for(const [post,y,url] of [[up,200,first],[down,600,second]]) {
      post.videos[0].src=url;
      const tile=post.videos[0].parentElement;
      tile.getBoundingClientRect=()=>({top:y-70,bottom:y+70,left:0,right:300,width:300,height:140});
      a.s.observedContainers.set(post.article,tile);
      a.s.visibleVideoTweets.set(post.article,{ratio:1,center:y});
    }
    const run=()=>{
      const [key,task]=[...a.delayed].find(([,x])=>x.ms===350);
      a.delayed.delete(key);task.fn();
    };
    a.win.scrollY=55;a.events.scroll();run();
    assert.equal(a.msgs('prewarmVideo')[0].url,second);
    a.win.scrollY=10;a.events.scroll();a.s.routeSeq++;run();
    assert.equal(a.msgs('prewarmVideo').length,1);
    a.viewport();run();
    assert.equal(a.msgs('prewarmVideo')[1].url,first);
  }],
  ['V21 • a shared wrapper starts and prewarms only the uniquely hit second player', () => {
    const a = setup(), post=makePost(1,2), {tile,event}=makeVideoTile(post,[]);
    tile.querySelectorAll = q => q === 'video' ? post.videos : [];
    tile.video = post.videos[0];
    for (const [i,video] of post.videos.entries()) {
      video.src = i ? second : first;
      video.parentElement = tile;
      video.getBoundingClientRect = () => ({left:100*i, right:100*i+100, top:0,bottom:100});
    }
    event.clientX=150;event.clientY=40;
    a.pointer(event);
    a.click(event);
    assert.deepEqual(a.msgs('prewarmVideo').map(m=>m.url),[second]);
    assert.deepEqual(a.msgs('playVideo').map(m=>m.url),[second]);
    post.videos[0].getBoundingClientRect = post.videos[1].getBoundingClientRect;
    a.advance(1200);
    a.click(event);
    assert.equal(a.msgs('playVideo').length,1);
  }],
  ['V23 • one offscreen sibling cannot capture a tap on an unmounted carousel tile', () => {
    const a = setup(), post=makePost(1), {tile,event}=makeVideoTile(post,[]);
    tile.video=post.videos[0];
    tile.video.src=first;
    tile.video.getBoundingClientRect=()=>({left:0,right:100,top:0,bottom:100,width:100,height:100});
    event.clientX=180;event.clientY=60;
    a.pointer(event);
    a.click(event);
    assert.equal(a.msgs('prewarmVideo').length,0);
    assert.equal(a.msgs('playVideo').length,0);
    assert.equal(event.prevented,false);
  }],
  ['V22 • stale source children cannot play a sibling with a different poster ID', () => {
    const a = setup(), post=makePost(1,2);
    const v = post.videos[1];
    v.currentSrc='blob:https://x.com/fixture';
    v.getAttribute=()=>thumb(22222222);
    v.querySelectorAll=()=>[{src:'https://video.twimg.com/ext_tw_video/11111111/a.mp4'}];
    assert.equal(a.match(post.article,v),null);
  }],
  ['V20 • late identified poster metadata still starts the correct segment after 1.8 seconds', () => {
    const a=setup(), post=makePost(1,0);
    const {event}=makeVideoTile(post,[{src:thumb(22222222)}]);
    a.click(event);
    for(let i=0;i<15;i++)a.tick();
    assert.equal(a.msgs('videoTimeout').length,0);
    a.store('1',thumb(22222222),'22222222',{mp4:second});a.tick();
    assert.deepEqual(a.msgs('playVideo').map(p=>p.url),[second]);
    assert.equal(a.intervals.size,0);
    assert.equal(a.win.__nxPlayInlineOnce,undefined);
  }],
  ['P1 • local card edits stay local, full scans still inspect navigation and promotions', () => {
    const a = setup(), count = {cards:0,nav:0,dialogs:0,snapshots:0}, queries = [];
    a.isolateScan(count);
    a.s.config.hidePromoted = true;
    a.s.currentHomeTop15 = Array.from({length:15},(_,i)=>({url:'/status/'+(i+1)}));
    a.doc.querySelectorAll = q => { queries.push(q); return []; };
    const article = {id:'42', isConnected:true};
    const element = {nodeType:1, closest:q => q.includes('article') ? article : null};
    const change = {type:'characterData',target:{nodeType:3,parentElement:element}};
    const flush = () => {
      const entry = [...a.delayed].find(([,v]) => v.ms === 240);
      assert.ok(entry);
      a.delayed.delete(entry[0]);
      entry[1].fn();
    };
    a.scan([change, change]);
    flush();
    assert.deepEqual(count,{cards:1,nav:0,dialogs:0,snapshots:0});
    assert.deepEqual(queries, []);
    article.id = '2';
    a.scan([change]); flush();
    assert.equal(count.snapshots,1);
    a.scan(); flush();
    assert.ok(queries.some(q => q.includes('cellInnerDiv')));
    assert.equal(count.nav,1);
    assert.equal(count.dialogs,1);
  }],
  ['P2 • a recycled promotion becomes visible without altering independent reader filters', () => {
    const a = setup();
    a.s.config.hidePromoted = true;
    let promo = true;
    const cell = {
      dataset:{}, classList:{contains:()=>false}, querySelectorAll:()=>[],
      matches:q => q.includes('cellInnerDiv') || (q.includes('promo-hidden') && cell.dataset.nxPromoHidden === '1'),
      querySelector:q => q.includes('premium_sign_up') && promo ? {} : null
    };
    a.scanPromos(cell);
    assert.equal(cell.dataset.nxPromoHidden, '1');
    promo = false;
    cell.dataset.nxHidden = '1';
    a.scanPromos(cell);
    assert.equal(cell.dataset.nxPromoHidden, undefined);
    assert.equal(cell.dataset.nxHidden, '1');
  }],
  ['V6 • reverse order, stable poster', () => {
    const a = setup(), post = makePost(1, 2);
    post.videos[1].getAttribute = k => k === 'poster' ? 'https://example.test/secondtoken.jpg' : null;
    a.s.tweetVideos.set('1', [{mp4: second}, {mp4: first}]);
    a.s.posterVideos.set('secondtoken', {mp4:second});
    a.click(post.event(1));
    assert.deepEqual(a.msgs('playVideo').map(x => x.url), [second]);
  }],
  ['V7 • removed element', () => {
    const a = setup(), post = makePost(1);
    a.click(post.event());
    post.videos[0].isConnected = false;
    post.videos[0].src = first;
    a.tick();
    assert.equal(a.msgs('playVideo').length, 0);
    assert.equal(a.intervals.size, 0);
  }],
  ['S6 • stale response', () => {
    const a = setup(), older = a.before(), newer = a.before();
    a.response({items:rows('B', 15)}, true, newer);
    a.response({items:rows('A', 15)}, true, older);
    assert.equal(a.s.currentHomeTop15[0].url, 'B1');
  }],
  ['S7 • response before tab appears', () => {
    const a = setup(), token = a.before('/HomeLatestTimeline');
    a.response({items:rows('A', 15)}, true, token);
    assert.equal(a.s.currentHomeTop15.length, 0);
    a.lane('following');
    assert.equal(a.s.currentHomeTop15.length, 15);
    a.lane('forYou');
    assert.equal(a.s.currentHomeTop15.length, 0);
    a.lane('following');
    assert.equal(a.s.currentHomeTop15.length, 15);
  }],
  ['S8 • disable and clear', () => {
    const a = setup(), token = a.before();
    a.s.homeEpoch++;
    a.reset();
    a.response({items:rows('A',15)},true,token);
    assert.equal(a.s.currentHomeTop15.length, 0);
  }],
  ['V8 • detail page supplements incomplete metadata without duplicates', () => {
    const a = setup(), post = makePost(1, 2);
    a.win.location.pathname = '/fixture/status/1';
    a.doc.querySelectorAll = () => [post.article];
    a.s.tweetVideos.set('1', [{mp4:first}]);
    post.videos[0].src = first;
    post.videos[1].src = second;
    const found = a.win.__nxExtractDetailPageVideos();
    assert.deepEqual(Array.from(found, item => item.url), [first,second]);
  }],
  ['S11 • returning from detail waits for card layout and cancels on a new gesture or lane', () => {
    for (const mode of ['shift','touch','native','lane','disabled','late']) {
      const a=setup(), article=makePost(123).article, moves=[];
      let top=70, selection='Following';
      a.s.homeLane='following';
      a.s.config.reader={rememberPosition:mode!=='disabled'};
      a.doc.querySelector=q=>q.includes('tablist') ? {textContent:selection}:null;
      a.doc.elementFromPoint=()=>({closest:()=>article});
      article.getBoundingClientRect=()=>({top,height:144});
      a.win.scrollBy=(_,dy)=>{moves.push(dy);top-=dy};
      if(mode!=='late')a.s.articlesByID.set('123',[article]);
      a.bootForTimers();
      a.history.pushState(null,'','/fixture/status/123');
      a.navigate('/home');
      a.events.popstate();
      const run=ms=>{
        for (const [id,task] of [...a.delayed]) if (task.ms===ms) {
          a.delayed.delete(id);task.fn();
        }
      };
      top = mode==='native'?72:270;
      if(mode==='touch') a.events.wheel();
      if(mode==='lane') selection='For you';
      run(48);
      if(mode==='late') a.s.articlesByID.set('123',[article]);
      run(160);
      if(mode==='shift')top+=55;
      run(320);
      assert.deepEqual(moves, mode==='shift'?[200,55]:mode==='late'?[200]:[],mode);
    }
  }],
  ['S9 • restore only the same lane and epoch', () => {
    const a = setup(), article = makePost(1).article;
    const movements = [];
    a.s.homeLane = 'following';
    a.doc.querySelector = selector => selector.includes('tablist') ? {textContent:'Following'} : null;
    a.win.scrollBy = (_, dy) => movements.push(dy);
    a.s.articlesByID.set('1',[article]);
    article.getBoundingClientRect = () => ({top:510,height:130});
    a.win.__nxRestoreHome('1', -40, 'forYou', 0);
    a.win.__nxRestoreHome('1', -40, 'following', 1);
    assert.deepEqual(movements, []);
    a.win.__nxRestoreHome('1', -40, 'following', 0);
    assert.deepEqual(movements, [550]);
  }],
  ['V9 • a neighbouring status with a common prefix is not the focal tweet', () => {
    const a = setup(), post = makePost(123, 1);
    a.win.location.pathname = '/fixture/status/12';
    a.doc.querySelectorAll = () => [post.article];
    post.videos[0].src = first;
    assert.equal(a.win.__nxExtractDetailPageVideos().length, 0);
  }],
  ['S10 • a cursor with a replacement instruction remains pagination', () => {
    const a = setup();
    a.s.currentHomeTop15 = rows('A',15);
    const top = a.isTop('https://x.com/home?cursor=next', '');
    assert.equal(top, false);
    a.response({items:rows('B',4), clear:true}, top, a.before('', top));
    assert.equal(a.s.currentHomeTop15[0].url, 'A1');
    assert.equal(a.msgs('homeFeedLoaded').length, 0);
  }],
  ['V10 • refreshed addresses preserve the media sequence', () => {
    const a = setup();
    a.store('7', '', '10000001', {mp4:first});
    a.store('7', '', '10000002', {mp4:second});
    a.store('7', '', '10000001', {mp4:first + '?tag=1'});
    assert.deepEqual(Array.from(a.s.tweetVideos.get('7'), item => item.mp4), [first+'?tag=1',second]);
  }],
  ['V11 • selected stream, cover and history agree for the second video', () => {
    const a = setup(), post = makePost(71,2);
    post.videos.forEach((v,i) => {
      v.src = i ? second : first;
      v.duration = i ? 92 : 36;
      v.getAttribute = key => key === 'poster' ? 'https://example.test/poster' + i + '.jpg' : '';
    });
    a.click(post.event(1));
    const p = a.msgs('playVideo')[0];
    assert.equal(p.url, second);
    assert.equal(p.videoStreamUrl,second);
    assert.equal(p.mediaThumbUrls[0],'https://example.test/poster1.jpg');
    assert.equal(p.videoDurationSec,92);
  }],
  ['V12 • metadata-only menu candidate never inherits the first cover', () => {
    const a = setup(), post = makePost(72,2);
    post.videos[0].src = first;
    const clip = a.selected(post.article,null,{mediaKey:'109999999',preview:'https://example.test/b.jpg',duration:89},{url:second});
    assert.equal(clip.mediaID,'109999999');
    assert.equal(clip.videoStreamUrl,second);
    assert.equal(clip.mediaThumbUrls[0],'https://example.test/b.jpg');
    assert.equal(clip.videoDurationSec,89);
  }],
  ['V13 • two unmounted covers resolve by media ID even when metadata arrives in reverse order', () => {
    const a = setup(), post = makePost(1,0);
    const left = makeVideoTile(post,[{src:thumb(11111111)}]);
    const right = makeVideoTile(post,[{style:{backgroundImage:'url("' + thumb(22222222) + '")'}}]);
    a.store('1',thumb(22222222),'22222222',{mp4:second,duration:9});
    a.store('1',thumb(11111111),'11111111',{mp4:first,duration:75});
    a.pointer(right.event);
    assert.equal(a.msgs('prewarmVideo')[0].url,second);
    a.click(right.event);
    a.click(left.event);
    assert.equal(right.event.prevented,true);
    assert.deepEqual(a.msgs('playVideo').map(p => [p.url,p.mediaID,p.videoDurationSec,p.mediaThumbUrls[0]]),[
      [second,'22222222',9,thumb(22222222)],[first,'11111111',75,thumb(11111111)]
    ]);
    assert.equal(a.intervals.size,0);
  }],
  ['V14 • a mounted sibling cannot supply the missing stream, exact metadata can arrive later', () => {
    const a = setup(), post = makePost(1);
    post.videos[0].src = first;
    a.store('1',thumb(11111111),'11111111',{mp4:first});
    const {event} = makeVideoTile(post,[{currentSrc:thumb(22222222)}]);
    a.click(event);
    assert.equal(event.prevented,false);
    a.tick();
    assert.equal(a.msgs('playVideo').length,0);
    a.store('1',thumb(22222222),'22222222',{mp4:second});
    a.tick();
    assert.deepEqual(a.msgs('playVideo').map(p=>p.url),[second]);
    assert.equal(a.intervals.size,0);
  }],
  ['V15 • recycled tiles cancel pending playback, a fresh tap opens the replacement', () => {
    const a = setup(), post = makePost(1,0), img = {src:thumb(11111111)};
    const {event} = makeVideoTile(post,[img]);
    a.click(event);
    img.src = thumb(22222222);
    a.store('1',img.src,'22222222',{mp4:second});
    a.tick();
    assert.equal(a.intervals.size,0);
    assert.equal(a.msgs('playVideo').length,0);
    a.click(event);
    assert.deepEqual(a.msgs('playVideo').map(p=>p.url),[second]);
  }],
  ['V16 • shared container with conflicting covers never opens the only cached clip or follows a card', () => {
    const a = setup(), post = makePost(1,0);
    a.store('1',thumb(11111111),'11111111',{mp4:first});
    const {event} = makeVideoTile(post,[{src:thumb(11111111)},{src:thumb(22222222)}],true);
    a.click(event);
    assert.equal(event.prevented,true);
    for(let i=0;i<12;i++) a.tick();
    assert.equal(a.msgs('videoTimeout')[0].inline,false);
    assert.equal(a.msgs('playVideo').length,0);
  }],
  ['V17 • inline fallback uses the newly mounted video and verifies its original cover', () => {
    const a = setup(), post = makePost(1,0);
    const {event,tile} = makeVideoTile(post,[{src:thumb(22222222)}]);
    a.click(event);
    let plays = 0, poster = thumb(22222222) + '?name=small';
    const video = makePost(1).videos[0];
    video.parentElement = tile;
    video.getAttribute = k => k === 'poster' ? poster : '';
    video.play = () => {plays++;return Promise.resolve();};
    tile.video = video;
    for(let i=0;i<12;i++) a.tick();
    const timeout = a.msgs('videoTimeout')[0];
    assert.equal(timeout.inline,true);
    poster = thumb(11111111);
    assert.equal(a.win.__nxPlayInlineOnce(timeout.id),false);
    poster = thumb(22222222) + '?name=large';
    tile.contains = el => tile.video === el;
    tile.video = null;
    assert.equal(a.win.__nxPlayInlineOnce(timeout.id),false);
    tile.video = video;
    assert.equal(a.win.__nxPlayInlineOnce(timeout.id),true);
    assert.equal(plays,1);
    assert.equal(a.win.__nxPlayInlineOnce,undefined);
  }],
  ['M1 • the timeline cannot show media actions or mount a media column', () => {
    const a = setup(), post = makePost(12,2);
    post.videos[0].src = first;
    post.videos[1].src = second;
    a.doc.querySelectorAll = () => [post.article];
    for (const path of ['/home','/search','/fixture','/i/lists/12','/fixture/status/12/photo/1']) {
      a.win.location.pathname = path;
      assert.equal(a.win.__nxDetailMedia().length,0);
    }
    assert.doesNotMatch(raw,/mountTweetMediaMenu|NX 媒体|\.nx-media-menu\s*\{/);
    assert.equal(a.msgs('saveVideo').length,0);
  }],
  ['M2 • detail selection opens the chosen clip even when timeline playback is disabled', () => {
    const a = setup(), post = makePost(12,2);
    a.s.config.useNativeVideoPlayer = false;
    a.win.location.pathname = '/fixture/status/12';
    a.doc.querySelectorAll = () => [post.article];
    post.videos[0].src = first;
    post.videos[1].src = second;
    post.videos[1].getAttribute = k => k === 'poster' ? 'https://example.test/selected.jpg' : '';
    post.videos[1].duration = 91;
    a.s.tweetVideos.set('12',[{mp4:first}]);
    const rows = a.win.__nxDetailMedia();
    assert.equal(rows.length,2);
    assert.equal(rows[1].seconds,91);
    assert.equal(rows[1].run,undefined);
    assert.equal(a.msgs('playVideo').length,0);
    assert.equal(a.win.__nxChooseDetailMedia(rows[1].token),true);
    const p = a.msgs('playVideo')[0];
    assert.equal(p.url,second);
    assert.equal(p.downloadUrl,second);
    assert.equal(p.videoStreamUrl,second);
    assert.equal(p.mediaThumbUrls[0],rows[1].preview);
    assert.equal(a.msgs('saveVideo').length,0);
  }],
  ['M3 • previously presented media cannot launch a changed video or a reply', () => {
    const a = setup(), post = makePost(125), reply = makePost(1250);
    a.win.location.pathname = '/fixture/status/125';
    a.doc.querySelectorAll = () => [reply.article,post.article];
    post.videos[0].src = first;
    reply.videos[0].src = second;
    const [row] = a.win.__nxDetailMedia();
    post.videos[0].src = second;
    assert.equal(a.win.__nxChooseDetailMedia(row.token),false);
    post.videos[0].src = first;
    a.win.location.pathname = '/fixture/status/1250';
    assert.equal(a.win.__nxChooseDetailMedia(row.token),false);
    a.win.location.pathname = '/fixture/status/125';
    a.s.routeSeq++;
    assert.equal(a.win.__nxChooseDetailMedia(row.token),false);
    assert.equal(a.msgs('playVideo').length,0);
  }],
  ['M4 • GIF saving is explicit, metadata-only clips retain their distinct covers', () => {
    const a = setup(), post = makePost(12,0);
    a.win.location.pathname = '/fixture/status/12';
    a.doc.querySelectorAll = () => [post.article];
    const gif = 'https://video.twimg.com/tweet_video/abc123xyz.mp4';
    a.s.tweetVideos.set('12',[{mp4:gif,preview:'https://example.test/a.jpg'},{mp4:second,preview:'https://example.test/b.jpg'}]);
    const rows = a.win.__nxDetailMedia();
    assert.equal(rows.length,2);
    assert.equal(rows[0].kind,'gif');
    assert.equal(rows[1].kind,'video');
    assert.equal(a.msgs('saveVideo').length,0);
    assert.equal(a.win.__nxChooseDetailMedia(rows[0].token),true);
    assert.equal(a.msgs('saveVideo')[0].url,gif);
    assert.equal(a.msgs('playVideo').length,0);
    assert.equal(a.win.__nxChooseDetailMedia(rows[1].token),true);
    assert.equal(a.msgs('playVideo')[0].mediaThumbUrls[0],rows[1].preview);
  }],
  ['M5 • enhancing a media tweet never adds a flex child or opens the detail picker', () => {
    const a = setup(), post = makePost(52,2), article = post.article;
    const original = article.querySelector.bind(article);
    const group = {parentElement:article, closest:() => article};
    article.querySelector = q => q === '[role="group"]' ? group : original(q);
    article.dataset = {};
    article.classList = {remove(){}};
    article.closest = () => null;
    article.children = [{className:'avatar'},{className:'content'}];
    article.appendChild = () => assert.fail('unexpected extra column');
    a.s.config.hidePromoted = false;
    a.s.config.enableVideoPrewarm = false;
    post.videos[0].src = first;
    post.videos[1].src = second;
    a.doc.createElement = () => assert.fail('layout control created while scrolling');
    for (const path of ['/home','/fixture/status/52','/home']) {
      a.win.location.pathname = path;
      a.enhance(article);
      a.enhance(article);
      assert.equal(article.children.length,2);
    }
    assert.equal(a.msgs('saveVideo').length,0);
    assert.equal(a.msgs('playVideo').length,0);
  }],
  ['M6 • sharing a placeholder image does not merge two separate videos', () => {
    const a = setup(), post = makePost(9,2);
    a.win.location.pathname = '/fixture/status/9';
    a.doc.querySelectorAll = () => [post.article];
    post.videos.forEach((v,i) => {
      v.src = i ? second : first;
      v.getAttribute = k => k === 'poster' ? 'https://example.test/placeholder.jpg' : '';
    });
    const rows = a.win.__nxDetailMedia();
    assert.equal(rows.length,2);
    assert.equal(a.win.__nxChooseDetailMedia(rows[1].token),true);
    assert.equal(a.msgs('playVideo')[0].url,second);
  }],
  ['R1 • content filters apply to home only and leave unknown languages visible', () => {
    const {policy} = setup(), data = {home:true, media:true, video:false, lang:'und'};
    assert.equal(policy(data,{feed:'video'}),'仅看视频');
    assert.equal(policy(data,{feed:'text'}),'仅看文字');
    assert.equal(policy(data,{feed:'media',language:'zh'}),'');
    assert.equal(policy({...data,home:false},{feed:'video'}),'');
    assert.equal(policy({...data,lang:'ja'},{language:'zh'}),'语言筛选');
    assert.equal(policy({...data,repost:true},{feed:'original'}),'转帖');
  }],
  ['R2 • author mute handles case and expiry', () => {
    const {policy} = setup(), data = {home:true,author:'nx',until:2500};
    const filter = {mutedHandles:'foo，@NX,bar'};
    assert.equal(policy(data,filter,2499),'已静音作者');
    assert.equal(policy(data,filter,2500),'');
    assert.equal(policy({...data,author:'nxx'},filter,2499),'');
  }],
  ['R3 • automatic translation requires positive public metadata and revokes stale data', () => {
    const a = setup(), id = '123456789';
    const target = {rest_id:id, legacy:{full_text:'some  text'},core:{user_results:{result:{legacy:{protected:false}}}}};
    for (const restriction of [{community_results:{}},{trusted_friends_info_result:{}},{quoted_status_result:{}},
        {core:{}},{core:{user_results:{result:{privacy:{protected:true}}}}},{legacy:{}},
        {legacy:{is_quote_status:true,full_text:'some text'}},{legacy:{full_text:'x'.repeat(4501)}}]) {
      a.vis(target);
      assert.equal(a.pub.get(id),'some text');
      a.vis({...target,...restriction});
      assert.equal(a.pub.has(id),false);
    }
  }],
  ['R4 • reader jump respects the selected lane and stale or missing cards', () => {
    const a = setup(), article = makePost(1).article, moves = [];
    a.s.homeLane = 'following';
    a.doc.querySelector = sel => sel.includes('tablist') ? {textContent:'Following'} : null;
    a.win.scrollBy = (_, dy) => moves.push(dy);
    a.s.articlesByID.set('1',[article]);
    article.closest = () => null;
    article.getBoundingClientRect = () => ({top:410,height:130});
    assert.equal(a.win.__nxJumpBack('1',-10,'forYou'),false);
    assert.equal(a.win.__nxJumpBack('123',-10,'following'),false);
    assert.equal(a.win.__nxJumpBack('1',-10,'following'),true);
    article.isConnected = false;
    assert.equal(a.win.__nxJumpBack('1',-10,'following'),false);
    assert.deepEqual(moves,[420]);
  }],
  ['R5 • list reading position never jumps to another list or home', () => {
    const a = setup(), article = makePost(1).article, moves = [];
    a.win.location.pathname = '/i/lists/105';
    a.win.scrollBy = (_, dy) => moves.push(dy);
    a.s.articlesByID.set('1',[article]);
    article.closest = () => null;
    article.getBoundingClientRect = () => ({top:100,height:100});
    assert.equal(a.win.__nxJumpBack('1',0,'list/10'),false);
    assert.equal(a.win.__nxJumpBack('1',0,'following'),false);
    assert.equal(a.win.__nxJumpBack('1',20,'list/105'),true);
    assert.deepEqual(moves,[80]);
  }],
  ['Diagnostics • only sanitized status, supported routes and bounded messages', () => {
    const a = setup('https://x.com/settings/languages');
    const target = 'https://api.x.com/1.1/private.json?secret=private';
    const fail = (status, url = target) => a.reportWebFailure(url, status, {route: a.s.routeSeq});
    fail(401);
    a.s.config.diagnostics = true;
    fail(404, 'https://notx.com/i/api/example');
    fail(403, 'https://x.com/unrelated');
    fail(302);
    a.reportWebFailure(target, 400, {route: -1});
    assert.equal(a.sent.length, 0);
    fail(429);
    assert.deepEqual(Object.keys(a.sent[0]).sort(), ['documentID','routeSeq','status','type']);
    assert.equal(a.sent[0].status, 429);
    assert.ok(!JSON.stringify(a.sent).includes('private'));
    for (let i=0; i<20; i++) fail(500);
    assert.equal(a.sent.length, 8);
    a.s.routeSeq++;
    a.navigate('/messages'); fail(403);
    assert.equal(a.sent.length, 8);
    a.navigate('/home'); fail(0);
    assert.equal(a.sent.length, 9);
  }],
  ['Diagnostics • GraphQL data errors only forward small numeric service codes', () => {
    const a = setup();
    a.s.config.diagnostics = true;
    function payload(code, data = null) {
      a.handleGraphQLParsedObject('https://x.com/i/api/graphql/fixture/settings',
        {data, errors:[{code, message:'private-message'}]}, false, false, {route:a.s.routeSeq});
    }
    payload(99999);
    payload('private-message');
    payload(88);
    payload(88, {content:true});
    assert.deepEqual(a.msgs('webServiceError').map(e => e.code), [undefined, undefined, 88]);
    assert.ok(!JSON.stringify(a.sent).includes('private-message'));
  }],
  ['Diagnostics • report video timeout causes without disclosing the media', () => {
    function simulate(reason, enabled = true) {
      const a = setup(), post = makePost(1, reason === 'multiple' ? 2 : 1);
      a.s.config.diagnostics = enabled;
      if (reason === 'multiple') a.s.tweetVideos.set('1', [{mp4:first}, {mp4:second}]);
      if (reason === 'conflict') {
        post.videos[0].getAttribute = k => k === 'poster' ? thumb('22222222') : '';
        post.videos[0].currentSrc = 'https://video.twimg.com/ext_tw_video/11111111/vid/video.mp4';
      }
      a.click(post.event());
      for (let i = 0; i < 12; i++) a.tick();
      const report = a.msgs('videoTimeout')[0];
      assert.equal(a.msgs('playVideo').length, 0);
      assert.equal(report.reason, enabled ? reason : undefined);
      assert.ok(!/https|22222222|11111111/.test(JSON.stringify(report)));
    }
    simulate('missing');
    simulate('missing', false);
    simulate('conflict');
    simulate('multiple');
  }],
  ['Diagnostics • XHR status, abort and opt-out', () => {
    const a = setup();
    a.s.config.diagnostics = true;
    function request(status, aborted) {
      const xhr = a.xhr();
      xhr.open('GET', 'https://x.com/i/api/graphql/sensitive/TweetDetail');
      xhr.send();
      xhr.status = status;
      if (aborted) xhr.listeners.abort?.();
      xhr.listeners.loadend?.call(xhr);
    }
    request(0, true); request(200); request(403); request(0);
    a.s.config.diagnostics = false;
    request(500);
    assert.deepEqual(a.msgs('webFailure').map(e => e.status), [403, 0]);
  }],
  ['D3 • disabling automatic close cancels scans', () => {
    const a = setup();
    a.bootForTimers();
    a.s.config.hideUpsell = false;
    a.nav();
    assert.ok(![...a.delayed.values()].some(e => [60,260,750,1600].includes(e.ms)));
  }],
  ['V18 • legacy card player_stream_url and quoted video card harvesting', () => {
    const a = setup();
    const payload = {
      data: {
        home: {
          home_timeline_urt: {
            instructions: [{
              entries: [{
                content: {
                  itemContent: {
                    tweet_results: {
                      result: {
                        rest_id: '123456789012',
                        details: { full_text: 'Legacy player card' },
                        card: {
                          legacy: {
                            name: 'player',
                            binding_values: [
                              { key: 'player_stream_url', value: { string_value: 'https://cdn.example.test/v/123456789012/clip.mp4' } },
                              { key: 'player_stream_content_type', value: { string_value: 'video/mp4' } },
                              { key: 'player_image_large', value: { image_value: { url: 'https://pbs.twimg.com/amplify_video_thumb/123456789012/img/cover.jpg' } } },
                              { key: 'website_dest_url', value: { string_value: 'https://example.test/watch/123456789012' } },
                              { key: 'content_duration_seconds', value: { string_value: '45' } }
                            ]
                          }
                        }
                      }
                    }
                  }
                }
              }]
            }]
          }
        }
      }
    };
    a.handleGraphQLParsedObject('https://x.com/i/api/graphql/fixture/SearchByRawQuery', payload, false, true, { route: a.s.routeSeq });
    const list = a.s.tweetVideos.get('123456789012') || [];
    assert.equal(list.length, 1);
    assert.equal(list[0].mp4, 'https://cdn.example.test/v/123456789012/clip.mp4');
    assert.equal(list[0].duration, 45);
    assert.equal(a.s.tweetExternalLinks.get('123456789012')?.url, 'https://example.test/watch/123456789012');
  }],
  ['VS1 • video_shield sniffs chunklist.m3u8, non-twimg /pl/ mp4, XHR/fetch #EXTM3U, PerformanceObserver, DOM/Shadow/meta/script and pauses videos', async () => {
    const shieldRaw = fs.readFileSync(path.join(__dirname, '../Sources/Resources/Scripts/video_shield.js'), 'utf8');
    const messages = [];
    const mediaListeners = {};
    const windowListeners = {};
    let perfCb = null;

    class MockElement {
      constructor(tag, attrs = {}) {
        this.tagName = tag.toUpperCase();
        this.nodeType = 1;
        this.attrs = { ...attrs };
        this.dataset = {};
        this.textContent = attrs.textContent || '';
        this.paused = false;
      }
      getAttribute(k) { return this.attrs[k] ?? null; }
      setAttribute(k, v) { this.attrs[k] = String(v); }
      querySelectorAll() { return []; }
      pause() { this.paused = true; }
    }
    class MockHTMLMediaElement extends MockElement {
      constructor(attrs = {}) { super('VIDEO', attrs); this._src = attrs.src || ''; }
      get src() { return this._src; }
      set src(v) { this._src = v; }
    }
    class MockHTMLSourceElement extends MockElement {
      constructor(attrs = {}) { super('SOURCE', attrs); this._src = attrs.src || ''; }
      get src() { return this._src; }
      set src(v) { this._src = v; }
    }

    const shadowVideo = new MockHTMLMediaElement({ src: 'https://cdn.example.test/shadow/movie.mp4' });
    const shadowHost = new MockElement('DIV');
    shadowHost.shadowRoot = {
      querySelectorAll(sel) {
        if (sel === 'video') return [shadowVideo];
        if (sel === '*') return [shadowVideo];
        return [];
      }
    };
    const metaTag = new MockElement('META', { property: 'og:video:secure_url', content: 'https://cdn.example.test/og/clip.mp4?poster=thumb.jpg' });
    const ldScript = new MockElement('SCRIPT', {
      type: 'application/ld+json',
      textContent: JSON.stringify({ '@type': 'VideoObject', contentUrl: 'https://cdn.example.test/ld/chunklist_w99.m3u8' })
    });
    const inlineScript = new MockElement('SCRIPT', {
      textContent: 'window.__cfg = { hls: "https:\\/\\/cdn.example.test\\/pl\\/feature.mp4?token=1\\u0026a=2", bad: "https://cdn.example.test/seg_001.m4s" };'
    });

    class MockXHR {
      open(m, u) { this._m = m; this._u = u; this._ls = []; }
      addEventListener(type, fn) { if (type === 'readystatechange') this._ls.push(fn); }
      send() {}
      getResponseHeader(k) { return (this._headers || {})[k.toLowerCase()] || ''; }
      _emit(state) { this.readyState = state; this._ls.forEach(fn => fn.call(this)); }
    }

    const fetchResponses = new Map();
    const doc = {
      readyState: 'complete',
      hidden: false,
      title: 'External Demo',
      documentElement: {},
      addEventListener(evt, fn) { mediaListeners[evt] = fn; },
      querySelectorAll(sel) {
        if (sel === 'video') return [];
        if (sel === '*') return [shadowHost];
        if (sel.includes('og:video')) return [metaTag];
        if (sel === 'script') return [ldScript, inlineScript];
        if (sel === 'iframe') return [];
        return [];
      }
    };
    const win = {
      location: new URL('https://watch.example.test/e/123'),
      addEventListener(type, fn) { windowListeners[type] = fn; },
      open() { return null; },
      fetch(url) {
        const entry = fetchResponses.get(url);
        return Promise.resolve({
          ok: true,
          url: entry?.finalUrl || url,
          bodyUsed: false,
          headers: { get: k => entry?.headers?.[k.toLowerCase()] || '' },
          clone() { return { text: () => Promise.resolve(entry?.text || '') }; }
        });
      },
      webkit: { messageHandlers: { videoShield: { postMessage(p) { messages.push(p); } } } }
    };

    const ctx = {
      window: win,
      document: doc,
      URL,
      Element: MockElement,
      HTMLMediaElement: MockHTMLMediaElement,
      HTMLSourceElement: MockHTMLSourceElement,
      XMLHttpRequest: MockXHR,
      PerformanceObserver: class {
        constructor(cb) { perfCb = cb; }
        observe() {}
      },
      performance: {
        setResourceTimingBufferSize() {},
        getEntriesByType() { return []; }
      },
      MutationObserver: class { observe() {} },
      setTimeout() { return 1; },
      clearTimeout() {},
      setInterval() { return 1; }
    };
    vm.runInNewContext(shieldRaw, ctx, { timeout: 2000 });

    const sniffed = () => messages.filter(m => m.type === 'sniffedVideo');
    const urls = () => sniffed().map(m => m.url);

    // Initial boot sniffed Shadow DOM video, og:video (despite ?poster=thumb.jpg), JSON-LD chunklist_w99.m3u8, and escaped inline script /pl/feature.mp4 (while rejecting seg_001.m4s)
    assert.ok(urls().includes('https://cdn.example.test/shadow/movie.mp4'));
    assert.ok(urls().includes('https://cdn.example.test/og/clip.mp4?poster=thumb.jpg'));
    assert.ok(urls().includes('https://cdn.example.test/ld/chunklist_w99.m3u8'));
    assert.ok(urls().includes('https://cdn.example.test/pl/feature.mp4?token=1&a=2'));
    assert.ok(!urls().some(u => u.includes('seg_001.m4s')));

    // Confidence upgrade: inline script URL confirmed later via HTMLMediaElement.src re-emits with source='video'
    const dynamicVideo = new MockHTMLMediaElement();
    dynamicVideo.src = 'https://cdn.example.test/pl/feature.mp4?token=1&a=2';
    const upgraded = sniffed().filter(m => m.url === 'https://cdn.example.test/pl/feature.mp4?token=1&a=2');
    assert.deepEqual(upgraded.map(m => m.source), ['script', 'video']);

    // XHR extensionless redirected stream with MPEGURL Content-Type
    const xhr1 = new ctx.XMLHttpRequest();
    xhr1.open('GET', 'https://api.example.test/get_stream?id=1');
    xhr1.send();
    xhr1.responseURL = 'https://cdn.example.test/stream/opaque-id-1';
    xhr1._headers = { 'content-type': 'application/vnd.apple.mpegurl' };
    xhr1._emit(2);
    const x1 = sniffed().find(m => m.url === 'https://cdn.example.test/stream/opaque-id-1');
    assert.ok(x1 && x1.isHLS === true && x1.source === 'network');

    // XHR text/plain response starting with #EXTM3U
    const xhr2 = new ctx.XMLHttpRequest();
    xhr2.open('GET', 'https://cdn.example.test/playlist/opaque-2');
    xhr2.send();
    xhr2.responseURL = 'https://cdn.example.test/playlist/opaque-2';
    xhr2.responseType = '';
    xhr2.responseText = '#EXTM3U\n#EXT-X-VERSION:3\n';
    xhr2._headers = { 'content-type': 'text/plain' };
    xhr2._emit(4);
    const x2 = sniffed().find(m => m.url === 'https://cdn.example.test/playlist/opaque-2');
    assert.ok(x2 && x2.isHLS === true);

    // PerformanceObserver sniffs stream even without performance.getEntriesByType
    perfCb({ getEntries: () => [
      { name: 'https://cdn.example.test/live/chunklist.m3u8' },
      { name: 'https://cdn.example.test/video/init.mp4' },
      { name: 'https://cdn.example.test/stream?format=hls' }
    ]});
    assert.ok(urls().includes('https://cdn.example.test/live/chunklist.m3u8'));
    assert.ok(urls().includes('https://cdn.example.test/stream?format=hls'));
    assert.ok(!urls().some(u => u.includes('init.mp4')));

    // fetch text/plain #EXTM3U sniff
    fetchResponses.set('https://cdn.example.test/hls/manifest-blob', {
      headers: { 'content-type': 'text/plain' },
      text: '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2000000\n720.m3u8'
    });
    await win.fetch('https://cdn.example.test/hls/manifest-blob');
    await new Promise(r => setTimeout(r, 0));
    assert.ok(sniffed().some(m => m.url === 'https://cdn.example.test/hls/manifest-blob' && m.isHLS === true));

    // __nxPauseAllVideos pauses videos inside Shadow DOM too
    assert.equal(shadowVideo.paused, false);
    win.__nxPauseAllVideos();
    assert.equal(shadowVideo.paused, true);
  }]
];
(async () => {
  for (const [name, run] of checks) {
    try { await run(); } catch (error) { throw new Error(name, {cause:error}); }
  }
  console.log(Object.keys(results).length + checks.length, 'offline NX page regressions passed');
})().catch(err => { console.error(err); process.exit(1); });
