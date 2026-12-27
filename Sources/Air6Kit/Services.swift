import Foundation
import Security

public struct DeviceProfile: Codable, Equatable, Sendable,Identifiable {
    public var name:String
    public let device:Device
    public var id:String {device.identity}
    public init(name:String,device:Device) {
        let nick=String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(36))
        self.name=nick.isEmpty ? device.endpoint:nick
        self.device=device
    }
}

private func text(_ any:Any?,limit:Int=100)->String? {
    let t=(any as? String ?? (any as? NSNumber)?.stringValue ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
    if ["","--","-","unknown","null","n/a","undefined"].contains(t.lowercased()){return nil}
    return String(t.prefix(limit))
}
private func bool(_ v:Any?)->Bool? {
    switch text(v)?.lowercased(){
    case "true","1","on":return true
    case "false","0","off":return false
    default:return nil
    }
}

public struct IMSDetails:Equatable, Sendable {
    public let registered:Bool?, enabled:Bool?, speech:Bool?,pcm:Bool?
    public let apn:String?,mode:String?,registration:String?
    public init(_ values:[String:Any]=[:]){
        registered=bool(values["imsRegistered"]);enabled=bool(values["imsEnabled"])
        speech=bool(values["speechDaemonRunning"]);pcm=bool(values["speechOn"])
        apn=text(values["imsApn"]);mode=text(values["imsModeText"]);registration=text(values["imsStatusText"])
    }
    public var label:String {
        if enabled==false {return "IMS 已关闭"}
        if let registered {return registered ? "IMS 已注册":"IMS 未注册"}
        return "IMS 状态未知"
    }
}

public struct Telemetry:Equatable,Sendable {
    public let timestamp:Date
    public let carrier:String?,network:String?,registration:String?,mccmnc:String?,band:String?,sim:String?,dataAPN:String?,pdp:String?
    public let rsrp:String?,rsrq:String?,sinr:String?,bandwidth:String?,radio:Bool?,ready:Bool?,roaming:Bool?,attached:Bool?
    public let bars:Int?,unread:Int?
    public let version:String?,uptime:String?,slot:String?,chip:String?
    public init(_ root:[String:Any]) throws {
        guard let m=root["modem"] as? [String:Any],!m.isEmpty else {throw PhoneProblem.malformed}
        let s=root["system"] as? [String:Any] ?? [:]
        timestamp=Date()
        // Allowlist only. Never retain the raw telemetry, SIM identifiers, Wi-Fi or proxy credentials.
        carrier=text(m["operatorShort"]) ?? text(m["operator"])
        mccmnc=text(m["mccmnc"])
        network=text(m["ratCur"]) ?? text(m["badge"])
        registration=text(m["regStateText"])
        sim=text(m["simStatus"]);radio=bool(m["radioOn"]);ready=bool(m["simReady"])
        roaming=bool(m["roaming"]);attached=bool(m["registered"])
        dataAPN=text(m["apn"]);pdp=text(m["pdpType"])
        let attachedValue=bool(m["registered"])
        func reading(_ key:String,_ range:ClosedRange<Double>,_ unit:String) ->String? {
            guard let raw=text(m[key]),let x=Double(raw),range.contains(x),attachedValue != false else{return nil}
            return raw+" "+unit
        }
        rsrp=reading("rsrp",-160 ... -1,"dBm")
        rsrq=reading("rsrq",-45 ... 0,"dB")
        sinr=reading("sinr",-50 ... 80,"dB")
        bandwidth=reading("bwMhz",1 ... 640,"MHz")
        band=attachedValue==false ? nil : text(m["band"])
        bars=text(m["signalBars"]).flatMap(Int.init).map{min(5,max(0,$0))}
        unread=text(s["unreadSms"]).flatMap(Int.init).map{max(0,$0)}
        version=text(s["distro"]);slot=text(s["activeSlot"]);chip=text(s["soc"]);uptime=text(s["uptimeStr"])
    }
}

public struct SMSItem:Identifiable,Equatable,Sendable {
    public let id:Int
    public let phone:String
    public let body:String
    public let time:String?
    public let sent:Bool
    public var read:Bool
    public init?(raw:[String:Any]) {
        guard let id=Int(text(raw["id"]) ?? ""), id>0,let body=raw["text"] as? String else{return nil}
        self.id=id;self.phone=text(raw["phone"]) ?? "";self.body=body
        time=text(raw["timeStr"]);sent=text(raw["type"])=="sent"
        read=sent || bool(raw["read"])==true
    }
    public static func list(_ root:[String:Any])throws->[SMSItem] {
        guard let raw=root["messages"] else{throw PhoneProblem.malformed}
        if let empty=raw as? [String:Any],empty.isEmpty {return []}
        guard let entries=raw as? [[String:Any]] else{throw PhoneProblem.malformed}
        var unique=Set<Int>()
        let values=entries.compactMap(SMSItem.init(raw:)).filter{unique.insert($0.id).inserted}
        if !entries.isEmpty && values.isEmpty {throw PhoneProblem.malformed}
        return values
    }
}
public struct SMSDraft:Equatable,Sendable {
    public let recipient:String,content:String
    public let segments:Int
    public init?(to:String,body:String){
        guard let dest=Telephone.normalized(to),Telephone.comparable(dest).count>=3 else{return nil}
        let b=body.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !b.isEmpty,b.utf16.count<=670,!b.contains("\u{0000}") else{return nil}
        // The installed sender segments UCS-2/UTF-16 in 67-unit blocks.
        var split=false
        if b.utf16.count>70 {
            var i=0
            for scalar in b.unicodeScalars {
                if i%67==66 && scalar.utf16.count==2 {split=true;break}
                i+=scalar.utf16.count
            }
        }
        guard !split else{return nil}
        recipient=dest;content=b;segments=b.utf16.count<=70 ? 1:(b.utf16.count+66)/67
    }
}
public enum IMSSetting:Equatable,Sendable {
    case enabled(Bool), apn(String)
    public func fields()throws->[String:Any] {
        switch self {
        case .enabled(let flag):return ["action":"telephony_action","subAction":"ims_toggle","enabled":flag]
        case .apn(let value):
            guard value.utf8.count<=100,!value.isEmpty,value.utf8.allSatisfy({($0>=48 && $0<=57) || ($0>=65 && $0<=90) || ($0>=97 && $0<=122) || [45,46,95].contains($0)}) else{throw PhoneProblem.rejected}
            return ["action":"telephony_action","subAction":"ims_apn","apn":value,"resetRadio":false]
        }
    }
}
public enum SMSAction: Sendable {
    case send(SMSDraft),read(Int),readAll
    public func fields()throws->[String:Any]{
        switch self {
        case .send(let draft):return ["action":"sms_action","subAction":"send","phone":draft.recipient,"text":draft.content]
        case .read(let id):guard id>0 else{throw PhoneProblem.rejected};return ["action":"sms_action","subAction":"mark_read","id":id]
        case .readAll:return ["action":"sms_action","subAction":"mark_all_read"]
        }
    }
}
extension AirConnection {
    private func callService(_ token:String,path:String="air6-api",fields:[String:Any]?=nil,timeout:Double=14) async throws -> [String:Any] {
        let body=try fields.map{try JSONSerialization.data(withJSONObject:$0)}
        let r=try APIRequests(device).build(path,token:token,body:body,timeout:timeout)
        let (data,code)=try await fetch(r)
        let result=try Reply.json(data,code:code)
        guard result["ok"] as? Bool == true else{throw PhoneProblem.rejected}
        return result
    }
    public func telemetry(_ token:String)async throws->Telemetry {
        try Telemetry(await callService(token,path:"air6-api?action=telemetry"))
    }
    public func smsList(_ token:String,mode:MailboxMode = .manual)async throws->[SMSItem] {
        if mode == .readOnly {
            let result=try await callService(token,path:"air6-sms-snapshot",timeout:7)
            guard (result["readOnly"] as? Bool)==true else{throw PhoneProblem.malformed}
            return try SMSItem.list(result)
        }
        return try SMSItem.list(await callService(token,path:"air6-api?action=sms_list",timeout:32))
    }
    public func sms(_ action:SMSAction,token:String)async throws->Int {
        let result=try await callService(token,fields:action.fields(),timeout:88)
        return result["segments"] as? Int ?? 0
    }
    public func applyIMS(_ action:IMSSetting,token:String)async throws->CallState {
        let obj=try await callService(token,fields:action.fields(),timeout:20)
        return try Reply.status(obj)
    }
}

// Pair only when a user supplies a specific LAN address. Cancel TLS before sending
// the HTTP request. No cookies, password, bearer token or other profile is involved.
private final class PinReader:NSObject, URLSessionDelegate,@unchecked Sendable {
    let host:String
    let port:Int
    private let lock=NSLock()
    private var pin:String?
    var result:String? {lock.withLock{pin}}
    init(_ device:Device){host=device.address;port=device.port}
    func urlSession(_ session:URLSession,didReceive challenge:URLAuthenticationChallenge,
                    completionHandler:@escaping(URLSession.AuthChallengeDisposition,URLCredential?)->Void) {
        let p=challenge.protectionSpace
        if p.authenticationMethod==NSURLAuthenticationMethodServerTrust,p.host==host,p.port==port,
           let trust=p.serverTrust,let chain=SecTrustCopyCertificateChain(trust) as? [SecCertificate],
           let leaf=chain.first {
            lock.withLock{pin=Device.sha(SecCertificateCopyData(leaf) as Data)}
        }
        completionHandler(.cancelAuthenticationChallenge,nil)
    }
}

extension Device {
    public static func inspect(address:String,port:Int)async throws->String {
        let d=try Device(address:address,certificateSHA256:String(repeating:"0",count:64),port:port)
        let reader=PinReader(d),config=URLSessionConfiguration.ephemeral
        config.urlCredentialStorage=nil;config.httpCookieStorage=nil;config.urlCache=nil
        config.connectionProxyDictionary=["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0,"ProxyAutoConfigEnable":0,"ProxyAutoDiscoveryEnable":0]
        let session=URLSession(configuration:config,delegate:reader,delegateQueue:nil)
        defer{session.invalidateAndCancel()}
        guard let url=URL(string:"https://"+d.endpoint+"/") else {throw PhoneProblem.profile}
        var r=URLRequest(url:url,timeoutInterval:6);r.httpMethod="HEAD"
        _=try? await session.data(for:r)
        guard let result=reader.result else{throw PhoneProblem.network}
        return result
    }
}
