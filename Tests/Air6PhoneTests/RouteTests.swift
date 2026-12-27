import Testing
import Air6Kit
@testable import Air6Phone

struct RouteTests {
    @Test func headsetNegotiation(){
        let mic=Route(id:"a",device:12,name:"test",hertz:24000,bluetooth:true)
        let out=Route(id:"b",device:21,name:"test",hertz:44100,bluetooth:true)
        let builtin=Route(id:"c",device:33,name:"test",hertz:48000,bluetooth:false)
        let bt=DuplexPlan(mic:mic,speaker:out,manual:false,requestProcessing:true)
        #expect(bt.processing && bt.bluetooth && bt.usesDefaultPair)
        #expect(bt.inputID==12 && bt.outputID==21)
        let split=DuplexPlan(mic:builtin,speaker:out,manual:true,requestProcessing:true)
        #expect(split.processing && !split.usesDefaultPair && split.inputID==33 && split.outputID==21)
        let normal=DuplexPlan(mic:builtin,speaker:builtin,manual:false,requestProcessing:true)
        #expect(normal.processing && normal.usesDefaultPair && normal.inputID==33 && normal.outputID==33)
        let routes=Routes(inputs:[mic,builtin],outputs:[out,builtin],defaultIn:12,defaultOut:21)
        #expect(DuplexPlan.isDefaultPair(routes,mic:routes.input("a"),speaker:routes.output("b")))
        #expect(!DuplexPlan.isDefaultPair(routes,mic:builtin,speaker:out))
        let off=DuplexPlan(mic:mic,speaker:out,manual:false,requestProcessing:false)
        #expect(!off.processing && off.inputID==12 && off.outputID==21)
        let unplugged=DuplexPlan(mic:mic,speaker:nil,manual:true,requestProcessing:true)
        #expect(!unplugged.processing && unplugged.outputID==nil)
        let listen=DuplexPlan(mic:nil,speaker:out,manual:false,requestProcessing:true)
        #expect(!listen.processing && listen.inputID==nil)
    }
}
