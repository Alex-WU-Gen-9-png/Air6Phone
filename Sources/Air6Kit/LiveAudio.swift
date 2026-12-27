import Foundation
import AVFAudio
import Air6AudioC

/// Single-producer / single-consumer queue. Nodes retain this object for the whole render lifetime.
/// The Core Audio closures only access the C allocation. They do not dispatch to the main thread.
public final class LiveAudioRing: @unchecked Sendable {
    private let ring:OpaquePointer
    public let rate:Int
    private let playback:Bool
    public init?(rate:Int=16000,playback:Bool) {
        guard (8000...384000).contains(rate),let p=a6_new(UInt32(rate),playback) else{return nil}
        ring=p;self.rate=rate;self.playback=playback
    }
    deinit { a6_free(ring) }
    public struct Snapshot:Sendable {
        public let samples:Int,trimmed:Int,underruns:Int,rendered:Int,zeroFill:Int,queued:Int,prime:Int
        public let rate:Int
        public let renderedSignal:Int
        public var queueMS:Int {queued*1000/rate}
        public var targetMS:Int {prime*1000/rate}
    }
    public var stats:Snapshot {
        let v=a6_counters(ring)
        return .init(samples:Int(v.produced),trimmed:Int(v.dropped),underruns:Int(v.starvation),
                     rendered:Int(v.rendered),zeroFill:Int(v.silent),queued:Int(v.queued),prime:Int(v.prime),rate:rate,renderedSignal:Int(v.renderedSignal))
    }
    public func flush(){a6_flush(ring)}
    public func enable(_ flag:Bool){a6_enable(ring,flag)}
    public func volume(_ gain:Float){a6_gain(ring,gain)}
    public func write(_ samples:[Float]){
        guard !samples.isEmpty else{return}
        samples.withUnsafeBufferPointer{a6_write(ring,$0.baseAddress,UInt32($0.count),1)}
    }
    public func pull(into buffer:AVAudioPCMBuffer,frames:Int)->Int {
        guard !playback, frames>0, frames<=buffer.frameCapacity,let p=buffer.floatChannelData?[0] else{return 0}
        let n=a6_read(ring,p,UInt32(frames))
        buffer.frameLength=n;return Int(n)
    }
    public func makeSource()->AVAudioSourceNode {
        precondition(playback && rate==Int(PCM.rate))
        return AVAudioSourceNode(format:PCM.format) { [self] isSilent,_,frames,output in
            let silent=a6_render(ring,output,frames)
            isSilent.pointee=ObjCBool(silent)
            return 0
        }
    }
    public func makeSink()->AVAudioSinkNode {
        precondition(!playback)
        return AVAudioSinkNode { [self] _,frames,input in
            a6_capture(ring,input,frames)
            return 0
        }
    }
    // This uses the exact same pull code as the live source node.
    public func renderForTest(_ n:Int)->[Float] {
        precondition(playback && n>0)
        var result=[Float](repeating:0,count:n)
        _=result.withUnsafeMutableBufferPointer{a6_play(ring,$0.baseAddress,UInt32(n))}
        return result
    }
}

/// Carries one unmatched byte across arbitrary TCP boundaries. No unbounded chunk queue.
public struct DownlinkDecoder {
    private var odd:UInt8?
    private let maxSamples:Int
    public private(set) var skipped=0
    public init(limit:Int=1920){maxSamples=min(3200,max(320,limit))}
    public mutating func take(_ bytes:Data)->[Float] {
        if bytes.isEmpty{return []}
        let first=odd
        let offset=first==nil ? 0:1
        let whole=(bytes.count+offset)/2
        odd=(bytes.count+offset)%2==0 ? nil:bytes.last
        guard whole>0 else{return []}
        let start=max(0,whole-maxSamples)
        skipped+=start
        return bytes.withUnsafeBytes{ raw -> [Float] in
            var samples=[Float]();samples.reserveCapacity(whole-start)
            for i in start..<whole {
                let word:UInt16
                if i==0,let f=first {word=UInt16(f) | (UInt16(raw[0])<<8)}
                else {word=UInt16(littleEndian:raw.loadUnaligned(fromByteOffset:2*i-offset,as:UInt16.self))}
                samples.append(Float(Int16(bitPattern:word))/32768)
            }
            return samples
        }
    }
}

/// Keep the POST sequence ordered. The next request carries at most 100 ms of fresh PCM.
/// 40 ms is normal. Adapt to a slow local HTTP server without creating extra parallel POSTs.
public struct SpeechPackets {
    private var staging=Data()
    public private(set) var discarded=0
    private var smoothed=28.0
    public var streaming=false
    public var targetMS:Int {streaming ? 20:(smoothed>64 ? 80:(smoothed>39 ? 60:40))}
    public var queueMS:Int {staging.count/32}
    public init(){}
    public mutating func acknowledge(milliseconds:Double){
        smoothed=0.85*smoothed+0.15*min(160,max(0,milliseconds))
    }
    public mutating func enqueue(_ data:Data){
        guard !data.isEmpty && data.count%2==0 else{return}
        staging.append(data)
        if staging.count>3200 {
            let bytes=((staging.count-3200+639)/640)*640
            discarded+=bytes/2
            staging=Data(staging.dropFirst(bytes))
        }
    }
    public mutating func pop()->Data? {
        guard staging.count >= targetMS*32 else{return nil}
        let count=staging.count/640*640
        let data=Data(staging.prefix(count));staging=Data(staging.dropFirst(count))
        return data
    }
    public mutating func clear(){staging=Data()}
    public mutating func discardUnsent(){discarded+=staging.count/2;clear()}
}
