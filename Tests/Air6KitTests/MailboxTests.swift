import XCTest
@testable import Air6Kit

final class MailboxTests:XCTestCase {
    private func row(_ id:Int,sent:Bool=false,read:Bool=false)->SMSItem {
        SMSItem(raw:["id":id,"phone":"5551234","text":"test","read":read,"type":sent ? "sent":"received"])!
    }
    func testBadgeAndListCommitTogether() {
        var data=Mailbox(rows:[row(1),row(2),row(1),row(3,sent:true),row(4,read:true)])
        XCTAssertEqual(data.unread,2);XCTAssertEqual(data.rows.count,4)
        data.markRead(1);XCTAssertEqual(data.unread,1)
        data.sent(row(5,sent:true));XCTAssertEqual(data.unread,1)
        data.markRead(nil);XCTAssertEqual(data.unread,0)
        data=Mailbox(rows:(1...127).map{row($0)})
        XCTAssertEqual(data.rows.count,100);XCTAssertEqual(data.unread,100)
        data.sent(row(300,sent:true))
        XCTAssertEqual(data.rows.count,100);XCTAssertEqual(data.unread,99)
    }
    func testDelayedResultDoesNotCrossDevicesOrUndoReads() throws {
        var g=MailboxGate()
        let request=try XCTUnwrap(g.begin())
        XCTAssertNil(g.begin())
        g.invalidate()
        let next=try XCTUnwrap(g.begin())
        XCTAssertFalse(g.finish(request,success:true))
        XCTAssertTrue(g.finish(next,success:false))
        XCTAssertEqual(g.failures,1)
        let last=try XCTUnwrap(g.begin())
        XCTAssertTrue(g.finish(last,success:true))
        XCTAssertEqual(g.failures,0)
    }
    func testBoundedRetry() {
        XCTAssertEqual(MailboxMode.readOnly.delay(foreground:true,failures:0),5)
        XCTAssertEqual(MailboxMode.readOnly.delay(foreground:false,failures:0),15)
        XCTAssertEqual(MailboxMode.firmware.delay(foreground:false,failures:0),45)
        XCTAssertEqual(MailboxMode.firmware.delay(foreground:false,failures:99),180)
        XCTAssertEqual(MailboxMode.manual.delay(foreground:false,failures:0),0)
    }
}
