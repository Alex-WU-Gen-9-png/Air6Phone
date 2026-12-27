import Foundation
import Testing
import Air6Kit
@testable import Air6Phone

/// Optional integration check on the already staged test helper. It only ever
/// passes --loop and feeds a generated signal, never a real audio input.
struct OpusDeviceTests {
    final class Stats:@unchecked Sendable {
        var rx=0,acks=0,errors=0,ends=0,nonzero=0
        var rtts=[Int]()
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["A6_LOOP_SHA"] != nil))
    func generatedDeviceLoop() async throws {
        let digest=try #require(ProcessInfo.processInfo.environment["A6_LOOP_SHA"])
        try #require(digest.count==64 && digest.utf8.allSatisfy{(48...57).contains($0)||(97...102).contains($0)})
        let pairing=try #require(ProcessInfo.processInfo.environment["A6_LOOP_DEVICE"])
        let device=try Device.load(URL(fileURLWithPath:pairing))
        let home=FileManager.default.homeDirectoryForCurrentUser
        let key=home.appendingPathComponent(".ssh/air6phone_trial")
        let pin=home.appendingPathComponent("Library/Application Support/Air6Phone/Trial/known_hosts")
        let path="/tmp/koala-a6-"+String(digest.prefix(16))+"/air6opus"
        let cmd="test ! -e /var/run/air6_voice_active.flag && test -f \(path) && test ! -L \(path) && test \"$(sha256sum \(path) | cut -d' ' -f1)\" = '\(digest)' && exec \(path) --loop"
        let options=["BatchMode=yes","PasswordAuthentication=no","PreferredAuthentications=publickey","IdentitiesOnly=yes","IdentityAgent=none","ControlPath=none","StrictHostKeyChecking=yes","UpdateHostKeys=no","ClearAllForwardings=yes","HostKeyAlgorithms=ssh-ed25519","ConnectionAttempts=1","UserKnownHostsFile="+pin.path,"GlobalKnownHostsFile=/dev/null","ConnectTimeout=2","ServerAliveInterval=2","ServerAliveCountMax=1","LogLevel=ERROR"]
        let p=Process()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/ssh")
        p.arguments=["-F","/dev/null","-T"]+options.flatMap{["-o",$0]}+["-i",key.path,"root@"+device.address,cmd]
        let q=DispatchQueue(label:"opus.synthetic.traffic",qos:.userInteractive)
        let link=OpusLink(AirConnection(device),codec:try #require(OpusCodec()),process:p)
        let count=Stats()
        let d=try q.sync {try link.download(token:"",queue:q,block:{pcm in
            if pcm.count==640 { count.rx+=1 }
            if pcm.contains(where:{$0 != 0}) {count.nonzero+=1}
        },done:{ _ in count.ends+=1 })}
        defer{q.sync{d.cancel()}}
        for _ in 0..<100 {
            if q.sync(execute:{link.opus || count.ends>0}){break}
            try await Task.sleep(for:.milliseconds(20))
        }
        try #require(q.sync{link.opus})
        let epoch=ProcessInfo.processInfo.systemUptime
        var tx=0
        while tx<300 {
            let t=ProcessInfo.processInfo.systemUptime
            try #require(t-epoch<10)
            let next=min(300,Int((t-epoch)*50)+1)
            if next<=tx {
                try await Task.sleep(for:.milliseconds(1));continue
            }
            let n=min(5,next-tx)
            let f=(0..<320*n).map{Float(sin(0.157*Double($0+320*tx))*0.12)}
            let bytes=PCM.encode(f)
            let sent=try q.sync { () throws -> Bool in
                try #require(link.opus)
                guard count.acks==tx else{return false}
                let stamp=ProcessInfo.processInfo.systemUptime
                _=try link.upload(bytes,token:"",queue:q,done:{ e in
                    if e != nil{count.errors+=1}
                    count.acks+=n
                    count.rtts.append(Int((ProcessInfo.processInfo.systemUptime-stamp)*1000))
                })
                return true
            }
            if sent {tx+=n}else{try await Task.sleep(for:.milliseconds(2))}
        }
        for _ in 0..<50 {
            if q.sync(execute:{count.acks==300}){break}
            try await Task.sleep(for:.milliseconds(10))
        }
        q.sync {
            let r=count.rtts.sorted()
            if !r.isEmpty {print("generated PCM frames",count.rx,"acknowledged",count.acks,"batches",r.count,"p50 p95 max ms",r[r.count/2],r[r.count*95/100],r.last!)}
            #expect(count.rx==300)
            #expect(count.acks==300)
            #expect(count.nonzero>=298)
            #expect(count.errors==0)
            #expect(count.ends==0)
            #expect(link.opus)
        }
    }
}
