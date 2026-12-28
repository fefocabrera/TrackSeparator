import Foundation
import CryptoKit

enum SixStem: Int, CaseIterable {
    case drums, bass, other, vocals, guitar, piano
}

// Only construct when the user explicitly selects this optional engine.
// Host audio must be authorized PCM; this adapter does not obtain it.
final class TS6ModelAdapter {
    static let stemFrames = Int(TS6_FRAMES)
    static let sampleRate = Int(TS6_SAMPLE_RATE)
    static let sampleCount = Int(TS6_FRAMES) * Int(TS6_CHANNELS)
    static let checksum = "761501fb6448709414eb4ce13d67dbd2866de165c94770c7d893d63b9ba0c2d1"
    private let engine: OpaquePointer

    struct AdapterError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Output {
        fileprivate let planar: [Float]
        func sampleRange(for stem: SixStem) -> ArraySlice<Float> {
            let start = stem.rawValue * TS6ModelAdapter.sampleCount
            return planar[start ..< start + TS6ModelAdapter.sampleCount]
        }
    }

    // Call initialization and separation serially on a dedicated background
    // queue. Neither hashing, loading nor inference is real-time-thread safe.
    init(modelURL: URL) throws {
        guard modelURL.isFileURL else {
            throw AdapterError(message: "El modelo debe estar disponible como archivo local.")
        }
        let handle = try FileHandle(forReadingFrom: modelURL)
        defer { try? handle.close() }
        var sha = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            sha.update(data: chunk)
        }
        let digest = sha.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == Self.checksum else {
            throw AdapterError(message: "El modelo opcional no coincide con el SHA-256 esperado.")
        }
        var error = [CChar](repeating: 0, count: 512)
        let errorCapacity = error.count
        guard let opened = modelURL.path.withCString({ path in
            error.withUnsafeMutableBufferPointer {
                TS6Create(path, $0.baseAddress, errorCapacity)
            }
        }) else {
            throw AdapterError(message: String(cString: error))
        }
        engine = opened
    }

    deinit { TS6Destroy(engine) }

    // Exactly 171990 planar stereo frames: first all left, then all right.
    // Return the six predicted stereo stems or throw; no fallback/partial output.
    func separate(planarStereo: [Float]) throws -> Output {
        guard planarStereo.count == Self.sampleCount else {
            throw AdapterError(message: "Se esperaba un bloque estéreo de 3,9 s a 44,1 kHz.")
        }
        var out = [Float](repeating: 0, count: Self.sampleCount * SixStem.allCases.count)
        var error = [CChar](repeating: 0, count: 512)
        let errorCapacity = error.count
        let success = planarStereo.withUnsafeBufferPointer { input in
            out.withUnsafeMutableBufferPointer { output in
                error.withUnsafeMutableBufferPointer { message in
                    TS6Separate(engine, input.baseAddress, input.count,
                                output.baseAddress, output.count,
                                message.baseAddress, errorCapacity)
                }
            }
        }
        guard success == 1 else { throw AdapterError(message: String(cString: error)) }
        return Output(planar: out)
    }
}
