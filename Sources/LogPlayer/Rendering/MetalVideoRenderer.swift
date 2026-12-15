import Foundation
import Metal
import MetalKit
import CoreVideo
import CoreGraphics
import simd

struct VertexUniforms {
    var scale: SIMD2<Float>
    var rotation: Int32
    var flipX: Int32
}

struct FragmentUniforms {
    var domainMin: SIMD4<Float>
    var domainMax: SIMD4<Float>
    var colorMatrix: Int32      // 0 = BT.709, 1 = BT.2020, 2 = BT.601
    var isFullRange: Int32
    var is10Bit: Int32
    var lutEnabled: Int32
    var lutIntensity: Float
    var lutSize: Int32
    var splitEnabled: Int32
    var splitPosition: Float
    var exposureEV: Float
    var viewportWidth: Float
}

public final class MetalVideoRenderer: NSObject, MTKViewDelegate {
    public let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let ycbcrPipeline: MTLRenderPipelineState
    private let bgraPipeline: MTLRenderPipelineState
    private var textureCache: CVMetalTextureCache?

    private var lutTexture: MTLTexture
    private var fallbackLUTTexture: MTLTexture
    private var lutSize: Int32 = 2
    private var domainMin = SIMD3<Float>(0, 0, 0)
    private var domainMax = SIMD3<Float>(1, 1, 1)

    // Render parameters updated from main thread
    public var lutEnabled: Bool = true
    public var lutIntensity: Float = 1.0
    public var splitEnabled: Bool = false
    public var splitPosition: Float = 0.5
    public var exposureEV: Float = 0.0
    public var videoRotationDegrees: Int32 = 0
    public var flipX: Bool = false

    /// Called on each frame draw to fetch the latest CVPixelBuffer from AVPlayerItemVideoOutput.
    public var frameProvider: (() -> CVPixelBuffer?)?

    /// Cached latest pixel buffer so pausing, resizing, or toggling LUT redraws instantaneously.
    private var lastPixelBuffer: CVPixelBuffer?
    public private(set) var lastDetectedColorInfo: String = ""

    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device = device,
              let commandQueue = device.makeCommandQueue() else {
            return nil
        }
        self.device = device
        self.commandQueue = commandQueue

        // Compile embedded MSL shaders
        guard let library = try? device.makeLibrary(source: LUTShaderSource.source, options: nil),
              let vertexFunc = library.makeFunction(name: "videoVertexShader"),
              let ycbcrFrag = library.makeFunction(name: "ycbcrLUTFragmentShader"),
              let bgraFrag = library.makeFunction(name: "bgraLUTFragmentShader") else {
            return nil
        }

        let ycbcrDesc = MTLRenderPipelineDescriptor()
        ycbcrDesc.vertexFunction = vertexFunc
        ycbcrDesc.fragmentFunction = ycbcrFrag
        ycbcrDesc.colorAttachments[0].pixelFormat = .bgra8Unorm

        let bgraDesc = MTLRenderPipelineDescriptor()
        bgraDesc.vertexFunction = vertexFunc
        bgraDesc.fragmentFunction = bgraFrag
        bgraDesc.colorAttachments[0].pixelFormat = .bgra8Unorm

        guard let ycbcrPipe = try? device.makeRenderPipelineState(descriptor: ycbcrDesc),
              let bgraPipe = try? device.makeRenderPipelineState(descriptor: bgraDesc) else {
            return nil
        }
        self.ycbcrPipeline = ycbcrPipe
        self.bgraPipeline = bgraPipe

        // Create identity 2x2x2 fallback 3D LUT texture
        guard let fallback = MetalVideoRenderer.makeIdentityLUTTexture(device: device) else {
            return nil
        }
        self.fallbackLUTTexture = fallback
        self.lutTexture = fallback

        super.init()

        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
    }

    public func configure(view: MTKView) {
        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.clearColor = MTLClearColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1.0)
        // Output from the Nikon N-Log -> Rec.709 LUT is Rec.709 (BT.1886); tagging the layer
        // lets macOS ColorSync map Rec.709 cleanly to Display P3 / XDR panels.
        if let rec709 = CGColorSpace(name: CGColorSpace.itur_709) {
            view.colorspace = rec709
        }
        view.preferredFramesPerSecond = 120
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.delegate = self
    }

    public func setLUT(_ lut: CubeLUT?) {
        guard let lut, let tex = lut.makeMetalTexture(device: device) else {
            self.lutTexture = fallbackLUTTexture
            self.lutSize = 2
            self.domainMin = SIMD3<Float>(0, 0, 0)
            self.domainMax = SIMD3<Float>(1, 1, 1)
            return
        }
        self.lutTexture = tex
        self.lutSize = Int32(lut.size)
        self.domainMin = lut.domainMin
        self.domainMax = lut.domainMax
    }

    public func clearFrame() {
        lastPixelBuffer = nil
        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
    }

    public func setExplicitPixelBuffer(_ buffer: CVPixelBuffer) {
        lastPixelBuffer = buffer
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // Aspect scaling is recalculated each draw from current drawableSize.
    }

    public func draw(in view: MTKView) {
        if let fresh = frameProvider?() {
            lastPixelBuffer = fresh
        }

        guard let drawable = view.currentDrawable,
              let renderPassDesc = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDesc) else {
            return
        }

        guard let pixelBuffer = lastPixelBuffer,
              let cache = textureCache else {
            encoder.endEncoding()
            commandBuffer.present(drawable)
            commandBuffer.commit()
            return
        }

        let drawableSize = view.drawableSize
        guard drawableSize.width > 0 && drawableSize.height > 0 else {
            encoder.endEncoding()
            commandBuffer.present(drawable)
            commandBuffer.commit()
            return
        }

        let rawWidth = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
        let rawHeight = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
        let isRotated90 = (videoRotationDegrees == 90 || videoRotationDegrees == 270)
        let displayWidth = isRotated90 ? rawHeight : rawWidth
        let displayHeight = isRotated90 ? rawWidth : rawHeight

        let videoAspect = displayWidth / max(displayHeight, 1.0)
        let viewAspect = drawableSize.width / max(drawableSize.height, 1.0)

        var scale = SIMD2<Float>(1.0, 1.0)
        if videoAspect > viewAspect {
            scale.y = Float(viewAspect / videoAspect)
        } else {
            scale.x = Float(videoAspect / viewAspect)
        }

        var vUniforms = VertexUniforms(
            scale: scale,
            rotation: videoRotationDegrees,
            flipX: flipX ? 1 : 0
        )

        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let colorMatrix = detectYCbCrMatrix(pixelBuffer)
        let isFullRange = isFullRangeFormat(pixelFormat, pixelBuffer: pixelBuffer)
        let is10Bit = is10BitBiPlanarFormat(pixelFormat)

        var fUniforms = FragmentUniforms(
            domainMin: SIMD4<Float>(domainMin.x, domainMin.y, domainMin.z, 0),
            domainMax: SIMD4<Float>(domainMax.x, domainMax.y, domainMax.z, 0),
            colorMatrix: colorMatrix,
            isFullRange: isFullRange ? 1 : 0,
            is10Bit: is10Bit ? 1 : 0,
            lutEnabled: lutEnabled ? 1 : 0,
            lutIntensity: lutIntensity,
            lutSize: lutSize,
            splitEnabled: splitEnabled ? 1 : 0,
            splitPosition: splitPosition,
            exposureEV: exposureEV,
            viewportWidth: Float(drawableSize.width) * scale.x
        )

        let planeCount = CVPixelBufferGetPlaneCount(pixelBuffer)

        if planeCount == 2 {
            // Bi-planar YCbCr (10-bit or 8-bit, 4:2:0 or 4:2:2)
            let yMetalFmt: MTLPixelFormat = is10Bit ? .r16Unorm : .r8Unorm
            let uvMetalFmt: MTLPixelFormat = is10Bit ? .rg16Unorm : .rg8Unorm

            var yCVTex: CVMetalTexture?
            var uvCVTex: CVMetalTexture?

            let yW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            let yH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            let uvW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)

            let s1 = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, pixelBuffer, nil,
                yMetalFmt, yW, yH, 0, &yCVTex
            )
            let s2 = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, pixelBuffer, nil,
                uvMetalFmt, uvW, uvH, 1, &uvCVTex
            )

            if s1 == kCVReturnSuccess, s2 == kCVReturnSuccess,
               let yT = yCVTex.flatMap({ CVMetalTextureGetTexture($0) }),
               let uvT = uvCVTex.flatMap({ CVMetalTextureGetTexture($0) }) {
                encoder.setRenderPipelineState(ycbcrPipeline)
                encoder.setVertexBytes(&vUniforms, length: MemoryLayout<VertexUniforms>.stride, index: 0)
                encoder.setFragmentBytes(&fUniforms, length: MemoryLayout<FragmentUniforms>.stride, index: 0)
                encoder.setFragmentTexture(yT, index: 0)
                encoder.setFragmentTexture(uvT, index: 1)
                encoder.setFragmentTexture(lutTexture, index: 2)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        } else {
            // Single-plane BGRA fallback
            var bgraCVTex: CVMetalTexture?
            let w = CVPixelBufferGetWidth(pixelBuffer)
            let h = CVPixelBufferGetHeight(pixelBuffer)
            let s = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, pixelBuffer, nil,
                .bgra8Unorm, w, h, 0, &bgraCVTex
            )
            if s == kCVReturnSuccess,
               let tex = bgraCVTex.flatMap({ CVMetalTextureGetTexture($0) }) {
                encoder.setRenderPipelineState(bgraPipeline)
                encoder.setVertexBytes(&vUniforms, length: MemoryLayout<VertexUniforms>.stride, index: 0)
                encoder.setFragmentBytes(&fUniforms, length: MemoryLayout<FragmentUniforms>.stride, index: 0)
                encoder.setFragmentTexture(tex, index: 0)
                encoder.setFragmentTexture(lutTexture, index: 2)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func detectYCbCrMatrix(_ pb: CVPixelBuffer) -> Int32 {
        if let attachment = CVBufferCopyAttachment(pb, kCVImageBufferYCbCrMatrixKey, nil) {
            let str = attachment as? String ?? ""
            if str == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) {
                return 1
            } else if str == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) {
                return 2
            }
        }
        return 0 // ITU-R BT.709 default
    }

    private func isFullRangeFormat(_ fmt: OSType, pixelBuffer: CVPixelBuffer) -> Bool {
        switch fmt {
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return true
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            return false
        default:
            return true
        }
    }

    private func is10BitBiPlanarFormat(_ fmt: OSType) -> Bool {
        switch fmt {
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange:
            return true
        default:
            return false
        }
    }

    private static func makeIdentityLUTTexture(device: MTLDevice) -> MTLTexture? {
        let size = 2
        var data: [UInt16] = []
        data.reserveCapacity(size * size * size * 4)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    data.append(CubeLUT.floatToHalfBits(Float(r)))
                    data.append(CubeLUT.floatToHalfBits(Float(g)))
                    data.append(CubeLUT.floatToHalfBits(Float(b)))
                    data.append(CubeLUT.floatToHalfBits(1.0))
                }
            }
        }
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba16Float
        desc.width = size
        desc.height = size
        desc.depth = size
        desc.usage = [.shaderRead]
        desc.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        let bytesPerRow = size * 4 * MemoryLayout<UInt16>.stride
        let bytesPerImage = size * bytesPerRow
        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress else { return }
            tex.replace(
                region: MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: size, height: size, depth: size)),
                mipmapLevel: 0,
                slice: 0,
                withBytes: ptr,
                bytesPerRow: bytesPerRow,
                bytesPerImage: bytesPerImage
            )
        }
        return tex
    }
}
