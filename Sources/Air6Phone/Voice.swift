import Foundation
import AVFoundation
import Air6Kit
import SwiftUI

@MainActor final class Voice:ObservableObject {
    @Published var routes=Routes.current()
    @Published private(set) var input=UserDefaults.standard.string(forKey:"inputChoice") ?? ""
    @Published private(set) var output=UserDefaults.standard.string(forKey:"outputChoice") ?? ""
    @Published private(set) var levelIn:Float=0
    @Published private(set) var levelOut:Float=0
    @Published private(set) var sent=0
    @Published private(set) var received=0
    @Published private(set) var lost=0
    @Published private(set) var live=false
    @Published private(set) var testing=false
    @Published private(set) var testOutput=false
    @Published private(set) var micEnabled=false
    @Published private(set) var processing=false
    @Published private(set) var error=""
    @Published private(set) var report=""
    @Published private(set) var suspended=false
    @Published var muted=false {didSet {if muted {packets.clear();levelIn=0;sendTask?.cancel();sendTask=nil;txID=UUID()}}}
    @Published var deafened=false {didSet{hw.listening = !deafened}}
    @Published var loudness:Float=0.86 { didSet{hw.gain=loudness} }
    @Published var useVoiceProcessing=true
    private let hw=AudioHardware()
    private var listener:RouteWatch?
    private var sessionID=UUID(),txID=UUID()
    private var inputAtStart:Route?,outputAtStart:Route?
    private var sendTask:Task<Void,Never>?, receiveTask:Task<Void,Never>?,testTask:Task<Void,Never>?
    private var packets=MicPackets(), framer=PCMFramer()
    private var connection:AirConnection?,token=""
    private var lastArrival=Date.distantPast,lastRefresh=Date.distantPast
    private var maximum:Float=0
    private var txFailed=0
    private var activity:NSObjectProtocol?
    private var monitoring:Task<Void,Never>?
    var failedLogin:(()->Void)?
    var simulation:Bool=false
    var chosenInput:Route? {routes.input(input)}
    var chosenOutput:Route? {routes.output(output)}
    var canStart:Bool {chosenInput != nil && chosenOutput != nil}
    var activeTest:Bool {testing || testOutput}
    var anyActive:Bool {live || activeTest}
    var permission: AVAuthorizationStatus {AVCaptureDevice.authorizationStatus(for:.audio)}
    var selectedProcessing:Bool { input.isEmpty && output.isEmpty && useVoiceProcessing }
    init() {
        listener=RouteWatch{[weak self] in Task{@MainActor in self?.refresh()}}
    }
    func refresh() {
        let list=Routes.current()
        if list != routes {routes=list}
        if anyActive && !simulation {
            let inputGone=(micEnabled && inputAtStart?.id != list.input(input)?.id)
            let outputGone=(!testing && outputAtStart?.id != list.output(output)?.id)
            if inputGone || outputGone || !hw.stillBound() {
                pause("音频设备有变化，已暂停。请选择设备后恢复语音。")
            }
        }
    }
    func choose(input newIn:String?=nil, output newOut:String?=nil, process:Bool?=nil) {
        let resume=live
        if activeTest {cancelTest()}
        if resume { haltHardware() }
        if let newIn { input=newIn;UserDefaults.standard.set(newIn,forKey:"inputChoice") }
        if let newOut { output=newOut;UserDefaults.standard.set(newOut,forKey:"outputChoice") }
        if let process {useVoiceProcessing=process}
        routes=Routes.current();report="";error=""
        if resume && !simulation { startHardware() }
        else if resume {live=true}
    }
    func askPermission() async -> Bool {
        switch permission {
        case .authorized:return true
        case .notDetermined:return await AVCaptureDevice.requestAccess(for:.audio)
        default:return false
        }
    }
    private func monitorHardware() {
        monitoring?.cancel()
        monitoring=Task{ [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(650))
                guard !Task.isCancelled,let self,self.anyActive else{return}
                self.refresh()
                if self.live && self.received>0 && Date().timeIntervalSince(self.lastArrival)>3 {
                    self.levelOut=0
                    self.error="下行音频中断，正在等待设备。"
                }
            }
        }
    }
    private func haltHardware() {
        sessionID=UUID();txID=UUID()
        monitoring?.cancel();monitoring=nil
        testTask?.cancel();testTask=nil
        sendTask?.cancel();sendTask=nil
        packets=MicPackets();framer=PCMFramer()
        hw.stop()
        live=false;testing=false;testOutput=false;micEnabled=false;processing=false
        levelIn=0;levelOut=0
    }
    func pause(_ why:String) {
        let hadCall=live
        haltHardware()
        suspended=hadCall || connection != nil
        error=why
    }
    func cancelTest() { if activeTest {haltHardware()} }
    func testMicrophone() async {
        guard !live,!suspended,connection==nil else{return}
        if testing {cancelTest();return}
        cancelTest()
        guard await askPermission() else{error="请在系统设置的「隐私与安全性 → 麦克风」中允许 Air6 电话。";return}
        guard !anyActive,!suspended,connection==nil else{return}
        routes=Routes.current()
        inputAtStart=chosenInput
        guard inputAtStart != nil else{error="所选麦克风不在线，请重新选择。";return}
        report="";error="";maximum=0
        let check=sessionID
        do {
            try hw.start(mic:true,monitorOnly:true,processing:false,input:input,output:output){[weak self] block in
                Task{@MainActor in
                    guard let self,self.sessionID==check,self.testing else{return}
                    guard let block else{self.pause("无法转换麦克风采样率。");return}
                    let rms=PCM.level(block)
                    self.maximum=max(self.maximum,rms);self.levelIn=rms
                }
            }
            testing=true;micEnabled=true;monitorHardware()
            testTask=Task { [weak self] in
                try? await Task.sleep(for:.seconds(6))
                guard !Task.isCancelled,let self,self.sessionID==check else{return}
                let any=self.maximum>0.12
                self.haltHardware()
                self.report=any ? "已检测到麦克风声音。测试数据未保存或上传。" : "没有检测到明显声音，请检查麦克风和输入音量。"
            }
        } catch {self.error="麦克风未能启动，请重新选择输入设备。";haltHardware()}
    }
    func testSpeaker() {
        guard !live,!suspended,connection==nil else{return}
        if testOutput {cancelTest();return}
        cancelTest();routes=Routes.current();outputAtStart=chosenOutput
        guard outputAtStart != nil else{error="所选扬声器不在线，请重新选择。";return}
        let check=sessionID
        report="";error=""
        do {
            hw.listening=true;hw.gain=loudness
            try hw.start(mic:false,monitorOnly:false,processing:false,input:input,output:output){_ in}
            testOutput=true;monitorHardware()
            // A short, soft single-frequency device test with a cosine fade.
            let tone=(0..<7200).map{ index -> Float in
                let t=Double(index)/16000
                let edge=min(1,min(t,0.45-t)*35)
                return Float(0.12*edge*sin(2*Double.pi*620*t))
            }
            guard hw.play(tone) else{throw PhoneProblem.media}
            levelOut=0.45
            testTask=Task{[weak self] in
                try? await Task.sleep(for:.seconds(1))
                guard !Task.isCancelled,let self,self.sessionID==check else{return}
                self.haltHardware();self.report="已向所选扬声器发送测试音。"
            }
        } catch {self.error="无法打开扬声器，请重新选择输出设备。";haltHardware()}
    }

    func begin(_ api:AirConnection,token:String) {
        guard connection==nil else{return}
        cancelTest();simulation=false
        connection=api;self.token=token
        sent=0;received=0;lost=0;txFailed=0;lastArrival=Date();error="";report=""
        activity=ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.latencyCritical],reason:"Air6 通话")
        startHardware()
        startReceiving()
    }
    private func startHardware() {
        routes=Routes.current()
        let mic=permission == .authorized
        inputAtStart=chosenInput;outputAtStart=chosenOutput
        guard outputAtStart != nil && (!mic || inputAtStart != nil) else {
            pause("所选设备已离线。请重新选择麦克风或扬声器。");return
        }
        let stamp=sessionID
        do {
            hw.listening = !deafened;hw.gain=loudness
            try hw.start(mic:mic,monitorOnly:false,processing:useVoiceProcessing,input:input,output:output){ [weak self] samples in
                Task { @MainActor in
                    guard let self, self.sessionID==stamp,self.live else{return}
                    guard let samples else{self.pause("麦克风格式转换失败，请重新选择设备。");return}
                    self.mic(samples)
                }
            }
            micEnabled=hw.inputEnabled;processing=hw.voiceProcessing;live=true;suspended=false
            error=mic ? "" : "当前仅能收听，请在系统设置中允许麦克风。"
            monitorHardware()
        } catch { pause("无法启动所选设备。请切回系统默认，或关闭语音处理再试。") }
    }
    private func mic(_ samples:[Float]) {
        guard !muted else{return}
        levelIn=PCM.level(samples)
        packets.append(PCM.encode(samples))
        transmit()
    }
    private func transmit() {
        guard live,!muted,sendTask==nil,let connection,let data=packets.next() else{return}
        let stamp=txID,auth=token
        sendTask=Task { [weak self] in
            do {
                try await connection.sendPCM(data,token:auth)
                guard let self,!Task.isCancelled,self.txID==stamp else{return}
                self.sent += data.count/2
                self.txFailed=0
                if self.error.hasPrefix("上行") {self.error=""}
            } catch {
                guard let self,!Task.isCancelled,self.txID==stamp else{return}
                if error as? PhoneProblem == .authentication {self.failedLogin?();return}
                self.txFailed += 1
                self.error="上行未获确认。"+friendly(error)
                if self.txFailed>=4 {self.pause("上行持续失败，已停止送话。请重连语音。");return}
            }
            guard let self,self.txID==stamp else{return}
            self.sendTask=nil;self.transmit()
        }
    }
    private func startReceiving() {
        guard let connection else{return}
        let auth=token
        receiveTask?.cancel()
        receiveTask=Task { [weak self] in
            var retry=0
            while !Task.isCancelled && retry<4 {
                do {
                    let stream=try connection.receivePCM(auth)
                    for try await data in stream {
                        guard !Task.isCancelled,let self else{return}
                        if self.live { self.play(data) }
                        if self.received > PCM.samplesPerFrame*10 && self.lastArrival.timeIntervalSinceNow > -0.2 {retry=0}
                    }
                    if !Task.isCancelled {throw PhoneProblem.media}
                } catch {
                    guard !Task.isCancelled,let self else{return}
                    if error as? PhoneProblem == .authentication {self.failedLogin?();return}
                    retry += 1
                    self.framer=PCMFramer(); self.levelOut=0
                    if retry==4 {self.pause("未取得下行声音。请检查 PCM 通道后重连。");return}
                    self.error="下行重连 \(retry)/3 · "+friendly(error)
                    try? await Task.sleep(for:.milliseconds(300*retry))
                }
            }
        }
    }
    private func play(_ data:Data) {
        var peak:Float=0
        let frames=framer.take(data)
        guard !frames.isEmpty else{return}
        for frame in frames {
            received += frame.count
            if !hw.play(frame){lost+=1}
            peak=max(peak,PCM.level(frame))
        }
        lastArrival=Date()
        if error.hasPrefix("下行") {error=""}
        if lastArrival.timeIntervalSince(lastRefresh)>0.035 || peak>levelOut {
            levelOut=peak;lastRefresh=lastArrival
        }
    }
    func startDemo() {
        cancelTest();simulation=true;live=true;micEnabled=false;error="";report=""
        sent=0;received=0;lost=0
    }
    func demoLevels(_ phase:Double) {
        guard simulation,live else{return}
        levelIn=muted ? 0:Float(0.32+0.26*sin(3.6*phase))
        levelOut=Float(0.5+0.21*sin(4.9*phase)+0.1*sin(9.5*phase))
    }
    @discardableResult func stop(notify:Bool=true) -> Task<Void,Never>? {
        let api=connection,auth=token
        connection=nil;token=""
        receiveTask?.cancel();receiveTask=nil
        haltHardware()
        if let activity {ProcessInfo.processInfo.endActivity(activity);self.activity=nil}
        suspended=false;muted=false;deafened=false;simulation=false;error="";report=""
        if notify,let api {return Task{await api.stopAudio(auth)}}
        return nil
    }
}
