import SwiftUI
import MetalKit

struct CampusCamera {
    var center = CGPoint(x:200,y:110)
    var scale = 1.0, rotation = 0.0
    var anchor = CGPoint.zero
    func screen(_ p:CGPoint) -> CGPoint {
        let x = (p.x-center.x)*scale, y = (center.y-p.y)*scale
        return CGPoint(x:anchor.x+x*cos(rotation)-y*sin(rotation),y:anchor.y+x*sin(rotation)+y*cos(rotation))
    }
    func world(_ p:CGPoint) -> CGPoint {
        let x = (p.x-anchor.x)/scale, y = (p.y-anchor.y)/scale
        return CGPoint(x:center.x+x*cos(rotation)+y*sin(rotation),y:center.y+x*sin(rotation)-y*cos(rotation))
    }
    mutating func transform(at p:CGPoint,zoom:Double = 1,turn:Double = 0,move:CGPoint = .zero) {
        let before = world(p)
        scale = max(0.35,min(100,scale*zoom)); rotation = (rotation+turn).remainder(dividingBy:2 * .pi)
        let after = world(CGPoint(x:p.x+move.x,y:p.y+move.y))
        center.x += before.x-after.x; center.y += before.y-after.y
    }
    mutating func fit(_ points:[CGPoint],_ size:CGSize) {
        guard let p = points.first else { return }
        var bounds = CGRect(origin:p,size:.zero)
        for point in points { bounds = bounds.union(CGRect(origin:point,size:.zero)) }
        center = CGPoint(x:bounds.midX,y:bounds.midY)
        scale = max(0.35,min(24,min(size.width/max(1,bounds.width),size.height/max(1,bounds.height))))
        rotation = 0
    }
}

// Geometry remains in GPU buffers across gestures. Transform and line widths are in points.
struct CampusSurface:UIViewRepresentable {
    let map:CampusPack, floor:Int, dark:Bool
    @Binding var camera:CampusCamera
    let pick:(CGPoint,Bool)->Void
    func makeCoordinator() -> Renderer { Renderer(self) }
    func makeUIView(context:Context) -> MTKView {
        let v = MTKView(frame:.zero,device:MTLCreateSystemDefaultDevice())
        v.isPaused = true; v.enableSetNeedsDisplay = true
        context.coordinator.configure(v)
        return v
    }
    func updateUIView(_ view:MTKView,context:Context) {
        context.coordinator.parent = self
        view.clearColor = dark ? MTLClearColorMake(0.10,0.11,0.12,1) : MTLClearColorMake(0.9255,0.9373,0.9176,1)
        view.setNeedsDisplay()
    }

    @MainActor final class Renderer:NSObject, MTKViewDelegate, UIGestureRecognizerDelegate {
        struct Buffer {
            let name:String, xy:MTLBuffer, indices:MTLBuffer?, colors:MTLBuffer?
        }
        var parent:CampusSurface
        var buffers:[Int:[Buffer]] = [:]
        var queue:MTLCommandQueue?, pipeline:MTLRenderPipelineState?
        init(_ value:CampusSurface) { parent = value }
        func configure(_ view:MTKView) {
            guard let gpu = view.device else { return }
            queue = gpu.makeCommandQueue()
            let descriptor = MTLRenderPipelineDescriptor()
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = view.colorPixelFormat
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .sourceAlpha
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            if gpu.supportsTextureSampleCount(4) { view.sampleCount = 4 }
            descriptor.rasterSampleCount = view.sampleCount
            do {
                let library = try gpu.makeLibrary(source:Self.shader,options:nil)
                descriptor.vertexFunction = library.makeFunction(name:"planVertex")
                descriptor.fragmentFunction = library.makeFunction(name:"planFragment")
                pipeline = try gpu.makeRenderPipelineState(descriptor:descriptor)
            } catch {
                let warning = UILabel()
                warning.text = "Не удалось отобразить план этажа"
                warning.sizeToFit(); view.addSubview(warning)
                return
            }
            func buffer(_ data:Data) -> MTLBuffer? {
                data.withUnsafeBytes { gpu.makeBuffer(bytes:$0.baseAddress!,length:$0.count,options:.storageModeShared) }
            }
            buffers = parent.map.meshes.mapValues { mesh in
                mesh.layers.compactMap { layer -> Buffer? in
                    guard let xy = buffer(layer.xy) else { return nil }
                    let indices = layer.indices.flatMap(buffer), colors = layer.colors.flatMap(buffer)
                    if layer.indices != nil && indices == nil || layer.colors != nil && colors == nil { return nil }
                    return Buffer(name:layer.name,xy:xy,indices:indices,colors:colors)
                }
            }
            view.delegate = self
            let tap = UITapGestureRecognizer(target:self,action:#selector(gesture))
            let twice = UITapGestureRecognizer(target:self,action:#selector(gesture))
            twice.numberOfTapsRequired = 2; tap.require(toFail:twice)
            let gestures:[UIGestureRecognizer] = [tap,twice,UILongPressGestureRecognizer(target:self,action:#selector(gesture)),
                UIPanGestureRecognizer(target:self,action:#selector(gesture)),UIPinchGestureRecognizer(target:self,action:#selector(gesture)),UIRotationGestureRecognizer(target:self,action:#selector(gesture))]
            for g in gestures { g.delegate = self; view.addGestureRecognizer(g) }
        }
        func gestureRecognizer(_ g:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool {
            g.view === other.view && !(g is UITapGestureRecognizer) && !(other is UITapGestureRecognizer)
        }
        @objc func gesture(_ g:UIGestureRecognizer) {
            let p = g.location(in:g.view)
            switch g {
            case let pan as UIPanGestureRecognizer:
                parent.camera.transform(at:p,move:pan.translation(in:g.view)); pan.setTranslation(.zero,in:g.view)
            case let pinch as UIPinchGestureRecognizer:
                parent.camera.transform(at:p,zoom:pinch.scale); pinch.scale = 1
            case let turn as UIRotationGestureRecognizer:
                parent.camera.transform(at:p,turn:turn.rotation); turn.rotation = 0
            case let tap as UITapGestureRecognizer:
                if tap.numberOfTapsRequired == 2 { parent.camera.transform(at:p,zoom:2) }
                else { parent.pick(parent.camera.world(p),false) }
            default:
                if g.state == .began { parent.pick(parent.camera.world(p),true) }
            }
        }
        func mtkView(_ view:MTKView,drawableSizeWillChange size:CGSize) { view.setNeedsDisplay() }
        func draw(in view:MTKView) {
            guard view.bounds.width>0, view.bounds.height>0, let pipeline, let cmd = queue?.makeCommandBuffer(),
                  let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let e = cmd.makeRenderCommandEncoder(descriptor:pass) else { return }
            e.setRenderPipelineState(pipeline)
            let c = parent.camera, s = c.scale, center = parent.map.origin
            func vec(_ x:Double,_ y:Double,_ z:Double,_ w:Double) -> SIMD4<Float> { SIMD4(Float(x),Float(y),Float(z),Float(w)) }
            let transform = vec(center.x-c.center.x,center.y-c.center.y,s*cos(c.rotation),s*sin(c.rotation))
            let viewport = vec(c.anchor.x,c.anchor.y,2/view.bounds.width,2/view.bounds.height)
            for floor in (parent.floor == 3 ? [2,3]:[parent.floor]) {
                let below = floor != parent.floor
                for b in buffers[floor] ?? [] {
                    if below && b.indices == nil { continue }
                    var tint:SIMD4<Float>, width = 0.0
                    switch b.name {
                    case "room": tint = vec(1,1,1,below ? 0.28:1)
                    case "wall": tint = vec(0.62,0.65,0.70,below ? 0.25:1)
                    case "path": tint = vec(1,1,0.98,1); width = s>6 ? 4:2.5
                    case "stair": tint = vec(0.55,0.62,0.70,1); width = s>15 ? 2.5:1.5
                    case "door": tint = vec(0.8,0.82,0.85,1); width = s>15 ? 2.5:1.5
                    case "furn": tint = vec(0.78,0.66,0.52,1); width = s>15 ? 1.5:1
                    case "fence": tint = vec(0.3,0.32,0.35,1); width = 2.5
                    case "edit": tint = vec(0.36,0.4,0.45,1); width = 3
                    default: tint = vec(0.58,0.6,0.63,1); width = 1.5
                    }
                    let params = [transform,viewport,tint,vec(width,parent.dark ? 1:0,b.colors == nil ? 0:1,0)]
                    params.withUnsafeBytes { e.setVertexBytes($0.baseAddress!,length:$0.count,index:2) }
                    e.setVertexBuffer(b.xy,offset:0,index:0)
                    e.setVertexBuffer(b.colors ?? b.xy,offset:0,index:1)
                    if let index = b.indices {
                        e.drawIndexedPrimitives(type:.triangle,indexCount:index.length/4,indexType:.uint32,indexBuffer:index,indexBufferOffset:0)
                    } else { e.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:b.xy.length/16*6) }
                }
            }
            e.endEncoding(); cmd.present(drawable); cmd.commit()
        }
        static let shader = """
        #include <metal_stdlib>
        using namespace metal;
        struct Out { float4 position [[position]]; float4 tint; };
        float2 projectPoint(float2 p, float4 t) {
            p += t.xy;
            return float2(p.x*t.z+p.y*t.w,p.x*t.w-p.y*t.z);
        }
        vertex Out planVertex(uint id [[vertex_id]],device const float2 *xy [[buffer(0)]],
                              device const uchar *rgb [[buffer(1)]],constant float4 *u [[buffer(2)]]) {
            float4 t=u[0], v=u[1], color=u[2], opts=u[3];
            float2 pt;
            if (opts.x>0) {
                uint i=(id/6)*2, k=id%6;
                float2 a=projectPoint(xy[i],t), b=projectPoint(xy[i+1],t), d=b-a;
                float2 n=float2(-d.y,d.x)/max(0.001f,length(d));
                pt=(k==1 || k==2 || k==4 ? b:a)+n*(k==0 || k==1 || k==3 ? -0.5f:0.5f)*opts.x;
            } else {
                pt=projectPoint(xy[id],t);
                if (opts.z>0) color.rgb=float3(rgb[id*3],rgb[id*3+1],rgb[id*3+2])/255.0f;
            }
            if (opts.y>0) {
                float l=dot(color.rgb,float3(.299f,.587f,.114f));
                color.rgb=clamp(.10f+.68f*(1-l)+.8f*(color.rgb-l),0.0f,1.0f);
            }
            Out o; o.position=float4(((pt+v.xy)*v.zw-1)*float2(1,-1),0,1); o.tint=color; return o;
        }
        fragment float4 planFragment(Out in [[stage_in]]) { return in.tint; }
        """
    }
}

struct CampusOverlay:View {
    let map:CampusPack, camera:CampusCamera, floor:Int, accent:Color
    let paths:[RouteResult], selected:Int, progress:Int
    let start,end,focus:RouteRoom?
    let blocks:[CampusBlock], locks:Bool, level:Int
    let location:CGPoint?, accuracy:Double?
    @Environment(\.colorScheme) var scheme
    var body:some View {
        Canvas { ctx,size in
            let viewport = CGRect(origin:.zero,size:size).insetBy(dx:-10,dy:-10)
            func icon(_ name:String,_ p:CGPoint,_ width:Double,_ color:Color? = nil) {
                guard viewport.contains(p) else { return }
                var image = ctx.resolve(Image("ya_"+name))
                if let color { image.shading = .color(color) }
                ctx.draw(image,in:CGRect(x:p.x-width/2,y:p.y-width/2,width:width,height:width))
            }
            func dot(_ p:CGPoint,_ radius:Double,_ color:Color) {
                ctx.fill(Path(ellipseIn:CGRect(x:p.x-radius,y:p.y-radius,width:2*radius,height:2*radius)),with:.color(color))
            }
            for i in paths.indices.sorted(by:{ ($0 == selected ? 1:0)<($1 == selected ? 1:0) }) {
                let active = i == selected
                var line = Path(), last:CGPoint?, arrows = Path(), distance = 0.0
                for item in paths[i].points.dropFirst(active ? progress:0) {
                    guard item.floor == floor else { last = nil; continue }
                    let p = camera.screen(item.point)
                    if let prev = last {
                        line.addLine(to:p)
                        let dx = p.x-prev.x, dy = p.y-prev.y, length = hypot(dx,dy)
                        distance += length
                        if active && distance>54 && length>0 {
                            distance = 0
                            let x = dx/length, y = dy/length
                            arrows.move(to:CGPoint(x:p.x-5*x+3*y,y:p.y-5*y-3*x))
                            arrows.addLine(to:p)
                            arrows.addLine(to:CGPoint(x:p.x-5*x-3*y,y:p.y-5*y+3*x))
                        }
                    } else { line.move(to:p) }
                    last = p
                }
                if active { ctx.stroke(line,with:.color(scheme == .dark ? .black:.white),style:StrokeStyle(lineWidth:10,lineCap:.round,lineJoin:.round)) }
                ctx.stroke(line,with:.color(accent.opacity(active ? 1:0.45)),style:StrokeStyle(lineWidth:active ? 7:5.5,lineCap:.round,lineJoin:.round))
                ctx.stroke(arrows,with:.color(scheme == .dark ? .black:.white),lineWidth:1.6)
            }
            var occupied:[CGRect] = []
            if camera.scale>=2.5 {
                for connection in map.routes.connections {
                    guard let pos = connection.pos[String(floor)] else { continue }
                    let p = camera.screen(CGPoint(x:pos[0],y:pos[1]))
                    guard viewport.contains(p) else { continue }
                    let stair = connection.kind == "stair", lift = connection.kind == "lift"
                    dot(p,11,scheme == .dark ? .black:.white)
                    icon(stair ? "stairs_glyph":lift ? "elevator_small":"escalator_small",p,18,stair ? .green:lift ? accent:.orange)
                    occupied.append(CGRect(x:p.x-11,y:p.y-11,width:22,height:22))
                }
            }
            if locks && camera.scale>=8 {
                let now = Date()
                for rule in map.rules where rule.floor == floor {
                    guard let pts = rule.pts, let first = pts.first, first.count>=2 else { continue }
                    let p = camera.screen(CGPoint(x:first[0],y:first[1]))
                    let color:Color = rule.required(now)>level ? .red:.green
                    var line = Path(); line.move(to:p)
                    for q in pts.dropFirst() where q.count>=2 { line.addLine(to:camera.screen(CGPoint(x:q[0],y:q[1]))) }
                    ctx.stroke(line,with:.color(color),style:StrokeStyle(lineWidth:2,dash:[4,3]))
                    icon("lock",p,16,color)
                }
            }
            if camera.scale>=2 {
                let halo:Color = scheme == .dark ? .black:.white
                for place in map.places where place.floor == floor && (camera.scale>=6 || place.priority>=2) {
                    if occupied.count>220 { break }
                    let p = camera.screen(CGPoint(x:place.x,y:place.y))
                    guard viewport.contains(p) else { continue }
                    var text = place.number.isEmpty ? place.title:place.number
                    if camera.scale>=20 && !place.number.isEmpty && !place.title.isEmpty { text += "\n"+place.title }
                    let label = Text(text).font(.custom("Manrope",size:place.priority>=2 ? 13:11).weight(.semibold))
                    let rendered = ctx.resolve(label.foregroundColor(.primary))
                    let measured = rendered.measure(in:CGSize(width:220,height:48))
                    let rect = CGRect(x:p.x-measured.width/2,y:p.y-measured.height/2,width:measured.width,height:measured.height)
                    if occupied.contains(where:{ $0.intersects(rect) }) { continue }
                    occupied.append(rect.insetBy(dx:-4,dy:-2))
                    let edge = ctx.resolve(label.foregroundColor(halo))
                    for shift in [-1.0,1.0] {
                        ctx.draw(edge,in:rect.offsetBy(dx:shift,dy:0)); ctx.draw(edge,in:rect.offsetBy(dx:0,dy:shift))
                    }
                    ctx.draw(rendered,in:rect)
                }
            }
            for b in blocks where b.place.floor == floor { icon("no_entry",camera.screen(b.place.point),26) }
            if let start, start.floor == floor {
                let p = camera.screen(start.point); dot(p,9,.white); dot(p,6,.red)
            }
            if let end, end.floor == floor { icon("finish_small",camera.screen(end.point),28) }
            if let focus, focus.floor == floor {
                let p = camera.screen(focus.point); dot(p,14,accent.opacity(0.35)); dot(p,8,.white); dot(p,6,accent)
            }
            if let location {
                let p = camera.screen(location)
                dot(p,min(1500,(accuracy ?? 0)*camera.scale),.blue.opacity(0.15)); dot(p,10,.white); dot(p,7,.blue)
            }
        }.allowsHitTesting(false)
    }
}
