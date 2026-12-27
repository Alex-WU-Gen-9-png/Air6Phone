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

// Audio callbacks never wait for the UI or network. Copy before the tap returns.
private final class CapturePipe: @unchecked Sendable {
    private let convert:InputResampler
    private let q=DispatchQueue(label:"air6.microphone",qos:.userInitiated)
    private let room=DispatchSemaphore(value:4)
    private let accept: @Sendable ([Float]?) -> Void
    init(format:AVAudioFormat, accept:@escaping @Sendable ([Float]?)->Void) throws {
        convert=try InputResampler(format);self.accept=accept
    }
    func push(_ buffer:AVAudioPCMBuffer) {
        guard buffer.frameLength>0,room.wait(timeout:.now()) == .success else {return}
        guard let copy=AVAudioPCMBuffer(pcmFormat:buffer.format,frameCapacity:buffer.frameLength) else{room.signal();return}
        copy.frameLength=buffer.frameLength
        let src=UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating:buffer.audioBufferList))
        let dst=UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard src.count==dst.count else{room.signal();return}
        for i in src.indices {
            guard let p=src[i].mData,let out=dst[i].mData else{room.signal();return}
            memcpy(out,p,min(Int(src[i].mDataByteSize),Int(dst[i].mDataByteSize)))
        }
        q.async { [self] in
            defer {room.signal()}
            do { let samples=try convert.convert(copy);if !samples.isEmpty{accept(samples)} }
            catch { accept(nil) }
        }
    }
}

@MainActor final class AudioHardware {
    private var engine=AVAudioEngine()
    private var inputEngine:AVAudioEngine?
    private var inputID:AudioDeviceID?
    private var outputID:AudioDeviceID?
    private var player=AVAudioPlayerNode()
    private var tap=false
    private var queued=0
    private var epoch=0
    private(set) var voiceProcessing=false
    private(set) var inputEnabled=false
    var gain:Float=0.86 { didSet {player.volume=listening ? gain:0} }
    var listening=true { didSet { player.volume=listening ? gain:0 } }
    var running:Bool {engine.isRunning && (inputEngine?.isRunning ?? true)}
    func stillBound() -> Bool {
        if let id=outputID,engine.outputNode.auAudioUnit.deviceID != id {return false}
        if let id=inputID,(inputEngine ?? engine).inputNode.auAudioUnit.deviceID != id {return false}
        return running
    }
    func start(mic:Bool, monitorOnly:Bool, processing:Bool, input:String, output:String, sink:@escaping @Sendable ([Float]?)->Void) throws {
        stop()
        let routes=Routes.current()
        let pickedIn=routes.input(input),pickedOut=routes.output(output)
        guard (!mic || pickedIn != nil),monitorOnly || pickedOut != nil else{throw PhoneProblem.media}
        let separate = (mic && !input.isEmpty) || (!monitorOnly && !output.isEmpty)
        let useProcess = processing && !separate && !monitorOnly
        inputID = mic && separate ? pickedIn?.device : nil
        outputID = !monitorOnly && separate ? pickedOut?.device : nil
        do {try configure(mic:mic,monitorOnly:monitorOnly,processing:useProcess,sink:sink)}
        catch {
            stop()
            guard useProcess && mic else{throw error}
            do {try configure(mic:mic,monitorOnly:monitorOnly,processing:false,sink:sink)}
            catch {stop();throw error}
        }
    }
    static func route(_ node:AVAudioIONode,to id:AudioDeviceID) throws {
        let unit=node.auAudioUnit
        try unit.setDeviceID(id)
        guard unit.deviceID==id else{throw PhoneProblem.media}
    }
    private func configure(mic:Bool,monitorOnly:Bool,processing:Bool,sink:@escaping @Sendable ([Float]?)->Void) throws {
        engine=AVAudioEngine()
        player=AVAudioPlayerNode()
        if mic && processing && !monitorOnly {
            try engine.inputNode.setVoiceProcessingEnabled(true)
            voiceProcessing=engine.inputNode.isVoiceProcessingEnabled
        }
        if !monitorOnly {
            if let id=outputID {try Self.route(engine.outputNode,to:id)}
            let out=engine.outputNode.outputFormat(forBus:0)
            guard out.sampleRate>0 && out.channelCount>0 else{throw PhoneProblem.media}
            engine.attach(player)
            engine.connect(player,to:engine.mainMixerNode,format:PCM.format)
            player.volume=listening ? gain:0
        }
        if mic {
            if inputID != nil && !monitorOnly { inputEngine=AVAudioEngine() }
            let node=(inputEngine ?? engine).inputNode
            if let id=inputID {try Self.route(node,to:id)}
            let format=node.outputFormat(forBus:0)
            guard format.sampleRate>0,format.channelCount>0 else {throw PhoneProblem.media}
            let pipe=try CapturePipe(format:format,accept:sink)
            node.installTap(onBus:0,bufferSize:AVAudioFrameCount(max(256,format.sampleRate*0.02)),format:nil) { b,_ in pipe.push(b) }
            tap=true
        }
        engine.prepare();try engine.start()
        if let inputEngine {inputEngine.prepare();try inputEngine.start()}
        if let id=outputID,engine.outputNode.auAudioUnit.deviceID != id {throw PhoneProblem.media}
        if let id=inputID,(inputEngine ?? engine).inputNode.auAudioUnit.deviceID != id {throw PhoneProblem.media}
        if !monitorOnly {player.play()}
        inputEnabled=mic
    }
    @discardableResult func play(_ samples:[Float])->Bool {
        guard engine.isRunning,player.isPlaying, queued<15,let buffer=PCM.makeBuffer(samples) else{return false}
        queued += 1
        let stamp=epoch
        player.scheduleBuffer(buffer,completionCallbackType:.dataPlayedBack){[weak self] _ in
            Task { @MainActor in
                guard let self, self.epoch==stamp else{return}
                self.queued=max(0,self.queued-1)
            }
        }
        return true
    }
    func stop() {
        epoch += 1
        if tap {(inputEngine ?? engine).inputNode.removeTap(onBus:0);tap=false}
        if let inputEngine {inputEngine.stop();self.inputEngine=nil}
        inputID=nil;outputID=nil
        if player.isPlaying {player.stop()}
        if engine.isRunning {engine.stop()}
        if voiceProcessing {try? engine.inputNode.setVoiceProcessingEnabled(false)}
        queued=0;voiceProcessing=false;inputEnabled=false
    }
}
