import Foundation
import JavaScriptCore
import Testing
@testable import Relay

@MainActor struct RelaySourcePlaybackTests {
    private func context(mock: String) throws -> JSContext {
        let context = try #require(JSContext())
        let url = try #require(Bundle.main.url(forResource: "RelaySourcePlayback", withExtension: "js"))
        context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        context.evaluateScript(mock)
        #expect(context.exception == nil)
        return context
    }
    private func run(_ context: JSContext, paused: Bool, receipts: [[String: Any]] = []) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: ["app": "org.videolan.vlc",
            "paused": paused, "token": "test", "receipts": receipts])
        let argument = try #require(String(data: data, encoding: .utf8))
        let value = try #require(context.objectForKeyedSubscript("run").call(withArguments: [[argument]])?.toString())
        #expect(context.exception == nil)
        return try #require(JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any])
    }
    private let vlc = """
    var fake = {active:true, item:'fixture', time:10, toggles:0,
      running:function(){return true}, playing:function(){return this.active},
      pathOfCurrentItem:function(){return this.item}, currentTime:function(){return this.time},
      play:function(){this.active=!this.active; this.toggles++}};
    function Application(){return fake;}
    """

    @Test func vlcPausesOnlyPlayingSourceAndResumesMatchingReceipt() throws {
        let c = try context(mock: vlc)
        let paused = try run(c, paused: true)
        #expect(paused["changed"] as? Int == 1)
        let receipts = try #require(paused["receipts"] as? [[String: Any]])
        #expect(try run(c, paused: true)["changed"] as? Int == 0)
        #expect(try run(c, paused: false, receipts: receipts)["changed"] as? Int == 1)
        #expect(try run(c, paused: false, receipts: receipts)["changed"] as? Int == 0)
        #expect(c.evaluateScript("fake.toggles")?.toInt32() == 2)
    }
    @Test func vlcDoesNotResumeChangedOrInitiallyPausedSource() throws {
        let c = try context(mock: vlc)
        c.evaluateScript("fake.active=false")
        #expect(try run(c, paused: true)["changed"] as? Int == 0)
        c.evaluateScript("fake.active=true")
        let receipts = try #require(try run(c, paused: true)["receipts"] as? [[String: Any]])
        c.evaluateScript("fake.item='different'")
        #expect(try run(c, paused: false, receipts: receipts)["changed"] as? Int == 0)
        c.evaluateScript("fake.item='fixture'; fake.time=30")
        #expect(try run(c, paused: false, receipts: receipts)["changed"] as? Int == 0)
    }
    @Test func browserReceiptDoesNotOverrideManualPlaybackOrDifferentDocument() throws {
        let c = try context(mock: """
        var element = {paused:false, ended:false, isConnected:true, currentSrc:'fixture', currentTime:5, starts:0,
          pause:function(){this.paused=true}, play:function(){this.paused=false; this.starts++; if(this.release)this.release();},
          addEventListener:function(n,f){this.release=f}, removeEventListener:function(){this.release=null}};
        var window={}, document={querySelectorAll:function(){return [element]}};
        """)
        #expect(c.evaluateScript("eval(relayBrowserCode(true, 'a'))")?.toInt32() == 1)
        #expect(c.evaluateScript("eval(relayBrowserCode(false, 'wrong-stream'))")?.toInt32() == 0)
        c.evaluateScript("element.play(); element.pause()")
        #expect(c.evaluateScript("eval(relayBrowserCode(false, 'a'))")?.toInt32() == 0)
        #expect(c.evaluateScript("element.starts")?.toInt32() == 1)
        c.evaluateScript("element.paused=false")
        #expect(c.evaluateScript("eval(relayBrowserCode(true, 'b'))")?.toInt32() == 1)
        #expect(c.evaluateScript("eval(relayBrowserCode(false, 'b'))")?.toInt32() == 1)
        #expect(c.exception == nil)
    }

    @Test func scriptingFailureReportsCodeWithoutLeakingMediaDetails() throws {
        let c = try context(mock: """
        function Application() { throw {errorNumber:-1743, message:'private media path'}; }
        """)
        let result = try run(c, paused: true)
        #expect(result["failed"] as? Int == 1)
        #expect(result["errorCodes"] as? [Int] == [-1743])
        #expect(result["changed"] as? Int == 0)
        let encoded = try JSONSerialization.data(withJSONObject: result)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("private media path"))
    }
}
