import Foundation
import Darwin
import os
import Air6Kit
import Air6AudioC

final class OpusCodec {
    let codec:OpaquePointer
    init?(){guard let c=a6_codec_new() else{return nil};codec=c}
    deinit{a6_codec_free(codec)}
    func encode(_ data:Data)->[UInt8]? {
        let n=data.count/640
        guard data.count%640==0,(1...5).contains(n) else{return nil}
        var packet=[UInt8](repeating:0,count:1+n*60)
        packet[0]=UInt8(n)
        let ok=packet.withUnsafeMutableBufferPointer { b in
            data.withUnsafeBytes { raw -> Bool in
                let p=raw.bindMemory(to:UInt8.self)
                for i in 0..<n {
                    if !a6_opus_send(codec,p.baseAddress!+i*640,b.baseAddress!+1+i*60){return false}
                };return true
            }
        }
        return ok ? packet:nil
    }
    func decode(_ packet:ArraySlice<UInt8>)->Data? {
        guard packet.count==60 else{return nil}
        var raw=Data(count:640)
        let ok=raw.withUnsafeMutableBytes{ dst in
            packet.withUnsafeBufferPointer{ p in a6_opus_recv(codec,p.baseAddress,dst.bindMemory(to:UInt8.self).baseAddress) }
        }
        return ok ? raw:nil
    }
}
private final class Lease:StreamControl,@unchecked Sendable {
    private let lock=NSLock()
    private var action:(()->Void)?
    init(_ action:@escaping ()->Void){self.action=action}
    func cancel(){
        let fn=lock.withLock {let x=action;action=nil;return x};fn?()
    }
}
/// A short lived, single-use experiment on the original, pinned device only.
/// No URL, command, executable or SSH argument ever comes from a phone number.
final class OpusLink:VoiceTransport,@unchecked Sendable {
    private let ordinary:AirConnection
    private let codec:OpusCodec
    private let ssh:Process
    private let log=Logger(subsystem:"local.koala.air6phone",category:"PCM")
    private var launching=true,ready=false,retired=false
    var opus:Bool {ready && !retired}
    var uploadReady:Bool {retired || (ready && !inFlight) || (inFlight && pending != nil)}
    private var write:FileHandle?,source:DispatchSourceRead?,timer:DispatchSourceTimer?
    private var receive:(@Sendable (Data)->Void)?
    private var completed:(@Sendable (PhoneProblem)->Void)?
    private var buffer=[UInt8]()
    private var pending:(@Sendable (PhoneProblem?)->Void)?
    private var started=0.0,postBegan=0.0,lastReceived=0.0
    private var now:Double{ProcessInfo.processInfo.systemUptime}
    private var inFlight=false
    init(_ api:AirConnection,codec:OpusCodec,process:Process){ordinary=api;self.codec=codec;ssh=process}
    static func eligible(_ marker:String,outgoing:String,now:Int)->String? {
        let fields=marker.split(separator:" ",omittingEmptySubsequences:false).map(String.init)
        guard fields.count==3,let end=Int(fields[0]),now<end,end<=now+900,
              fields[1].range(of:"^[0-9]{4}$",options:.regularExpression) != nil,
              let number=Telephone.normalized(outgoing),number.count>=7,number.hasSuffix(fields[1]),
              fields[2].count==64,fields[2].utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)})
              else{return nil}
        return fields[2]
    }
    static func forTrial(_ api:AirConnection,outgoing:String?)->VoiceTransport {
        let home=FileManager.default.homeDirectoryForCurrentUser
        let once=home.appendingPathComponent("Library/Application Support/Air6Phone/Trial/.opus-once")
        let pin=home.appendingPathComponent("Library/Application Support/Air6Phone/Trial/known_hosts")
        let key=home.appendingPathComponent(".ssh/air6phone_trial")
        guard let outgoing,api.device==SessionVault.original,api.device.port==443,
              let attrs=try? FileManager.default.attributesOfItem(atPath:once.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              attrs[.ownerAccountID] as? UInt32 == getuid(),attrs[.posixPermissions] as? Int == 0o600,
              let b=attrs[.size] as? Int,b<128,
              let text=try? String(contentsOf:once,encoding:.utf8),
              let h=eligible(text,outgoing:outgoing,now:Int(Date().timeIntervalSince1970)),
              FileManager.default.isReadableFile(atPath:pin.path),FileManager.default.isReadableFile(atPath:key.path),
              let codec=OpusCodec(),Darwin.unlink(once.path)==0 else{return api}
        let path="/tmp/koala-a6-"+String(h.prefix(16))+"/air6opus"
        let cmd="test -f \(path) && test ! -L \(path) && test \"$(sha256sum \(path) | cut -d' ' -f1)\" = '\(h)' && test -e /var/run/air6_voice_active.flag && grep -q '^closed' /proc/asound/card0/pcm6c/sub0/status && grep -q '^closed' /proc/asound/card0/pcm2p/sub0/status && exec \(path) --live"
        let options=["BatchMode=yes","PasswordAuthentication=no","PreferredAuthentications=publickey","IdentitiesOnly=yes","IdentityAgent=none","ControlPath=none","StrictHostKeyChecking=yes","UpdateHostKeys=no","ClearAllForwardings=yes","HostKeyAlgorithms=ssh-ed25519","ConnectionAttempts=1","UserKnownHostsFile="+pin.path,"GlobalKnownHostsFile=/dev/null","ConnectTimeout=2","ServerAliveInterval=2","ServerAliveCountMax=1","LogLevel=ERROR"]
        let p=Process()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/ssh")
        p.arguments=["-F","/dev/null","-T"]+options.flatMap{["-o",$0]}+["-i",key.path,"root@"+api.device.address,cmd]
        return OpusLink(api,codec:codec,process:p)
    }
    func download(token:String,queue:DispatchQueue,block:@escaping @Sendable (Data)->Void,
                  done:@escaping @Sendable (PhoneProblem)->Void) throws -> StreamControl {
        guard launching else{return try ordinary.download(token:token,queue:queue,block:block,done:done)}
        launching=false
        let ip=Pipe(),op=Pipe()
        ssh.standardInput=ip;ssh.standardOutput=op;ssh.standardError=FileHandle.nullDevice
        do {try ssh.run()} catch {
            retired=true;log.notice("opus fallback launch")
            return try ordinary.download(token:token,queue:queue,block:block,done:done)
        }
        started=now
        let reader=op.fileHandleForReading,writer=ip.fileHandleForWriting
        write=writer
        let fd=reader.fileDescriptor
        _=fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1)
        _=fcntl(writer.fileDescriptor,F_SETFL,O_NONBLOCK)
        _=fcntl(fd,F_SETFL,O_NONBLOCK)
        let s=DispatchSource.makeReadSource(fileDescriptor:fd,queue:queue)
        s.setEventHandler{[weak self] in self?.readPipe(fd)}
        s.setCancelHandler{try? reader.close()}
        source=s;receive=block;completed=done
        let t=DispatchSource.makeTimerSource(queue:queue)
        t.schedule(deadline:.now()+0.2,repeating:0.2)
        t.setEventHandler{[weak self] in self?.watchdog()}
        timer=t;t.resume();s.resume()
        log.notice("opus start")
        return Lease{[weak self] in self?.finish(fallback:false)}
    }
    func upload(_ data:Data,token:String,queue:DispatchQueue,
                done:@escaping @Sendable (PhoneProblem?)->Void) throws -> StreamControl {
        guard !retired else{return try ordinary.upload(data,token:token,queue:queue,done:done)}
        guard ready,!inFlight,let frame=codec.encode(data),send(frame) else{
            finish(fallback:true);throw PhoneProblem.media
        }
        inFlight=true;pending=done;postBegan=now
        // The acknowledgement must still be consumed after a mute or a route change.
        return Lease{[weak self] in self?.pending=nil}
    }
    private func send(_ frame:[UInt8])->Bool {
        guard let write else{return false}
        return frame.withUnsafeBytes {Darwin.write(write.fileDescriptor,$0.baseAddress,$0.count)==$0.count}
    }
    private func watchdog(){
        guard !retired else{return}
        if !ready {if now-started>1.7 {finish(fallback:true)};return}
        if now-lastReceived>0.95 || (inFlight && now-postBegan>0.85) || !send([0]) {finish(fallback:true)}
    }
    private func readPipe(_ fd:Int32){
        guard !retired else{return}
        var temp=[UInt8](repeating:0,count:4096)
        let n=temp.withUnsafeMutableBytes{Darwin.read(fd,$0.baseAddress,$0.count)}
        if n<0 && (errno==EAGAIN || errno==EINTR){return}
        guard n>0 else{finish(fallback:true);return}
        buffer.append(contentsOf:temp.prefix(n))
        while !buffer.isEmpty && !retired {
            switch buffer[0] {
            case 82 where !ready:
                ready=true;lastReceived=now;buffer.removeFirst()
                log.notice("opus active")
            case 68 where ready:
                guard buffer.count>=61 else{return}
                guard let audio=codec.decode(buffer[1..<61]) else{finish(fallback:true);return}
                buffer.removeFirst(61);lastReceived=now;receive?(audio)
            case 65 where ready && inFlight:
                buffer.removeFirst();inFlight=false;let callback=pending;pending=nil;callback?(nil)
            case 88 where ready:buffer.removeFirst();log.notice("opus xrun")
            case 76 where ready:buffer.removeFirst();log.notice("opus discarded")
            default:finish(fallback:true);return
            }
        }
    }
    private func finish(fallback:Bool) {
        guard !retired else{return}
        retired=true
        timer?.cancel();timer=nil;source?.cancel();source=nil
        try? write?.close();write=nil
        if ssh.isRunning {ssh.terminate()}
        let post=pending,end=completed
        receive=nil;pending=nil;completed=nil;buffer.removeAll()
        if fallback {
            log.notice("opus fallback")
            post?(.media);end?(.media)
        }else{log.notice("opus end")}
    }
    deinit{finish(fallback:false)}
}
