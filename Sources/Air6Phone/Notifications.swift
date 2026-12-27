import SwiftUI
import AppKit
import UserNotifications
import Air6Kit

/// A simulation has no reference to a modem or credentials. Its only effects are
/// the presentation and dismissal of a local test banner.
@MainActor final class IncomingAlerts:NSObject,UNUserNotificationCenterDelegate {
    private weak var phone:Phone?
    private var actualID:String?
    private var observed:CallState?
    private var previewID:String?
    private var previewPanel:NSPanel?
    private var previewTimeout:Task<Void,Never>?
    private var enabled:Bool {UserDefaults.standard.bool(forKey:"systemRingEnabled")}
    private var center:UNUserNotificationCenter {UNUserNotificationCenter.current()}
    func setup(_ p:Phone){
        phone=p
        center.delegate=self
        let actions=[
            UNNotificationAction(identifier:"answer",title:"接听",options:[.foreground,.authenticationRequired]),
            UNNotificationAction(identifier:"end",title:"拒接",options:[.destructive,.authenticationRequired])]
        let wait=[
            UNNotificationAction(identifier:"waiting",title:"接听等待来电",options:[.foreground,.authenticationRequired]),
            UNNotificationAction(identifier:"ignore",title:"忽略提醒",options:[])]
        let sample=[
            UNNotificationAction(identifier:"testYes",title:"模拟接听",options:[]),
            UNNotificationAction(identifier:"testNo",title:"关闭",options:[])]
        center.setNotificationCategories([
            .init(identifier:"air6.call",actions:actions,intentIdentifiers:[],options:[]),
            .init(identifier:"air6.wait",actions:wait,intentIdentifiers:[],options:[]),
            .init(identifier:"air6.preview",actions:sample,intentIdentifiers:[],options:[])])
        p.simulateNotification={ [weak self] in self?.preview() }
        p.toggleAlerts={ [weak self] flag in self?.setEnabled(flag) }
    }
    private func setEnabled(_ flag:Bool) {
        if !flag {
            UserDefaults.standard.set(false,forKey:"systemRingEnabled")
            phone?.systemRingEnabled=false;phone?.notificationStatus="已使用 App 自带的浮动提醒。"
            clearActual();return
        }
        Task{
            let ok=(try? await center.requestAuthorization(options:[.alert,.sound])) ?? false
            UserDefaults.standard.set(ok,forKey:"systemRingEnabled")
            phone?.systemRingEnabled=ok
            phone?.notificationStatus=ok ? "已开启 macOS 来电通知。":"没有通知权限，仍会使用应用内浮窗。"
        }
    }
    func clearActual(){
        if let id=actualID {clear(id)}
        actualID=nil;observed=nil
    }
    private func clear(_ id:String){
        center.removePendingNotificationRequests(withIdentifiers:[id])
        center.removeDeliveredNotifications(withIdentifiers:[id])
    }
    func changed(_ show:Bool){
        clearActual()
        guard show,let p=phone else{return}
        endPreview()
        guard enabled,!p.demo,let line=p.state.invite else{return}
        let id="call-"+UUID().uuidString
        actualID=id;observed=p.state
        let text=UNMutableNotificationContent()
        text.title=p.hideNumber ? (line.waiting ? "呼叫等待":"有新来电"):line.pretty
        text.body=p.activeName+" · "+(line.waiting ? "第二路来电":"移动电话")
        text.categoryIdentifier=line.waiting ? "air6.wait":"air6.call"
        text.threadIdentifier="air6.call"
        let request=UNNotificationRequest(identifier:id,content:text,trigger:nil)
        center.add(request){[weak self] _ in Task{@MainActor in if self?.actualID != id {self?.clear(id)}}}
    }
    func preview() {
        guard let phone,!phone.onCall else{return}
        endPreview()
        let id="preview-"+UUID().uuidString
        previewID=id
        if enabled {
            let x=UNMutableNotificationContent();x.title="模拟来电 · Air6 电话"
            x.body="本机演示，不连接 SIM，不开麦。";x.categoryIdentifier="air6.preview"
            center.add(.init(identifier:id,content:x,trigger:nil)){ [weak self] error in
                Task{@MainActor in
                    guard let self,self.previewID==id else{return}
                    if error != nil {self.showPanel(id,false)}
                }
            }
        } else {showPanel(id,false)}
        phone.notificationStatus=enabled ? "已发出模拟通知。系统专注模式可能隐藏通知。":"正在显示模拟来电浮窗。"
        previewTimeout=Task{[weak self] in
            try? await Task.sleep(for:.seconds(25))
            guard !Task.isCancelled,self?.previewID==id else{return}
            self?.endPreview()
        }
    }
    private func showPanel(_ id:String,_ answered:Bool){
        guard previewID==id,let screen=NSScreen.main else{return}
        let p=previewPanel ?? NSPanel(contentRect:NSRect(x:0,y:0,width:380,height:116),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.isOpaque=false;p.backgroundColor = .clear;p.hasShadow=true;p.isReleasedWhenClosed=false
        p.level = .floating;p.hidesOnDeactivate=false
        p.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
        p.contentView=NSHostingView(rootView:SampleCall(answered:answered,accept:{[weak self] in self?.showPanel(id,true)},dismiss:{[weak self] in self?.endPreview()}))
        let area=screen.visibleFrame
        p.setFrameTopLeftPoint(NSPoint(x:area.maxX-394,y:area.maxY-14))
        p.orderFrontRegardless();previewPanel=p
    }
    func endPreview(){
        previewTimeout?.cancel();previewTimeout=nil
        if let id=previewID {clear(id);phone?.notificationStatus="模拟已结束，没有拨出或接听真实电话。"}
        previewID=nil;previewPanel?.orderOut(nil);previewPanel=nil
    }
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification,
        withCompletionHandler completionHandler:@escaping (UNNotificationPresentationOptions)->Void) {
        completionHandler(notification.request.content.categoryIdentifier=="air6.preview" ? [.banner] : [])
    }
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,didReceive response:UNNotificationResponse,
        withCompletionHandler completionHandler:@escaping ()->Void) {
        let id=response.notification.request.identifier,action=response.actionIdentifier
        Task{@MainActor [weak self] in
            defer{completionHandler()}
            guard let self else{return}
            if id==self.previewID {
                if action=="testYes" || action==UNNotificationDefaultActionIdentifier {self.showPanel(id,true)}
                else{self.endPreview()}
                return
            }
            guard id==self.actualID,let p=self.phone,!p.demo,p.state.incoming,
                  let previous=self.observed,p.state.sameGroup(as:previous) else{return}
            switch action {
            case "answer":p.request(.answer)
            case "waiting":p.request(.answerWaiting)
            case "end":if p.state.single && p.state.invite?.ringing==true {p.request(.end)}
            case "ignore":p.ignoreRing()
            default:p.returnToMain?()
            }
        }
    }
}

private struct SampleCall:View {
    var answered:Bool
    var accept:()->Void
    var dismiss:()->Void
    var body:some View {
        HStack(spacing:15) {
            VStack(alignment:.leading,spacing:5){
                Text("Air6 电话 · 本机模拟").font(.caption).foregroundStyle(.secondary)
                Text(answered ? "模拟通话中":"模拟来电").font(.system(size:18,weight:.semibold))
                Text("没有使用 SIM 或麦克风").font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading)
            CallButton(symbol:"phone.down.fill",text:answered ? "结束模拟":"模拟拒接",color:.berry,size:48,showLabel:false,action:dismiss)
            if !answered {CallButton(symbol:"phone.fill",text:"模拟接听",color:.phoneGreen,size:48,showLabel:false,action:accept)}
        }.padding(18).frame(width:362,height:100).clearPanel().padding(8)
    }
}
