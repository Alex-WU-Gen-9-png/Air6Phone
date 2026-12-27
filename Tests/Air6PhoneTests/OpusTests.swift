import Air6Kit
import Foundation
import Testing
@testable import Air6Phone

struct OpusTests {
    @Test func restrictedMarker(){
        let digest=String(repeating:"b",count:64)
        let marker="1220 0123 "+digest
        #expect(OpusLink.eligible(marker,outgoing:"5550123",now:1000)==digest)
        #expect(OpusLink.eligible(marker,outgoing:"5550123",now:1220)==nil)
        #expect(OpusLink.eligible(marker,outgoing:"5550124",now:1000)==nil)
        #expect(OpusLink.eligible(marker,outgoing:"5550123",now:1)==nil)
        #expect(OpusLink.eligible(marker+";",outgoing:"5550123",now:1000)==nil)
        #expect(OpusLink.eligible("1220 0123 "+String(repeating:"/",count:64),outgoing:"5550123",now:1000)==nil)
    }
    @Test func boundedPackets() throws {
        var s=SpeechPackets()
        s.streaming=true;s.enqueue(Data(repeating:0,count:640))
        #expect(s.pop()?.count==640)
        s.enqueue(Data(repeating:0,count:3200));s.discardUnsent()
        #expect(s.discarded==1600)
        s.streaming=false;s.enqueue(Data(repeating:0,count:640))
        #expect(s.pop()==nil)
        guard ProcessInfo.processInfo.environment["AIR6_OPUS_TRIAL"]=="1" else{return}
        let c=try #require(OpusCodec())
        #expect(c.encode(Data())==nil)
        #expect(c.encode(Data(repeating:0,count:640*6))==nil)
        #expect(c.decode(ArraySlice([1,2,3]))==nil)
        for count in [1,2,5] {
            let sound=(0..<count*320).map{Float(sin(0.042*Double($0))*0.34)}
            let encoded=try #require(c.encode(PCM.encode(sound)))
            #expect(encoded.count==1+count*60)
            for index in 0..<count {
                let start=1+index*60
                let bytes=try #require(c.decode(encoded[start..<(start+60)]))
                #expect(bytes.count==640)
                #expect(bytes.contains(where:{$0 != 0}))
            }
        }
    }
    @Test func failedBridgeReturnsToHTTPS() async throws {
        guard ProcessInfo.processInfo.environment["AIR6_OPUS_TRIAL"]=="1" else{return}
        let c=try #require(OpusCodec())
        let device=try Device(address:"192.168.1.1",certificateSHA256:String(repeating:"0",count:64))
        let dead=Process()
        dead.executableURL=URL(fileURLWithPath:"/usr/bin/true")
        let link=OpusLink(AirConnection(device),codec:c,process:dead)
        let q=DispatchQueue(label:"opus.test")
        let lease=try q.sync {try link.download(token:"",queue:q,block:{_ in Issue.record("Unexpected PCM")},done:{ problem in
            #expect(problem == .media)
        })}
        try await Task.sleep(for:.milliseconds(550))
        q.sync {#expect(!link.opus);#expect(link.uploadReady);lease.cancel()}
    }
}
