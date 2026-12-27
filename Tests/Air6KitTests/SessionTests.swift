import XCTest
@testable import Air6Kit

final class SessionTests:XCTestCase {
    func testSessionCheckAndStopUseBothCredentials() throws {
        let token=String(repeating:"af",count:32)
        let api=APIRequests(try Device(address:"192.168.50.1",certificateSHA256:String(repeating:"d",count:64)))
        for r in try [api.sessionCheck(token:token),api.status(token:token),api.logout(token:token),api.audio(.stop,token:token)] {
            XCTAssertEqual(r.value(forHTTPHeaderField:"X-Air6-Session"),token)
            XCTAssertEqual(r.value(forHTTPHeaderField:"Cookie"),"air6_sid="+token)
            XCTAssertFalse(r.url!.absoluteString.contains(token))
            XCTAssertFalse(r.httpShouldHandleCookies)
        }
        let fresh=try api.login("example value")
        XCTAssertNil(fresh.value(forHTTPHeaderField:"Cookie"))
        XCTAssertNil(fresh.value(forHTTPHeaderField:"X-Air6-Session"))
        XCTAssertEqual(fresh.httpMethod,"POST")
        XCTAssertEqual(try api.sessionCheck(token:token).url?.query,"action=auth_status")
        XCTAssertEqual(try api.audio(.stop,token:token).httpMethod,"POST")
        XCTAssertTrue(try api.audio(.stop,token:token).url!.query!.contains("&dir=stop"))
        XCTAssertThrowsError(try api.sessionCheck(token:token+"\r\nInjected-Header: ignored"))
    }
    func testAudioControlPayload()throws{
        let t=String(repeating:"a",count:64)
        let a=APIRequests(try Device(address:"192.168.50.1",certificateSHA256:t))
        let request=try a.action(.volume(4),token:t)
        let obj=try JSONSerialization.jsonObject(with:request.httpBody!) as! [String:Any]
        XCTAssertEqual(obj["volume"] as? Int,4)
        XCTAssertEqual(obj["subAction"] as? String,"set_volume")
    }
    func testAuthAndThrottle() throws {
        XCTAssertThrowsError(try Reply.json(Data(#"{"ok":false,"error":"请等待 30 秒"}"#.utf8),code:401,login:true)) {e in XCTAssertEqual(e as? PhoneProblem,.cooling(30))}
        XCTAssertThrowsError(try Reply.json(Data(),code:401,login:true)) {e in XCTAssertEqual(e as? PhoneProblem,.credentials)}
        XCTAssertThrowsError(try Reply.json(Data(),code:401)) {e in XCTAssertEqual(e as? PhoneProblem,.authentication)}
        XCTAssertThrowsError(try Reply.json(Data(#"{"ok":false,"authRequired":true}"#.utf8),code:200)) {e in XCTAssertEqual(e as? PhoneProblem,.authentication)}
        let obj=try Reply.json(Data(#"{"ok":true,"authenticated":false}"#.utf8),code:200)
        XCTAssertEqual(obj["authenticated"] as? Bool,false)
    }
}
