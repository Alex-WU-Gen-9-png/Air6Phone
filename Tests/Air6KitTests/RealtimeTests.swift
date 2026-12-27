import XCTest
import AVFAudio
@testable import Air6Kit

final class RealtimeTests:XCTestCase {
    func testFramerKeepsOddSamplesInOrder() {
        let seq=(0..<7000).map{Float(sin(Double($0)*0.03))}
        let wire=PCM.encode(seq)
        var chunks=DownlinkDecoder(),out=[Float](),k=0
        while k<wire.count {
            let n=min(wire.count-k,(k*31+997)%867+1)
            out+=chunks.take(wire.subdata(in:k..<(k+n)))
            k+=n
        }
        XCTAssertEqual(PCM.decode(wire),out)
        XCTAssertEqual(chunks.skipped,0)
        XCTAssertEqual(chunks.take(wire).count,1920)
        XCTAssertEqual(chunks.skipped,5080)
    }
    func testRingBoundAndRecovery() throws {
        let r=try XCTUnwrap(LiveAudioRing(playback:true))
        let block=[Float](repeating:0.5,count:320)
        r.write(block)
        XCTAssertEqual(r.renderForTest(160),[Float](repeating:0,count:160))
        r.write(block)
        XCTAssertEqual(r.renderForTest(320).last,0.5)
        for _ in 0..<220 {r.write(block)}
        r.write([Float](repeating:0.22,count:640))
        XCTAssertEqual(r.renderForTest(320).last,0.22)
        XCTAssertLessThanOrEqual(r.stats.queueMS,40)
        XCTAssertGreaterThan(r.stats.trimmed,60000)
        _=r.renderForTest(320);_=r.renderForTest(320)
        XCTAssertGreaterThan(r.stats.targetMS,40)
        XCTAssertEqual(r.stats.underruns,1)
        r.write(block+block+block);_=r.renderForTest(320)
        for _ in 0..<270 {r.write(block);_=r.renderForTest(320)}
        XCTAssertEqual(r.stats.targetMS,40)
        r.enable(false);r.write(block)
        XCTAssertEqual(r.renderForTest(160),[Float](repeating:0,count:160))
        r.enable(true);XCTAssertEqual(r.stats.queued,0)
    }
    func testAdaptivePacketsAndBound() {
        var p=SpeechPackets()
        XCTAssertEqual(p.targetMS,40)
        p.enqueue(Data(count:640));XCTAssertNil(p.pop())
        p.enqueue(Data(count:640));XCTAssertEqual(p.pop()?.count,1280)
        for _ in 0..<12 {p.acknowledge(milliseconds:90)}
        XCTAssertEqual(p.targetMS,80)
        for i in 0..<30 {p.enqueue(Data(repeating:UInt8(i),count:640))}
        XCTAssertEqual(p.queueMS,100);XCTAssertEqual(p.discarded,25*320)
        XCTAssertEqual(p.pop()?.first,25)
        for _ in 0..<24 {p.acknowledge(milliseconds:20)}
        XCTAssertEqual(p.targetMS,40)
    }
    func testCappedCapture() throws {
        let mic=try XCTUnwrap(LiveAudioRing(rate:48000,playback:false))
        mic.write([Float](repeating:0.1,count:48000))
        let b=AVAudioPCMBuffer(pcmFormat:AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!,frameCapacity:480)!
        XCTAssertEqual(mic.pull(into:b,frames:480),480)
        XCTAssertLessThanOrEqual(mic.stats.queueMS,20)
        XCTAssertGreaterThan(mic.stats.trimmed,45000)
        mic.enable(false);mic.enable(true)
        XCTAssertEqual(mic.pull(into:b,frames:480),0)
    }
}

private final class Lease:StreamControl,@unchecked Sendable {
    private let lock=NSLock()
    private var stopped=false
    var cancelled:Bool{lock.withLock{stopped}}
    func cancel(){lock.withLock{stopped=true}}
}
private final class FakeNetwork: VoiceTransport,@unchecked Sendable {
    let lock=NSLock()
    var writes=0,starts=0
    var onData:((Data)->Void)?
    var onEnd:(()->Void)?
    func download(token:String,queue:DispatchQueue,block:@escaping @Sendable (Data)->Void,done:@escaping @Sendable (PhoneProblem)->Void) throws -> StreamControl {
        let request=Lease()
        lock.withLock{
            starts+=1
            onData={byte in queue.async{if !request.cancelled {block(byte)}}}
            onEnd={queue.async{if !request.cancelled{done(.network)}}}
        }
        return request
    }
    func upload(_ data:Data,token:String,queue:DispatchQueue,done:@escaping @Sendable (PhoneProblem?)->Void)throws ->StreamControl {
        let request=Lease()
        lock.withLock{writes+=1}
        queue.asyncAfter(deadline:.now()+0.014){if !request.cancelled {done(nil)}}
        return request
    }
}

final class PipelineTests:XCTestCase {
    // No hardware, no tokens, no network. The whole test deliberately avoids pumping a UI runloop.
    func testSlowUIAndBurstNeverCloseDownload() throws {
        let fake=FakeNetwork(),ports=try AudioPorts(inputRate:48000)
        let pipe=MediaPipe(transport:fake,token:"fixture",diagnosticsEnabled:false){_ in XCTFail("unexpected fault")}
        try pipe.start(ports,muted:false)
        defer {_=pipe.stop()}
        let block=PCM.encode([Float](repeating:0.36,count:320))
        let input=[Float](repeating:0.25,count:960)
        Thread.sleep(forTimeInterval:0.08)
        let feed=try XCTUnwrap(fake.lock.withLock{fake.onData})
        for _ in 0..<240 {feed(block)}
        for _ in 0..<30 {
            ports.input?.write(input)
            feed(block)
            _=ports.output.renderForTest(320)
            Thread.sleep(forTimeInterval:0.020)
        }
        let m=pipe.snapshot
        XCTAssertGreaterThan(m.txOK,5)
        XCTAssertGreaterThan(m.trimmed,1000)
        XCTAssertLessThanOrEqual(m.rxQueueMS,120)
        XCTAssertEqual(m.rxRestarts,0)
        XCTAssertEqual(fake.lock.withLock{fake.starts},1)
        pipe.mute(true)
        let writes=fake.lock.withLock{fake.writes}
        ports.input?.write(input+input+input)
        Thread.sleep(forTimeInterval:0.10)
        XCTAssertEqual(fake.lock.withLock{fake.writes},writes)
        pipe.interrupt()
        feed(block)
        XCTAssertTrue(pipe.snapshot.routeSuspended)
        let next=try AudioPorts(inputRate:24000)
        try pipe.attach(next)
        pipe.mute(false)
        for _ in 0..<10 {next.input?.write(input);feed(block);Thread.sleep(forTimeInterval:0.03)}
        XCTAssertGreaterThan(fake.lock.withLock{fake.writes},writes)
        XCTAssertEqual(fake.lock.withLock{fake.starts},1)
        XCTAssertEqual(pipe.snapshot.routeRestarts,1)
        let interrupt=try XCTUnwrap(fake.lock.withLock{fake.onEnd})
        interrupt()
        Thread.sleep(forTimeInterval:0.35)
        XCTAssertEqual(fake.lock.withLock{fake.starts},2)
        XCTAssertEqual(pipe.snapshot.rxRestarts,1)
        let final=pipe.stop()
        XCTAssertTrue(final.finished)
        XCTAssertEqual(pipe.stop(),final)
    }
}
