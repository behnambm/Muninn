import Foundation
import MuninnNoise

/// Swift facade over the shared Snow Noise bridge (the C ABI in `libmuninn_noise_bridge`).
enum NoiseIdentity {
    /// Generate a static X25519 identity keypair. The private key must be persisted in Keychain.
    static func generate() throws -> (privateKey: Data, publicKey: Data) {
        var privateKey = Data(count: 32)
        var publicKey = Data(count: 32)
        let status = privateKey.withUnsafeMutableBytes { privateBuf in
            publicKey.withUnsafeMutableBytes { publicBuf in
                muninn_noise_generate_identity(
                    privateBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    publicBuf.baseAddress?.assumingMemoryBound(to: UInt8.self), 32)
            }
        }
        guard status == 0 else { throw NoiseError.identityGenerationFailed }
        return (privateKey, publicKey)
    }
}

enum NoiseRole: UInt8 { case initiator = 0, responder = 1 }

enum NoiseError: Error {
    case identityGenerationFailed
    case sessionCreationFailed
    case handshakeFailed
    case transportFailed
}

/// A live XK handshake/transport. One BLE thread owns it; call `close()` exactly once.
/// Handshake/transport failures throw rather than trap, so a wrong peer is rejected cleanly.
final class NoiseSession {
    private var handle: OpaquePointer?

    init(role: NoiseRole, localPrivate: Data, remotePublic: Data?, prologue: Data) throws {
        let created: OpaquePointer? = localPrivate.withUnsafeBytes { local in
            prologue.withUnsafeBytes { proto in
                if let remotePublic {
                    return remotePublic.withUnsafeBytes { remote in
                        muninn_noise_new(role.rawValue,
                                         local.baseAddress?.assumingMemoryBound(to: UInt8.self), local.count,
                                         remote.baseAddress?.assumingMemoryBound(to: UInt8.self), remote.count,
                                         proto.baseAddress?.assumingMemoryBound(to: UInt8.self), proto.count)
                    }
                }
                return muninn_noise_new(role.rawValue,
                                        local.baseAddress?.assumingMemoryBound(to: UInt8.self), local.count,
                                        nil, 0,
                                        proto.baseAddress?.assumingMemoryBound(to: UInt8.self), proto.count)
            }
        }
        guard let created else { throw NoiseError.sessionCreationFailed }
        handle = created
    }

    func writeHandshake(payload: Data) throws -> Data {
        try withBytes(payload) { input, output in
            muninn_noise_write_handshake(handle,
                                         input.baseAddress?.assumingMemoryBound(to: UInt8.self), input.count,
                                         output.baseAddress?.assumingMemoryBound(to: UInt8.self), output.count)
        }
    }

    func readHandshake(message: Data) throws -> Data {
        try withBytes(message) { input, output in
            muninn_noise_read_handshake(handle,
                                        input.baseAddress?.assumingMemoryBound(to: UInt8.self), input.count,
                                        output.baseAddress?.assumingMemoryBound(to: UInt8.self), output.count)
        }
    }

    @discardableResult func finish() -> Bool { muninn_noise_finish(handle) == 0 }

    func remoteStatic() -> Data? {
        var output = Data(count: 32)
        let count = output.withUnsafeMutableBytes {
            muninn_noise_remote_static(handle, $0.baseAddress?.assumingMemoryBound(to: UInt8.self), $0.count)
        }
        guard count == 32 else { return nil }
        return output
    }

    func writeTransport(plaintext: Data) throws -> Data {
        try withBytes(plaintext) { input, output in
            muninn_noise_write_transport(handle,
                                         input.baseAddress?.assumingMemoryBound(to: UInt8.self), input.count,
                                         output.baseAddress?.assumingMemoryBound(to: UInt8.self), output.count)
        }
    }

    func readTransport(ciphertext: Data) throws -> Data {
        try withBytes(ciphertext) { input, output in
            muninn_noise_read_transport(handle,
                                        input.baseAddress?.assumingMemoryBound(to: UInt8.self), input.count,
                                        output.baseAddress?.assumingMemoryBound(to: UInt8.self), output.count)
        }
    }

    func close() {
        if let handle { muninn_noise_free(handle); self.handle = nil }
    }

    deinit { close() }

    private func withBytes(_ input: Data,
                           _ op: (UnsafeRawBufferPointer, UnsafeMutableRawBufferPointer) -> Int) throws -> Data {
        guard input.count <= 65_535 else { throw NoiseError.transportFailed }
        var output = Data(count: 65_535)
        let count = input.withUnsafeBytes { inputBuf in
            output.withUnsafeMutableBytes { outputBuf in op(inputBuf, outputBuf) }
        }
        guard count >= 0 else { throw NoiseError.handshakeFailed }
        return output.prefix(count)
    }
}
