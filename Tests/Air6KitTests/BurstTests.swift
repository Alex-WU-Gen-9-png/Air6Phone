import XCTest
@testable import Air6Kit

final class BurstTests:XCTestCase {
    // Two synthetic bursts per second. Six adjacent 20 ms periods wait on
    // the network and arrive with the seventh frame after a 140 ms gap.
    // These are generated timings, not a recording or an exact network trace.
    func testRepeatedWirelessBursts() throws {
        let ring=try XCTUnwrap(LiveAudioRing(playback:true))
        let tone=[Float](repeating:0.125,count:320)
        var waiting=0,maxQueue=0
        for step in 0..<700 {
            let slot=step%25
            waiting+=1
            if slot<11 || slot>=17 {
                for _ in 0..<waiting {ring.write(tone)}
                waiting=0
            }
            _=ring.renderForTest(320)
            maxQueue=max(maxQueue,ring.stats.queueMS)
        }
        let v=ring.stats
        print("140ms synthetic burst: stalls",v.underruns,"trimmed ms",v.trimmed/16,"peak post-render ms",maxQueue,"rendered ms",v.rendered/16)
        XCTAssertLessThanOrEqual(v.underruns,3)
        XCTAssertLessThanOrEqual(v.trimmed,1600)
        XCTAssertLessThanOrEqual(maxQueue,180)
        for _ in 0..<195 {
            ring.write([Float](repeating:0,count:320))
            _=ring.renderForTest(320)
        }
        XCTAssertLessThanOrEqual(ring.stats.queueMS,70)
        XCTAssertEqual(ring.stats.underruns,v.underruns)
    }
}
