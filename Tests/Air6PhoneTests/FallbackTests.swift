import Foundation
import Testing
import Air6Kit
@testable import Air6Phone

struct FallbackTests {
    @Test func privacyAndIdentity() throws {
        let home=FileManager.default.homeDirectoryForCurrentUser
        for name in ["/external",".ssh/../bad","x\\q","bad%h","bad\"q","key\npin","a//b"] {
            #expect(OpusAccess.resolve(name,home:home)==nil)
        }
        let pin=try #require(OpusAccess.resolve("Library/Application Support/Air6Phone/Trial/known_hosts",home:home))
        let access=OpusAccess(key:home.appendingPathComponent("k"),pin:pin)
        let api=try Device(address:"192.168.1.1",certificateSHA256:String(repeating:"0",count:64))
        let args=try #require(access.process(device:api,command:"true").arguments)
        #expect(args.contains("UserKnownHostsFile=\""+pin.path+"\""))
        #expect(args.contains("StrictHostKeyChecking=yes") && args.contains("IdentityAgent=none"))
        var phone=Demo()
        try phone.apply(.dial("5550123"));phone.advance(0)
        let id=try #require(phone.state.active?.id)
        #expect(OpusLink.sameCall(phone.state,number:"5550123",lineID:id))
        #expect(!OpusLink.sameCall(phone.state,number:"5550124",lineID:id))
        #expect(!OpusLink.sameCall(phone.state,number:"5550123",lineID:"other"))
        phone.ring()
        #expect(!OpusLink.sameCall(phone.state,number:"5550123",lineID:id))
        #expect(!OpusLink.sameCall(Demo().state,number:"5550123",lineID:id))
    }
    final class Result:@unchecked Sendable {var cause:PhoneProblem?}
    @Test(arguments:[true,false]) func shutdownGate(verified:Bool) async throws {
        guard ProcessInfo.processInfo.environment["AIR6_OPUS_TRIAL"]=="1" else{return}
        let codec=try #require(OpusCodec())
        let device=try Device(address:"192.168.1.1",certificateSHA256:String(repeating:"0",count:64))
        let p=Process()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/printf");p.arguments=["R"]
        let link=OpusLink(AirConnection(device),codec:codec,process:p,verify:{verified})
        let result=Result(),q=DispatchQueue(label:"air6.verify")
        let d=try q.sync{try link.download(token:"",queue:q,block:{_ in Issue.record("Unexpected audio")},
            done:{problem in result.cause=problem})}
        defer{q.sync{d.cancel()}}
        for _ in 0..<120 {
            if q.sync(execute:{result.cause != nil}){break}
            try await Task.sleep(for:.milliseconds(15))
        }
        q.sync {
            #expect(result.cause == (verified ? .media : .ambiguous))
            #expect(link.uploadReady==verified)
            #expect(!link.opus && !link.validatingFallback)
        }
    }
}
