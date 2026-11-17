import Dispatch
import Foundation
import Metal

/// Renderer B: one instanced quad per tile, cushion evaluated per pixel in the fragment shader.
///
/// `swift build` does not compile `.metal` files, so the shader source lives in this file and is
/// compiled at runtime with `MTLDevice.makeLibrary(source:options:)` (one-time cost, measured in
/// `compileMilliseconds`). No manifest change or resource bundle is needed.
public final class MetalTreemapRenderer {
    public let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    public let compileMilliseconds: Double
    private var target: MTLTexture?

    public struct Timing: Sendable {
        /// Copying the tiles and palette into GPU-visible buffers.
        public var upload: Double = 0
        /// Encode, commit, and wait for completion (wall clock, excludes upload).
        public var submitAndWait: Double = 0
        /// GPU execution time reported by the command buffer.
        public var gpu: Double = 0
        public var total: Double { upload + submitAndWait }
    }

    public enum Failure: Error { case noDevice, noQueue, noFunction(String) }

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Tile {
        packed_float4 rect;      // x, y, w, h in pixels, origin top-left
        packed_float4 surface;   // s2x, s1x, s2y, s1y (tile-local)
        uint node;
        ushort ext;
        ushort kind;
    };

    struct Uniforms {
        float2 viewport;
        float ambient;
        float contrast;
        float4 light;            // xyz normalized
    };

    struct VOut {
        float4 position [[position]];
        float2 origin [[flat]];
        float4 surface [[flat]];
        float3 color [[flat]];
    };

    vertex VOut tile_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                            const device Tile* tiles [[buffer(0)]],
                            constant Uniforms& u [[buffer(1)]],
                            const device float4* palette [[buffer(2)]]) {
        Tile t = tiles[iid];
        float2 corner = float2(vid & 1, vid >> 1);
        float2 p = float2(t.rect[0], t.rect[1]) + corner * float2(t.rect[2], t.rect[3]);
        VOut o;
        o.position = float4(p.x / u.viewport.x * 2.0 - 1.0, 1.0 - p.y / u.viewport.y * 2.0, 0.0, 1.0);
        o.origin = float2(t.rect[0], t.rect[1]);
        o.surface = float4(t.surface);
        o.color = palette[t.ext].xyz;
        return o;
    }

    fragment float4 tile_fragment(VOut in [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
        float uu = in.position.x - in.origin.x;   // position.xy is the pixel center
        float vv = in.position.y - in.origin.y;
        float nx = -(2.0 * in.surface.x * uu + in.surface.y);
        float ny = -(2.0 * in.surface.z * vv + in.surface.w);
        float cosa = (nx * u.light.x + ny * u.light.y + u.light.z) / sqrt(nx * nx + ny * ny + 1.0);
        cosa = min(cosa, 1.0);
        float pixel = max((1.0 - u.ambient) * cosa, 0.0);
        pixel = (pixel + u.ambient) * u.contrast;
        float3 c = clamp(in.color * pixel, 0.0, 255.0);
        return float4(floor(c) / 255.0, 1.0);
    }
    """

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw Failure.noDevice }
        guard let queue = device.makeCommandQueue() else { throw Failure.noQueue }
        self.device = device
        self.queue = queue
        let t0 = DispatchTime.now().uptimeNanoseconds
        let library = try device.makeLibrary(source: MetalTreemapRenderer.shaderSource, options: nil)
        guard let vfn = library.makeFunction(name: "tile_vertex") else { throw Failure.noFunction("tile_vertex") }
        guard let ffn = library.makeFunction(name: "tile_fragment") else { throw Failure.noFunction("tile_fragment") }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vfn
        desc.fragmentFunction = ffn
        desc.colorAttachments[0].pixelFormat = .rgba8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: desc)
        compileMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
    }

    func targetTexture(width: Int, height: Int) -> MTLTexture {
        if let t = target, t.width == width, t.height == height { return t }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        let t = device.makeTexture(descriptor: desc)!
        target = t
        return t
    }

    /// Renders `layout` into an offscreen texture (reused across calls of the same size).
    public func render(_ layout: TreemapLayout, palette: TreemapPalette, cushion: CushionParams = CushionParams()) -> (MTLTexture, Timing) {
        var timing = Timing()
        let t0 = DispatchTime.now().uptimeNanoseconds
        let count = layout.rects.count
        let tileBuffer: MTLBuffer? = count == 0 ? nil : layout.rects.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
        let paletteData = palette.colors.map { SIMD4<Float>($0.x, $0.y, $0.z, 0) }
        let paletteBuffer = paletteData.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)!
        }
        let t1 = DispatchTime.now().uptimeNanoseconds

        let texture = targetTexture(width: layout.width, height: layout.height)
        let light = cushion.normalizedLight
        let uniforms: [Float] = [Float(layout.width), Float(layout.height), cushion.ambient, cushion.contrast,
                                 light.x, light.y, light.z, 0]
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let bg = TreemapPalette.background / 255
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(bg.x), green: Double(bg.y), blue: Double(bg.z), alpha: 1)

        let cmd = queue.makeCommandBuffer()!
        let enc = cmd.makeRenderCommandEncoder(descriptor: pass)!
        enc.setRenderPipelineState(pipeline)
        if let tileBuffer {
            enc.setVertexBuffer(tileBuffer, offset: 0, index: 0)
            uniforms.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 1) }
            uniforms.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
            enc.setVertexBuffer(paletteBuffer, offset: 0, index: 2)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        let t2 = DispatchTime.now().uptimeNanoseconds
        timing.upload = Double(t1 - t0) / 1e6
        timing.submitAndWait = Double(t2 - t1) / 1e6
        timing.gpu = (cmd.gpuEndTime - cmd.gpuStartTime) * 1000
        return (texture, timing)
    }

    /// Copies the texture into a new RGBA8 buffer (for PNG export and comparison; not on the hot path).
    public func readPixels(_ texture: MTLTexture) -> UnsafeMutablePointer<UInt32> {
        let w = texture.width, h = texture.height
        let pixels = UnsafeMutablePointer<UInt32>.allocate(capacity: w * h)
        texture.getBytes(pixels, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return pixels
    }
}
