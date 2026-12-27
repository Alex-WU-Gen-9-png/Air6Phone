import SwiftUI
import Air6Kit

struct MessagesScreen:View {
    @ObservedObject var phone:Phone
    @State private var askSync=false
    @State private var confirmAuto=false
    @State private var readAll=false
    @State private var search=""
    @State private var selected:String?
    private struct Conversation:Identifiable {
        var id:String
        var rows:[SMSItem]
        var unread:Int{rows.filter{!$0.read}.count}
    }
    private var conversations:[Conversation] {
        var seen=[String](),groups=[String:[SMSItem]]()
        for item in phone.mailbox {
            let key=item.phone.isEmpty ? "unknown-\(item.id)":item.phone
            if groups[key]==nil {seen.append(key)}
            groups[key,default:[]].append(item)
        }
        return seen.compactMap{key in
            let rows=groups[key] ?? []
            guard search.isEmpty || rows.contains(where:{$0.phone.contains(search) || $0.body.localizedCaseInsensitiveContains(search)}) else{return nil}
            return Conversation(id:key,rows:rows)
        }
    }
    private var current:Conversation? {conversations.first{$0.id==selected}}
    private func compose(_ phoneNumber:String="") {
        if phone.smsTarget != phoneNumber {phone.smsBody=""}
        phone.smsTarget=phoneNumber
        phone.openCompose()
    }
    private func sync(){
        if phone.demo || phone.smsMode != .manual {Task{await phone.syncMessages()}}
        else{askSync=true}
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:13){
                if current != nil {
                    Button{selected=nil}label:{Image(systemName:"chevron.left")}.buttonStyle(.plain).help("返回会话列表")
                }
                DetailHeadline(text:current?.rows.first?.phone ?? "短信")
                if phone.serviceBusy {ProgressView().controlSize(.small)}
                else {
                    if phone.refreshingSMS {ProgressView().controlSize(.small)}
                    else {Button{sync()}label:{Image(systemName:"arrow.triangle.2.circlepath")}.help("同步短信").disabled(!phone.serviceAllowed)}
                    Button{compose()}label:{Image(systemName:"square.and.pencil")}.help("新建短信").disabled(!phone.serviceAllowed)
                }
            }
            if !phone.demo {
                HStack(spacing:8) {
                    Menu {
                        Button("自动 · 只读 AirOS 数据库"){phone.setMailboxMode(.readOnly)}
                        Button("自动 · 使用固件导入…"){confirmAuto=true}
                        Divider()
                        Button("仅手动同步"){phone.setMailboxMode(.manual)}
                    } label: {Label(phone.smsMode.label,systemImage:"arrow.triangle.2.circlepath")}
                        .fixedSize().disabled(!phone.serviceAllowed)
                    if phone.didSync {
                        Text("\(phone.unreadCount) 条未读 · 最近 \(phone.mailbox.count) 条")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if phone.mailbox.isEmpty,phone.radio?.unread != nil {
                        Text("设备报告 \(phone.unreadCount) 条未读").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let d=phone.inbox.refreshed {
                        Text(d,format:.dateTime.hour().minute().second())
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).help("上次成功同步")
                    }
                }
                if !phone.mailboxError.isEmpty {InfoLabel(label:phone.mailboxError,icon:"exclamationmark.triangle.fill",tone:.orange)}
            }
            if !phone.smsResponse.isEmpty {InfoLabel(label:phone.smsResponse)}
            if let current {thread(current)}
            else if !phone.didSync && phone.mailbox.isEmpty {
                Spacer()
                VStack(spacing:13){
                    Image(systemName:"message.fill").font(.system(size:52)).foregroundStyle(Color.ocean.gradient)
                    Text(phone.demo ? "预览模拟短信":"从设备同步短信").font(.title2.bold())
                    Text(phone.demo ? "使用离线示例体验接收、回复和分段发送。":(phone.smsMode == .manual ? "选择自动同步，或点下方按钮导入设备最近的 100 条短信。":(phone.smsMode == .readOnly ? "只读取这台 Air6 的本地短信库，不主动清理基带副本。":"已开启固件自动导入，电话接通期间暂停同步。")))
                        .font(.system(size:13)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth:306).fixedSize(horizontal:false,vertical:true)
                    if !phone.demo && phone.smsMode == .manual {
                        Button("启用自动同步…"){confirmAuto=true}.buttonStyle(.borderedProminent).controlSize(.large)
                            .disabled(!phone.serviceAllowed || phone.refreshingSMS)
                    }
                    HStack{
                        Button(phone.demo ? "载入示例":"同步短信",action:sync).buttonStyle(.borderedProminent).disabled(phone.refreshingSMS)
                        Button("写短信"){compose()}
                    }.controlSize(.large).disabled(!phone.serviceAllowed)
                }.frame(maxWidth:.infinity)
                Spacer()
            } else {inbox}
        }.padding(.horizontal,30).padding(.vertical,23)
        .onAppear{phone.requestMailboxUpdate()}
        .sheet(isPresented:$phone.showCompose){Composer(phone:phone)}
        .alert("允许这台设备自动导入短信？",isPresented:$confirmAuto){
            Button("取消",role:.cancel){}
            Button("启用固件自动导入"){phone.setMailboxMode(.firmware)}
        }message:{Text("此选项会定期调用 AirOS 原有接口。固件可能在导入后清理基带副本，即使写库未成功也存在风险。可随时改为手动同步。")}
        .alert("从 \(phone.activeName) 同步短信？",isPresented:$askSync){
            Button("取消",role:.cancel){}
            Button("同步短信"){Task{await phone.syncMessages()}}
        }message:{ Text("固件会将基带短信导入 AirOS 的本地数据库，并可能清理基带存储里的副本。正文仅在本次 App 会话内显示。") }
        .confirmationDialog("将此设备全部短信标为已读？",isPresented:$readAll,titleVisibility:.visible){
            Button("全部标为已读"){Task{await phone.smsAction(.readAll)}}
        }
    }
    @ViewBuilder private var inbox:some View {
        HStack(spacing:8){
            HStack{
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索号码或内容",text:$search).textFieldStyle(.plain)
                if !search.isEmpty{Button{search=""}label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.plain)}
            }.padding(9).background(.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:10))
            if phone.mailbox.contains(where:{!$0.read}) {
                Button("全部已读"){readAll=true}.disabled(!phone.serviceAllowed)
            }
        }
        if conversations.isEmpty {ContentUnavailableView(search.isEmpty ? "没有短信":"没有匹配的短信",systemImage:"message")}
        else {
            ScrollView {
                LazyVStack(spacing:0){
                    ForEach(conversations){c in
                        if let first=c.rows.first {
                            Button{selected=c.id}label:{
                                HStack(spacing:12){
                                    ZStack{
                                        Circle().fill(c.unread>0 ? Color.ocean.opacity(0.15):Color.secondary.opacity(0.12))
                                        Image(systemName:"person.fill").font(.system(size:19)).foregroundStyle(c.unread>0 ? Color.ocean:Color.secondary)
                                    }.frame(width:41,height:41)
                                    VStack(alignment:.leading,spacing:6){
                                        HStack{
                                            Text(first.phone.isEmpty ? "未知发送方":first.phone).font(.headline)
                                            Spacer()
                                            if let t=first.time {Text(t).font(.caption).foregroundStyle(.secondary)}
                                        }
                                        HStack{
                                            Text((first.sent ? "我：":"")+first.body).lineLimit(1).foregroundStyle(.secondary)
                                            Spacer()
                                            if c.unread>0 {Text("\(c.unread)").font(.caption.bold()).foregroundStyle(.white).padding(.horizontal,6).padding(.vertical,2).background(Color.ocean,in:Capsule())}
                                        }
                                    }
                                }.padding(.vertical,13).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Divider().padding(.leading,52)
                        }
                    }
                }
            }
        }
    }
    private func thread(_ c:Conversation)->some View {
        VStack(spacing:12){
            ScrollView{
                LazyVStack(spacing:14) {
                    ForEach(Array(c.rows.reversed())){row in
                        VStack(alignment:row.sent ? .trailing:.leading,spacing:5){
                            if let t=row.time {Text(t).font(.caption).foregroundStyle(.secondary)}
                            Text(row.body).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                                .padding(.horizontal,14).padding(.vertical,10)
                                .foregroundStyle(row.sent ? Color.white:Color.primary)
                                .background(row.sent ? Color.blue:Color.secondary.opacity(0.14),in:RoundedRectangle(cornerRadius:15))
                            if !row.read {Button("标为已读"){Task{await phone.smsAction(.read(row.id))}}.font(.caption).disabled(!phone.serviceAllowed)}
                        }.frame(maxWidth:360,alignment:row.sent ? .trailing:.leading)
                            .frame(maxWidth:.infinity,alignment:row.sent ? .trailing:.leading)
                    }
                }
            }.defaultScrollAnchor(.bottom)
            if let recipient=c.rows.first?.phone,Telephone.normalized(recipient) != nil {
                HStack{
                    Button("拨号键盘",systemImage:"phone.fill"){phone.putNumber(recipient)}
                    Spacer()
                    Button("回复",systemImage:"arrowshape.turn.up.left.fill"){compose(recipient)}.buttonStyle(.borderedProminent)
                }.controlSize(.large).disabled(!phone.serviceAllowed)
            }
        }
    }
}

private struct Composer:View {
    @ObservedObject var phone:Phone
    private var draft:SMSDraft? {SMSDraft(to:phone.smsTarget,body:phone.smsBody)}
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack{
                Text(phone.demo ? "模拟短信":"新建短信").font(.title2.bold())
                Spacer()
                Button("取消"){phone.showCompose=false}.keyboardShortcut(.cancelAction)
            }
            Text("发送线路 · "+phone.simName+"  "+(phone.demo ? "":phone.profileLabel)).font(.subheadline).foregroundStyle(.secondary)
            TextField("收件人号码",text:$phone.smsTarget).textFieldStyle(.roundedBorder).controlSize(.large)
            TextEditor(text:$phone.smsBody).font(.system(size:15)).scrollContentBackground(.hidden)
                .frame(height:152).padding(9).background(.background,in:RoundedRectangle(cornerRadius:13))
            HStack{
                Text("\(phone.smsBody.utf16.count) / 670"+(draft.map{"  ·  预计 \($0.segments) 段"} ?? "")).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                if phone.serviceBusy{ProgressView().controlSize(.small)}
                Button(phone.demo ? "模拟发送":"确认发送…",systemImage:"arrow.up.circle.fill"){
                    if let draft {phone.requestSMS=draft}
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(draft==nil || !phone.serviceAllowed)
            }
            if !phone.smsResponse.isEmpty {InfoLabel(label:phone.smsResponse,icon:"info.circle",tone:.orange)}
            else if draft==nil && !phone.smsTarget.isEmpty && !phone.smsBody.isEmpty {
                InfoLabel(label:"请检查收件人、内容长度，或调整分段边界附近的表情符号。",icon:"exclamationmark.triangle.fill",tone:.orange)
            }
        }.padding(24).frame(width:444).interactiveDismissDisabled(phone.serviceBusy)
        .alert(phone.demo ? "模拟发送短信？":"向 \(phone.requestSMS?.recipient ?? "") 发送短信？",
               isPresented:Binding(get:{phone.requestSMS != nil},set:{if !$0{phone.requestSMS=nil}}),presenting:phone.requestSMS){entry in
            Button("取消",role:.cancel){}
            Button(phone.demo ? "仅模拟":"发送"){Task{await phone.smsAction(.send(entry))}}
        }message:{entry in Text(phone.demo ? "此操作不会发到真实号码。":"将使用 \(phone.activeName) 的 SIM 卡发送，预计 \(entry.segments) 段，可能产生短信费用。")}
    }
}
