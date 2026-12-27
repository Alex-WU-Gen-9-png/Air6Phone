import XCTest
@testable import Air6Kit

final class MultipleCalls:XCTestCase {
    func testWaitingSwapMerge() throws {
        var phone=Demo()
        phone.ring()
        XCTAssertTrue(phone.state.invite?.ringing==true)
        try phone.apply(.answer)
        let first=phone.state.active
        phone.ring()
        let pending=phone.state
        XCTAssertTrue(pending.canAnswerWaiting)
        XCTAssertFalse(pending.canSwap)
        XCTAssertThrowsError(try phone.apply(.end))
        XCTAssertThrowsError(try phone.apply(.merge))
        XCTAssertThrowsError(try phone.apply(.endForeground))
        try phone.apply(.answerWaiting)
        XCTAssertTrue(phone.state.canMerge)
        XCTAssertEqual(phone.state.held?.id,first?.id)
        XCTAssertTrue(phone.state.canSwap)
        XCTAssertFalse(PhoneCommand.merge.permits(old:pending,fresh:phone.state))
        let before=phone.state
        try phone.apply(.swap)
        XCTAssertEqual(phone.state.active?.id,first?.id)
        XCTAssertFalse(PhoneCommand.endForeground.permits(old:before,fresh:phone.state))
        try phone.apply(.merge)
        XCTAssertTrue(phone.state.conference)
        XCTAssertTrue(phone.state.lines.allSatisfy{$0.established && $0.multiparty})
        XCTAssertFalse(phone.state.canSwap || phone.state.canMerge)
        XCTAssertThrowsError(try phone.apply(.endForeground))
        try phone.apply(.endAll)
        XCTAssertTrue(phone.state.idle)
    }
    func testAddCall() throws {
        var phone=Demo()
        try phone.apply(.dial("5550134"))
        phone.advance(0)
        XCTAssertThrowsError(try phone.apply(.add("5550111")))
        try phone.apply(.swap)
        XCTAssertNotNil(phone.state.held)
        try phone.apply(.add("5550111"))
        phone.advance(0)
        XCTAssertEqual(phone.state.count,2)
        XCTAssertTrue(phone.state.canEndForeground)
        try phone.apply(.endForeground)
        XCTAssertTrue(phone.state.single)
        XCTAssertEqual(phone.state.active?.number,"5550134")
        try phone.apply(.end)
        XCTAssertTrue(phone.state.idle)
    }
    func testRawProtocol() throws {
        let pairs:[(PhoneCommand,String)]=[(.answerWaiting,"accept_waiting"),(.swap,"swap"),(.merge,"merge"),(.endForeground,"hangup_foreground"),(.endAll,"hangup_all"),(.enableSpeech,"speech_on"),(.add("5550111"),"dial")]
        for (k,v) in pairs {XCTAssertEqual(try k.payload()["subAction"],v)}
        XCTAssertThrowsError(try PhoneCommand.volume(8).payload())
        XCTAssertThrowsError(try PhoneCommand.volume(0).payload())
        let line=Line(id:"1",number:"5550012",direction:"MO",label:"",code:0)
        let duplicate=CallState(lines:[line,line])
        XCTAssertFalse(duplicate.complete)
        XCTAssertFalse(PhoneCommand.endAll.permits(old:duplicate,fresh:duplicate))
    }
}
