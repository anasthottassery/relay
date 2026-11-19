// JXA, executed in a bounded helper process. No page text, titles or credentials
// are returned. Receipts stay on the Mac and authorize a matching resume only.
function relayBrowserCode(paused, token) {
    return '(' + function (paused, token) {
        var key = '__relayMediaPauseV1';
        var old = window[key];
        if (paused) {
            if (old && old.token === token) return old.items.length;
            if (old) old.items.forEach(function (x) { x.element.removeEventListener('play', x.release); });
            var lease = {token: token, items: []};
            Array.prototype.slice.call(document.querySelectorAll('video,audio'), 0, 32).forEach(function (element) {
                if (element.paused || element.ended) return;
                element.pause();
                if (!element.paused) return;
                var item = {element: element, source: element.currentSrc, time: element.currentTime, owned: true};
                item.release = function () { item.owned = false; };
                element.addEventListener('play', item.release, {once: true});
                lease.items.push(item);
            });
            window[key] = lease;
            return lease.items.length;
        }
        if (!old || old.token !== token) return 0;
        var count = 0;
        old.items.forEach(function (item) {
            var element = item.element;
            element.removeEventListener('play', item.release);
            if (item.owned && element.isConnected && element.paused && !element.ended &&
                element.currentSrc === item.source && Math.abs(element.currentTime - item.time) < 0.5) {
                var promise = element.play();
                if (promise && promise.catch) promise.catch(function () {});
                count++;
            }
        });
        delete window[key];
        return count;
    }.toString() + ')(' + JSON.stringify(paused) + ',' + JSON.stringify(token) + ')';
}

function run(argv) {
    var request = JSON.parse(argv[0]);
    var result = {receipts: [], changed: 0, failed: 0, errorCodes: []};
    function failure(error) {
        result.failed++;
        // Error descriptions may contain tab URLs or media paths. Export only codes.
        var code = Number(error && error.errorNumber);
        if (isFinite(code) && code !== 0 && result.errorCodes.indexOf(code) < 0) {
            result.errorCodes.push(code);
        }
    }
    var allowed = ['org.videolan.vlc', 'com.google.Chrome', 'com.apple.Music'];
    if (allowed.indexOf(request.app) < 0) return JSON.stringify(result);
    try {
        var app = Application(request.app);
        if (!app.running()) return JSON.stringify(result);
        if (request.app === 'com.google.Chrome') {
            var code = relayBrowserCode(request.paused, request.token);
            var tabs = [];
            if (request.paused) {
                app.windows().slice(0, 8).forEach(function (window) {
                    window.tabs().slice(0, 32 - tabs.length).forEach(function (tab) {
                        tabs.push({window: window.id(), tab: tab.id()});
                    });
                });
            } else tabs = request.receipts;
            tabs.forEach(function (receipt) {
                try {
                    var tab = app.windows.byId(receipt.window).tabs.byId(receipt.tab);
                    var changed = Number(tab.execute({javascript: code})) || 0;
                    if (changed > 0) { result.changed += changed; result.receipts.push(receipt); }
                } catch (error) { failure(error); }
            });
        } else if (request.app === 'org.videolan.vlc') {
            if (request.paused && app.playing()) {
                var item = String(app.pathOfCurrentItem());
                if (!item) return JSON.stringify(result);
                app.play(); // VLC exposes a toggle; guard its state on both sides.
                if (!app.playing()) {
                    result.receipts.push({item: item, position: Number(app.currentTime())});
                    result.changed++;
                }
            } else if (!request.paused && request.receipts.length) {
                var saved = request.receipts[0];
                if (!app.playing() && String(app.pathOfCurrentItem()) === saved.item &&
                    Math.abs(Number(app.currentTime()) - saved.position) < 1) {
                    app.play(); result.changed++;
                }
            }
        } else if (request.app === 'com.apple.Music') {
            if (request.paused && String(app.playerState()) === 'playing') {
                var track = String(app.currentTrack().persistentID());
                app.pause();
                if (String(app.playerState()) === 'paused') {
                    result.receipts.push({item: track, position: Number(app.playerPosition())});
                    result.changed++;
                }
            } else if (!request.paused && request.receipts.length) {
                var savedTrack = request.receipts[0];
                if (String(app.playerState()) === 'paused' &&
                    String(app.currentTrack().persistentID()) === savedTrack.item &&
                    Math.abs(Number(app.playerPosition()) - savedTrack.position) < 1) {
                    app.play(); result.changed++;
                }
            }
        }
    } catch (error) { failure(error); }
    return JSON.stringify(result);
}
