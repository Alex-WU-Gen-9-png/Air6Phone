import Foundation
import CryptoKit
import Security

/// A device is paired at build time, using only the public certificate fingerprint.
public struct Device: Codable, Equatable, Sendable {
    public let address: String
    public let port:Int
    public var endpoint:String {port==443 ? address:address+":"+String(port)}
    public var identity:String {Self.sha(Data((endpoint+"|"+certificateSHA256).utf8))}
    static func sha(_ data:Data)->String {SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
    enum CodingKeys:String,CodingKey{case address,port,certificateSHA256}
    public init(from decoder:Decoder) throws {
        let values=try decoder.container(keyedBy:CodingKeys.self)
        try self.init(address:values.decode(String.self,forKey:.address),certificateSHA256:values.decode(String.self,forKey:.certificateSHA256),port:values.decodeIfPresent(Int.self,forKey:.port) ?? 443)
    }
    public let certificateSHA256: String
    public init(address: String, certificateSHA256: String, port:Int=443) throws {
        let pieces=address.split(separator:".",omittingEmptySubsequences:false)
        let parts=pieces.compactMap { UInt8($0) }
        guard (1...65535).contains(port),parts.count==4, pieces.count==4, parts.map({String($0)}).joined(separator:".")==address,
              parts[0]==10 || (parts[0]==192 && parts[1]==168) || (parts[0]==172 && (16...31).contains(parts[1])),
              certificateSHA256.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else {throw PhoneProblem.profile}
        self.port=port;self.address=address; self.certificateSHA256=certificateSHA256
    }
    public static func load(_ url: URL) throws -> Device {
        let d=try PropertyListDecoder().decode(Self.self,from:Data(contentsOf:url))
        return d
    }
    public func matches(_ der:Data) -> Bool {
        SHA256.hash(data:der).map{String(format:"%02x",$0)}.joined() == certificateSHA256
    }
}

public enum VoiceDirection: String { case dl, ul, stop }
public struct APIRequests {
    let device: Device
    public init(_ device:Device) { self.device=device }
    func build(_ path:String, token:String?=nil, body:Data?=nil, type:String="application/json",timeout:Double=7) throws -> URLRequest {
        guard let url=URL(string:"https://\(device.endpoint)/cgi-bin/"+path) else {throw PhoneProblem.profile}
        var r=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:timeout)
        r.httpShouldHandleCookies=false
        r.httpMethod = body == nil ? "GET":"POST"
        r.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        r.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        if let token {
            guard Self.valid(token) else { throw PhoneProblem.missingToken }
            r.setValue(token,forHTTPHeaderField:"X-Air6-Session")
            // Stock uHTTPd forwards cookies to CGI even when a custom header is not exported.
            r.setValue("air6_sid="+token,forHTTPHeaderField:"Cookie")
        }
        if let body {
            r.httpBody=body
            r.setValue(type, forHTTPHeaderField:"Content-Type")
        }
        return r
    }
    public static func valid(_ token:String) -> Bool {
        token.utf8.count == 64 && token.utf8.allSatisfy{ (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }
    }
    public func status(token:String?) throws -> URLRequest {
        try build("air6-api?action=telephony_status",token:token,timeout:4)
    }
    public func sessionCheck(token:String) throws -> URLRequest {
        try build("air6-api?action=auth_status",token:token,timeout:5)
    }
    public func login(_ password:String) throws -> URLRequest {
        try build("air6-api",body:JSONSerialization.data(withJSONObject:["action":"auth_login","password":password]))
    }
    public func action(_ command:PhoneCommand, token:String) throws -> URLRequest {
        var fields:[String:Any]=try command.payload()
        if case .volume(let n)=command {fields["volume"]=n}
        return try build("air6-api",token:token,body:JSONSerialization.data(withJSONObject:fields),timeout:12)
    }
    public func logout(token:String) throws -> URLRequest {
        try build("air6-api",token:token,body:JSONSerialization.data(withJSONObject:["action":"auth_logout"]),timeout:3)
    }
    public func audio(_ dir:VoiceDirection,token:String,pcm:Data?=nil) throws -> URLRequest {
        // This version recognizes &dir=ul and &dir=stop. Keep the SID out of the URL.
        let path="air6-voice-stream?_t=\(UInt64(Date().timeIntervalSince1970*1000))&dir=\(dir.rawValue)"
        switch dir {
        case .dl: return try build(path,token:token,timeout:6)
        case .ul:
            guard let pcm,pcm.count>0,pcm.count%2==0,pcm.count<=6400 else { throw PhoneProblem.media }
            return try build(path,token:token,body:pcm,type:"application/octet-stream",timeout:2)
        case .stop: return try build(path,token:token,body:Data(),type:"application/octet-stream",timeout:3)
        }
    }
}

public enum Reply {
    public static func check(_ code:Int, login:Bool=false) throws {
        switch code {
        case 200..<300:return
        case 401:throw login ? PhoneProblem.credentials : PhoneProblem.authentication
        case 403:throw login ? PhoneProblem.credentials : PhoneProblem.forbidden
        default:throw PhoneProblem.request(code)
        }
    }
    public static func json(_ data:Data,code:Int,login:Bool=false) throws -> [String:Any] {
        if login && code==401, data.count<8192,let body=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
           let reason=body["error"] as? String, reason.contains("秒"),let n=reason.range(of:"[0-9]+",options:.regularExpression),let delay=Int(reason[n]) {
            throw PhoneProblem.cooling(delay)
        }
        try check(code,login:login)
        guard data.count < 2_000_000,let v=try? JSONSerialization.jsonObject(with:data) as? [String:Any] else {
            throw PhoneProblem.malformed
        }
        if v["authRequired"] as? Bool == true { throw login ? PhoneProblem.credentials : PhoneProblem.authentication }
        if v["ok"] as? Bool == false { throw login ? PhoneProblem.credentials : PhoneProblem.rejected }
        return v
    }
    public static func status(_ dict:[String:Any]) throws -> CallState {
        guard let tele=dict["telephony"] as? [String:Any] else {throw PhoneProblem.malformed}
        return try CallState.decode(tele)
    }
}

private class TrustDelegate: NSObject,URLSessionTaskDelegate,@unchecked Sendable {
    let device:Device
    private let lock=NSLock()
    private var invalid=false
    var failed:Bool {lock.withLock{invalid}}
    init(_ device:Device) {self.device=device}
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let s=challenge.protectionSpace
        guard s.authenticationMethod==NSURLAuthenticationMethodServerTrust, s.host==device.address, s.port==device.port,
              let trust=s.serverTrust,let chain=SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf=chain.first,device.matches(SecCertificateCopyData(leaf) as Data),
              SecTrustSetPolicies(trust,SecPolicyCreateBasicX509())==errSecSuccess,
              SecTrustSetAnchorCertificates(trust,[leaf] as CFArray)==errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust,true)==errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust,false)==errSecSuccess,SecTrustEvaluateWithError(trust,nil) else {
            lock.withLock{invalid=true}
            completionHandler(.cancelAuthenticationChallenge,nil);return
        }
        completionHandler(.useCredential,URLCredential(trust:trust))
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void) { completionHandler(nil) }
    func mapped(_ error:Error) -> Error {
        if failed {return PhoneProblem.certificate}
        if let p=error as? PhoneProblem {return p}
        if error is CancellationError || (error as? URLError)?.code == .cancelled {return CancellationError()}
        switch (error as? URLError)?.code {
        case .notConnectedToInternet,.dataNotAllowed,.cannotFindHost:return PhoneProblem.networkPermission
        case .timedOut:return PhoneProblem.timeout
        case .serverCertificateUntrusted,.serverCertificateHasBadDate,.serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid,.secureConnectionFailed:return PhoneProblem.certificate
        default:return PhoneProblem.network
        }
    }
    static func configuration() -> URLSessionConfiguration {
        let c=URLSessionConfiguration.ephemeral
        c.urlCredentialStorage=nil; c.httpCookieStorage=nil;c.httpShouldSetCookies=false;c.urlCache=nil
        c.connectionProxyDictionary = ["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0,"ProxyAutoConfigEnable":0,"ProxyAutoDiscoveryEnable":0]
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity=false;c.httpMaximumConnectionsPerHost=5;c.timeoutIntervalForResource=24*3600
        return c
    }
}

public protocol StreamControl: AnyObject, Sendable {func cancel()}
extension URLSessionTask: StreamControl {}

/// Data and completion callbacks are serialized on the supplied non-UI dispatch queue.
public extension VoiceTransport {
    var validatingFallback:Bool {false}
    var opus:Bool {false}
    var uploadReady:Bool {true}
}
public protocol VoiceTransport: AnyObject,Sendable {
    var validatingFallback:Bool {get}
    var opus:Bool {get}
    var uploadReady:Bool {get}
    func download(token:String,queue:DispatchQueue,block:@escaping @Sendable (Data)->Void,
                  done:@escaping @Sendable (PhoneProblem)->Void) throws -> StreamControl
    func upload(_ data:Data,token:String,queue:DispatchQueue,
                done:@escaping @Sendable (PhoneProblem?)->Void) throws -> StreamControl
}

private final class DownloadDelegate:TrustDelegate,URLSessionDataDelegate,@unchecked Sendable {
    let block:@Sendable (Data)->Void
    let done:@Sendable (PhoneProblem)->Void
    private var rejected:PhoneProblem?
    init(device:Device, block:@escaping @Sendable (Data)->Void,done:@escaping @Sendable (PhoneProblem)->Void) {
        self.block=block;self.done=done;super.init(device)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,
                    completionHandler:@escaping(URLSession.ResponseDisposition)->Void) {
        do {
            guard let r=response as? HTTPURLResponse else { throw PhoneProblem.media }
            try Reply.check(r.statusCode)
            guard r.statusCode==200,["application/octet-stream","audio/pcm","audio/raw"].contains(r.mimeType ?? "") else {throw PhoneProblem.media}
            completionHandler(.allow)
        } catch {rejected=error as? PhoneProblem ?? .media;completionHandler(.cancel)}
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
        // A burst is drained into an overwrite-capable PCM ring. Never cancel on local pressure.
        if !data.isEmpty && rejected==nil {block(data)}
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        let problem=rejected ?? error.flatMap{mapped($0) as? PhoneProblem} ?? .media
        done(problem)
        session.finishTasksAndInvalidate()
    }
}

public final class AirConnection: @unchecked Sendable {
    private let pin: TrustDelegate
    private let req: APIRequests
    private let session: URLSession
    public let device:Device
    public init(_ device:Device) {
        self.device=device;req=APIRequests(device)
        pin=TrustDelegate(device)
        session=URLSession(configuration:TrustDelegate.configuration(),delegate:pin,delegateQueue:nil)
    }
    deinit {session.invalidateAndCancel()}
    func fetch(_ request:URLRequest) async throws -> (Data,Int) {
        do {
            try Task.checkCancellation()
            let (data,response)=try await session.data(for:request)
            guard let http=response as? HTTPURLResponse else {throw PhoneProblem.malformed}
            return (data,http.statusCode)
        } catch {throw pin.mapped(error)}
    }
    public func probe() async throws -> Int {
        let (_,code)=try await fetch(req.status(token:nil))
        guard code==401 || code==200 else { throw PhoneProblem.request(code) }
        return code
    }
    public func signIn(_ password:String) async throws -> String {
        let (data,code)=try await fetch(req.login(password))
        let body=try Reply.json(data,code:code,login:true)
        guard body["ok"] as? Bool == true,let token=body["sessionToken"] as? String,APIRequests.valid(token) else { throw PhoneProblem.missingToken }
        return token
    }
    public func recognized(_ token:String) async throws -> Bool {
        let (data,code)=try await fetch(req.sessionCheck(token:token))
        let obj=try Reply.json(data,code:code)
        guard let result=obj["authenticated"] as? Bool else{throw PhoneProblem.malformed}
        return result
    }
    public func confirm(_ token:String) async throws -> Bool {
        if try await recognized(token) {return true}
        try await Task.sleep(for:.milliseconds(440))
        return try await recognized(token)
    }
    public func signOut(_ token:String) async {
        _ = try? await fetch(req.logout(token:token))
    }
    public func status(_ token:String) async throws -> CallState {
        let (data,code)=try await fetch(req.status(token:token))
        return try Reply.status(Reply.json(data,code:code))
    }
    public func send(_ command:PhoneCommand,token:String) async throws -> CallState? {
        let (data,code)=try await fetch(req.action(command,token:token))
        let obj=try Reply.json(data,code:code)
        guard obj["ok"] as? Bool==true else { throw PhoneProblem.rejected }
        return try? Reply.status(obj)
    }
    public func stopAudio(_ token:String) async {
        _ = try? await fetch(req.audio(.stop,token:token))
    }
}

extension AirConnection:VoiceTransport {
    public func download(token:String,queue:DispatchQueue,block:@escaping @Sendable (Data)->Void,
                         done:@escaping @Sendable (PhoneProblem)->Void) throws -> StreamControl {
        var request=try req.audio(.dl,token:token)
        request.networkServiceType = .responsiveAV
        let delegate=DownloadDelegate(device:device,block:block,done:done)
        let operations=OperationQueue()
        operations.qualityOfService = .userInitiated
        operations.maxConcurrentOperationCount=1
        operations.underlyingQueue=queue
        let transport=URLSession(configuration:TrustDelegate.configuration(),delegate:delegate,delegateQueue:operations)
        let task=transport.dataTask(with:request)
        task.priority=URLSessionTask.highPriority;task.resume()
        return task
    }
    public func upload(_ data:Data,token:String,queue:DispatchQueue,
                       done:@escaping @Sendable (PhoneProblem?)->Void) throws -> StreamControl {
        var request=try req.audio(.ul,token:token,pcm:data)
        request.networkServiceType = .responsiveAV
        let task=session.dataTask(with:request){[pin] _,response,error in
            let problem:PhoneProblem?
            if let error {problem=pin.mapped(error) as? PhoneProblem ?? .network}
            else if let code=(response as? HTTPURLResponse)?.statusCode {
                switch code {
                case 204:problem=nil
                case 401:problem = .authentication
                case 403:problem = .forbidden
                default:problem = .request(code)
                }
            }else{problem = .media}
            queue.async{done(problem)}
        }
        task.priority=URLSessionTask.highPriority;task.resume()
        return task
    }
}
