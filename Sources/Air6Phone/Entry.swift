import SwiftUI
import AppKit
import Air6Kit

struct RingBanner:View {
    @ObservedObject var phone:Phone
    var body:some View {
        HStack(spacing:14){
            VStack(alignment:.leading,spacing:5){
                Text(phone.state.invite?.waiting==true ? "Air6 · 呼叫等待":"Air6 · 来电").font(.caption).foregroundStyle(.secondary)
                Text(phone.hideNumber ? "移动电话":(phone.state.invite?.pretty ?? "未知号码"))
                    .font(.system(size:17,weight:.semibold,design:.rounded)).lineLimit(1).minimumScaleFactor(0.65)
            }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle()).onTapGesture{phone.returnToMain?()}
            WaitingControls(phone:phone,floating:true)
        }.padding(19).frame(width:354,height:96).clearPanel().padding(8)
    }
}

@MainActor final class AppHost:NSObject,NSApplicationDelegate,NSWindowDelegate {
    let phone=Phone()
    let alerts=IncomingAlerts()
    private var window:NSWindow!
    private var panel:NSPanel?
    private var item:NSStatusItem?
    private let helpTitle="Air6 电话 Beta"
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        menu();alerts.setup(phone)
        let root=Dashboard(phone:phone)
        let view=NSHostingView(rootView:root)
        let win=NSWindow(contentRect:NSRect(x:0,y:0,width:854,height:684),styleMask:[.titled,.resizable,.closable,.miniaturizable,.fullSizeContentView],backing:.buffered,defer:false)
        window=win;win.isReleasedWhenClosed=false;win.delegate=self
        win.title=helpTitle;win.titlebarAppearsTransparent=true;win.titleVisibility = .hidden
        win.isMovableByWindowBackground=true
        win.contentView=view;win.contentMinSize=NSSize(width:780,height:648)
        win.center()
        if !CommandLine.arguments.contains("--preview") {win.setFrameAutosaveName("Air6PhonePrimary")}
        let bar=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        item=bar
        bar.button?.target=self;bar.button?.action=#selector(open)
        phone.incomingChanged={ [weak self] active in self?.ring(active) }
        phone.returnToMain={ [weak self] in self?.open() }
        phone.connectionChanged={ [weak self] in self?.syncIcon() }
        syncIcon()
        if CommandLine.arguments.contains("--preview") {phone.preview()} else {Task {await phone.resumeIfPossible()}}
        open()
    }
    func syncIcon() {
        let symbol = phone.state.incoming ? "phone.badge.waveform.fill": (phone.onCall ? "phone.fill":"phone")
        let img=NSImage(systemSymbolName:symbol,accessibilityDescription:"打开 Air6 电话") ?? NSImage(systemSymbolName:"phone.fill",accessibilityDescription:"打开 Air6 电话")
        img?.isTemplate=true
        item?.button?.image=img
        item?.button?.toolTip=phone.demo ? "Air6 电话 · 模拟模式":(phone.onCall ? phone.phase:(phone.loggedIn && !phone.offline ? "Air6 已连接":"Air6 未连接"))
    }
    func ring(_ active:Bool) {
        alerts.changed(active)
        panel?.orderOut(nil);panel=nil
        guard active,let screen=window.screen ?? NSScreen.main, !(NSApp.isActive && window.isVisible && !window.isMiniaturized) else{return}
        let p=NSPanel(contentRect:NSRect(x:0,y:0,width:370,height:112),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.isOpaque=false;p.backgroundColor = .clear;p.hasShadow=true;p.isReleasedWhenClosed=false
        p.level = .floating;p.hidesOnDeactivate=false
        p.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
        p.contentView=NSHostingView(rootView:RingBanner(phone:phone))
        let area=screen.visibleFrame
        p.setFrameTopLeftPoint(NSPoint(x:area.maxX-386,y:area.maxY-13));p.orderFrontRegardless()
        panel=p
    }
    @objc func open() {
        panel?.orderOut(nil)
        if window.isMiniaturized {window.deminiaturize(nil)}
        window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {open();return true}
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {false}
    func windowShouldClose(_ sender:NSWindow)->Bool {
        if !phone.loggedIn || !phone.onCall {phone.voice.cancelTest()}
        sender.orderOut(nil)
        if phone.state.incoming && !phone.ignored {ring(true)}
        return false
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        if phone.onCall && !phone.demo {
            let a=NSAlert()
            a.messageText="仍有电话在进行"
            a.informativeText="退出只会停止 Mac 的声音和来电提醒。SIM 卡上的通话可能继续计费。"
            a.addButton(withTitle:"返回通话");a.addButton(withTitle:"仍然退出")
            if a.runModal() == .alertFirstButtonReturn {open();return .terminateCancel}
        }
        alerts.endPreview();alerts.clearActual();phone.stopForExit()
        if let item {NSStatusBar.system.removeStatusItem(item)}
        return .terminateNow
    }
    @objc func showSound(){open();if phone.onCall {phone.showSound=true}else{phone.screen = .sound}}
    @objc func simulation(){alerts.preview()}
    @objc func messages(){open();if !phone.onCall{phone.screen = .sms}}
    @objc func cellular(){open();if !phone.onCall{phone.screen = .ims}}
    @objc func dialPad(){open();if !phone.onCall {phone.screen = .pad}}
    @objc func recent(){open();if !phone.onCall {phone.screen = .recents}}
    func menu() {
        let main=NSMenu()
        func submenu(_ label:String)->NSMenu {
            let item=NSMenuItem();let m=NSMenu(title:label);item.submenu=m;main.addItem(item);return m
        }
        func add(_ m:NSMenu,_ title:String,_ sel:Selector,_ key:String="",_ target:AnyObject?=nil) {
            let i=m.addItem(withTitle:title,action:sel,keyEquivalent:key);i.target=target
        }
        let app=submenu(helpTitle)
        add(app,"关于 "+helpTitle,#selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        app.addItem(.separator())
        add(app,"声音与设备…",#selector(showSound),",",self)
        app.addItem(.separator())
        add(app,"隐藏 "+helpTitle,#selector(NSApplication.hide(_:)),"h")
        add(app,"退出 "+helpTitle,#selector(NSApplication.terminate(_:)),"q")
        let edit=submenu("编辑")
        add(edit,"撤销",Selector(("undo:")),"z")
        add(edit,"重做",Selector(("redo:")),"Z")
        edit.addItem(.separator())
        add(edit,"剪切",#selector(NSText.cut(_:)),"x")
        add(edit,"复制",#selector(NSText.copy(_:)),"c")
        add(edit,"粘贴",#selector(NSText.paste(_:)),"v")
        add(edit,"全选",#selector(NSText.selectAll(_:)),"a")
        let display=submenu("显示")
        add(display,"拨号键盘",#selector(dialPad),"1",self)
        add(display,"最近通话",#selector(recent),"2",self)
        add(display,"声音与设备",#selector(showSound),"3",self)
        add(display,"短信",#selector(messages),"4",self)
        add(display,"IMS 与网络",#selector(cellular),"5",self)
        display.addItem(.separator())
        add(display,"模拟来电通知",#selector(simulation),"",self)
        let w=submenu("窗口")
        add(w,"打开主窗口",#selector(open),"0",self)
        add(w,"最小化",#selector(NSWindow.performMiniaturize(_:)),"m")
        add(w,"关闭窗口",#selector(NSWindow.performClose(_:)),"w")
        NSApp.windowsMenu=w;NSApp.mainMenu=main
    }
}

@main struct Air6PhoneApp {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--hardware-check"){exit(HardwareCheck.run())}
        let app=NSApplication.shared
        let delegate=AppHost()
        app.delegate=delegate
        withExtendedLifetime(delegate){app.run()}
    }
}
