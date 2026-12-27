import Foundation
import AVFAudio
import os

/// One allocation per audio graph. Old nodes and callbacks can never access the replacement graph.
public final class AudioPorts: @unchecked Sendable {
    public let input:LiveAudioRing?
    public let output:LiveAudioRing
    public init(inputRate:Int?) throws {
        guard let play=LiveAudioRing(playback:true) else{throw PhoneProblem.media}
        output=play
        if let inputRate {
            guard let mic=LiveAudioRing(rate:inputRate,playback:false) else{throw PhoneProblem.media}
            input=mic
        }else {input=nil}
    }
    public func silence(){input?.enable(false);output.enable(false)}
}

/// Only aggregated counters leave the media queue. Times are local and are not mouth-to-ear delay.
public struct MediaHealth: Equatable, Sendable {
    public var sent=0,received=0,played=0,trimmed=0,starved=0,upDiscarded=0
    public var txOK=0,txErrors=0,rxRestarts=0,routeRestarts=0,txGapMS=0,rxGapMS=0
    public var txBatchMS=40,txQueueMS=0,rxQueueMS=0,rxTargetMS=40
    public var rttMS=0,p95MS=0
    public var input:Float=0,output:Float=0
    public var opus=false
    public var micFrames=0,downFrames=0,renderBlocks=0
    public var micNoSignal=false,downNoSignal=false,renderNoSignal=false
    public var event="",finished=false
    public var micError=false,routeSuspended=false
    public var lateUpload=false,lateDownload=false
    public init(){}
    public var droppedFrames:Int {(trimmed+319)/320}
}
/// A count of non-silent 20 ms windows. The threshold is -60 dBFS peak.
/// This is not voice recognition and no samples are stored between calls.
struct SignalBlocks {
    private var n=0,signal=false
    private(set) var count=0
    mutating func visit(_ samples:[Float]){
        for x in samples {
            if abs(x)>0.001 {signal=true}
            n+=1
            if n==320 {if signal {count+=1};n=0;signal=false}
        }
    }
}
private final class InputDrain {
    let ring:LiveAudioRing
    let buffer:AVAudioPCMBuffer
    let converter:InputResampler
    let frames:Int
    init(_ capture:LiveAudioRing) throws {
        ring=capture;frames=max(1,capture.rate/100)
        guard let fmt=AVAudioFormat(standardFormatWithSampleRate:Double(capture.rate),channels:1),
              let b=AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:AVAudioFrameCount(frames)) else{throw PhoneProblem.media}
        buffer=b
        converter=try InputResampler(fmt)
    }
    func next() throws -> [Float]? {
        guard ring.stats.queued>=frames,ring.pull(into:buffer,frames:frames)>0 else{return nil}
        return try converter.convert(buffer)
    }
}

/// All mutable media state is owned by 'queue'. Core Audio only sees AudioPorts.
/// The UI samples published values at 10 Hz; no receive or send operation waits on it.
public final class MediaPipe:@unchecked Sendable {
    private let queue=DispatchQueue(label:"local.koala.air6phone.pcm", qos:.userInteractive,autoreleaseFrequency:.workItem)
    private let diagnostics=Logger(subsystem:"local.koala.air6phone",category:"PCM")
    private let transport:VoiceTransport
    private let token:String
    private let publishLock=NSLock()
    private var published=MediaHealth(),health=MediaHealth()
    public var snapshot:MediaHealth {publishLock.withLock{published}}
    private var clock:DispatchSourceTimer?
    private var running=false,muted=false
    private var ports:AudioPorts?
    private var reader:InputDrain?
    private var uploader:StreamControl?,download:StreamControl?
    private var postNumber=0,downloadNumber=0,runID=0
    private var wholeBytes=0,priorRenderedSignal=0
    private var micLedger=SignalBlocks(),downLedger=SignalBlocks()
    private var decoder=DownlinkDecoder(limit:3200)
    private var packets=SpeechPackets()
    private var durations=[Int]()
    private var consecutiveDL=0,consecutiveUL=0
    private var priorPlays=0,priorUnder=0,priorDrops=0,priorCaptureDiscard=0
    private var upStart=0.0,downStart=0.0,streamBegan=0.0,lastTx=0.0,lastRx=0.0,firstRx=0.0,sessionStart=0.0
    private var nextUp=0.0,nextDown=0.0,nextMeter=0.0,nextStats=0.0,lastMic=0.0,lastOut=0.0
    private var inputLevel:Float=0,outputLevel:Float=0
    private var txError="",rxError=""
    private var terminal:PhoneProblem?
    private let fault:@Sendable (PhoneProblem)->Void
    private let logEnabled:Bool
    private var now:Double {ProcessInfo.processInfo.systemUptime}
    public init(transport:VoiceTransport,token:String,diagnosticsEnabled:Bool=true,failed:@escaping @Sendable (PhoneProblem)->Void) {
        self.transport=transport;self.token=token;fault=failed;logEnabled=diagnosticsEnabled
    }
    public func start(_ ports:AudioPorts,muted:Bool) throws {
        let drain=try ports.input.map{try InputDrain($0)}
        try queue.sync {
            guard !running && !health.finished else{throw PhoneProblem.busy}
            self.muted=muted
            self.ports=ports;reader=drain
            ports.input?.enable(!muted)
            running=true;sessionStart=now;upStart=sessionStart;downStart=sessionStart
            nextMeter=0;nextStats=sessionStart+1
            let timer=DispatchSource.makeTimerSource(flags:.strict,queue:queue)
            timer.schedule(deadline:.now(),repeating:.milliseconds(5),leeway:.milliseconds(1))
            timer.setEventHandler{[weak self] in self?.tick()}
            clock=timer
            timer.resume()
        }
    }
    private func cancelUpload() {
        postNumber+=1;uploader?.cancel();uploader=nil
        packets.clear();inputLevel=0
    }
    public func mute(_ state:Bool) {
        queue.sync {
            muted=state;ports?.input?.enable(!state)
            cancelUpload()
            // Audio retained in a rate-conversion filter cannot escape a mute boundary.
            if let input=ports?.input {reader=try? InputDrain(input)}
            upStart=now;lastMic=now;txError="";consecutiveUL=0
            update(now)
        }
    }
    private func detach() {
        if let p=ports {
            p.silence()
            let stats=p.output.stats
            priorRenderedSignal+=stats.renderedSignal
            priorPlays+=stats.rendered;priorUnder+=stats.underruns;priorDrops+=stats.trimmed
            if let c=p.input { priorCaptureDiscard+=c.stats.trimmed*16000/c.rate }
        }
        ports=nil;reader=nil;cancelUpload()
    }
    /// Route interruption detaches hardware while preserving the open downlink connection.
    public func interrupt() {
        queue.sync {
            guard running else{return}
            detach();health.routeSuspended=true;outputLevel=0
            update(now);emit("route-pause")
        }
    }
    public func attach(_ ports:AudioPorts) throws {
        let drain=try ports.input.map{try InputDrain($0)}
        try queue.sync {
            guard running,terminal==nil else{throw PhoneProblem.media}
            detach();self.ports=ports;reader=drain
            ports.input?.enable(!muted)
            upStart=now;lastMic=now;consecutiveUL=0;txError=""
            health.routeSuspended=false;health.micError=false;health.routeRestarts+=1
            update(now);emit("route-resume")
        }
    }
    @discardableResult public func stop()->MediaHealth {
        queue.sync {
            if running || !health.finished {
                running=false;runID+=1;downloadNumber+=1
                clock?.setEventHandler{};clock?.cancel();clock=nil
                download?.cancel();download=nil
                detach();health.finished=true
                health.lateDownload=false;health.lateUpload=false
                update(now);emit("end")
            }
            return health
        }
    }
    private func fail(_ p:PhoneProblem) {
        guard terminal==nil,running else{return}
        terminal=p
        detach()
        downloadNumber+=1;download?.cancel();download=nil
        update(now);emit("error");fault(p)
    }
    private func tick(){
        guard running,terminal==nil else{return}
        let t=now
        if !muted,let reader {
            do {
                for _ in 0..<8 {
                    guard let samples=try reader.next() else{break}
                    if samples.isEmpty {break}
                    micLedger.visit(samples)
                    inputLevel=max(inputLevel,PCM.level(samples));lastMic=t
                    packets.enqueue(PCM.encode(samples))
                }
                sendIfPossible(t)
            } catch {health.micError=true;fail(.media);return}
        }
        if download==nil,t>=nextDown { openDownload(t) }
        else if download != nil && !transport.validatingFallback && t-max(streamBegan,lastRx)>2.4 {
            // No audio received for over two seconds. A full local ring never takes this path.
            let lease=download
            ended(.timeout,identifier:downloadNumber)
            lease?.cancel()
        }
        if t>=nextMeter {update(t);nextMeter=t+0.09}
        if t>=nextStats {emit("tick");nextStats=t+1}
    }
    private func sendIfPossible(_ t:Double) {
        packets.streaming=transport.opus
        guard transport.uploadReady else{packets.discardUnsent();return}
        guard running,!muted,ports?.input != nil,uploader==nil,t>=nextUp,let pcm=packets.pop() else{return}
        postNumber+=1
        let id=postNumber,n=pcm.count/2
        do {
            uploader=try transport.upload(pcm,token:token,queue:queue){[weak self] failure in
                self?.posted(id,n,t,failure)
            }
        }catch { posted(id,n,t,error as? PhoneProblem ?? .network) }
    }
    private func posted(_ id:Int,_ n:Int,_ started:Double,_ error:PhoneProblem?) {
        guard running,postNumber==id,terminal==nil else{return}
        uploader=nil
        let t=now
        if let error {
            health.txErrors+=1;consecutiveUL+=1
            if error == .authentication || error == .certificate || error == .forbidden {fail(error);return}
            txError="上行正在恢复。"+friendly(error)
            // Discard, never replay old voice in a new HTTP request.
            nextUp=t+min(0.65,Double(consecutiveUL)*0.07);packets.clear()
            return
        }
        let ms=(t-started)*1000
        durations.append(Int(ms.rounded()));if durations.count>120 {durations.removeFirst()}
        packets.acknowledge(milliseconds:ms)
        health.rttMS=Int(ms.rounded())
        if lastTx>0 {health.txGapMS=max(health.txGapMS,Int((t-lastTx)*1000))}
        lastTx=t;health.sent+=n;health.txOK+=1;consecutiveUL=0;txError=""
        sendIfPossible(t)
    }
    private func openDownload(_ t:Double) {
        downloadNumber+=1;streamBegan=t;firstRx=0
        priorDrops+=decoder.skipped
        decoder=DownlinkDecoder(limit:3200)
        let id=downloadNumber
        do {
            download=try transport.download(token:token,queue:queue,block:{[weak self] chunk in
                self?.received(chunk,identifier:id)
            },done:{[weak self] problem in self?.ended(problem,identifier:id)})
        }catch {ended(error as? PhoneProblem ?? .network,identifier:id)}
    }
    private func ended(_ problem:PhoneProblem,identifier:Int) {
        guard running,terminal==nil,identifier==downloadNumber else{return}
        downloadNumber+=1;download=nil
        if problem == .ambiguous || problem == .authentication || problem == .certificate || problem == .forbidden {fail(problem);return}
        health.rxRestarts+=1;consecutiveDL+=1
        nextDown=now+[0.11,0.22,0.42,0.85,1.5][min(4,consecutiveDL-1)]
        rxError="下行重连中（\(health.rxRestarts)）。"+friendly(problem)
        update(now);emit("reconnect")
    }
    private func received(_ data:Data,identifier:Int){
        guard running,terminal==nil,identifier==downloadNumber else{return}
        let t=now
        if firstRx==0 {firstRx=t}
        if lastRx>0 {health.rxGapMS=max(health.rxGapMS,Int((t-lastRx)*1000))}
        lastRx=t
        if t-firstRx>1.5 {consecutiveDL=0}
        rxError=""
        wholeBytes+=data.count
        health.received=wholeBytes/2
        let samples=decoder.take(data)
        downLedger.visit(samples)
        if let ports,!samples.isEmpty {
            ports.output.write(samples)
            outputLevel=max(outputLevel,PCM.level(samples));lastOut=t
        }
    }
    private func update(_ t:Double) {
        let dst=ports?.output.stats,src=ports?.input?.stats
        health.played=priorPlays+(dst?.rendered ?? 0)
        health.micFrames=micLedger.count;health.downFrames=downLedger.count
        health.renderBlocks=priorRenderedSignal+(dst?.renderedSignal ?? 0)
        health.micNoSignal=running && src != nil && !muted && health.sent>=64000 && health.micFrames==0
        health.downNoSignal=running && health.received>=64000 && health.downFrames==0
        health.renderNoSignal=running && dst != nil && health.downFrames>=40 && health.played>=32000 && health.renderBlocks==0
        health.trimmed=priorDrops+decoder.skipped+(dst?.trimmed ?? 0)
        health.starved=priorUnder+(dst?.underruns ?? 0)
        health.upDiscarded=packets.discarded+priorCaptureDiscard+((src?.trimmed ?? 0)*16000/max(1,src?.rate ?? 1))
        if !health.finished && terminal==nil {health.opus=transport.opus;health.txBatchMS=packets.targetMS}
        health.txQueueMS=packets.queueMS+(src?.queueMS ?? 0)
        health.rxQueueMS=dst?.queueMS ?? 0;health.rxTargetMS=dst?.targetMS ?? 0
        if !durations.isEmpty {health.p95MS=durations.sorted()[Int(Double(durations.count-1)*0.95)]}
        health.input=(!muted && t-lastMic<0.28) ? inputLevel:0
        health.output=t-lastOut<0.28 ? outputLevel:0
        inputLevel*=0.35;outputLevel*=0.35
        health.event = !txError.isEmpty ? txError:rxError
        health.lateUpload=running && src != nil && !muted && t-max(lastTx,upStart)>1.3
        health.lateDownload=running && ports != nil && t-max(lastRx,downStart)>1.4
        publishLock.withLock {published=health}
    }
    private func emit(_ phase:String) {
        guard logEnabled else{return}
        let m=health
        // No addresses, credentials, call IDs, phone numbers or sample values.
        let line="pcm \(phase) elapsed=\(Int((now-sessionStart)*1000)) tx=\(m.sent) rx=\(m.received) played=\(m.played) ok=\(m.txOK) err=\(m.txErrors) packet=\(m.txBatchMS) rtt=\(m.rttMS) p95=\(m.p95MS) upq=\(m.txQueueMS) downq=\(m.rxQueueMS) dropIn=\(m.upDiscarded) dropOut=\(m.trimmed) under=\(m.starved) renew=\(m.rxRestarts) route=\(m.routeRestarts) txgap=\(m.txGapMS) rxgap=\(m.rxGapMS) micSig=\(m.micFrames) downSig=\(m.downFrames) renderSig=\(m.renderBlocks)"
        diagnostics.notice("\(line,privacy:.public)")
    }
    deinit {clock?.cancel();download?.cancel();uploader?.cancel()}
}
