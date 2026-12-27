import Foundation
import Air6Kit
import Testing
@testable import Air6Phone

/// A synthetic child intentionally splits an Opus frame and closes the pipe
/// after a successful acknowledgement. No device, network or microphone.
struct OpusStreamTests {
    final class Counts:@unchecked Sendable {var frames=0,acks=0,ends=0}
    @Test func splitFrameAndDisconnect() async throws {
        guard ProcessInfo.processInfo.environment["AIR6_OPUS_TRIAL"]=="1" else{return}
        let c=try #require(OpusCodec())
        let p=Process()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
        p.arguments=["-IB","-c","""
import os,sys,time
os.write(1,b'R')
while True:
 n=os.read(0,1)
 if not n:sys.exit(1)
 if n!=bytes([0]):break
if n!=bytes([2]):sys.exit(2)
b=sys.stdin.buffer.read(120)
if len(b)!=120:sys.exit(3)
os.write(1,b'D'+b[:33])
time.sleep(.014)
os.write(1,b[33:60]+b'D'+b[60:]+b'A')
"""]
        let q=DispatchQueue(label:"opus.disconnect")
        let device=try Device(address:"192.168.1.1",certificateSHA256:String(repeating:"0",count:64))
        let link=OpusLink(AirConnection(device),codec:c,process:p)
        let count=Counts()
        let d=try q.sync {try link.download(token:"",queue:q,block:{ pcm in
            #expect(pcm.count==640)
            count.frames+=1
        },done:{ problem in
            #expect(problem == .media)
            count.ends+=1
        })}
        defer{q.sync{d.cancel()}}
        for _ in 0..<60 {
            if q.sync(execute:{link.opus}){break}
            try await Task.sleep(for:.milliseconds(20))
        }
        if !q.sync(execute:{link.opus}){
            print("loopback process state",p.isRunning,p.isRunning ? -1:p.terminationStatus,q.sync{count.ends},q.sync{link.uploadReady})
        }
        try #require(q.sync{link.opus})
        let tone=PCM.encode((0..<640).map{Float(sin(0.174*Double($0))*0.2)})
        let u=try q.sync {try link.upload(tone,token:"",queue:q,done:{ failure in
            #expect(failure==nil)
            count.acks+=1
        })}
        defer{q.sync{u.cancel()}}
        for _ in 0..<60 {
            if q.sync(execute:{count.ends>0}){break}
            try await Task.sleep(for:.milliseconds(20))
        }
        q.sync {
            #expect(count.frames==2)
            #expect(count.acks==1)
            #expect(count.ends==1)
            #expect(link.uploadReady)
            #expect(!link.opus)
        }
    }
}
