import Foundation
import SwiftUI
import AppKit
import Air6Kit
import AVFoundation

enum Screen:String,CaseIterable,Identifiable {
    case pad="拨号键盘",recents="最近通话",sound="声音与设备"
    var id:String {rawValue}
    var symbol:String {switch self{case .pad:return "circle.grid.3x3.fill";case .recents:return "clock.fill";case .sound:return "waveform"}}
}

@MainActor final class Phone:ObservableObject {
    @Published var screen:Screen = .pad
    @Published var number=""
    @Published private(set) var loggedIn=false
    @Published private(set) var joining=false
    @Published private(set) var demo=false
    @Published private(set) var state=CallState()
    @Published private(set) var busy=false
    @Published private(set) var message=""
    @Published private(set) var offline=false
    @Published private(set) var since:Date?
    @Published private(set) var pending:String?
    @Published private(set) var ignored=false
    @Published var warning=""
    @Published var keypad=false
    @Published var dtmf=""
    @Published var addSheet=false
    @Published var showSound=false
    @Published var ringSound=true
    @Published var hideNumber=true
    @Published var confirming:PhoneCommand?
    @Published var showDisconnect=false
    @Published var ongoingHere=false
    let voice=Voice()
    let profile:Device?
    private var api:AirConnection?
    private var session=""
    private var cycle=UUID()
    private var revision=0
    private var pollTask:Task<Void,Never>?
    private var ringTask:Task<Void,Never>?
    private var demoTask:Task<Void,Never>?
    private var pendingTime=Date.distantPast
    private var accepted=[String:String]()
    private var lastSeen:Date?
    private var demoDevice=Demo()
    private var handoffTask:Task<Void,Never>?
    private var lastRing:String?
    private var requestAttention:Int?
    var incomingChanged:((Bool)->Void)?
    var connectionChanged:(()->Void)?
    var returnToMain:(()->Void)?
    var onCall:Bool { !state.idle || pending != nil }
    var canAct:Bool { loggedIn && !busy && !offline }
    var profileLabel:String {profile?.address ?? "未配对"}
    var displayNumber:String {state.foreground?.pretty ?? pending ?? "未知号码"}
    var phase:String {
        if state.conference {return "会议通话"}
        if state.invite?.waiting==true{return "呼叫等待"}
        if state.incoming {return "来电"}
        if state.active != nil {return "通话中"}
        if pending != nil && state.lines.isEmpty{return "正在呼叫"}
        return state.foreground?.label ?? "正在同步"
    }
    var authorizedLine:Bool {
        guard let line=state.foreground,let saved=accepted[line.id] else{return false}
        return Telephone.matches(saved,line.number)
    }
    init() {
        profile=Bundle.main.url(forResource:"Device",withExtension:"plist").flatMap{ try? Device.load($0) }
        voice.failedLogin = { [weak self] in self?.expired() }
    }
    func showError(_ text:String) {message=text}
    @Published var remember=UserDefaults.standard.bool(forKey:"rememberAirOS")
    @Published var renewSheet=false
    @Published var renewingError=""
    @Published var connectStage=""
    @Published private(set) var issuedAt:Date?
    private var saved:Bool {UserDefaults.standard.bool(forKey:"hasAirOSSession")}
    private func removeSaved() {
        guard let profile,saved else{return}
        if SessionVault(device:profile).remove(){
            UserDefaults.standard.removeObject(forKey:"hasAirOSSession")
            UserDefaults.standard.removeObject(forKey:"issuedAt")
        }
    }
    private func keepIfRequested(_ key:String) {
        guard let profile else{return}
        UserDefaults.standard.set(remember,forKey:"rememberAirOS")
        guard remember else{removeSaved();return}
        if SessionVault(device:profile).store(key) {
            UserDefaults.standard.set(true,forKey:"hasAirOSSession")
            UserDefaults.standard.set(issuedAt ?? Date(),forKey:"issuedAt")
        } else {message="已连接，但钥匙串未能保存会话。本次登录在退出 App 后失效。"}
    }
    func resumeIfPossible() async {
        guard let profile,remember,saved,!joining,!loggedIn else{return}
        guard let key=SessionVault(device:profile).get() else {message="无法读取本机保存的会话，请手动登录。";return}
        await login(device:profile,password:nil,savedToken:key)
    }
    func connect(_ password:String) async {
        guard !loggedIn,!joining else{return}
        guard let profile else{message=friendly(PhoneProblem.profile);return}
        guard !password.isEmpty else{message="请输入 AirOS 管理密码。";return}
        await login(device:profile,password:password,savedToken:nil)
    }
    private func login(device:Device,password:String?,savedToken:String?) async {
        joining=true;message="";connectStage=savedToken==nil ? "正在验证密码…":"正在恢复登录…"
        defer {joining=false;connectStage=""}
        let server=AirConnection(device)
        let id=cycle
        do {
            let key:String
            if let savedToken {key=savedToken}
            else {key=try await server.signIn(password ?? "")}
            guard id==cycle else{return}
            connectStage="正在核对登录会话…"
            guard try await server.confirm(key) else{
                if savedToken != nil {removeSaved();throw PhoneProblem.authentication}
                throw PhoneProblem.sessionRejected
            }
            guard id==cycle else{return}
            api=server;session=key;loggedIn=true;demo=false;offline=true;screen = .pad
            issuedAt=savedToken != nil ? (UserDefaults.standard.object(forKey:"issuedAt") as? Date):Date()
            if savedToken==nil {keepIfRequested(key)}
            let reminder=message
            await refresh()
            guard cycle==id else{return}
            if message.isEmpty && !reminder.isEmpty {message=reminder}
            startPoll();connectionChanged?()
        } catch {
            if cycle==id { message=friendly(error) }
        }
    }
    func renew(_ password:String) async {
        guard let api,loggedIn,!demo,!busy,!onCall,!password.isEmpty else{return}
        let stamp=cycle
        busy=true;revision+=1;renewingError=""
        defer{if cycle==stamp{busy=false}}
        do {
            let key=try await api.signIn(password)
            guard try await api.confirm(key) else{throw PhoneProblem.sessionRejected}
            let newState=try await api.status(key)
            guard cycle==stamp else{return}
            let previous=session
            session=key;issuedAt=Date();message="";keepIfRequested(key)
            renewSheet=false;accept(newState)
            if previous != key {Task{await api.signOut(previous)}}
        } catch{renewingError=friendly(error)}
    }
    func preview() {
        guard !loggedIn && !joining else{return}
        reset();demoDevice=Demo();loggedIn=true;demo=true;screen = .pad
        accept(demoDevice.state);connectionChanged?()
    }
    func disconnect() {
        guard !onCall || demo else{message="请先结束通话，再断开设备。";return}
        let server=api,key=session
        if !demo {removeSaved()}
        reset()
        if let server { Task{await server.signOut(key)} }
    }
    private func reset() {
        cycle=UUID();revision+=1;pollTask?.cancel();demoTask?.cancel()
        dismissRing();lastRing=nil
        voice.stop();state=CallState();accepted=[:];session="";api=nil;number="";dtmf="";pending=nil
        loggedIn=false;demo=false;offline=false;busy=false;message="";warning="";screen = .pad
        confirming=nil;showDisconnect=false;showSound=false;addSheet=false;keypad=false
        since=nil;issuedAt=nil;renewSheet=false;renewingError="";ignored=false;ongoingHere=false;lastSeen=nil
        connectionChanged?()
    }
    func stopForExit() {
        pollTask?.cancel();demoTask?.cancel();dismissRing()
        voice.stop(notify:false)
    }
    private func expired() {
        let wasActive=onCall && !demo
        removeSaved()
        reset()
        message=wasActive ? "登录已失效，Mac 已停止收发声音。电话可能仍在通话中，请到 AirOS 核实。" : friendly(PhoneProblem.authentication)
    }
    private func startPoll(){
        pollTask?.cancel()
        pollTask=Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.loggedIn, !self.demo else{return}
                let delay=self.offline ? 3200 : (self.onCall ? 950:2000)
                try? await Task.sleep(for:.milliseconds(delay))
                guard !Task.isCancelled else{return}
                await self.refresh()
            }
        }
    }
    func refresh() async {
        guard !busy,loggedIn,!demo,let api else{return}
        let stamp=revision,epoch=cycle
        do {
            let status=try await api.status(session)
            guard !Task.isCancelled,epoch==cycle,stamp==revision,!busy else{return}
            if offline {message=""}
            accept(status)
        } catch {
            guard !Task.isCancelled,epoch==cycle,stamp==revision,!busy else{return}
            if error as? PhoneProblem == .authentication {
                do {
                    let valid=try await api.confirm(session)
                    guard !Task.isCancelled,epoch==cycle,stamp==revision,!busy else{return}
                    if valid {handleFailure(PhoneProblem.statusRejected)}else{expired()}
                } catch { if epoch==cycle && stamp==revision {handleFailure(error)} }
            } else { handleFailure(error) }
        }
    }
    private func handleFailure(_ error:Error) {
        if error as? PhoneProblem == .authentication {expired();return}
        if error as? PhoneProblem == .certificate {reset();message=friendly(error);return}
        offline=true
        if voice.live { voice.pause("失去通话状态，已暂停收发声音。请重新确认线路。") }
        dismissRing();lastRing=nil
        message=friendly(error)+(onCall ? " 电话可能仍在通话中。":"")
        connectionChanged?()
    }
    private func accept(_ new:CallState) {
        let previous=state,was=onCall
        let wasOffline=offline
        offline=false;lastSeen=Date();state=new
        if let command=confirming,!command.permits(old:previous,fresh:new){confirming=nil}
        if new.incoming { renewSheet=false;keypad=false;addSheet=false;showSound=false;showDisconnect=false }
        if new.invite?.id != previous.invite?.id || new.invite?.number != previous.invite?.number {ignored=false}
        if let invite=new.invite,!ignored {
            let key=invite.id+"/"+invite.number
            if key != lastRing {lastRing=key;beginRing()}
        } else if lastRing != nil {dismissRing();lastRing=nil}
        if let pending {
            if let matching=new.lines.first(where:{$0.direction=="MO" && !$0.isHeld && ($0.outgoing || $0.established) && Telephone.matches($0.number,pending)}) {
                accepted[matching.id]=pending;self.pending=nil
            } else if new.incoming || Date().timeIntervalSince(pendingTime)>8 {
                self.pending=nil
                if !new.incoming {message="未确认新呼叫已建立。请检查线路与 IMS。"}
            }
        }
        if new.idle && pending == nil {
            if was { finishCall() }
        } else {
            if new.active != nil && since==nil { since=Date() }
            if new.active == nil {keypad=false;dtmf=""}
            if !new.single || new.held==nil {addSheet=false}
            if new.count>0 {
                let activeIds=Set(new.lines.map(\.id));accepted=accepted.filter{activeIds.contains($0.key)}
            }
            updateMedia()
        }
        if wasOffline || was != onCall || new.incoming != previous.incoming || new.ims != previous.ims {connectionChanged?()}
    }
    private func finishCall() {
        handoffTask=voice.stop()
        accepted.removeAll();pending=nil;since=nil;dtmf="";keypad=false;warning="";showSound=false;addSheet=false;confirming=nil
        ongoingHere=false
    }
    private func updateMedia() {
        let allowed = state.complete && state.active != nil && state.lines.filter{$0.established}.allSatisfy { row in
            guard let n=accepted[row.id] else{return false}
            return Telephone.matches(n,row.number)
        }
        ongoingHere=allowed
        guard allowed else {
            if voice.live || voice.suspended { handoffTask=voice.stop(notify:state.idle); }
            return
        }
        guard !voice.live,!voice.suspended else{return}
        if demo {voice.startDemo();return}
        guard let api else{return}
        if let pendingStop=handoffTask {
            let epoch=cycle
            Task { [weak self] in
                await pendingStop.value
                guard let self,self.cycle==epoch, self.ongoingHere, !self.voice.live, !self.voice.suspended, !self.offline else{return}
                self.handoffTask=nil
                self.updateMedia()
            }
            return
        }
        voice.begin(api,token:session)
    }
    func takeAudio() async {
        guard canAct,!demo, let api, state.complete,state.active != nil else{return}
        let before=state,stamp=cycle
        busy=true;revision+=1;defer{if stamp==cycle{busy=false}}
        voice.cancelTest()
        _=await voice.askPermission()
        do {
            let fresh=try await api.status(session)
            guard stamp==cycle else{return}
            guard fresh.sameGroup(as:before) else{accept(fresh);throw PhoneProblem.ambiguous}
            for l in fresh.lines where l.established {accepted[l.id]=l.number}
            if voice.suspended || voice.live {handoffTask=voice.stop()}
            accept(fresh)
        } catch {if stamp==cycle {if error as? PhoneProblem == .ambiguous{message=friendly(error)}else{handleFailure(error)}}}
    }
    func ignoreRing() { ignored=true;dismissRing() }
    private func beginRing() {
        dismissRing();voice.cancelTest()
        incomingChanged?(true)
        if demo {return}
        requestAttention=NSApp.requestUserAttention(.criticalRequest)
        ringTask=Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.state.incoming, !self.ignored else{return}
                if self.ringSound && self.state.active == nil {NSSound.beep()}
                try? await Task.sleep(for:.seconds(3))
            }
        }
    }
    private func dismissRing(){
        ringTask?.cancel();ringTask=nil
        if let requestAttention {NSApp.cancelUserAttentionRequest(requestAttention); self.requestAttention=nil}
        incomingChanged?(false)
    }
    func simulateRing() {
        guard demo,!busy else{return}
        demoDevice.ring();accept(demoDevice.state)
    }
    func putNumber(_ number:String){self.number=number;screen = .pad;message=""}
    func key(_ v:String) {
        guard !busy else{return}
        if keypad && state.active != nil {
            guard dtmf.count<32 else{dtmf="";return}
            dtmf+=v
            Task{await perform(.digit(v))}
        } else if number.count<26 { number+=v; message="" }
    }
    func request(_ command:PhoneCommand) {
        guard canAct else{return}
        guard (try? command.payload()) != nil else {message=friendly(PhoneProblem.invalidNumber);return}
        guard command.permits(old:state,fresh:state) else{message=friendly(PhoneProblem.ambiguous);return}
        if !demo {
            switch command {
            case .dial,.add,.merge,.endAll: confirming=command;return
            default:break
            }
        }
        Task{await perform(command)}
    }
    func perform(_ command:PhoneCommand) async {
        guard canAct else{return}
        let old=state,epoch=cycle
        guard command.permits(old:old,fresh:old) else{message=friendly(PhoneProblem.ambiguous);return}
        busy=true;revision+=1;message="";warning=""
        defer { if epoch==cycle {busy=false} }
        if demo {runSim(command);return}
        guard let api else{return}
        switch command {
        case .dial,.answer,.answerWaiting:
            voice.cancelTest()
            if voice.permission == .notDetermined { _=await voice.askPermission() }
        default:break
        }
        guard epoch==cycle else{return}
        var operationSent=false
        do {
            let fresh=try await api.status(session)
            guard !Task.isCancelled,epoch==cycle else{return}
            guard command.permits(old:old,fresh:fresh) else {accept(fresh);throw PhoneProblem.ambiguous}
            operationSent=true
            let result=try await api.send(command,token:session)
            guard epoch==cycle else{return}
            register(command,before:fresh)
            if let result {accept(result)}
            try? await Task.sleep(for:.milliseconds(260))
            guard epoch==cycle else{return}
            let check=try await api.status(session)
            guard epoch==cycle else{return}
            accept(check)
            if command == .merge && !check.conference {warning="合并请求已发送，等待运营商确认。"}
            if command == .swap && fresh.sameGroup(as:check) {warning="尚未确认线路切换，请查看状态。"}
        } catch {
            guard epoch==cycle else{return}
            if error as? PhoneProblem == .authentication || error as? PhoneProblem == .certificate {handleFailure(error);return}
            let reason=friendly(error)
            if operationSent {
                if let live=try? await api.status(session),epoch==cycle {accept(live);message=reason+" 请核对当前线路，操作不会自动重发。"}
                else if epoch==cycle {handleFailure(error)}
            } else if error as? PhoneProblem == .ambiguous {message=reason}
            else {handleFailure(error)}
        }
    }
    private func register(_ command:PhoneCommand,before:CallState) {
        switch command {
        case .dial(let n),.add(let n):pending=n;pendingTime=Date();number="";addSheet=false
        case .answer,.answerWaiting:
            if let item=before.invite {accepted[item.id]=item.number}
            returnToMain?()
        case .merge:
            for line in before.lines {accepted[line.id]=line.number}
        default:break
        }
    }
    private func runSim(_ command:PhoneCommand) {
        do {
            let old=state
            try demoDevice.apply(command)
            register(command,before:old);accept(demoDevice.state)
            if demoDevice.state.lines.contains(where:{$0.outgoing}) {
                demoTask?.cancel()
                demoTask=Task { [weak self] in
                    for value in [3,0] {
                        try? await Task.sleep(for:.milliseconds(680))
                        guard let self,!Task.isCancelled,self.demo,self.demoDevice.state.lines.contains(where:{$0.outgoing}) else{return}
                        self.demoDevice.advance(value);self.accept(self.demoDevice.state)
                    }
                }
            }
        } catch { message=friendly(error) }
    }
    func demoTick() {
        if demo && voice.live {voice.demoLevels(Date().timeIntervalSinceReferenceDate)}
    }
}
