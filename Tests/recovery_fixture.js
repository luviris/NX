async function runRecoveryFixture() {
    // WKWebView.callAsyncJavaScript function body. All routes use this local document.
    const wait = ms => new Promise(done => setTimeout(done, ms));
    const main = document.querySelector("main");
    const card = '<article data-testid="tweet"><a href="/fixture/status/123"><time>1m</time></a><div data-testid="tweetText">𠮷 👩🏽‍💻</div><div role="group"></div></article>';
    const lane = '<div role="tablist"><span role="tab" aria-selected="true">Following</span></div>';
    const paths = [
        ["/home", card, "content"],
        ["/fixture/status/123", card, "content"],
        ["/i/flow/uls_content_and_app_language_selector", '<button role="checkbox">中文</button>', "content"],
        ["/i/flow/setup_profile", '<input type="file">', "content"],
        ["/settings/download_your_data", '<input type="password">', "verification"],
        ["/explore/tabs/news", '<div data-testid="trend">News</div>', "content"]
    ];
    await wait(300);
    let count = 0;
    for (let i = 0; i < 10; i++) {
        for (const [path, body, expected] of paths) {
            history.replaceState(null, "", path);
            main.innerHTML = body + '<div role="alert">Notice</div>';
            const outcome = window.__nxPageOutcome();
            if (outcome !== expected) return path+" "+outcome;
            count++;
            main.innerHTML = '<button>重试</button>';
            if (window.__nxPageOutcome() !== "error") return path+" error missed";
            await wait(20);
        }
    }
    history.replaceState(null, "", "/home");
    const space = '<div id="space" style="height:4200px"></div>';
    const offset = () => main.querySelector("article").getBoundingClientRect().top;
    main.innerHTML = lane + space;
    await wait(300);
    scrollTo(0,3900);
    window.__nxRestoreHome("123",70,"following",0);
    await wait(1600);
    main.insertAdjacentHTML("beforeend",card);
    await wait(200);
    document.querySelector("#space").style.height = "4286px";
    // Also allow the bounded final pass when WKWebView already preserved the offset.
    await wait(1450);
    const cold = Math.abs(offset() - 70);

    main.innerHTML = '<textarea></textarea><input type="search">';
    const [draft, search] = main.children;
    for (const [editor, text] of [[draft,"abc"], [search,"x"], [search,""]]) {
        editor.value = text;
        editor.dispatchEvent(new InputEvent("input", {bubbles:true}));
    }
    draft.replaceWith(draft.cloneNode(true));
    await wait(100);
    main.innerHTML = lane + space + card;
    await wait(300);
    scrollBy(0,offset()-80);
    await wait(120);
    const before = offset();
    history.pushState({step:1},"","/fixture/status/123");
    main.innerHTML = card;
    await wait(150);
    // loadHTMLString can have a one-entry WKBackForwardList. Deliver the
    // same SPA event as the router without leaving the local document.
    history.replaceState(null, "", "/home");
    dispatchEvent(new PopStateEvent("popstate", {state:null}));
    main.innerHTML = lane + space;
    await wait(300);
    scrollTo(0,3900);
    await wait(1300);
    main.insertAdjacentHTML("beforeend",card);
    await wait(650);
    document.querySelector("#space").style.height = "4286px";
    await wait(1260);
    const back = Math.abs(offset()-before);
    const metrics = "routes="+count+" errorChecks="+count+" cold="+cold+" back="+back;
    if (count !== 60 || cold > 3 || back > 3 || Math.abs(before - 80) > 3) throw new Error(metrics);
    return metrics;
}
