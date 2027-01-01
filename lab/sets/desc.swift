import CoreMedia
import VideoToolbox
let sets: [[UInt8]] = [[64,1,12,1,255,255,2,32,0,0,3,0,144,0,0,3,0,0,3,0,153,152,176,36], [66,1,1,2,32,0,0,3,0,144,0,0,3,0,0,3,0,153,160,1,224,32,2,28,77,158,98,228,144,164,64,86,72,66,171,8,204,73,203,239,244,121,179,151,244,115,47,37,59,250,57,190,89,235,133,8,97,24,145,21,88,153,148,239,232,230,249,103,174,20,70,38,36,213,231,153,79,159,92,243,41,179,196,146,171,44,217,235,156,132,181,128,181,1,1,1,4,0,0,3,0,4,0,0,3,0,99,234,203,222,252,1,46,128,37,224,2,93,0,75,194], [68,1,193,84,189,164,191,36]]
var f: CMFormatDescription?
let p = sets.map { s -> UnsafePointer<UInt8> in let m = UnsafeMutablePointer<UInt8>.allocate(capacity: s.count); m.initialize(from: s, count: s.count); return UnsafePointer(m) }
let e = CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: 3, parameterSetPointers: p, parameterSetSizes: sets.map { $0.count }, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &f)
print("APP == desc", e, f.map { "\(CMVideoFormatDescriptionGetDimensions($0))" } ?? "none")
if let f = f { var s: VTDecompressionSession?; print("APP log session", VTDecompressionSessionCreate(allocator: nil, formatDescription: f, decoderSpecification: nil, imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &s)) }
