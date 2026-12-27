import SwiftUI
import MetalKit
import QuartzCore

/// A signed-in, live scope is driven by measured RMS. The welcome artwork is decorative.
enum WaveGPU {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct VOut { float4 pos [[position]]; float2 uv; };
    vertex VOut air6ScopeVertex(uint i [[vertex_id]]) {
        float2 uv = float2((i << 1) & 2, i & 2);
        return { float4(uv * 2.0 - 1.0, 0.0, 1.0), uv };
    }
    fragment float4 meter(VOut v [[stage_in]], constant float4 *u [[buffer(0)]]) {
        float w=u[1].x, h=u[1].y, time=u[0].x;
        float x=v.uv.x, y=(v.uv.y - .5)*2.;
        float count = u[1].z;
        float index = floor(x*count);
        float p=(index+.5)/count;
        float a=u[0].y, b=u[0].z;
        float envelope=pow(max(0.,sin(M_PI_F*p)),1.65);
        float left=.5+.5*cos(13.0*p-3.2-.49*sin(.80*time));
        float right=.5+.5*cos(15.0*p+2.6+.48*sin(.63*time));
        float detail=.71+.21*cos(53.*p-2.2*time)+.08*sin(93.*p-3.1*time);
        float height=.027+envelope*detail*(a*(.24+.82*left)*(1.-p)+b*(.22+.9*right)*p);
        float radius=(w/count)*.31;
        float dx=abs(fract(x*count)-.5)*(w/count);
        float dy=max(abs(y)-height,0.)*.5*h;
        float d=length(float2(dx,dy))-radius;
        float alpha=1.-smoothstep(-.95,.9,d);
        float3 teal=float3(.02,.78,.61),blue=float3(.11,.48,.99),mid=float3(.01,.72,.84);
        float3 ink=mix(mix(teal,mid,smoothstep(.12,.5,p)),blue,smoothstep(.51,.9,p));
        ink=mix(ink,float3(.8,1.,1.),clamp(.13*y+.065+u[0].w*.13,0.,.45));
        float halo=.12*exp(-5.*y*y)*envelope;
        float fade=.23+.77*smoothstep(0.,.18,min(x,1.-x));
        float opacity=(alpha*.98+(1.-alpha)*halo)*fade;
        return float4(ink*opacity,opacity);
    }
    """
    static func pipeline(_ d:MTLDevice)throws->MTLRenderPipelineState {
        let lib=try d.makeLibrary(source:source,options:nil)
        let p=MTLRenderPipelineDescriptor()
        p.vertexFunction=lib.makeFunction(name:"air6ScopeVertex")
        p.fragmentFunction=lib.makeFunction(name:"meter")
        p.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try d.makeRenderPipelineState(descriptor:p)
    }
    static func render(_ encoder:MTLRenderCommandEncoder,pipeline:MTLRenderPipelineState,values:SIMD4<Float>,w:Int,h:Int) {
        var constants=[values,SIMD4<Float>(Float(w),Float(h),69,0)]
        encoder.setRenderPipelineState(pipeline)
        constants.withUnsafeMutableBytes {data in
            encoder.setFragmentBytes(data.baseAddress!,length:data.count,index:0)
        }
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        encoder.endEncoding()
    }
    static func test() throws -> Bool {
        guard let d=MTLCreateSystemDefaultDevice(),let queue=d.makeCommandQueue() else{return false}
        let pipe=try pipeline(d)
        let w=680,h=180
        let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
        td.storageMode = .shared;td.usage = .renderTarget
        guard let target=d.makeTexture(descriptor:td) else{return false}
        let pass=MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture=target;pass.colorAttachments[0].loadAction = .clear;pass.colorAttachments[0].storeAction = .store
        var counts=[Int]()
        for v:Float in [0,1] {
            guard let cmd=queue.makeCommandBuffer(),let enc=cmd.makeRenderCommandEncoder(descriptor:pass) else{return false}
            render(enc,pipeline:pipe,values:SIMD4<Float>(3.1,v,v,0),w:w,h:h)
            cmd.commit();cmd.waitUntilCompleted()
            guard cmd.status == .completed else{return false}
            var bytes=[UInt8](repeating:0,count:w*h*4)
            target.getBytes(&bytes,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)
            counts.append(stride(from:3,to:bytes.count,by:4).filter{bytes[$0]>150}.count)
        }
        return counts[0]>100 && counts[1]>counts[0]*3
    }
}

private final class WavePainter:NSObject,MTKViewDelegate {
    static let device=MTLCreateSystemDefaultDevice()
    static let pipeline=device.flatMap{try? WaveGPU.pipeline($0)}
    private let queue=device?.makeCommandQueue()
    var input:Float=0,output:Float=0
    var dark=false,still=false
    private var a:Float=0,b:Float=0
    private let start=CACurrentMediaTime()
    func mtkView(_ view:MTKView,drawableSizeWillChange size:CGSize) {}
    func draw(in view:MTKView) {
        guard let pipeline=Self.pipeline,let queue, let buffer=queue.makeCommandBuffer(),
              let pass=view.currentRenderPassDescriptor,let drawable=view.currentDrawable,
              let enc=buffer.makeRenderCommandEncoder(descriptor:pass) else{return}
        a=still ? input : a+(input-a)*(input>a ? 0.53:0.20)
        b=still ? output : b+(output-b)*(output>b ? 0.53:0.20)
        let values=SIMD4<Float>(still ? 1.2:Float(CACurrentMediaTime()-start).truncatingRemainder(dividingBy:2048),a,b,dark ? 1:0)
        WaveGPU.render(enc,pipeline:pipeline,values:values,w:drawable.texture.width,h:drawable.texture.height)
        buffer.present(drawable);buffer.commit()
    }
}

private struct MetalScope:NSViewRepresentable {
    let input:Float,output:Float
    let dark:Bool,still:Bool
    func makeCoordinator()->WavePainter {WavePainter()}
    func makeNSView(context:Context)->MTKView {
        let v=MTKView(frame:.zero,device:WavePainter.device)
        v.colorPixelFormat = .bgra8Unorm
        v.layer?.isOpaque=false;v.clearColor=MTLClearColorMake(0,0,0,0)
        v.delegate=context.coordinator;v.preferredFramesPerSecond=30
        return v
    }
    func updateNSView(_ v:MTKView,context:Context) {
        let d=context.coordinator
        d.input=input;d.output=output;d.dark=dark;d.still=still
        v.isPaused=still;v.enableSetNeedsDisplay=still
        if still {v.needsDisplay=true}
    }
    static func dismantleNSView(_ v:MTKView,coordinator:WavePainter) {v.isPaused=true;v.delegate=nil}
}

struct Signal:View {
    var input:Float=1.12,output:Float=1.16
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    static var accelerated:Bool {WavePainter.pipeline != nil}
    var body:some View {
        Group {
            if Self.accelerated {MetalScope(input:input,output:output,dark:scheme == .dark,still:still)}
            else {
                Canvas { context,size in
                    let step=size.width/69,mid=size.height/2
                    for i in 0..<69 {
                        let x=(CGFloat(i)+0.5)*step,p=x/size.width
                        let bar=CGFloat(input)*(1-p)+CGFloat(output)*p
                        let curve=Foundation.pow(max(0.0,Foundation.sin(Double(p)*Double.pi)),1.6)
                        let ripple=0.45+0.26*Foundation.cos(46.0*Double(p))
                        let height:CGFloat=max(1.4,bar*mid*CGFloat(curve*ripple))
                        let path=Path(roundedRect:CGRect(x:x-step*0.30,y:mid-height,width:step*0.6,height:height*2),cornerRadius:step*0.3)
                        context.fill(path,with:.color(Color(hue:0.45+Double(p)*0.15,saturation:0.89,brightness:0.91)))
                    }
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
