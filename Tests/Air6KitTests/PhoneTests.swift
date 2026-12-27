import XCTest
import AVFAudio
@testable import Air6Kit

final class PhoneTests:XCTestCase {
    let token=String(repeating:"b",count:64)
    func testNoCredentialsInURL() throws {
        let d=try Device(address:"192.168.50.1",certificateSHA256:token)
        let r=APIRequests(d)
        for req in try [r.audio(.ul,token:token,pcm:Data([1,2])),r.audio(.stop,token:token),r.audio(.dl,token:token),
                        r.status(token:token),r.action(.dial("555100"),token:token)] {
            XCTAssertEqual(req.url?.scheme,"https")
            XCTAssertEqual(req.url?.host,d.address)
            XCTAssertFalse(req.url!.absoluteString.contains(token))
            XCTAssertEqual(req.value(forHTTPHeaderField:"X-Air6-Session"),token)
            XCTAssertEqual(req.value(forHTTPHeaderField:"Cookie"),"air6_sid="+token)
            XCTAssertFalse(req.httpShouldHandleCookies)
        }
        let up=try r.audio(.ul,token:token,pcm:Data([1,2]))
        XCTAssertEqual(up.httpMethod,"POST")
        XCTAssertTrue(up.url!.absoluteString.contains("&dir=ul"))
        XCTAssertEqual(try r.audio(.dl,token:token).httpMethod,"GET")
        XCTAssertThrowsError(try r.audio(.ul,token:token,pcm:Data([1])))
        XCTAssertThrowsError(try r.audio(.ul,token:token,pcm:Data(count:6402)))
        XCTAssertThrowsError(try r.status(token:String(repeating:"-",count:64)))
        XCTAssertThrowsError(try Device(address:"example.net",certificateSHA256:token))
        XCTAssertThrowsError(try Device(address:"1.1.1.1",certificateSHA256:token))
    }
    func testNumbers() throws {
        XCTAssertEqual(Telephone.normalized("+81 (90) 1234-5678"),"+819012345678")
        for value in ["+", "++55", "00a", "555;xx", "*20#","+81,2","123\n4","９９９９","123456789012345678901"]{
            XCTAssertNil(Telephone.normalized(value))
            XCTAssertThrowsError(try PhoneCommand.dial(value).payload())
        }
        XCTAssertEqual(try PhoneCommand.digit("#").payload()["digit"],"#")
        XCTAssertThrowsError(try PhoneCommand.digit("99").payload())
        XCTAssertEqual(try PhoneCommand.answer.payload()["subAction"],"accept_ringing")
    }
    func testStateAndSafety() throws {
        let ringing:[String:Any]=["activeCallCount":"1","callResultCode":0,"hasIncoming":true,"imsRegistered":1,
                       "activeCalls":[["number":"5550123","direction":"MT","id":1,"stateCode":4,"stateLabel":"来电"]],
                       "history":[["timeStr":"11:15","phone":"5550199","direction":"MO"]]]
        let incoming=try CallState.decode(ringing)
        XCTAssertTrue(incoming.ims && incoming.incoming && incoming.single)
        XCTAssertEqual(incoming.first?.number,"5550123")
        XCTAssertEqual(incoming.recent.first?.time,"11:15")
        XCTAssertTrue(PhoneCommand.answer.permits(old:incoming,fresh:incoming))
        let other=CallState(count:1,incoming:true,lines:[Line(id:"1",number:"5550998",direction:"MT",label:"",code:4)])
        XCTAssertFalse(PhoneCommand.answer.permits(old:incoming,fresh:other))
        XCTAssertFalse(PhoneCommand.end.permits(old:incoming,fresh:other))
        let connected=CallState(lines:[Line(id:"1",number:"5550123",direction:"MT",label:"",code:0)])
        XCTAssertTrue(connected.first!.established)
        XCTAssertFalse(PhoneCommand.end.permits(old:incoming,fresh:connected))
        XCTAssertFalse(PhoneCommand.dial("555").permits(old:CallState(),fresh:connected))
        XCTAssertTrue(PhoneCommand.digit("9").permits(old:connected,fresh:connected))
        let multi=CallState(count:2,lines:connected.lines)
        XCTAssertFalse(PhoneCommand.end.permits(old:connected,fresh:multi))
        XCTAssertThrowsError(try CallState.decode([:]))
        XCTAssertThrowsError(try Reply.json(Data(),code:401))
        XCTAssertThrowsError(try Reply.json(Data("{}".utf8),code:500))
        XCTAssertThrowsError(try Reply.json(Data(#"{"ok":false}"#.utf8),code:200))
    }
    func testPCMResamplingAndDuration() throws {
        for (rate,channels) in [(24000,1),(48000,1),(44100,2),(16000,1),(96000,2)] {
            let f=AVAudioFormat(standardFormatWithSampleRate:Double(rate),channels:AVAudioChannelCount(channels))!
            let converter=try InputResampler(f)
            var result=[Float]()
            let size=rate/50
            for chunk in 0..<50 {
                let b=AVAudioPCMBuffer(pcmFormat:f,frameCapacity:AVAudioFrameCount(size))!
                b.frameLength=AVAudioFrameCount(size)
                for c in 0..<channels { for k in 0..<size {
                    b.floatChannelData![c][k]=Float(0.5*sin(Double(chunk*size+k)*1000*2*Double.pi/Double(rate)))
                }}
                result += try converter.convert(b)
            }
            XCTAssertEqual(Double(result.count),16000,accuracy:120,"\(rate) Hz")
            XCTAssertGreaterThan(PCM.level(result),0.7)
            let crossing=zip(result,result.dropFirst()).filter{$0<0 && $1>=0}.count
            XCTAssertEqual(Double(crossing),1000,accuracy:10)
        }
    }
    func testStreamBoundaries() {
        let floats=(0..<1280).map{Float(sin(Double($0)*0.02))*0.4}
        let wire=PCM.encode(floats)
        var result=[Float](),framer=PCMFramer()
        var i=0
        for k in [1,79,615,1,3,1103,758] {
            result += framer.take(wire.subdata(in:i..<(i+k))).flatMap{$0}
            i+=k
        }
        XCTAssertEqual(result.count,floats.count)
        XCTAssertEqual(result,PCM.decode(wire))
        let limits=PCM.encode([-1.1,0,1.1,Float.nan])
        XCTAssertEqual(Array(limits),[0,128,0,0,255,127,0,0])
        var packets=MicPackets()
        for _ in 0..<3 {packets.append(Data(count:640));XCTAssertNil(packets.next())}
        packets.append(Data(count:640));XCTAssertEqual(packets.next()?.count,2560)
        packets.append(Data(count:8000));XCTAssertEqual(packets.discardedSamples,800)
        XCTAssertEqual(packets.next()?.count,6400)
        packets.append(Data(count:3000));packets.clear();XCTAssertNil(packets.next())
    }
}
