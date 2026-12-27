import Foundation

/// Fictional NANP 555-01xx numbers. This implementation has no transport or microphone.
public struct Demo {
    public private(set) var lines=[Line]()
    public private(set) var recent=[Recent(id:"a",number:"+1 415 555 0148",incoming:true,failed:false,time:"10:26"),
                                       Recent(id:"b",number:"+1 415 555 0133",incoming:false,failed:false,time:"09:58"),
                                       Recent(id:"c",number:"+1 415 555 0171",incoming:true,failed:true,time:"昨天 17:30")]
    private var next=1
    private var volume=5
    public init() {}
    private func revise(_ line:Line,_ state:Int,group:Bool=false)->Line {
        let labels=["通话中","通话保持","拨号中","对方振铃中","来电振铃","呼叫等待"]
        return Line(id:line.id,number:line.number,direction:line.direction,label:labels[state],code:state,multiparty:group)
    }
    public var state:CallState {
        .init(ims:true,speechReady:true,speechOn:lines.contains{$0.established || $0.outgoing},
              volume:volume,incoming:lines.contains{$0.waiting || $0.ringing},lines:lines,recent:recent)
    }
    private mutating func insert(_ number:String,dir:String,code:Int) {
        let l=Line(id:String(next),number:number,direction:dir,label:"",code:code)
        next+=1;lines.append(revise(l,code))
    }
    public mutating func ring() {
        if state.idle {insert("+1 415 555 0148",dir:"MT",code:4)}
        else if state.single && state.active != nil {insert("+1 415 555 0171",dir:"MT",code:5)}
    }
    public mutating func advance(_ target:Int) {
        lines=lines.map{$0.outgoing ? revise($0,target):$0}
    }
    public mutating func apply(_ command:PhoneCommand) throws {
        guard command.permits(old:state,fresh:state) else{throw PhoneProblem.ambiguous}
        _=try command.payload()
        switch command {
        case .dial(let n),.add(let n): insert(n,dir:"MO",code:2)
        case .answer,.answerWaiting:lines=lines.map{revise($0,($0.ringing || $0.waiting) ? 0:1)}
        case .swap:lines=lines.map{revise($0,$0.isHeld ? 0:1)}
        case .merge:lines=lines.map{revise($0,0,group:true)}
        case .end,.endAll,.endForeground:
            let ending=lines.filter{command != .endForeground || !$0.isHeld}
            for item in ending {
                recent.insert(Recent(id:UUID().uuidString,number:item.number,incoming:item.direction=="MT",failed:!item.established && !item.isHeld,time:"刚刚"),at:0)
            }
            lines=lines.filter{!ending.contains($0)}.map{revise($0,0)}
        case .volume(let n):volume=n
        case .digit,.enableSpeech,.unmuteUp,.unmuteDown:break
        }
    }
}
