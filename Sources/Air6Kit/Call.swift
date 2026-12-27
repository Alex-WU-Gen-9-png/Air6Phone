import Foundation

public enum PhoneProblem: Error, LocalizedError, Equatable {
    case profile, certificate, authentication, credentials, missingToken, invalidNumber, ambiguous, busy
    case networkPermission, sessionRejected, statusRejected, cooling(Int)
    case malformed, network, timeout, forbidden, request(Int), rejected, media, silenced, unavailable
    public var errorDescription: String? {
        switch self {
        case .networkPermission:return "网络未连接或本地网络访问受限。请在「系统设置 → 隐私与安全性 → 本地网络」允许 Air6 电话。"
        case .sessionRejected:return "密码验证通过，但 Air6 未识别新会话。请勿连续重试密码。"
        case .statusRejected:return "已登录，设备暂未允许读取通话状态。请保持连接，等待复查。"
        case .cooling(let seconds):return "设备限制了登录尝试，请等待约 \(seconds) 秒后再试。"
        case .profile: return "缺少配对资料。请使用为这台 Air6 构建的 App。"
        case .certificate: return "Air6 证书不匹配或已过期。已停止连接，请核对设备。"
        case .authentication: return "登录已过期，请重新连接 Air6。"
        case .credentials: return "登录未通过，请核对 AirOS 管理密码。"
        case .missingToken: return "没有收到有效会话。请核对固件版本。"
        case .invalidNumber: return "请输入电话号码，可在开头使用 +。不支持 USSD。"
        case .busy: return "当前线路在使用中。"
        case .ambiguous: return "通话状态已变化，请确认后重新操作。"
        case .malformed: return "Air6 返回了无法识别的通话状态。"
        case .network: return "暂时无法连接 Air6。请检查局域网连接和访问权限。"
        case .timeout: return "Air6 响应超时，请先核对通话状态。"
        case .forbidden: return "Air6 拒绝了请求。请检查设备的语音服务。"
        case .request(let code): return "Air6 请求失败（HTTP \(code)）。"
        case .rejected: return "设备未执行操作，请检查 SIM 卡和 IMS 状态。"
        case .media: return "尚未收到有效音频。请尝试重连语音。"
        case .silenced: return "设备语音通道处于静音状态。"
        case .unavailable: return "设备暂时不可用。"
        }
    }
}

public func friendly(_ error: Error) -> String {
    if let p = error as? PhoneProblem { return p.errorDescription! }
    return PhoneProblem.network.errorDescription!
}

public enum Telephone {
    public static func normalized(_ input: String) -> String? {
        var text = ""
        for character in input {
            if " -()\u{00a0}\u{2011}\u{2013}".contains(character) { continue }
            if character == "+", text.isEmpty { text.append("+"); continue }
            guard "0123456789".contains(character) else { return nil }
            text.append(character)
        }
        let digits = text.hasPrefix("+") ? text.count - 1 : text.count
        guard (2...20).contains(digits) else { return nil }
        return text
    }
    public static func comparable(_ input: String) -> String {
        input.filter { "0123456789".contains($0) }
    }
    public static func matches(_ first: String, _ second: String) -> Bool {
        let a = comparable(first), b = comparable(second)
        if a.isEmpty || b.isEmpty { return true }
        if a == b { return true }
        let short = min(a.count,b.count)
        return short >= 8 && a.suffix(min(10,short)) == b.suffix(min(10,short))
    }
}

private func field(_ value: Any?) -> String {
    if let str = value as? String {return String(str.prefix(80))}
    if let n = value as? NSNumber {return n.stringValue}
    return ""
}
private func flag(_ value: Any?) -> Bool {
    ["true","1","on","yes"].contains(field(value).lowercased())
}

public struct Line: Equatable, Sendable {
    public let id: String
    public let number: String
    public let direction: String
    public let label: String
    public let code: Int?
    public let multiparty: Bool
    public init(id: String, number: String, direction: String, label: String, code: Int?, multiparty: Bool = false) {
        self.id=id; self.number=number; self.direction=direction; self.label=label
        self.code=code; self.multiparty=multiparty
    }
    init(_ row: [String:Any]) {
        self.init(id: field(row["id"]), number: field(row["number"]), direction: field(row["direction"]),
                  label: field(row["stateLabel"]), code: Int(field(row["stateCode"])), multiparty: flag(row["multiparty"]))
    }
    public var isHeld:Bool {code==1 || (code==nil && label.contains("保持"))}
    public var outgoing:Bool {code==2 || code==3}
    public var ringing:Bool {code==4 || (code==nil && label=="来电振铃")}
    public var waiting:Bool {code==5 || (code==nil && label=="呼叫等待")}
    public var pretty:String {number.isEmpty ? "未知号码":number}
    public var established: Bool {
        if let code { return code == 0 }
        return ["通话中","已接通","通话","活动","ACTIVE"].contains(label.uppercased())
    }
}

public struct Recent: Identifiable, Equatable, Sendable {
    public let id: String
    public let number: String
    public let incoming: Bool
    public let failed: Bool
    public let time: String
    public init(id: String, number: String, incoming: Bool, failed: Bool, time: String) {
        self.id=id; self.number=number; self.incoming=incoming; self.failed=failed; self.time=time
    }
}

public struct CallState: Sendable {
    public let ims: Bool, speechReady: Bool, speechOn: Bool, ulMuted: Bool, dlMuted: Bool
    public let details:IMSDetails
    public let volume:Int
    public let count: Int
    public let incoming: Bool
    public let lines: [Line]
    public let recent: [Recent]
    public var first: Line? { lines.first }
    public var idle: Bool { count == 0 && !incoming && lines.isEmpty }
    public var single: Bool { count == 1 && lines.count == 1 && first?.multiparty != true }
    public init(ims: Bool = false, speechReady: Bool = false, speechOn: Bool = false,
                ulMuted: Bool = false, dlMuted: Bool = false, count: Int = 0, volume:Int=5, details:IMSDetails=IMSDetails(),
                incoming: Bool = false, lines: [Line] = [], recent: [Recent] = []) {
        self.details=details
        self.volume=max(1,min(7,volume));self.ims=ims; self.speechReady=speechReady; self.speechOn=speechOn
        self.ulMuted=ulMuted; self.dlMuted=dlMuted; self.count=max(count,lines.count)
        self.incoming=incoming; self.lines=lines; self.recent=recent
    }
    public static func decode(_ row: [String:Any]) throws -> CallState {
        guard let n = Int(field(row["activeCallCount"])), (0...32).contains(n),
              row["hasIncoming"] != nil else { throw PhoneProblem.malformed }
        if let result = Int(field(row["callResultCode"])), result != 0 { throw PhoneProblem.unavailable }
        let lines = ((row["activeCalls"] as? [[String:Any]]) ?? []).map(Line.init)
        let recent = ((row["history"] as? [[String:Any]]) ?? []).prefix(80).enumerated().map { index,x in
            Recent(id: "\(index):\(field(x["id"]))", number:field(x["phone"]), incoming:field(x["direction"]) == "MT",
                   failed: field(x["status"]) == "failed", time:field(x["timeStr"]))
        }
        return .init(ims:flag(row["imsRegistered"]), speechReady:flag(row["speechDaemonRunning"]),
                     speechOn:flag(row["speechOn"]),ulMuted:flag(row["ulMuted"]),dlMuted:flag(row["dlMuted"]),
                     count:n, volume:Int(field(row["volumeLevel"])) ?? 5, details:IMSDetails(row), incoming:flag(row["hasIncoming"]) || lines.contains{$0.ringing || $0.waiting},lines:lines,recent:recent)
    }
    public var active: Line? {lines.first{$0.established}}
    public var held: Line? {lines.first{$0.isHeld}}
    public var invite: Line? {lines.first{$0.ringing || $0.waiting}}
    public var foreground:Line? {active ?? lines.first{$0.outgoing} ?? invite ?? first}
    public var conference:Bool {lines.contains{$0.multiparty}}
    public var complete:Bool {count == lines.count && count>0 && Set(lines.map(\.id)).count == count}
    public var canSwap:Bool {
        complete && !conference && !incoming && count<=2 && lines.allSatisfy{$0.established || $0.isHeld}
        && (single || (active != nil && held != nil))
    }
    public var canMerge:Bool {canSwap && count==2 && active != nil && held != nil}
    public var canAnswerWaiting:Bool {complete && count==2 && invite?.waiting==true && active != nil && !conference}
    public var canEndForeground:Bool {
        complete && count==2 && !conference && held != nil && lines.contains{$0.established || $0.outgoing} && !incoming
    }
    public func sameGroup(as previous:CallState)->Bool {
        guard complete && previous.complete && count==previous.count && incoming==previous.incoming else{return false}
        return lines.allSatisfy{ item in previous.lines.contains{ old in
            old.id==item.id && old.direction==item.direction && old.multiparty==item.multiparty &&
            old.number==item.number && old.code==item.code && (old.code != nil || old.label==item.label)
        }}
    }
    public func sameLine(as previous: CallState) -> Bool {
        guard single, previous.single, let a=first,let b=previous.first else { return false }
        return a.id == b.id && a.direction == b.direction && Telephone.matches(a.number,b.number)
    }
}

public enum PhoneCommand: Equatable, Sendable {
    case dial(String), answer, end, digit(String), enableSpeech, unmuteUp, unmuteDown
    case answerWaiting, swap, merge, endForeground, endAll, volume(Int), add(String)
    public func payload() throws -> [String:String] {
        var dict=["action":"telephony_action"]
        switch self {
        case .dial(let raw),.add(let raw):
            guard let number=Telephone.normalized(raw) else {throw PhoneProblem.invalidNumber}
            dict["subAction"]="dial";dict["phone"]=number
        case .answer: dict["subAction"]="accept_ringing"
        case .answerWaiting: dict["subAction"]="accept_waiting"
        case .swap: dict["subAction"]="swap"
        case .merge: dict["subAction"]="merge"
        case .endForeground: dict["subAction"]="hangup_foreground"
        case .endAll: dict["subAction"]="hangup_all"
        case .volume(let value):
            guard (1...7).contains(value) else {throw PhoneProblem.rejected}
            dict["subAction"]="set_volume";dict["volume"]=String(value)
        case .end: dict["subAction"]="hangup_all"
        case .digit(let key):
            guard key.count==1, "0123456789*#".contains(key) else {throw PhoneProblem.invalidNumber}
            dict["subAction"]="send_dtmf";dict["digit"]=key
        case .enableSpeech: dict["subAction"]="speech_on"
        case .unmuteUp: dict["subAction"]="unmute"
        case .unmuteDown: dict["subAction"]="dl_unmute"
        }
        return dict
    }
    public func permits(old: CallState, fresh: CallState) -> Bool {
        switch self {
        case .dial: return old.idle && fresh.idle
        case .answer: return fresh.single && fresh.invite?.ringing==true && fresh.sameGroup(as:old)
        case .add:return fresh.single && fresh.held != nil && fresh.sameGroup(as:old)
        case .answerWaiting:return fresh.canAnswerWaiting && fresh.sameGroup(as:old)
        case .swap:return fresh.canSwap && fresh.sameGroup(as:old)
        case .merge:return fresh.canMerge && fresh.sameGroup(as:old)
        case .endForeground:return fresh.canEndForeground && fresh.sameGroup(as:old)
        case .endAll:return fresh.sameGroup(as:old)
        case .end: return fresh.sameLine(as:old) && old.incoming == fresh.incoming
        case .digit,.enableSpeech,.unmuteUp,.unmuteDown,.volume:
            return !fresh.incoming && fresh.sameGroup(as:old) && fresh.active != nil
        }
    }
}
