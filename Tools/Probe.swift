import Foundation
@main enum Probe {
    static func main() async {
        do {
            let d=try Device.load(URL(fileURLWithPath:CommandLine.arguments[1]))
            let result=try await AirConnection(d).probe()
            print("AirOS HTTPS pin + telephony API response",result)
            let wrong=try Device(address:d.address,certificateSHA256:String(repeating:"0",count:64))
            do {
                _=try await AirConnection(wrong).probe()
                print("bad certificate unexpectedly passed"); exit(3)
            } catch PhoneProblem.certificate { print("Mismatched certificate refused") }
        } catch { print("Probe failed:",friendly(error));exit(2) }
    }
}
