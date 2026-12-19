// Local WKWebView only. Synthetic cards, no X account or network dependency.
(() => {
    // Keep the local synthetic page in its foreground state when the test
    // window is behind the simulator. Both revisions get the same fixture.
    Object.defineProperty(document, "hidden", {value:false});
    const report = data => webkit.messageHandlers.measure.postMessage(data);
    const lane = '<div role="tablist"><span role="tab" aria-selected="true">Following</span></div>';
    const card = i => '<article data-testid="tweet"><a href="/sample/status/'+i+'"><time>1m</time></a>'+
        '<div data-testid="tweetText">离线样本 '+i+' 👩🏽‍💻</div><div role="group">Reply</div>'+
        '<img alt="" src="data:image/svg+xml,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22 width=%22240%22 height=%22150%22%3E%3Crect width=%22240%22 height=%22150%22 fill=%22%23eef5fa%22/%3E%3C/svg%3E"></article>';
    const home = lane + Array.from({length:28},(_,i)=>card(100+i)).join('');
    const start = performance.now();
    window.__nxInitialConfig={timings:true,diagnostics:true,recordHomeSnapshots:true,reader:{rememberPosition:true}};
    let phase="home", t=start, main, metrics={}, deadline;
    function advance(next) {
        phase=next; t=performance.now();
        clearTimeout(deadline);
        deadline=setTimeout(()=>report({failure:next,hidden:document.hidden}),4500);
    }
    window.benchmarkScan = () => {
        if (!main || phase==="wait" || phase==="scroll") return;
        if (window.__nxPageOutcome()!=="content") return;
        if (phase==="home") {
            metrics.home=performance.now()-start;
            phase="wait";
            setTimeout(()=>{
                scrollTo(0,3600);
                const article=main.querySelectorAll("article")[10];
                metrics.top=article.getBoundingClientRect().top;
                advance("detail");
                history.pushState(null,"","/sample/status/110");
                main.innerHTML=card(110);
            },80);
        } else if (phase==="detail") {
            metrics.detail=performance.now()-t;
            phase="wait";
            setTimeout(()=>{
                advance("back");
                history.replaceState(null,"","/home");
                dispatchEvent(new PopStateEvent("popstate",{state:null}));
                main.innerHTML=home;
                scrollTo(0,3360);
                const article=main.querySelectorAll("article")[10];
                const done=()=>{
                    const delta=Math.abs(article.getBoundingClientRect().top-metrics.top);
                    if (delta>3) {setTimeout(done,8);return}
                    metrics.back=performance.now()-t;
                    metrics.error=delta;
                    clearTimeout(deadline);
                    phase="wait";
                    report(metrics);
                };
                done();
            },80);
        }
    };
    document.addEventListener("DOMContentLoaded",()=>{
        main=document.querySelector("main");
        main.innerHTML=home;
        advance("home");
    },{once:true});
    window.beginScrolling = duration => {
        phase="scroll";
        let ticks=0;
        const began = performance.now();
        // Fixed one step per second. WebKit can throttle hidden windows,
        // so advance to the same number of scrolls on both revisions.
        const step = () => {
            const rows=main.querySelectorAll("article");
            rows[ticks%rows.length].querySelector('[data-testid="tweetText"]').textContent="阅读测试 "+ticks;
            scrollTo(0,Math.round(4000-3750*Math.cos(ticks/14)));
            if (++ticks%10===0) {
                rows[0].remove();
                main.insertAdjacentHTML("beforeend",card(200+ticks));
            }
        };
        const timer = setInterval(()=>{
            const due = Math.min(duration,Math.floor((performance.now()-began)/1000));
            if (due<=ticks) return;
            while(ticks<due) step();
            report({ticks});
            if (ticks===duration) clearInterval(timer);
        },250);
    };
})();
