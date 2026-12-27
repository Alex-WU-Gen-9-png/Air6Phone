import Foundation
import SwiftUI
import AppKit
import Air6Kit
import AVFoundation

enum Screen:String,CaseIterable,Identifiable {
    case pad="拨号键盘",recents="最近通话",sms="短信",ims="IMS 与网络",sound="声音与设备"
    var id:String {rawValue}
    var symbol:String {switch self{case .pad:return "circle.grid.3x3.fill";case .recents:return "clock.fill";case .sms:return "message.fill";case .ims:return "antenna.radiowaves.left.and.right";case .sound:return "waveform"}}
}

@MainActor final class Phone:ObservableObject {
    @Published var screen:Screen = .pad {didSet{if screen == .sms && oldValue != .sms {requestMailboxUpdate()}}}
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
    @Published private(set) var profiles:[DeviceProfile]=[]
    @Published private(set) var profile:Device?
    @Published var manageDevices=false
    @Published private(set) var radio:Telemetry?
    @Published private(set) var readingRadio=false
    @Published var serviceNotice=""
    @Published private(set) var serviceBusy=false
    @Published private(set) var inbox=Mailbox()
    @Published private(set) var smsMode:MailboxMode = .manual
    @Published private(set) var refreshingSMS=false
    @Published private(set) var mailboxError=""
    var mailbox:[SMSItem] {inbox.rows}
    var didSync:Bool {inbox.refreshed != nil}
    var unreadCount:Int {
        if !didSync && mailbox.isEmpty && !demo {return radio?.unread ?? 0}
        return inbox.unread
    }
    private var mailboxLoop:Task<Void,Never>?
    private var mailboxFetch:Task<Void,Never>?
    private var mailboxGate=MailboxGate()
    private var nextMail=Date.distantPast
    private var automaticMailPending=false
    var canResumeSMS:Bool {serviceAllowed && !demo && !showCompose && !renewSheet && !manageDevices && confirming==nil && !showDisconnect && requestSMS==nil && requestIms==nil && state.idle}
    @Published private(set) var smsResponse=""
    @Published var showCompose=false
    @Published var smsTarget=""
    @Published var smsBody=""
    @Published var requestSMS:SMSDraft?
    @Published private(set) var smsSuccess=0
    @Published var requestIms:IMSSetting?
    @Published var systemRingEnabled=UserDefaults.standard.bool(forKey:"systemRingEnabled")
    @Published var notificationStatus=""
    var toggleAlerts:((Bool)->Void)?
    var simulateNotification:(()->Void)?
    private var radioTask:Task<Void,Never>?
    private var prefStore:UserDefaults
    private var original:Device?
    var canSwitch:Bool {!busy && !onCall && !joining && !serviceBusy && !demo}
    var serviceAllowed:Bool {loggedIn && !offline && !busy && !onCall && !serviceBusy && !joining}
    var activeName:String {profiles.first{$0.device==profile}?.name ?? "AirOS"}
    var simName:String {demo ? "模拟线路":radio?.carrier ?? activeName}
    var imsStatus:String {demo ? "模拟模式":state.details.label}
    private func pref(_ name:String)->String {
        guard let profile,profile != original else{return name}
        return "profile."+profile.identity+"."+name
    }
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
    var profileLabel:String {profile?.endpoint ?? "未配对"}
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
    init(store:UserDefaults = .standard,bundled:Device?=SessionVault.original) {
        prefStore=store;original=bundled
        var result=[DeviceProfile]()
        if let bundled {result.append(DeviceProfile(name:"Air6",device:bundled))}
        if let data=store.data(forKey:"paired.devices.v1"),let saved=try? JSONDecoder().decode([DeviceProfile].self,from:data){
            for item in saved {
                if let index=result.firstIndex(where:{$0.device==item.device}) {result[index]=item}
                else{result.append(item)}
            }
        }
        profiles=result
        let selected=store.string(forKey:"active.device.v1")
        profile=result.first{$0.id==selected}?.device ?? result.first?.device
        remember=store.bool(forKey:pref("rememberAirOS"))
        loadMailboxMode()
        voice.failedLogin = { [weak self] in self?.expired() }
    }
    func showError(_ text:String) {message=text}
    @Published var remember=false
    @Published var renewSheet=false
    @Published var renewingError=""
    @Published var connectStage=""
    @Published private(set) var issuedAt:Date?
    private var saved:Bool {prefStore.bool(forKey:pref("hasAirOSSession"))}
    var canResume:Bool {profile != nil && remember && saved && !loggedIn && !joining}
    private var restoreTask:Task<Void,Never>?
    private var restoreTries=0
    private func stopRestore(){
        restoreTask?.cancel();restoreTask=nil;restoreTries=0
    }
    private func scheduleRestore(){
        guard restoreTries<3 else{return}
        let delay=[2,5,12][restoreTries];restoreTries+=1
        let epoch=cycle
        restoreTask=Task { [weak self] in
            try? await Task.sleep(for:.seconds(delay))
            guard let self,!Task.isCancelled,epoch==self.cycle,self.canResume else{return}
            self.restoreTask=nil
            await self.resumeIfPossible()
        }
    }
    func retrySavedSession() async {
        guard canResume else{return}
        stopRestore()
        await resumeIfPossible()
    }
    private func removeSaved() {
        guard let profile,saved else{return}
        if SessionVault(device:profile).remove(){
            prefStore.removeObject(forKey:pref("hasAirOSSession"))
            prefStore.removeObject(forKey:pref("issuedAt"))
        }
    }
    private func keepIfRequested(_ key:String) {
        guard let profile else{return}
        prefStore.set(remember,forKey:pref("rememberAirOS"))
        guard remember else{removeSaved();return}
        if SessionVault(device:profile).store(key) {
            prefStore.set(true,forKey:pref("hasAirOSSession"))
            prefStore.set(issuedAt ?? Date(),forKey:pref("issuedAt"))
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
        stopRestore()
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
            stopRestore()
            api=server;session=key;loggedIn=true;demo=false;offline=true;screen = .pad
            issuedAt=savedToken != nil ? (prefStore.object(forKey:pref("issuedAt")) as? Date):Date()
            if savedToken==nil {keepIfRequested(key)}
            let reminder=message
            await refresh()
            guard cycle==id else{return}
            if message.isEmpty && !reminder.isEmpty {message=reminder}
            startPoll();startTelemetry();startMailboxLoop();connectionChanged?()
        } catch {
            if cycle==id {
                message=friendly(error)
                if savedToken != nil && error as? PhoneProblem == .networkPermission {scheduleRestore()}
            }
        }
    }
    func renew(_ password:String) async {
        guard let api,loggedIn,!demo,!busy,!onCall,!serviceBusy,!password.isEmpty else{return}
        let stamp=cycle
        busy=true;revision+=1;renewingError=""
        defer{if cycle==stamp{busy=false}}
        do {
            let key=try await api.signIn(password)
            guard try await api.confirm(key) else{throw PhoneProblem.sessionRejected}
            let newState=try await api.status(key)
            guard cycle==stamp else{return}
            let previous=session
            cancelMailboxRead();session=key;issuedAt=Date();message="";keepIfRequested(key);requestMailboxUpdate()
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
        guard (!onCall || demo) && !serviceBusy else{message="请先结束通话，再断开设备。";return}
        let server=api,key=session
        if !demo {removeSaved()}
        reset()
        if let server { Task{await server.signOut(key)} }
    }
    private func reset() {
        stopRestore();cycle=UUID();revision+=1;pollTask?.cancel();demoTask?.cancel()
        dismissRing();lastRing=nil
        clearServices()
        voice.stop();state=CallState();accepted=[:];session="";api=nil;number="";dtmf="";pending=nil
        loggedIn=false;demo=false;offline=false;busy=false;message="";warning="";screen = .pad
        confirming=nil;showDisconnect=false;showSound=false;addSheet=false;keypad=false
        since=nil;issuedAt=nil;renewSheet=false;renewingError="";ignored=false;ongoingHere=false;lastSeen=nil
        connectionChanged?()
    }
    func stopForExit() {
        stopRestore();stopMailboxLoop();radioTask?.cancel();pollTask?.cancel();demoTask?.cancel();dismissRing()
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
        if !new.idle {cancelMailboxRead()}
        else if was || wasOffline {requestMailboxUpdate()}
        if let command=confirming,!command.permits(old:previous,fresh:new){confirming=nil}
        if new.incoming {manageDevices=false;showCompose=false;requestSMS=nil;requestIms=nil;renewSheet=false;keypad=false;addSheet=false;showSound=false;showDisconnect=false }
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
            if voice.live || voice.suspended { handoffTask=voice.stop(notify:state.idle,preserveMute:true); }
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
        let outgoing = state.single && state.active?.direction=="MO" ? state.active?.number:nil
        voice.begin(api,token:session,outgoing:outgoing,lineID:state.active?.id)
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
            if voice.suspended || voice.live {handoffTask=voice.stop(preserveMute:true)}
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
        if case .dial=command,serviceBusy {message="设备正在处理短信或网络设置，请稍候。";return}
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
        if case .dial=command,serviceBusy {return}
        let old=state,epoch=cycle
        guard command.permits(old:old,fresh:old) else{message=friendly(PhoneProblem.ambiguous);return}
        cancelMailboxRead()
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

extension Phone {
    func switchTo(_ target:DeviceProfile) {
        guard canSwitch,target.device != profile,profiles.contains(target) else{return}
        let old=api,key=session,keep=saved
        reset()
        profile=target.device;remember=prefStore.bool(forKey:pref("rememberAirOS"));loadMailboxMode()
        prefStore.set(target.id,forKey:"active.device.v1")
        if let old,!keep {Task{await old.signOut(key)}}
        let stamp=cycle
        Task{if stamp==cycle {await resumeIfPossible()}}
    }
    func saveProfile(_ p:DeviceProfile,activate:Bool) {
        guard canSwitch else{return}
        if let i=profiles.firstIndex(where:{$0.device==p.device}){profiles[i]=p}
        else{profiles.append(p)}
        persistProfiles()
        if activate && p.device != profile {switchTo(p)}
    }
    func isRemovable(_ p:DeviceProfile)->Bool {canSwitch && p.device != profile && p.device != original}
    func forget(_ p:DeviceProfile) {
        guard isRemovable(p) else{return}
        let base="profile."+p.id+"."
        if prefStore.bool(forKey:base+"hasAirOSSession") && !SessionVault(device:p.device).remove(){
            serviceNotice="钥匙串暂时无法访问，设备仍然保留。";return
        }
        for key in ["hasAirOSSession","rememberAirOS","issuedAt","mailboxMode.v1"]{prefStore.removeObject(forKey:base+key)}
        profiles.removeAll{$0.id==p.id};persistProfiles()
    }
    private func persistProfiles(){if let data=try? JSONEncoder().encode(profiles){prefStore.set(data,forKey:"paired.devices.v1")}}
    private func clearServices(){
        radioTask?.cancel();radioTask=nil
        stopMailboxLoop();inbox=Mailbox();mailboxError=""
        radio=nil;readingRadio=false;serviceBusy=false;serviceNotice="";smsResponse=""
        smsTarget="";smsBody="";smsSuccess=0;requestSMS=nil;requestIms=nil
        showCompose=false;manageDevices=false
    }
    private func startTelemetry(){
        radioTask?.cancel()
        let stamp=cycle
        radioTask=Task{[weak self] in
            while !Task.isCancelled {
                guard let self,self.loggedIn,self.cycle==stamp,!self.demo else{return}
                if self.serviceAllowed {await self.refreshRadio()}
                try? await Task.sleep(for:.seconds(self.screen == .ims ? 12:40))
            }
        }
    }
    func refreshRadio() async {
        guard serviceAllowed,!readingRadio,!demo,let api else{return}
        let stamp=cycle
        readingRadio=true
        defer {if stamp==cycle {readingRadio=false}}
        do {
            let value=try await api.telemetry(session)
            if stamp==cycle && !Task.isCancelled {
                let changed=radio?.unread != value.unread
                radio=value
                if changed {requestMailboxUpdate()}
                if serviceNotice.hasPrefix("设备信息"){serviceNotice=""}
            }
        } catch {
            if stamp==cycle && !Task.isCancelled {serviceNotice="设备信息刷新失败。"+friendly(error)}
        }
    }
    func openCompose(){smsResponse="";showCompose=true}
    private func loadMailboxMode(){
        let saved=prefStore.string(forKey:pref("mailboxMode.v1"))
        let initial=profile != nil && profile==original ? Bundle.main.object(forInfoDictionaryKey:"Air6DefaultSMSMode") as? String:nil
        smsMode=MailboxMode(rawValue:saved ?? initial ?? "") ?? .manual
    }
    func setMailboxMode(_ mode:MailboxMode){
        guard !demo,profile != nil,!onCall,!serviceBusy else{return}
        stopMailboxLoop();smsMode=mode
        prefStore.set(mode.rawValue,forKey:pref("mailboxMode.v1"))
        mailboxError="";smsResponse=""
        if loggedIn {startMailboxLoop()}
    }
    private func cancelMailboxRead(){
        guard mailboxGate.inFlight != nil else{return}
        mailboxGate.invalidate();mailboxFetch?.cancel();mailboxFetch=nil;refreshingSMS=false
        nextMail=Date.distantPast
    }
    private func stopMailboxLoop(){
        mailboxLoop?.cancel();mailboxLoop=nil;cancelMailboxRead()
        mailboxGate=MailboxGate();nextMail=Date.distantPast;automaticMailPending=false
    }
    private func startMailboxLoop(){
        mailboxLoop?.cancel()
        guard smsMode != .manual,loggedIn,!demo else{return}
        let epoch=cycle
        nextMail=Date.distantPast
        mailboxLoop=Task{[weak self] in
            while !Task.isCancelled {
                guard let self,self.loggedIn,self.cycle==epoch else{return}
                self.runMailboxTick()
                try? await Task.sleep(for:.seconds(1))
            }
        }
    }
    func requestMailboxUpdate(){
        guard loggedIn,!demo,smsMode != .manual else{return}
        automaticMailPending=true
    }
    private func runMailboxTick(){
        guard canResumeSMS,!refreshingSMS,smsMode != .manual,!readingRadio else{return}
        if automaticMailPending {
            let floor=smsMode == .readOnly ? 2.0:10.0
            if let date=inbox.refreshed,Date().timeIntervalSince(date)<floor {return}
            automaticMailPending=false
        }else if Date()<nextMail {return}
        beginMailboxRead(manual:false)
    }
    private func beginMailboxRead(manual:Bool){
        guard serviceAllowed,!demo,let api,let id=mailboxGate.begin() else{return}
        automaticMailPending=false
        let epoch=cycle,key=session,mode=smsMode
        refreshingSMS=true
        if manual {smsResponse=""}
        mailboxFetch=Task { [weak self] in
            do {
                let list=try await api.smsList(key,mode:mode)
                guard let self,!Task.isCancelled,self.cycle==epoch,self.mailboxGate.finish(id,success:true) else{return}
                self.refreshingSMS=false;self.mailboxFetch=nil;self.mailboxError=""
                guard !self.onCall,!self.offline,self.session==key else{self.nextMail = .distantPast;return}
                self.inbox=Mailbox(rows:list)
                self.nextMail=Date().addingTimeInterval(Double(mode.delay(foreground:self.screen == .sms,failures:0)))
                if manual {self.smsResponse="已同步 \(self.mailbox.count) 条短信。"}
            }catch {
                guard let self,!Task.isCancelled,self.cycle==epoch,self.mailboxGate.finish(id,success:false) else{return}
                self.mailboxFetch=nil;self.refreshingSMS=false
                self.nextMail=Date().addingTimeInterval(Double(mode.delay(foreground:self.screen == .sms,failures:self.mailboxGate.failures)))
                if mode == .readOnly && error as? PhoneProblem == .request(404) {
                    self.nextMail=Date().addingTimeInterval(180)
                    self.mailboxError="这台设备没有安装只读接口。未调用基带导入。请在同步菜单中选择可用的方式。"
                } else {
                    self.mailboxError=(mode == .readOnly ? "只读同步失败，已保留上次结果。":"同步失败。")+friendly(error)
                }
            }
        }
    }
    func syncMessages() async {
        guard serviceAllowed else{return}
        if demo {
            inbox=Mailbox(rows:[
                SMSItem(raw:["id":1,"phone":"+1 415 555 0148","read":false,"type":"received","text":"这条消息仅用于离线预览。","timeStr":"示例"]),
                SMSItem(raw:["id":2,"phone":"+1 415 555 0133","read":true,"type":"sent","text":"模拟发送成功。","timeStr":"示例"])
            ].compactMap{$0})
            return
        }
        beginMailboxRead(manual:true)
        await mailboxFetch?.value
    }
    func smsAction(_ cmd:SMSAction) async {
        guard serviceAllowed else{return}
        cancelMailboxRead()
        let stamp=cycle
        serviceBusy=true;smsResponse=""
        defer {if stamp==cycle{serviceBusy=false}}
        do {
            var parts=0
            if !demo {
                guard let api else{return}
                let check=try await api.status(session)
                guard stamp==cycle else{return}
                guard check.idle && !onCall else{throw PhoneProblem.busy}
                parts=try await api.sms(cmd,token:session)
            }
            guard stamp==cycle else{return}
            switch cmd {
            case .read(let id):inbox.markRead(id)
            case .readAll:inbox.markRead(nil)
            case .send(let d):
                smsTarget="";smsBody="";showCompose=false
                smsResponse=demo ? "本次为模拟发送，没有使用 SIM。":"基带已接受发送请求"+(parts>0 ? "（\(parts) 段）。":"。")
                let next=min(0,mailbox.map(\.id).min() ?? 0)-1
                if let item=SMSItem(raw:["id":max(1,Int.max+next-smsSuccess),"type":"sent","phone":d.recipient,"text":d.content,"timeStr":"刚刚"]){inbox.sent(item)}
                smsSuccess+=1
            }
            requestMailboxUpdate()
        }catch{
            if stamp==cycle {
                if case .send=cmd {smsResponse="未确认发送。请先核实发件记录，App 不会自动重发。"+friendly(error)}
                else {smsResponse=friendly(error)}
            }
        }
    }
    func applyIMS(_ setting:IMSSetting) async {
        guard serviceAllowed,!demo,let api,!readingRadio else{return}
        let stamp=cycle
        serviceBusy=true;serviceNotice=""
        defer{if stamp==cycle {serviceBusy=false}}
        do {
            let fresh=try await api.status(session)
            guard stamp==cycle else{return}
            guard fresh.idle && !onCall && fresh.details.apn==state.details.apn && fresh.details.enabled==state.details.enabled else{throw PhoneProblem.ambiguous}
            let response=try await api.applyIMS(setting,token:session)
            guard stamp==cycle else{return}
            let after=try await api.status(session)
            guard stamp==cycle else{return}
            accept(after)
            switch setting {
            case .enabled(let e):guard response.details.enabled==e && after.details.enabled==e else{throw PhoneProblem.rejected}
            case .apn(let s):guard after.details.apn==s && after.details.enabled==true else{throw PhoneProblem.rejected}
            }
            serviceNotice="设备已确认 IMS 设置，注册状态将继续刷新。"
        }catch{if stamp==cycle{serviceNotice="没有确认 IMS 变更。"+friendly(error)}}
    }
}
