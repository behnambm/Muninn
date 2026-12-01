import Foundation
import MuninnNoise

private let capacity = 65_535
private let prologue = Array("muninn-pairing-v1".utf8)

private func identity() -> (privateKey: [UInt8], publicKey: [UInt8]) {
    var privateKey = [UInt8](repeating: 0, count: 32)
    var publicKey = [UInt8](repeating: 0, count: 32)
    let status = privateKey.withUnsafeMutableBufferPointer { privateBuffer in
        publicKey.withUnsafeMutableBufferPointer { publicBuffer in
            muninn_noise_generate_identity(privateBuffer.baseAddress, publicBuffer.baseAddress, 32)
        }
    }
    precondition(status == 0)
    return (privateKey, publicKey)
}

private func session(role: UInt8, localPrivate: [UInt8], remotePublic: [UInt8]?) -> OpaquePointer {
    localPrivate.withUnsafeBufferPointer { local in
        prologue.withUnsafeBufferPointer { proto in
            let handle: OpaquePointer?
            if let remotePublic {
                handle = remotePublic.withUnsafeBufferPointer { remote in
                    muninn_noise_new(role, local.baseAddress, local.count,
                                     remote.baseAddress, remote.count,
                                     proto.baseAddress, proto.count)
                }
            } else {
                handle = muninn_noise_new(role, local.baseAddress, local.count,
                                          nil, 0, proto.baseAddress, proto.count)
            }
            return handle!
        }
    }
}

private func writeHandshake(_ state: OpaquePointer, payload: [UInt8]) -> [UInt8] {
    var output = [UInt8](repeating: 0, count: capacity)
    let count = payload.withUnsafeBufferPointer { input in
        output.withUnsafeMutableBufferPointer { out in
            muninn_noise_write_handshake(state, input.baseAddress, input.count,
                                         out.baseAddress, out.count)
        }
    }
    precondition(count > 0)
    return Array(output.prefix(count))
}

private func readHandshake(_ state: OpaquePointer, message: [UInt8]) -> [UInt8] {
    var output = [UInt8](repeating: 0, count: capacity)
    let count = message.withUnsafeBufferPointer { input in
        output.withUnsafeMutableBufferPointer { out in
            muninn_noise_read_handshake(state, input.baseAddress, input.count,
                                        out.baseAddress, out.count)
        }
    }
    precondition(count >= 0)
    return Array(output.prefix(count))
}

private func writeTransport(_ state: OpaquePointer, plaintext: [UInt8]) -> [UInt8] {
    var output = [UInt8](repeating: 0, count: capacity)
    let count = plaintext.withUnsafeBufferPointer { input in
        output.withUnsafeMutableBufferPointer { out in
            muninn_noise_write_transport(state, input.baseAddress, input.count,
                                         out.baseAddress, out.count)
        }
    }
    precondition(count > 0)
    return Array(output.prefix(count))
}

private func readTransport(_ state: OpaquePointer, ciphertext: [UInt8]) -> [UInt8] {
    var output = [UInt8](repeating: 0, count: capacity)
    let count = ciphertext.withUnsafeBufferPointer { input in
        output.withUnsafeMutableBufferPointer { out in
            muninn_noise_read_transport(state, input.baseAddress, input.count,
                                        out.baseAddress, out.count)
        }
    }
    precondition(count >= 0)
    return Array(output.prefix(count))
}

let mac = identity(), phone = identity()
let initiator = session(role: 0, localPrivate: phone.privateKey, remotePublic: mac.publicKey)
let responder = session(role: 1, localPrivate: mac.privateKey, remotePublic: nil)
let first = writeHandshake(initiator, payload: [])
precondition(readHandshake(responder, message: first).isEmpty)
let second = writeHandshake(responder, payload: [])
precondition(readHandshake(initiator, message: second).isEmpty)
let invitation = Array("QR invitation, encrypted inside XK".utf8)
let third = writeHandshake(initiator, payload: invitation)
precondition(readHandshake(responder, message: third) == invitation)
precondition(muninn_noise_finish(initiator) == 0)
precondition(muninn_noise_finish(responder) == 0)

var authenticatedMac = [UInt8](repeating: 0, count: 32)
var authenticatedPhone = [UInt8](repeating: 0, count: 32)
precondition(authenticatedMac.withUnsafeMutableBufferPointer {
    muninn_noise_remote_static(initiator, $0.baseAddress, $0.count)
} == 32)
precondition(authenticatedPhone.withUnsafeMutableBufferPointer {
    muninn_noise_remote_static(responder, $0.baseAddress, $0.count)
} == 32)
precondition(authenticatedMac == mac.publicKey && authenticatedPhone == phone.publicKey)

let pairRequest = Array("PAIR_REQUEST".utf8)
precondition(readTransport(responder, ciphertext: writeTransport(initiator, plaintext: pairRequest)) == pairRequest)
let approval = Array("PAIR_APPROVED".utf8)
precondition(readTransport(initiator, ciphertext: writeTransport(responder, plaintext: approval)) == approval)

let sms = Array("SMS queued body".utf8)
let encrypted = writeTransport(initiator, plaintext: sms)
precondition(readTransport(responder, ciphertext: encrypted) == sms)
let ack = Array("ACK message-id".utf8)
let encryptedAck = writeTransport(responder, plaintext: ack)
precondition(readTransport(initiator, ciphertext: encryptedAck) == ack)
var replayOutput = [UInt8](repeating: 0, count: capacity)
let replayResult = encrypted.withUnsafeBufferPointer { input in
    replayOutput.withUnsafeMutableBufferPointer { output in
        muninn_noise_read_transport(responder, input.baseAddress, input.count,
                                    output.baseAddress, output.count)
    }
}
precondition(replayResult < 0)

muninn_noise_free(initiator)
muninn_noise_free(responder)
print("PASS: Swift C-ABI XK QR pinning, invitation, encrypted SMS/ACK, replay rejection")
