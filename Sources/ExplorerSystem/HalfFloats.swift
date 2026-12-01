import Accelerate
import Foundation

/// Vectors on disk: each number kept in 16 bits where memory holds 32, which halves the index's file and
/// changes how close two vectors lie only in the fourth decimal place.
enum HalfFloats {
    static func data(_ floats: [Float]) -> Data {
        var data = Data(count: floats.count * 2)
        guard !floats.isEmpty else { return data }
        floats.withUnsafeBytes { raw in
            data.withUnsafeMutableBytes { out in
                var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: raw.baseAddress), height: 1, width: vImagePixelCount(floats.count), rowBytes: floats.count * 4)
                var target = vImage_Buffer(data: out.baseAddress, height: 1, width: vImagePixelCount(floats.count), rowBytes: floats.count * 2)
                vImageConvert_PlanarFtoPlanar16F(&source, &target, 0)
            }
        }
        return data
    }

    static func floats(_ data: Data) -> [Float] {
        let count = data.count / 2
        var made = [Float](repeating: 0, count: count)
        guard count > 0 else { return made }
        data.withUnsafeBytes { raw in
            made.withUnsafeMutableBytes { out in
                var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: raw.baseAddress), height: 1, width: vImagePixelCount(count), rowBytes: count * 2)
                var target = vImage_Buffer(data: out.baseAddress, height: 1, width: vImagePixelCount(count), rowBytes: count * 4)
                vImageConvert_Planar16FtoPlanarF(&source, &target, 0)
            }
        }
        return made
    }
}
