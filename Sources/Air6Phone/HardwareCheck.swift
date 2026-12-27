import AVFoundation
import Foundation
import Air6Kit
import CoreAudio

@MainActor enum HardwareCheck {
    /// Offline self-test, never starts a capture session or sends any sound.
    static func run() -> Int32 {
        do {
            guard try WaveGPU.test() else{print("Metal drawing unavailable");return 3}
            print("Metal waveform: two distinct hardware-rendered frames OK")
            let list=Routes.current()
            print("Local audio routes:",list.inputs.count,"inputs,",list.outputs.count,"outputs")
            guard let mic=list.input(""),let speaker=list.output("") else{return 4}
            print("Default rates:",mic.hertz,speaker.hertz)
            guard let dev=list.output(speaker.id) else{return 5}
            let test=AVAudioEngine()
            try AudioHardware.route(test.outputNode,to:dev.device)
            let after=Routes.current()
            guard after.defaultOut==list.defaultOut,after.defaultIn==list.defaultIn else{return 6}
            print("App output binding OK, system defaults preserved")
            let mix=AVAudioEngine()
            let ports=try AudioPorts(inputRate:mic.hertz)
            let player=ports.output.makeSource()
            let fmt=AVAudioFormat(standardFormatWithSampleRate:Double(speaker.hertz),channels:2)!
            mix.attach(player)
            mix.connect(player,to:mix.mainMixerNode,format:PCM.format)
            try mix.enableManualRenderingMode(.offline,format:fmt,maximumFrameCount:2048)
            ports.output.write((0..<1600).map{Float(sin(Double($0)*0.0314)*0.2)})
            try mix.start()
            let result=AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:2048)!
            guard try mix.renderOffline(2048,to:result) == .success else{return 8}
            let block=Array(UnsafeBufferPointer(start:result.floatChannelData![0],count:Int(result.frameLength)))
            guard PCM.level(block)>0.4 else{return 9}
            mix.stop()
            guard ports.output.stats.rendered>0,ports.output.stats.renderedSignal>0 else{return 11}
            print("AVAudioSourceNode: ring -> 16k -> native mix OK")
            return 0
        } catch {print("Hardware check failed:",(error as NSError).domain,(error as NSError).code); if (error as NSError).domain.contains("MTL") { print(error.localizedDescription) };return 10}
    }
}
