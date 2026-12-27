import XCTest
@testable import Air6Kit
final class SignalTests:XCTestCase {
    func testSilenceIsNotSignal() throws {
        var ledger=SignalBlocks()
        ledger.visit([Float](repeating:0,count:640))
        ledger.visit([Float](repeating:0.0002,count:320))
        XCTAssertEqual(ledger.count,0)
        ledger.visit([0.04]);ledger.visit([Float](repeating:0,count:319))
        XCTAssertEqual(ledger.count,1)
        let ring=try XCTUnwrap(LiveAudioRing(playback:true))
        ring.write([Float](repeating:0,count:640))
        _=ring.renderForTest(320)
        XCTAssertEqual(ring.stats.rendered,320);XCTAssertEqual(ring.stats.renderedSignal,0)
        ring.write([Float](repeating:0.25,count:960))
        ring.volume(0)
        _=ring.renderForTest(640)
        XCTAssertEqual(ring.stats.renderedSignal,0)
        ring.volume(0.8)
        _=ring.renderForTest(320)
        XCTAssertEqual(ring.stats.renderedSignal,1)
    }
}
