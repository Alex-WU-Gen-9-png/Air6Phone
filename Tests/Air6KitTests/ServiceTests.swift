import XCTest
@testable import Air6Kit

final class ServiceTests:XCTestCase {
    func testUntrustedAndIsolatedAddresses()throws{
        let pin=String(repeating:"e",count:64)
        let a=try Device(address:"192.168.1.1",certificateSHA256:pin)
        let b=try Device(address:"10.42.0.1",certificateSHA256:pin)
        let c=try Device(address:"192.168.1.1",certificateSHA256:pin,port:8443)
        let d=try Device(address:"192.168.1.1",certificateSHA256:String(repeating:"a",count:64))
        XCTAssertEqual(Set([a,b,c,d].map(\.identity)).count,4)
        XCTAssertEqual(try APIRequests(c).status(token:pin).url?.port,8443)
        XCTAssertThrowsError(try Device(address:"10.0.0.5@malformed",certificateSHA256:pin))
        XCTAssertThrowsError(try Device(address:"169.254.0.2",certificateSHA256:pin))
        XCTAssertThrowsError(try Device(address:"172.16.0.2",certificateSHA256:pin,port:65536))
        XCTAssertThrowsError(try Device(address:"10.0.0.5",certificateSHA256:"unknown"))
        let legacy=try PropertyListSerialization.data(fromPropertyList:["address":"192.168.1.1","certificateSHA256":pin],format:.xml,options:0)
        XCTAssertEqual(try PropertyListDecoder().decode(Device.self,from:legacy),a)
    }
    func testDynamicRadioFields()throws {
        let t=try Telemetry(["modem":["operatorShort":"中国联通","ratCur":"5G SA","rsrp":-94,"sinr":14.3,"mccmnc":"46001","registered":true,"signalBars":4,"iccid":"NEVER_SHOW"],"system":["unreadSms":5],"wifi":["key":"private"]])
        XCTAssertEqual(t.carrier,"中国联通");XCTAssertEqual(t.rsrp,"-94 dBm")
        XCTAssertEqual(t.sinr,"14.3 dB");XCTAssertEqual(t.mccmnc,"46001");XCTAssertEqual(t.unread,5)
        XCTAssertFalse(String(describing:t).contains("NEVER_SHOW"))
        XCTAssertFalse(String(describing:t).contains("private"))
        let blank=try Telemetry(["modem":["registered":false,"rsrp":-1]])
        XCTAssertNil(blank.carrier);XCTAssertNil(blank.rsrp);XCTAssertNil(blank.unread)
        XCTAssertNil(IMSDetails().registered);XCTAssertNil(IMSDetails().enabled)
        let wifi=IMSDetails(["imsRegistered":"1","imsEnabled":true,"imsApn":"ims.sample","speechDaemonRunning":true])
        XCTAssertTrue(wifi.registered==true && wifi.enabled==true)
        XCTAssertEqual(wifi.apn,"ims.sample")
    }
    func testIMSChangesAreExplicit()throws {
        XCTAssertEqual(try IMSSetting.enabled(false).fields()["enabled"] as? Bool,false)
        let apn=try IMSSetting.apn("voice.ims").fields()
        XCTAssertEqual(apn["resetRadio"] as? Bool,false)
        XCTAssertEqual(apn["subAction"] as? String,"ims_apn")
        XCTAssertThrowsError(try IMSSetting.apn("value example").fields())
        XCTAssertThrowsError(try IMSSetting.apn("").fields())
    }
    func testSMSSegmentsAndText()throws {
        let sample=String(repeating:"你",count:70)
        let a=try XCTUnwrap(SMSDraft(to:"+1 415 555 0155",body:sample))
        XCTAssertEqual(a.content,sample)
        XCTAssertEqual(a.segments,1)
        XCTAssertEqual(SMSDraft(to:"5550100",body:sample+"好")?.segments,2)
        XCTAssertEqual(SMSDraft(to:"5550100",body:String(repeating:"界",count:670))?.segments,10)
        XCTAssertNil(SMSDraft(to:"5550100",body:String(repeating:"界",count:671)))
        XCTAssertNil(SMSDraft(to:"5550100",body:String(repeating:"界",count:66)+"🐨abcd"))
        XCTAssertNil(SMSDraft(to:"*123#",body:"foo"))
        XCTAssertEqual(try SMSAction.send(a).fields()["phone"] as? String,"+14155550155")
        let inbox=try SMSItem.list(["messages":[["id":4,"type":"received","text":"第一行\n第二行","phone":"5550101","read":false],["id":5,"type":"sent","text":"ok","phone":"5550101"]]])
        XCTAssertEqual(inbox.count,2)
        XCTAssertEqual(inbox.first?.body,"第一行\n第二行")
        XCTAssertFalse(inbox[0].read)
        XCTAssertTrue(inbox[1].read)
        XCTAssertTrue(try SMSItem.list(["messages":[String:Any]()]).isEmpty)
    }
}
