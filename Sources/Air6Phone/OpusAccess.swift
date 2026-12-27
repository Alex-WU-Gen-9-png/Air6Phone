import Foundation
import Air6Kit

/// Optional paths in the local, private pairing plist. Never take SSH configuration
/// from the network, device profile editor, dialled number or the trial marker.
struct OpusAccess {
    let key:URL, pin:URL
    static let trialDirectory="Library/Application Support/Air6Phone/Trial"
    static let markerName=".opus-once"
    static func resolve(_ label:String,home:URL)->URL? {
        let components=label.split(separator:"/",omittingEmptySubsequences:false)
        guard !components.isEmpty,components.count<24,
              label.range(of:"^[a-zA-Z0-9_./ -]+$",options:.regularExpression) != nil,
              !label.contains("\n"),!label.contains("\r"),
              components.allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".."}) else{return nil}
        let base=home.resolvingSymlinksInPath().standardizedFileURL
        let path=base.appendingPathComponent(label).resolvingSymlinksInPath().standardizedFileURL
        guard path.path.hasPrefix(base.path+"/"),
              !path.path.contains("\""),!path.path.contains("%"),!path.path.contains("\\"),
              !path.path.contains("$"),!path.path.contains("\n"),!path.path.contains("\r") else{return nil}
        return path
    }
    static func load(_ url:URL?,home:URL=FileManager.default.homeDirectoryForCurrentUser)->OpusAccess? {
        guard let url,let data=try? Data(contentsOf:url),
              let dict=try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any],
              let key=resolve(dict["opusKeyFile"] as? String ?? ".ssh/air6phone_trial",home:home),
              let pin=resolve(dict["opusHostFile"] as? String ?? trialDirectory+"/known_hosts",home:home),
              key != pin else{return nil}
        return OpusAccess(key:key,pin:pin)
    }
    func process(device:Device,command:String)->Process {
        // ssh -o parses space-delimited options even when passed as an argv element.
        let options=["BatchMode=yes","PasswordAuthentication=no","PreferredAuthentications=publickey",
                     "IdentitiesOnly=yes","IdentityAgent=none","ControlPath=none","StrictHostKeyChecking=yes",
                     "UpdateHostKeys=no","ClearAllForwardings=yes","HostKeyAlgorithms=ssh-ed25519",
                     "ConnectionAttempts=1","UserKnownHostsFile=\""+pin.path+"\"","GlobalKnownHostsFile=/dev/null",
                     "ConnectTimeout=2","ServerAliveInterval=2","ServerAliveCountMax=1","LogLevel=ERROR"]
        let p=Process()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/ssh")
        p.arguments=["-F","/dev/null","-T"]+options.flatMap{["-o",$0]}+["-i",key.path,"root@"+device.address,command]
        return p
    }
}
