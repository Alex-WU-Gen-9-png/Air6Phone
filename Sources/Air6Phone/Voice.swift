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
    @Published private(set) var health=MediaHealth()
    var sent:Int {health.sent}
    var received:Int {health.received}
    var lost:Int {health.droppedFrames}
    @Published private(set) var live=false
    @Published private(set) var testing=false
    @Published private(set) var testOutput=false
    @Published private(set) var micEnabled=false
    @Published private(set) var processing=false
    @Published private(set) var error=""
    @Published private(set) var report=""
    @Published private(set) var suspended=false
    @Published var muted=false {didSet {pipe?.mute(muted);if muted {levelIn=0}}}
    @Published var deafened=false {didSet{hw.listening = !deafened}}
    @Published var loudness:Float=0.86 {didSet{hw.gain=loudness}}
    @Published private(set) var useVoiceProcessing=true
    private let hw=AudioHardware()
    private var pipe:MediaPipe?
    private var ports:AudioPorts?
    private var listener:RouteWatch?
    private var inputAtStart:Route?,outputAtStart:Route?
    private var testTask:Task<Void,Never>?,monitoring:Task<Void,Never>?
    private var connection:AirConnection?,token=""
    private var activity:NSObjectProtocol?
    private var graphGeneration=0
    private var recoveryAttempt=0
    private var recovering=false
    private var retryAt:TimeInterval=0
    private var lastRouteCheck:TimeInterval=0
    private var uptime:TimeInterval{ProcessInfo.processInfo.systemUptime}
    var failedLogin:(()->Void)?
    var simulation:Bool=false
    var chosenInput:Route? {routes.input(input)}
    var chosenOutput:Route? {routes.output(output)}
    var canStart:Bool {chosenInput != nil && chosenOutput != nil}
    var activeTest:Bool {testing || testOutput}
    var anyActive:Bool {live || activeTest}
    var permission:AVAuthorizationStatus {AVCaptureDevice.authorizationStatus(for:.audio)}
    var selectedProcessing:Bool {input.isEmpty && output.isEmpty && useVoiceProcessing}
    init() {
        listener=RouteWatch { [weak self] in Task{@MainActor in self?.refresh()} }
    }
    private var matchesRoute:Bool {
        if let previous=inputAtStart,previous.id != chosenInput?.id {return false}
        if let previous=outputAtStart,previous.id != chosenOutput?.id {return false}
        return true
    }
    func refresh() {
        let list=Routes.current()
        if list != routes {routes=list}
        guard !simulation else{return}
        if activeTest && (!matchesRoute || !hw.stillBound()) {
            cancelTest();error="设备发生变化，本地测试已停止。";return
        }
        guard pipe != nil else{return}
        if live && (!matchesRoute || !hw.stillBound()) {
            interruptHardware()
            retryAt=uptime+0.4
            recovering=true;recoveryAttempt=0
            error="声音设备正在变化，已暂停送话和播放。"
        }
        guard recovering,uptime>=retryAt else{return}
        guard matchesRoute else {
            error="原设备已断开。为避免外放，已暂停音频。请重新选择设备。"
            retryAt=uptime+0.45
            return
        }
        guard recoveryAttempt<4 else {
            recovering=false;error="设备暂时无法重新启动，请点「音频」检查。";return
        }
        recoveryAttempt+=1
        retryAt=uptime+Double(recoveryAttempt)*0.6
        openGraph(new:false)
    }
    func choose(input newIn:String?=nil,output newOut:String?=nil,process:Bool?=nil) {
        if let newIn,newIn==input{return}
        if let newOut,newOut==output{return}
        if let process,process==useVoiceProcessing{return}
        if activeTest{cancelTest()}
        let restart=pipe != nil && (live || recovering) && !simulation
        if restart {interruptHardware()}
        if let newIn {input=newIn;UserDefaults.standard.set(newIn,forKey:"inputChoice")}
        if let newOut {output=newOut;UserDefaults.standard.set(newOut,forKey:"outputChoice")}
        if let process {useVoiceProcessing=process}
        routes=Routes.current();report="";error=""
        if restart {recovering=false;openGraph(new:false)}
    }
    func askPermission() async ->Bool {
        switch permission {
        case .authorized:return true
        case .notDetermined:return await AVCaptureDevice.requestAccess(for:.audio)
        default:return false
        }
    }
    private func interruptHardware(){
        ports?.silence()
        pipe?.interrupt()
        hw.stop();ports=nil
        suspended=true;live=false;micEnabled=false;processing=false
        levelIn=0;levelOut=0
    }
    func pause(_ why:String) {
        // A call-control failure is not a route change. Never reopen the mic without
        // an explicit reconfirmation of the active call in Phone.takeAudio.
        recovering=false
        ports?.silence()
        if let pipe{health=pipe.stop()}
        pipe=nil
        monitoring?.cancel();monitoring=nil
        hw.stop();ports=nil
        suspended=connection != nil;live=false;micEnabled=false;processing=false
        levelIn=0;levelOut=0;error=why
    }
    func cancelTest() {
        guard activeTest else{return}
        graphGeneration+=1;testTask?.cancel();testTask=nil
        ports?.silence();ports=nil;hw.stop()
        testing=false;testOutput=false;micEnabled=false
        inputAtStart=nil;outputAtStart=nil
        levelIn=0;levelOut=0
    }
    func testMicrophone() async {
        guard !live,!suspended,connection==nil else{return}
        if testing{cancelTest();return}
        cancelTest()
        let before=graphGeneration
        guard await askPermission() else{error="请在系统设置的「隐私与安全性 → 麦克风」中允许 Air6 电话。";return}
        guard before==graphGeneration,!anyActive,!suspended,connection==nil else{return}
        routes=Routes.current();inputAtStart=chosenInput;outputAtStart=nil
        guard inputAtStart != nil else{error="所选麦克风不在线，请重新选择。";return}
        report="";error=""
        do {
            let p=try hw.start(mic:true,monitorOnly:true,processing:false,input:input,output:output)
            ports=p
            guard let ring=p.input,let fmt=AVAudioFormat(standardFormatWithSampleRate:Double(ring.rate),channels:1),
                  let buffer=AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:AVAudioFrameCount(ring.rate/10)) else{throw PhoneProblem.media}
            testing=true;micEnabled=true
            testTask=Task{[weak self] in
                var high:Float=0
                for _ in 0..<120 {
                    try? await Task.sleep(for:.milliseconds(50))
                    guard let self,!Task.isCancelled,self.testing else{return}
                    let n=ring.pull(into:buffer,frames:Int(buffer.frameCapacity))
                    if n>0,let data=buffer.floatChannelData?[0] {
                        self.levelIn=PCM.level(Array(UnsafeBufferPointer(start:data,count:n)))
                        high=max(high,self.levelIn)
                    }
                }
                self?.cancelTest()
                self?.report=high>0.12 ? "已检测到本机拾音，测试声音未保存或上传。":"未检测到明显声音，请检查输入设备和音量。"
            }
        } catch {hw.stop();ports=nil;self.error="麦克风未能启动，请重新选择输入设备。"}
    }
    func testSpeaker() {
        guard !live,!suspended,connection==nil else{return}
        if testOutput {cancelTest();return}
        cancelTest();routes=Routes.current();outputAtStart=chosenOutput;inputAtStart=nil
        guard outputAtStart != nil else{error="所选扬声器不在线，请重新选择。";return}
        report="";error=""
        do {
            hw.listening=true;hw.gain=loudness
            let tone=(0..<7200).map{ index -> Float in
                let t=Double(index)/16000
                let edge=min(1,min(t,0.45-t)*35)
                return Float(0.12*edge*sin(2*Double.pi*620*t))
            }
            try hw.tone(tone,output:output)
            testOutput=true;levelOut=0.45
            testTask=Task{[weak self] in
                try? await Task.sleep(for:.seconds(1))
                guard !Task.isCancelled,let self else{return}
                self.cancelTest();self.report="已向所选扬声器发送测试音。"
            }
        } catch {hw.stop();self.error="无法启动所选扬声器。"}
    }
    func begin(_ api:AirConnection,token:String,outgoing:String?=nil) {
        guard connection==nil else{return}
        cancelTest();simulation=false
        connection=api;self.token=token
        graphGeneration+=1
        let stamp=graphGeneration
        error="";report="";health=MediaHealth()
        activity=ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.latencyCritical],reason:"Air6 通话")
        let wire:VoiceTransport=OpusLink.forTrial(api,outgoing:outgoing)
        pipe=MediaPipe(transport:wire,token:token){ [weak self] problem in
            Task{@MainActor in
                guard let self,self.graphGeneration==stamp else{return}
                if problem == .authentication {self.failedLogin?()}
                else {self.pause(friendly(problem))}
            }
        }
        openGraph(new:true)
        guard pipe != nil else{return}
        monitoring=Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(100))
                guard let self,!Task.isCancelled,let pipe=self.pipe else{return}
                if self.uptime-self.lastRouteCheck>0.55 {
                    self.lastRouteCheck=self.uptime;self.refresh()
                }
                let snapshot=pipe.snapshot
                self.health=snapshot
                guard self.live else{continue}
                self.levelIn=self.muted ? 0:snapshot.input
                self.levelOut=snapshot.output
                if !self.micEnabled {self.error="仅收听。请允许麦克风后恢复语音。"}
                else if snapshot.lateUpload {self.error="上行确认中断，正在恢复。"}
                else if snapshot.lateDownload {self.error="下行未收到新数据，正在恢复。"}
                else if self.error != snapshot.event {self.error=snapshot.event}
            }
        }
    }
    private func openGraph(new:Bool) {
        guard let pipe else{return}
        routes=Routes.current()
        let mic=permission == .authorized
        guard chosenOutput != nil && (!mic || chosenInput != nil) else {
            if new {pause("所选设备离线，请选择设备后恢复语音。")}
            else {error="设备尚未上线，请重新选择。"}
            return
        }
        inputAtStart=mic ? chosenInput:nil;outputAtStart=chosenOutput
        do {
            hw.listening = !deafened;hw.gain=loudness
            let graph=try hw.start(mic:mic,processing:useVoiceProcessing,input:input,output:output)
            if new {try pipe.start(graph,muted:muted)} else {try pipe.attach(graph)}
            ports=graph;micEnabled=hw.inputEnabled;processing=hw.voiceProcessing
            live=true;suspended=false;recovering=false;error=""
        } catch {
            hw.stop();ports=nil
            if new {pause("无法启动所选设备。请检查音频路由，或关闭语音处理再试。")}
            else {self.error="设备正在重启，请稍候或重新选择。"}
        }
    }
    func startDemo() {
        cancelTest();simulation=true;live=true;micEnabled=false;error="";report="";health=MediaHealth()
    }
    func demoLevels(_ phase:Double) {
        guard simulation,live else{return}
        levelIn=muted ? 0:Float(0.32+0.26*sin(3.6*phase))
        levelOut=Float(0.5+0.21*sin(4.9*phase))
    }
    @discardableResult func stop(notify:Bool=true,preserveMute:Bool=false)->Task<Void,Never>? {
        let api=connection,auth=token
        graphGeneration+=1;connection=nil;token="";recovering=false
        cancelTest()
        monitoring?.cancel();monitoring=nil
        ports?.silence()
        if let pipe {health=pipe.stop()}
        pipe=nil;ports=nil;hw.stop()
        if let activity {ProcessInfo.processInfo.endActivity(activity);self.activity=nil}
        suspended=false;live=false;micEnabled=false;processing=false
        inputAtStart=nil;outputAtStart=nil;levelIn=0;levelOut=0;simulation=false;error="";report=""
        if !preserveMute {muted=false;deafened=false}
        if notify,let api {return Task{await api.stopAudio(auth)}}
        return nil
    }
}
