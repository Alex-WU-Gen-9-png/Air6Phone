import Foundation
import AVFAudio
import Accelerate

public enum PCM {
    public static let rate:Double = 16000
    public static let samplesPerFrame = 320
    public static var format: AVAudioFormat { AVAudioFormat(standardFormatWithSampleRate:rate,channels:1)! }
    public static func encode(_ samples:[Float]) -> Data {
        let words=samples.map { sample -> Int16 in
            let safe = sample.isFinite ? min(1,max(-1,sample)) : 0
            return Int16((safe * (safe<0 ? 32768:32767)).rounded()).littleEndian
        }
        return words.withUnsafeBytes{Data($0)}
    }
    public static func decode(_ bytes:Data) -> [Float] {
        bytes.withUnsafeBytes { raw in
            (0..<(raw.count/2)).map {
                Float(Int16(littleEndian:raw.loadUnaligned(fromByteOffset:$0*2,as:Int16.self)))/32768
            }
        }
    }
    public static func level(_ samples:[Float]) -> Float {
        guard !samples.isEmpty else {return 0}
        let rms=vDSP.rootMeanSquare(samples)
        guard rms.isFinite, rms>0.00025 else {return 0}
        return max(0,min(1,(20*log10(rms)+64)/59))
    }
    public static func makeBuffer(_ samples:[Float]) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, let b=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(samples.count)),let p=b.floatChannelData?[0] else{return nil}
        p.update(from:samples,count:samples.count)
        b.frameLength=AVAudioFrameCount(samples.count)
        return b
    }
}

/// Preserve sample and 20 ms boundaries even if the transport splits a sample.
public struct PCMFramer {
    private var residual=Data()
    public init(){}
    public mutating func take(_ chunk:Data) -> [[Float]] {
        residual.append(chunk)
        let n=PCM.samplesPerFrame*2
        var result=[[Float]]()
        let whole=residual.count/n, start=max(0,whole-14)
        for i in start..<whole {
            let pos=residual.startIndex+i*n
            result.append(PCM.decode(residual[pos..<(pos+n)]))
        }
        if whole>0 { residual=Data(residual.suffix(residual.count-whole*n)) }
        return result
    }
}

/// 80 ms writes match the router. Never accumulate a long tail of delayed speech.
public struct MicPackets {
    private var bytes=Data()
    public private(set) var discardedSamples=0
    public var bufferedBytes:Int {bytes.count}
    public init() {}
    public mutating func append(_ pcm:Data) {
        guard pcm.count%2==0 else {return}
        bytes.append(pcm)
        if bytes.count>6400 {
            discardedSamples += (bytes.count-6400)/2
            bytes=Data(bytes.suffix(6400))
        }
    }
    public mutating func next() -> Data? {
        guard bytes.count>=2560 else{return nil}
        let n=(bytes.count/640)*640
        let head=Data(bytes.prefix(n));bytes=Data(bytes.dropFirst(n));return head
    }
    public mutating func clear(){bytes.removeAll(keepingCapacity:true)}
}

/// One converter per input stream keeps filter state and fractional sample times.
public final class InputResampler {
    private let converter:AVAudioConverter
    public let source:AVAudioFormat
    public init(_ format:AVAudioFormat) throws {
        guard format.channelCount>0, format.sampleRate.isFinite,format.sampleRate>0,
              let converter=AVAudioConverter(from:format,to:PCM.format) else {throw PhoneProblem.media}
        self.source=format;self.converter=converter
        converter.sampleRateConverterQuality=AVAudioQuality.high.rawValue
        converter.primeMethod = .none
        if format.channelCount>1 { converter.channelMap=[NSNumber(value:0)] }
    }
    public func convert(_ input:AVAudioPCMBuffer) throws -> [Float] {
        guard input.format==source,input.frameLength>0 else { throw PhoneProblem.media }
        let capacity=AVAudioFrameCount(ceil(Double(input.frameLength)*PCM.rate/source.sampleRate))+96
        guard let output=AVAudioPCMBuffer(pcmFormat:PCM.format,frameCapacity:capacity) else {throw PhoneProblem.media}
        var provided=false,err:NSError?
        let result=converter.convert(to:output,error:&err) { _,out in
            if provided {out.pointee = .noDataNow;return nil}
            provided=true;out.pointee = .haveData;return input
        }
        guard result != .error,err==nil,let ptr=output.floatChannelData?[0] else {throw PhoneProblem.media}
        return Array(UnsafeBufferPointer(start:ptr,count:Int(output.frameLength)))
    }
}
