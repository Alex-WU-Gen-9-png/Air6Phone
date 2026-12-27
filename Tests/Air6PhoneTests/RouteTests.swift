import Testing
import Air6Kit
@testable import Air6Phone

struct RouteTests {
    @Test func headsetNegotiation(){
        let mic=Route(id:"a",device:12,name:"test",hertz:24000,bluetooth:true)
        let out=Route(id:"b",device:21,name:"test",hertz:44100,bluetooth:true)
        let builtin=Route(id:"c",device:33,name:"test",hertz:48000,bluetooth:false)
        let bt=DuplexPlan(mic:mic,speaker:out,manual:false,requestProcessing:true)
        #expect(!bt.processing && bt.bluetooth)
        #expect(bt.inputID==12 && bt.outputID==21)
        let split=DuplexPlan(mic:builtin,speaker:out,manual:true,requestProcessing:true)
        #expect(!split.processing && split.inputID==33 && split.outputID==21)
        let normal=DuplexPlan(mic:builtin,speaker:builtin,manual:false,requestProcessing:true)
        #expect(normal.processing && normal.inputID==nil && normal.outputID==nil)
        let listen=DuplexPlan(mic:nil,speaker:out,manual:false,requestProcessing:true)
        #expect(!listen.processing && listen.inputID==nil)
    }
}
