import SwiftUI
import Air6Kit

struct Rail:View {
    @ObservedObject var phone:Phone
    @Environment(\.colorScheme) private var scheme
    var body:some View {
        VStack(alignment:.leading,spacing:0){
            HStack(spacing:7){
                Image(nsImage:NSApplication.shared.applicationIconImage)
                    .resizable().interpolation(.high).frame(width:48,height:48)
                VStack(alignment:.leading,spacing:2){
                    Text("Air6 电话").font(.system(size:19,weight:.bold,design:.rounded))
                    Text((phone.loggedIn ? phone.activeName:"AirOS")+" · "+(Bundle.main.infoDictionary?["Air6Channel"] as? String ?? "Beta")).lineLimit(1).font(.system(size:11,weight:.medium)).foregroundStyle(.secondary)
                }
            }.padding(.leading,4).padding(.bottom,19)
            ForEach(Screen.allCases){screen in
                let chosen=phone.screen==screen && !phone.onCall
                Button {
                    if !phone.onCall {phone.screen=screen}
                    else if screen == .sound {phone.showSound=true}
                } label: {
                    HStack(spacing:11){
                        Image(systemName:screen.symbol).symbolRenderingMode(.hierarchical)
                            .font(.system(size:16,weight:.medium)).frame(width:22)
                            .foregroundStyle(chosen ? Color.ocean : .secondary)
                        Text(screen.rawValue).font(.system(size:14,weight:chosen ? .semibold:.regular))
                        Spacer()
                        if screen == .sms,phone.unreadCount>0 {
                            let n=phone.unreadCount
                            Text(String(n)).font(.caption.bold()).foregroundStyle(.white).padding(.horizontal,6).padding(.vertical,1).background(Color.ocean,in:Capsule())
                        }
                    }.padding(.horizontal,13).frame(height:40)
                        .background(chosen ? Color.ocean.opacity(scheme == .dark ? 0.2:0.115):Color.clear,in:RoundedRectangle(cornerRadius:12))
                        .contentShape(Rectangle())
                }.buttonStyle(PressStyle(round:false)).padding(.bottom,4)
                .disabled(phone.onCall && screen != .sound)
                .opacity(phone.onCall && screen != .sound ? 0.46:1)
                .keyboardShortcut(screen.shortcut,modifiers:.command)
            }
            if phone.onCall {
                Label(phone.phase,systemImage:"phone.fill").foregroundStyle(.green)
                    .font(.system(size:13,weight:.semibold)).padding(.horizontal,16).padding(.vertical,12)
            }
            Spacer()
            if phone.demo {
                VStack(alignment:.leading,spacing:8) {
                    Label("模拟模式",systemImage:"play.circle.fill").font(.system(size:13,weight:.semibold)).foregroundStyle(.orange)
                    Text("演示操作不会拨出真实电话。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    if phone.state.idle || (phone.state.single && phone.state.active != nil) {
                        Button(phone.state.idle ? "模拟来电":"模拟第二路来电",systemImage:"phone.arrow.down.left.fill"){phone.simulateRing()}.controlSize(.large)
                    }
                }.padding(.horizontal,9).padding(.bottom,14)
            }
            Divider().padding(.horizontal,8).padding(.bottom,15)
            if phone.loggedIn && !phone.demo {
                VStack(alignment:.leading,spacing:6){
                    if let carrier=phone.radio?.carrier {
                        HStack(spacing:7){
                            Image(systemName:"simcard.fill").foregroundStyle(Color.ocean)
                            Text(carrier).lineLimit(1).font(.system(size:13,weight:.semibold))
                            Spacer()
                            if let n=phone.radio?.network{Text(n).font(.caption).foregroundStyle(.secondary).lineLimit(1)}
                        }
                    }
                    SmallStatus(text:phone.offline ? "重新连接中":phone.imsStatus,color:phone.offline ? .orange : (phone.state.details.registered==true ? .green:.orange))
                }.padding(.horizontal,10).padding(.bottom,8)
            }
            DeviceMenu(phone:phone)
            if phone.loggedIn && !phone.demo {
                Button("登录与续期",systemImage:"key.fill"){phone.renewingError="";phone.renewSheet=true}
                    .buttonStyle(.plain).font(.system(size:13)).foregroundStyle(.secondary)
                    .padding(.leading,13).padding(.top,18).disabled(phone.onCall || phone.busy || phone.serviceBusy)
            }
            if phone.loggedIn {
                Button(phone.demo ? "退出模拟":"断开连接",systemImage:"rectangle.portrait.and.arrow.right") {
                    if phone.demo { phone.disconnect() } else {phone.showDisconnect=true}
                }.buttonStyle(.plain).font(.system(size:13)).foregroundStyle(.secondary).padding(.leading,13).padding(.top,15)
                    .disabled((phone.onCall && !phone.demo) || phone.busy || phone.serviceBusy)
            }
        }.padding(.horizontal,15).padding(.top,54).padding(.bottom,25).frame(width:218)
        .background(.ultraThinMaterial)
    }
}

struct PairView:View {
    @ObservedObject var phone:Phone
    @State private var password=""
    @FocusState private var editing:Bool
    func login(){
        guard !phone.joining else{return}
        let value=password
        password=""
        Task{await phone.connect(value)}
    }
    var body:some View {
        VStack(spacing:0){
            if phone.screen == .recents {
                Image(systemName:"clock.fill").font(.system(size:52)).foregroundStyle(Color.ocean.gradient).frame(height:110)
            }else {
                Signal().frame(width:344,height:118)
            }
            Text(phone.screen == .pad ? "连接 "+phone.activeName:phone.screen.rawValue)
                .font(.system(size:30,weight:.bold,design:.rounded)).padding(.top,12)
            Text(phone.screen == .pad ? "在 Mac 上接听和拨打 SIM 卡电话":"请先登录 "+phone.activeName)
                .font(.system(size:15)).foregroundStyle(.secondary).padding(.top,9)
            HStack(spacing:10) {
                Image(systemName:"lock.fill").font(.system(size:14)).foregroundStyle(.secondary)
                SecureField("AirOS 管理密码",text:$password)
                    .textFieldStyle(.plain).textContentType(.password).font(.system(size:15))
                    .focused($editing).onSubmit(login)
            }.padding(.horizontal,15).frame(width:316,height:46)
                .background(Color(nsColor:.controlBackgroundColor).opacity(0.82),in:RoundedRectangle(cornerRadius:14))
                .overlay(RoundedRectangle(cornerRadius:14).stroke(editing ? Color.ocean.opacity(0.68):Color.primary.opacity(0.14),lineWidth:1.2))
                .padding(.top,30).disabled(phone.joining)
            Toggle("在此 Mac 上记住登录",isOn:$phone.remember)
                .toggleStyle(.checkbox).font(.system(size:13)).frame(width:316,alignment:.leading)
                .padding(.top,13).disabled(phone.joining)
            Button(action:login){
                HStack(spacing:9){
                    if phone.joining {ProgressView().controlSize(.small)}
                    Text(phone.joining ? phone.connectStage:"连接设备").font(.system(size:15,weight:.semibold))
                }.frame(width:316,height:46).foregroundStyle(.white)
                .background(LinearGradient(colors:[Color(red:0.02,green:0.67,blue:0.57),Color(red:0.01,green:0.55,blue:0.62)],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:14))
            }.buttonStyle(PressStyle(round:false)).padding(.top,12).disabled(phone.joining || phone.profile==nil)
            if phone.canResume {
                Button("重试已保存的登录"){Task{await phone.retrySavedSession()}}
                    .buttonStyle(.plain).foregroundStyle(Color.ocean).padding(.top,10)
            }
            if phone.message.isEmpty && phone.profile != nil {
                Label(phone.remember ? "仅将会话保存在本机钥匙串，不保存密码":"仅在局域网连接，不保存密码",systemImage:"lock.shield")
                    .font(.system(size:12)).foregroundStyle(.secondary).padding(.top,14)
            } else {
                Text(phone.profile==nil ? friendly(PhoneProblem.profile):phone.message)
                    .foregroundStyle(.red).font(.system(size:12)).multilineTextAlignment(.center)
                    .frame(maxWidth:348).fixedSize(horizontal:false,vertical:true).padding(.top,14)
            }
            Button("体验模拟通话",systemImage:"play.circle"){password="";phone.preview()}
                .buttonStyle(.plain).font(.system(size:14,weight:.medium)).foregroundStyle(Color.ocean)
                .disabled(phone.joining).padding(.top,28)
        }.padding(.bottom,24)
    }
}

struct HistoryView:View {
    @ObservedObject var phone:Phone
    @State private var query=""
    var items:[Recent] {
        phone.state.recent.filter{query.isEmpty || $0.number.localizedCaseInsensitiveContains(query) ||
            (!Telephone.comparable(query).isEmpty && Telephone.comparable($0.number).contains(Telephone.comparable(query)))}
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16){
            HStack{
                DetailHeadline(text:"最近通话")
                Button {Task{await phone.refresh()}}label:{Image(systemName:"arrow.clockwise")}.help("刷新通话记录").disabled(phone.demo)
            }
            HStack(spacing:7) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索号码",text:$query).textFieldStyle(.plain)
                if !query.isEmpty {Button{query=""}label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.plain).foregroundStyle(.secondary)}
            }.padding(10).background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:11))
            if items.isEmpty {
                ContentUnavailableView(query.isEmpty ? "暂无通话记录":"未找到号码",systemImage:"clock")
            } else {
                ScrollView {
                    LazyVStack(spacing:0){
                        ForEach(items){item in
                            Button{phone.putNumber(item.number)}label:{
                                HStack(spacing:13) {
                                    Image(systemName:item.incoming ? "phone.arrow.down.left.fill":"phone.arrow.up.right.fill")
                                        .foregroundStyle(item.failed ? .red:(item.incoming ? Color.ocean:Color.blue))
                                        .frame(width:40,height:40).background(.quaternary,in:Circle())
                                    VStack(alignment:.leading,spacing:4){
                                        Text(item.number.isEmpty ? "未知号码":item.number).font(.system(size:16,weight:.medium,design:.rounded))
                                            .foregroundStyle(item.failed ? Color.red:Color.primary)
                                        Text(item.failed ? "未接通":(item.incoming ? "呼入":"呼出")).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(item.time).font(.caption).foregroundStyle(.secondary)
                                    Image(systemName:"chevron.right").foregroundStyle(.tertiary)
                                }.padding(.vertical,11).padding(.horizontal,3).contentShape(Rectangle())
                            }.buttonStyle(.plain).help("将号码填入拨号键盘").disabled(Telephone.normalized(item.number)==nil)
                            Divider().padding(.leading,56)
                        }
                    }
                }
            }
        }.padding(.horizontal,34).padding(.vertical,22)
    }
}

extension PhoneCommand {
    var dialogTitle:String {
        switch self{
        case .dial(let n):return "使用 Air6 拨打 \(n)？"
        case .add(let n):return "保留原通话并拨打 \(n)？"
        case .merge:return "合并这两路通话？"
        case .endAll:return "结束全部通话？"
        default:return "确认操作？"
        }
    }
    var detailText:String {
        switch self {
        case .merge:return "合并后各方可以互相听见。需要运营商支持会议通话。"
        case .endAll:return "当前及保持中的通话都会结束。"
        default:return "由设备中的 SIM 卡拨出，可能产生运营商通话费用。"
        }
    }
    var buttonLabel:String { self == .merge ? "合并通话":(self == .endAll ? "全部挂断":"拨打") }
}

struct Dashboard:View {
    @ObservedObject var phone:Phone
    @Environment(\.colorScheme) var scheme
    var body:some View {
        HStack(spacing:0){
            Rail(phone:phone)
            Divider()
            ZStack {
                Color(nsColor:.windowBackgroundColor)
                LinearGradient(colors:[Color.ocean.opacity(scheme == .dark ? 0.085:0.04),Color.clear,Color.blue.opacity(0.028)],startPoint:.topLeading,endPoint:.bottomTrailing)
                VStack(spacing:0) {
                    if phone.loggedIn && !phone.message.isEmpty {
                        HStack {
                            InfoLabel(label:phone.message,icon:"exclamationmark.triangle.fill",tone:.orange)
                            Spacer()
                            if !phone.offline {Button{phone.showError("")}label:{Image(systemName:"xmark")}.buttonStyle(.plain)}
                        }.padding(.horizontal,20).padding(.vertical,8).background(.orange.opacity(0.09))
                    }
                    if phone.onCall { Talking(phone:phone,voice:phone.voice) }
                    else if phone.screen == .sound {SoundView(phone:phone,voice:phone.voice)}
                    else if !phone.loggedIn {PairView(phone:phone).id(phone.profile?.identity)}
                    else if phone.screen == .sms {MessagesScreen(phone:phone).id(phone.profile?.identity)}
                    else if phone.screen == .ims {NetworkPage(phone:phone).id(phone.profile?.identity)}
                    else if phone.screen == .recents {HistoryView(phone:phone)}
                    else {
                        VStack(spacing:9){
                            HStack(spacing:7){
                                Image(systemName:"simcard.fill").foregroundStyle(phone.demo ? .orange:Color.ocean)
                                Text(phone.demo ? "模拟通话":phone.simName + (phone.radio?.network.map{" · "+$0} ?? "")).font(.system(size:13,weight:.semibold))
                            }.padding(.horizontal,12).padding(.vertical,6).background(.primary.opacity(0.05),in:Capsule())
                            DialForm(raw:$phone.number,onCall:{
                                if phone.number.isEmpty {
                                    if let last=phone.state.recent.first(where:{!$0.incoming}) {phone.number=last.number}
                                    else{phone.showError("请输入电话号码。")}
                                }else{phone.request(.dial(phone.number))}
                            },enabled:phone.canAct && !phone.serviceBusy)
                        }.padding(.bottom,6)
                    }
                }.padding(.top,16)
            }.frame(minWidth:510,maxWidth:.infinity,maxHeight:.infinity)
        }.ignoresSafeArea(.container,edges:.top).frame(minWidth:780,minHeight:648)
        .tint(Color.ocean)
        .background(Color.clear)
        .alert(phone.confirming?.dialogTitle ?? "",isPresented:Binding(get:{phone.confirming != nil},set:{if !$0{phone.confirming=nil}}),presenting:phone.confirming){action in
            Button("取消",role:.cancel){}
            Button(action.buttonLabel,role:action == .endAll ? .destructive:nil){Task{await phone.perform(action)}}
        }message:{action in Text(action.detailText)}
        .sheet(isPresented:$phone.manageDevices){DevicesView(phone:phone)}
        .sheet(isPresented:$phone.renewSheet){RenewView(phone:phone)}
        .alert("断开 Air6？",isPresented:$phone.showDisconnect){
            Button("取消",role:.cancel){}
            Button("断开连接"){phone.disconnect()}
        }message:{Text("本机将停止接收来电提醒。")}
    }
}
struct RenewView:View {
    @ObservedObject var phone:Phone
    @State private var password=""
    var body:some View {
        VStack(alignment:.leading,spacing:16){
            Text("登录与续期").font(.title2.bold())
            if let issued=phone.issuedAt {
                Text("预计有效至 "+issued.addingTimeInterval(604800).formatted(date:.abbreviated,time:.shortened)).font(.headline)
            }
            Text("AirOS 会话通常有效 7 天。重新验证管理密码后，App 会先检查新会话，再替换当前会话。设备重启或修改密码可能提前结束会话。")
                .font(.system(size:13)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            SecureField("AirOS 管理密码",text:$password).controlSize(.large)
            Toggle("在本机钥匙串中记住新会话",isOn:$phone.remember)
            if !phone.renewingError.isEmpty {Text(phone.renewingError).foregroundStyle(.red)}
            HStack{
                Spacer()
                Button("取消"){phone.renewSheet=false}.keyboardShortcut(.cancelAction)
                Button("验证并续期"){let p=password;password="";Task{await phone.renew(p)}}
                    .keyboardShortcut(.defaultAction).disabled(password.isEmpty)
            }.controlSize(.large)
        }.padding(26).frame(width:410).disabled(phone.busy).interactiveDismissDisabled(phone.busy)
    }
}

extension Screen {
    var shortcut:KeyEquivalent {switch self {case .pad:return "1";case .recents:return "2";case .sound:return "3";case .sms:return "4";case .ims:return "5"}}
}
