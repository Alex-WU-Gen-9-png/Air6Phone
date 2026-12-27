import Foundation
import Metal
import CoreAudio
import AVFoundation
let info = ProcessInfo.processInfo
print("OS",info.operatingSystemVersionString,"CPU",info.activeProcessorCount,"RAM GiB",info.physicalMemory >> 30)
let system = AudioObjectID(kAudioObjectSystemObject)
for (title,selector) in [("input", kAudioHardwarePropertyDefaultInputDevice),("output", kAudioHardwarePropertyDefaultOutputDevice)] {
  var id = AudioDeviceID(0), n=UInt32(MemoryLayout<AudioDeviceID>.size)
  var p=AudioObjectPropertyAddress(mSelector: selector, mScope:kAudioObjectPropertyScopeGlobal, mElement:kAudioObjectPropertyElementMain)
  let r=AudioObjectGetPropertyData(system,&p,0,nil,&n,&id)
  var hz=0.0; n=UInt32(MemoryLayout<Double>.size); p.mSelector=kAudioDevicePropertyNominalSampleRate
  let h = r == noErr && id != 0 ? AudioObjectGetPropertyData(id,&p,0,nil,&n,&hz) : OSStatus(-1)
  print(title,"available:",id != 0,"rate:",hz,"status",r,h)
}
print("mic access code",AVCaptureDevice.authorizationStatus(for: .audio).rawValue)
guard let d=MTLCreateSystemDefaultDevice() else { print("Metal device unavailable in this context"); exit(3) }
print("GPU", d.name, "unified:",d.hasUnifiedMemory,"family9",d.supportsFamily(.apple9), "metal3",d.supportsFamily(.metal3))
let lib=try d.makeLibrary(source:"""
#include <metal_stdlib>
using namespace metal;
kernel void verify(device uint* values [[buffer(0)]], uint i [[thread_position_in_grid]]) { values[i] = 7 * i + 5; }
""",options:nil)
let pipeline=try d.makeComputePipelineState(function:lib.makeFunction(name:"verify")!)
let q=d.makeCommandQueue()!, b=d.makeBuffer(length:4*64,options:.storageModeShared)!
let cmd=q.makeCommandBuffer()!,e=cmd.makeComputeCommandEncoder()!
e.setComputePipelineState(pipeline);e.setBuffer(b,offset:0,index:0)
e.dispatchThreads(MTLSize(width:64,height:1,depth:1),threadsPerThreadgroup:MTLSize(width:32,height:1,depth:1))
e.endEncoding();cmd.commit();cmd.waitUntilCompleted()
guard cmd.status == .completed, (0..<64).allSatisfy({b.contents().assumingMemoryBound(to:UInt32.self)[$0] == UInt32(7 * $0 + 5)}) else { print("Metal runtime failed");exit(4) }
print("Metal runtime compilation + compute passed")
