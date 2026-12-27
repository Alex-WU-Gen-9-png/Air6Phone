import SwiftUI
import Air6Kit

struct DeviceMenu:View {
    @ObservedObject var phone:Phone
    var body:some View {
        Menu {
            ForEach(phone.profiles){entry in
                Button{
                    if entry.device != phone.profile {phone.switchTo(entry)}
                }label:{
                    if entry.device==phone.profile { Label(entry.name+" · "+entry.device.endpoint,systemImage:"checkmark") }
                    else {Text(entry.name+" · "+entry.device.endpoint)}
                }
            }
            Divider()
            Button("管理设备…",systemImage:"plus.circle"){phone.manageDevices=true}
        }label:{
            HStack(spacing:9){
                Image(systemName:"antenna.radiowaves.left.and.right").font(.system(size:18,weight:.medium))
                    .foregroundStyle(phone.loggedIn && !phone.offline ? Color.ocean:Color.secondary)
                    .frame(width:34,height:34).background(.primary.opacity(0.055),in:Circle())
                VStack(alignment:.leading,spacing:4) {
                    Text(phone.demo ? "离线演示":phone.activeName).font(.system(size:13,weight:.semibold)).lineLimit(1)
                    Text(phone.demo ? "模拟模式":phone.profileLabel).font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength:0)
                Image(systemName:"chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }.padding(7).contentShape(Rectangle())
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal:false,vertical:true)
        .disabled(!phone.canSwitch)
        .help(phone.onCall ? "通话期间不能切换设备":"切换或管理 AirOS 后台")
    }
}

struct DevicesView:View {
    @ObservedObject var phone:Phone
    @Environment(\.dismiss) var dismiss
    @State private var nickname=""
    @State private var address=""
    @State private var port="443"
    @State private var fingerprint=""
    @State private var busy=false
    @State private var trusted=false
    @State private var notice=""
    @State private var editing:DeviceProfile?
    @State private var deleting:DeviceProfile?
    private var device:Device? {
        let pin=fingerprint.lowercased().filter{!$0.isWhitespace && $0 != ":"}
        return try? Device(address:address.trimmingCharacters(in:.whitespacesAndNewlines),certificateSHA256:pin,port:Int(port) ?? -1)
    }
    private var changed:Bool { editing?.device != device || editing==nil }
    func inspect() {
        guard let n=Int(port),(1...65535).contains(n) else{notice="请输入有效的 HTTPS 端口。";return}
        let ip=address.trimmingCharacters(in:.whitespacesAndNewlines)
        busy=true;notice="";trusted=false
        Task {
            defer{busy=false}
            do {fingerprint=try await Device.inspect(address:ip,port:n)}
            catch {notice="未取得证书，请检查局域网 IPv4 地址、HTTPS 端口及访问权限。"}
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack{Text("AirOS 设备").font(.title2.bold());Spacer();Button("完成"){dismiss()}.keyboardShortcut(.cancelAction)}
            InfoLabel(label:"一次只连接一台设备。切换会清除本窗口的通话记录和短信，已有钥匙串会话分别保留。",icon:"lock.shield")
            ScrollView{
                VStack(spacing:8){
                    ForEach(phone.profiles){p in
                        HStack(spacing:10){
                            Image(systemName:p.device==phone.profile ? "checkmark.circle.fill":"wifi.router.fill").foregroundStyle(Color.ocean)
                            VStack(alignment:.leading,spacing:2){Text(p.name).fontWeight(.medium);Text(p.device.endpoint).font(.caption.monospaced()).foregroundStyle(.secondary)}
                            Spacer()
                            Button("编辑"){
                                editing=p;nickname=p.name;address=p.device.address;port=String(p.device.port);fingerprint=p.device.certificateSHA256;trusted=false;notice=""
                            }
                            if p.device != phone.profile {
                                Button("切换"){phone.switchTo(p);dismiss()}
                            }
                            if phone.isRemovable(p){
                                Button(role:.destructive){deleting=p}label:{Image(systemName:"trash")}.help("移除本机配对")
                            }
                        }.padding(.horizontal,2).padding(.vertical,6)
                    }
                }
            }.frame(height:104)
            Divider()
            HStack{
                Text(editing==nil ? "添加兼容 AirOS 的后台":"编辑配对资料").font(.headline)
                Spacer()
                if editing != nil {Button("新建设备"){editing=nil;nickname="";address="";port="443";fingerprint="";trusted=false;notice=""}}
            }
            VStack(alignment:.leading,spacing:10){
                TextField("设备名称",text:$nickname)
                HStack{
                    TextField("局域网 IPv4 地址",text:$address)
                    TextField("端口",text:$port).frame(width:69)
                    Button(busy ? "正在读取…":"读取证书"){inspect()}.disabled(address.isEmpty || busy)
                }
                TextField("证书 SHA-256 指纹",text:$fingerprint).font(.system(size:11,design:.monospaced))
                if let d=device {
                    Text(d.certificateSHA256.prefix(32)+"\n"+d.certificateSHA256.suffix(32)).font(.system(size:12,design:.monospaced)).textSelection(.enabled)
                }
                if changed {
                    Toggle("已通过可信途径核对这台设备的证书指纹",isOn:$trusted)
                    Text("读取证书时不发送密码。改变地址或指纹会建立独立配对，不会继承旧凭据。").font(.caption).foregroundStyle(.secondary)
                }
            }.textFieldStyle(.roundedBorder).controlSize(.large).disabled(busy)
                .onChange(of:address){_,_ in trusted=false}
                .onChange(of:port){_,_ in trusted=false}
                .onChange(of:fingerprint){_,_ in trusted=false}
            if !notice.isEmpty {Text(notice).font(.caption).foregroundStyle(.orange)}
            HStack{
                Spacer()
                Button(changed ? "保存并切换":"保存名称"){
                    guard let d=device else{return}
                    phone.saveProfile(DeviceProfile(name:nickname,device:d),activate:changed);dismiss()
                }.buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(device==nil || (changed && !trusted) || !phone.canSwitch || busy)
            }
        }.padding(24).frame(width:485)
        .alert("移除本机配对？",isPresented:Binding(get:{deleting != nil},set:{if !$0{deleting=nil}}),presenting:deleting){p in
            Button("取消",role:.cancel){};Button("移除",role:.destructive){phone.forget(p)}
        }message:{p in Text("将移除 \(p.name) 的本地资料和已保存会话。不会更改设备。")}
    }
}

struct NetworkPage:View {
    @ObservedObject var phone:Phone
    @State private var apn=""
    @State private var edit=false
    private var details:IMSDetails {phone.state.details}
    private var data:Telemetry? {phone.radio}
    private func row(_ name:String,_ value:String?)->some View {
        HStack(alignment:.firstTextBaseline,spacing:12){
            Text(name).foregroundStyle(.secondary)
            Spacer(minLength:8)
            Text(value ?? "暂不可用").fontWeight(.medium).multilineTextAlignment(.trailing).textSelection(.enabled)
        }.font(.system(size:13))
    }
    private func yes(_ value:Bool?,_ a:String,_ b:String)->String? {value.map{$0 ? a:b}}
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16){
                HStack {
                    DetailHeadline(text:"IMS 与网络")
                    if phone.readingRadio || phone.serviceBusy {ProgressView().controlSize(.small)}
                    Button {Task{await phone.refreshRadio()}}label:{Image(systemName:"arrow.clockwise")}.help("刷新设备信息").disabled(phone.readingRadio || !phone.serviceAllowed || phone.demo)
                }
                if phone.demo {
                    InfoLabel(label:"离线演示不连接基带。登录后可查看所选设备的运营商和 IMS 信息。")
                } else {
                    HStack(spacing:13){
                        Image(systemName:"simcard.fill").font(.system(size:24)).foregroundStyle(Color.ocean)
                            .frame(width:50,height:50).background(Color.ocean.opacity(0.1),in:RoundedRectangle(cornerRadius:14))
                        VStack(alignment:.leading,spacing:4){
                            Text(data?.carrier ?? (phone.readingRadio ? "读取运营商…":"运营商暂不可用")).font(.title2.bold()).lineLimit(1)
                            Text(data?.registration ?? data?.sim ?? phone.activeName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        VStack(alignment:.trailing,spacing:6){
                            if let bars=data?.bars {
                                HStack(alignment:.bottom,spacing:3){ForEach(1...5,id:\.self){i in
                                    Capsule().fill(i<=bars ? Color.ocean:Color.gray.opacity(0.22)).frame(width:5,height:CGFloat(4+i*3))
                                }}.accessibilityLabel("信号 \(bars) 格")
                            }
                            Text(data?.network ?? "制式未知").font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical,3)
                    if !phone.serviceNotice.isEmpty {InfoLabel(label:phone.serviceNotice,icon:"info.circle",tone:.orange)}
                    VStack(alignment:.leading,spacing:12) {
                        HStack {
                            Label("IMS 语音",systemImage:"phone.fill").font(.headline)
                            Spacer()
                            SmallStatus(text:phone.imsStatus,color:details.registered==true ? .green:.orange)
                        }
                        row("启用状态",yes(details.enabled,"已启用","已关闭"))
                        row("注册详情",details.registration)
                        row("模式",details.mode)
                        row("IMS APN",details.apn)
                        row("语音服务",yes(details.speech,"就绪","未就绪"))
                        row("PCM 通道",yes(details.pcm,"已开启","空闲"))
                        Divider()
                        HStack {
                            if let enabled=details.enabled {
                                Button(enabled ? "关闭 IMS…":"启用 IMS…"){phone.requestIms = .enabled(!enabled)}
                            }
                            Button("修改 IMS APN…"){apn=details.apn ?? ""; edit=true}
                        }.disabled(!phone.serviceAllowed || phone.readingRadio)
                    }.settingsPanel()
                    VStack(alignment:.leading,spacing:12) {
                        Label("蜂窝与 SIM 卡",systemImage:"antenna.radiowaves.left.and.right").font(.headline)
                        row("SIM 卡",data?.sim)
                        row("MCC / MNC",data?.mccmnc)
                        row("蜂窝射频",yes(data?.radio,"开启","关闭"))
                        row("漫游",yes(data?.roaming,"正在漫游","非漫游"))
                        row("频段",data?.band);row("主载波带宽",data?.bandwidth)
                        row("RSRP",data?.rsrp);row("RSRQ",data?.rsrq);row("SINR",data?.sinr)
                        row("数据 APN",data?.dataAPN);row("PDP 类型",data?.pdp)
                    }.settingsPanel()
                    VStack(alignment:.leading,spacing:12){
                        Label("设备信息",systemImage:"wifi.router").font(.headline)
                        row("固件",data?.version);row("平台",data?.chip)
                        row("启动槽",data?.slot);row("运行时间",data?.uptime)
                        row("本次刷新",data?.timestamp.formatted(date:.omitted,time:.standard))
                    }.settingsPanel()
                    InfoLabel(label:"IMS 注册和蜂窝制式不能单独证明当前通话使用了哪种编码。")
                }
            }.padding(.horizontal,32).padding(.vertical,20).frame(maxWidth:660).frame(maxWidth:.infinity)
        }.task{await phone.refreshRadio()}
        .alert("修改 IMS 专用 APN",isPresented:$edit) {
            TextField("IMS APN",text:$apn)
            Button("取消",role:.cancel){}
            Button("继续"){
                let setting=IMSSetting.apn(apn)
                if (try? setting.fields()) != nil {Task{@MainActor in try? await Task.sleep(for:.milliseconds(300));if phone.serviceAllowed{phone.requestIms=setting}}}
                else {phone.serviceNotice="请输入有效的 APN 名称。"}
            }
        }
        .confirmationDialog("确认更新当前设备？",isPresented:Binding(get:{phone.requestIms != nil},set:{if !$0{phone.requestIms=nil}}),titleVisibility:.visible,presenting:phone.requestIms){v in
            Button("应用到 "+phone.activeName,role:.destructive){Task{await phone.applyIMS(v)}}
            Button("取消",role:.cancel){}
        }message:{v in
            switch v {
            case .enabled(let flag):Text(flag ? "启用 IMS 后等待运营商完成注册。":"关闭 IMS 可能使这张 SIM 无法接听和拨打电话。")
            case .apn(let value):Text("将 IMS 专用 APN 改为 \(value) 并启用 IMS。会影响语音注册，不主动重启射频。")
            }
        }
    }
}
