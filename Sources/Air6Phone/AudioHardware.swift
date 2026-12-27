import AVFoundation
import Air6Kit
import CoreAudio
import Foundation

struct Route: Identifiable, Equatable {
    let id:String
    let device:AudioDeviceID
    let name:String
    let hertz:Int
    var detail:String {hertz>0 ? "\(name) · \(String(format:"%g",Double(hertz)/1000)) kHz" : name}
}
struct Routes: Equatable {
    var inputs:[Route]=[],outputs:[Route]=[]
    var defaultIn:AudioDeviceID=0,defaultOut:AudioDeviceID=0
    private static func query(_ obj:AudioObjectID,_ key:AudioObjectPropertySelector, _ scope:AudioObjectPropertyScope=kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector:key,mScope:scope,mElement:kAudioObjectPropertyElementMain)
    }
    static func current() -> Routes {
        let system=AudioObjectID(kAudioObjectSystemObject)
        func scalar<T>(_ obj:AudioObjectID,_ key:AudioObjectPropertySelector,_ initial:T)->T {
            var v=initial,addr=query(obj,key),size=UInt32(MemoryLayout<T>.size)
            let ok=withUnsafeMutablePointer(to:&v){AudioObjectGetPropertyData(obj,&addr,0,nil,&size,$0)}
            return ok == noErr ? v : initial
        }
        func string(_ id:AudioDeviceID,_ key:AudioObjectPropertySelector)->String? {
            var s:Unmanaged<CFString>?,a=query(id,key),n=UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id,&a,0,nil,&n,&s)==noErr else{return nil}
            return s?.takeRetainedValue() as String?
        }
        func hasChannels(_ id:AudioDeviceID,_ scope:AudioObjectPropertyScope)->Bool {
            var n:UInt32=0,p=query(id,kAudioDevicePropertyStreamConfiguration,scope)
            guard AudioObjectGetPropertyDataSize(id,&p,0,nil,&n)==noErr,n>0 else{return false}
            let data=UnsafeMutableRawPointer.allocate(byteCount:Int(n),alignment:MemoryLayout<AudioBufferList>.alignment)
            defer{data.deallocate()}
            guard AudioObjectGetPropertyData(id,&p,0,nil,&n,data)==noErr else{return false}
            let list=UnsafeMutableAudioBufferListPointer(data.assumingMemoryBound(to:AudioBufferList.self))
            return list.contains{$0.mNumberChannels>0}
        }
        var result=Routes()
        result.defaultIn=scalar(system,kAudioHardwarePropertyDefaultInputDevice,UInt32(0))
        result.defaultOut=scalar(system,kAudioHardwarePropertyDefaultOutputDevice,UInt32(0))
        var p=query(system,kAudioHardwarePropertyDevices),n:UInt32=0
        guard AudioObjectGetPropertyDataSize(system,&p,0,nil,&n)==noErr,n>0 else{return result}
        var ids=[AudioDeviceID](repeating:0,count:Int(n)/MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system,&p,0,nil,&n,&ids)==noErr else{return result}
        for id in ids where id != 0 {
            guard scalar(id,kAudioDevicePropertyDeviceIsAlive,UInt32(0)) != 0,
                  let uid=string(id,kAudioDevicePropertyDeviceUID),let name=string(id,kAudioObjectPropertyName),
                  !uid.hasPrefix("VPAUAggregate"), !name.hasPrefix("VPAUAggregate") else{continue}
            let raw=scalar(id,kAudioDevicePropertyNominalSampleRate,Double(0))
            let device=Route(id:uid,device:id,name:name,hertz:raw>0 && raw<2_000_000 ? Int(raw):0)
            if hasChannels(id,kAudioDevicePropertyScopeInput){result.inputs.append(device)}
            if hasChannels(id,kAudioDevicePropertyScopeOutput){result.outputs.append(device)}
        }
        return result
    }
    func input(_ uid:String)->Route? { inputs.first{uid.isEmpty ? $0.device == defaultIn : $0.id==uid} }
    func output(_ uid:String)->Route? { outputs.first{uid.isEmpty ? $0.device == defaultOut : $0.id==uid} }
}

final class RouteWatch {
    private var items:[(AudioObjectPropertyAddress,AudioObjectPropertyListenerBlock)]=[]
    private let system=AudioObjectID(kAudioObjectSystemObject)
    init(onChange:@escaping @Sendable ()->Void) {
        for sel in [kAudioHardwarePropertyDevices,kAudioHardwarePropertyDefaultInputDevice,kAudioHardwarePropertyDefaultOutputDevice] {
            var addr=AudioObjectPropertyAddress(mSelector:sel,mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
            let action:AudioObjectPropertyListenerBlock={_,_ in onChange()}
            if AudioObjectAddPropertyListenerBlock(system,&addr,.main,action)==noErr { items.append((addr,action)) }
        }
    }
    deinit {
        for (p,fn) in items {
            var addr=p
            AudioObjectRemovePropertyListenerBlock(system,&addr,.main,fn)
        }
    }
}

@MainActor final class AudioHardware {
    private var engine:AVAudioEngine?
    private var inputEngine:AVAudioEngine?
    private var player:AVAudioPlayerNode?
    private var activePorts:AudioPorts?
    private var boundIn:AudioDeviceID?, boundOut:AudioDeviceID?
    private(set) var voiceProcessing=false
    private(set) var inputEnabled=false
    var gain:Float=0.86 {didSet{applyGain()}}
    var listening=true {didSet{applyGain()}}
    private func applyGain(){
        let g:Float=listening ? gain:0
        activePorts?.output.volume(g)
        player?.volume=g
    }
    var running:Bool {engine?.isRunning==true && (inputEngine?.isRunning ?? true)}
    func stillBound() -> Bool {
        guard let engine, running else{return false}
        if let id=boundOut,engine.outputNode.auAudioUnit.deviceID != id {return false}
        if let id=boundIn,(inputEngine ?? engine).inputNode.auAudioUnit.deviceID != id{return false}
        return true
    }
    static func route(_ node:AVAudioIONode,to id:AudioDeviceID) throws {
        let unit=node.auAudioUnit
        if unit.deviceID != id {try unit.setDeviceID(id)}
        guard unit.deviceID==id else{throw PhoneProblem.media}
    }
    /// Engine creation and route selection go through the main actor. The network,
    /// render and capture paths have no dependencies on this actor.
    func start(mic:Bool, monitorOnly:Bool=false, processing:Bool, input:String, output:String) throws -> AudioPorts {
        stop()
        let list=Routes.current()
        let pickedIn=list.input(input),pickedOut=list.output(output)
        guard (!mic || pickedIn != nil),monitorOnly || pickedOut != nil else {throw PhoneProblem.media}
        let manual=(mic && !input.isEmpty) || (!monitorOnly && !output.isEmpty)
        let vpio=processing && !manual && !monitorOnly && mic
        let inID=(mic && manual) ? pickedIn?.device:nil
        let outID=(!monitorOnly && manual) ? pickedOut?.device:nil
        do {return try graph(mic:mic,monitorOnly:monitorOnly,processing:vpio,inputID:inID,outputID:outID)}
        catch {
            stop()
            guard vpio else{throw error}
            do {return try graph(mic:mic,monitorOnly:monitorOnly,processing:false,inputID:nil,outputID:nil)}
            catch {stop();throw error}
        }
    }
    private func graph(mic:Bool,monitorOnly:Bool,processing:Bool,inputID:AudioDeviceID?,outputID:AudioDeviceID?) throws -> AudioPorts {
        let playback=AVAudioEngine()
        engine=playback
        boundIn=inputID;boundOut=outputID
        if let id=outputID {try Self.route(playback.outputNode,to:id)}
        if processing {
            try playback.inputNode.setVoiceProcessingEnabled(true)
            voiceProcessing=playback.inputNode.isVoiceProcessingEnabled
        }
        if !monitorOnly {
            let out=playback.outputNode.outputFormat(forBus:0)
            guard out.sampleRate>0,out.channelCount>0 else{throw PhoneProblem.media}
        }
        if inputID != nil && !monitorOnly {inputEngine=AVAudioEngine()}
        let capture=inputEngine ?? playback
        var sourceFormat:AVAudioFormat?
        if mic {
            let node=capture.inputNode
            if let id=inputID {try Self.route(node,to:id)}
            let fmt=node.outputFormat(forBus:0)
            guard fmt.sampleRate.isFinite,fmt.sampleRate>=8000,fmt.sampleRate<=384000,
                  fmt.channelCount>0,fmt.commonFormat == .pcmFormatFloat32 else {throw PhoneProblem.media}
            sourceFormat=fmt
        }
        let ports=try AudioPorts(inputRate:sourceFormat.map{Int($0.sampleRate.rounded())})
        activePorts=ports;applyGain()
        if !monitorOnly {
            let source=ports.output.makeSource()
            playback.attach(source)
            playback.connect(source,to:playback.mainMixerNode,format:PCM.format)
        }
        if let sourceFormat,let entry=ports.input {
            let sink=entry.makeSink()
            capture.attach(sink)
            capture.connect(capture.inputNode,to:sink,format:sourceFormat)
        }
        playback.prepare();try playback.start()
        if let inputEngine {inputEngine.prepare();try inputEngine.start()}
        guard stillBound() else{throw PhoneProblem.media}
        inputEnabled=mic
        return ports
    }
    func tone(_ samples:[Float],output:String) throws {
        stop()
        guard let selected=Routes.current().output(output),let b=PCM.makeBuffer(samples) else{throw PhoneProblem.media}
        let e=AVAudioEngine()
        engine=e
        if !output.isEmpty {boundOut=selected.device;try Self.route(e.outputNode,to:selected.device)}
        let p=AVAudioPlayerNode()
        player=p;e.attach(p);e.connect(p,to:e.mainMixerNode,format:PCM.format)
        applyGain();e.prepare();try e.start()
        guard stillBound() else {throw PhoneProblem.media}
        p.scheduleBuffer(b);p.play()
    }
    func stop() {
        activePorts?.silence()
        if let player,player.isPlaying{player.stop()}
        if let inputEngine,inputEngine.isRunning {inputEngine.stop()}
        if let engine,engine.isRunning {engine.stop()}
        if voiceProcessing {try? engine?.inputNode.setVoiceProcessingEnabled(false)}
        activePorts=nil;engine=nil;inputEngine=nil;player=nil
        boundIn=nil;boundOut=nil;voiceProcessing=false;inputEnabled=false
    }
}
