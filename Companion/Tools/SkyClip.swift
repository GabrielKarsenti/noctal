// Cuts one stretch of a simulator recording into a small website clip whose colors match the screenshots.
// Usage: swiftc -O -o skyclip Companion/Tools/SkyClip.swift && ./skyclip recording.mov out.mp4 start end
import AVFoundation
import CoreImage

let arguments = CommandLine.arguments
let asset = AVURLAsset(url: URL(fileURLWithPath: arguments[1]))
let output = URL(fileURLWithPath: arguments[2])
let start = Double(arguments[3])!, end = Double(arguments[4])!
let (width, height, rate) = (640, 1392, 60.0)

try? FileManager.default.removeItem(at: output)
let frames = AVAssetImageGenerator(asset: asset)
frames.requestedTimeToleranceBefore = .zero
frames.requestedTimeToleranceAfter = .zero
let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
writer.shouldOptimizeForNetworkUse = true
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    AVVideoColorPropertiesKey: [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
    ],
    AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: 2_400_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        AVVideoExpectedSourceFrameRateKey: rate,
    ],
])
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
])
writer.add(input)
writer.startWriting()
writer.startSession(atSourceTime: .zero)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CIContext(options: [.workingColorSpace: space])
for number in 0..<Int((end - start) * rate) {
    let picture = try await frames.image(at: CMTime(seconds: start + Double(number) / rate, preferredTimescale: 6000)).image
    // The simulator labels its recordings P3, but the numbers in them are the same sRGB ones as in a screenshot.
    let image = CIImage(cgImage: picture.copy(colorSpace: space)!)
    let scaled = image.applyingFilter("CILanczosScaleTransform", parameters: [
        "inputScale": Double(height) / image.extent.height,
        "inputAspectRatio": (Double(width) / image.extent.width) / (Double(height) / image.extent.height),
    ])
    var buffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
    CVBufferSetAttachment(buffer!, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
    context.render(scaled, to: buffer!, bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: space)
    while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
    adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(number), timescale: CMTimeScale(rate)))
}
input.markAsFinished()
await writer.finishWriting()
print(output.lastPathComponent, writer.status == .completed ? "written" : "failed \(String(describing: writer.error))")
