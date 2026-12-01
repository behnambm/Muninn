//! C ABI for the Android JNI shim and the macOS Swift bridge.
//! C callers must pass valid buffers matching their declared lengths. Errors are stable negative
//! status values only; upstream error strings, key material, and payload bytes are never logged.

use crate::{generate_identity, NoiseSession, Role, MAX_NOISE_MESSAGE};
use core::slice;
use std::{panic::{catch_unwind, AssertUnwindSafe}, sync::Mutex};

const MAX_PROLOGUE: usize = 1024;

/// Opaque C handle. A mutex serializes stateful calls from platform callback threads.
#[repr(C)]
pub struct MuninnNoiseSession {
    pub(crate) inner: Mutex<NoiseSession>,
}

fn ranges_overlap(a: *const u8, a_len: usize, b: *const u8, b_len: usize) -> bool {
    if a_len == 0 || b_len == 0 {
        return false;
    }
    let a_start = a as usize;
    let b_start = b as usize;
    let Some(a_end) = a_start.checked_add(a_len) else { return true };
    let Some(b_end) = b_start.checked_add(b_len) else { return true };
    a_start < b_end && b_start < a_end
}

unsafe fn input<'a>(ptr: *const u8, len: usize, max: usize) -> Option<&'a [u8]> {
    if len > max || (len != 0 && ptr.is_null()) {
        return None;
    }
    if len == 0 {
        Some(&[])
    } else {
        // SAFETY: validity for `len` bytes is a precondition of this C ABI.
        Some(unsafe { slice::from_raw_parts(ptr, len) })
    }
}

unsafe fn output<'a>(ptr: *mut u8, len: usize) -> Option<&'a mut [u8]> {
    if len > MAX_NOISE_MESSAGE || ptr.is_null() {
        return None;
    }
    // SAFETY: writable capacity for `len` bytes is a precondition of this C ABI.
    Some(unsafe { slice::from_raw_parts_mut(ptr, len) })
}

fn status(f: impl FnOnce() -> i32) -> i32 {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(-1)
}

/// Write a new 32-byte X25519 identity private/public keypair into caller-owned buffers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn muninn_noise_generate_identity(
    private_out: *mut u8,
    public_out: *mut u8,
    capacity: usize,
) -> i32 {
    status(|| {
        if capacity < 32 || private_out.is_null() || public_out.is_null()
            || ranges_overlap(private_out, 32, public_out, 32)
        {
            return -1;
        }
        let Ok((mut private, public)) = generate_identity() else { return -1 };
        if private.len() != 32 || public.len() != 32 {
            return -1;
        }
        // SAFETY: C caller guarantees two writable, non-overlapping 32-byte output buffers.
        unsafe {
            core::ptr::copy_nonoverlapping(private.as_ptr(), private_out, 32);
            core::ptr::copy_nonoverlapping(public.as_ptr(), public_out, 32);
            private.fill(0);
        }
        0
    })
}

/// Create an XK handshake. `role=0` is Android/initiator and requires the QR-pinned remote key;
/// `role=1` is macOS/responder and must not supply a remote key.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn muninn_noise_new(
    role: u8,
    local_private: *const u8,
    local_private_len: usize,
    remote_public: *const u8,
    remote_public_len: usize,
    prologue: *const u8,
    prologue_len: usize,
) -> *mut MuninnNoiseSession {
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: pointer/length validity is required by this C ABI.
        let (Some(local), Some(remote), Some(prologue)) = (
            unsafe { input(local_private, local_private_len, 32) },
            unsafe { input(remote_public, remote_public_len, 32) },
            unsafe { input(prologue, prologue_len, MAX_PROLOGUE) },
        ) else { return core::ptr::null_mut() };
        let (role, known_remote) = match role {
            0 if remote.len() == 32 => (Role::Initiator, Some(remote)),
            1 if remote.is_empty() => (Role::Responder, None),
            _ => return core::ptr::null_mut(),
        };
        match NoiseSession::new(role, local, known_remote, prologue) {
            Ok(session) => Box::into_raw(Box::new(MuninnNoiseSession { inner: Mutex::new(session) })),
            Err(_) => core::ptr::null_mut(),
        }
    })).unwrap_or(core::ptr::null_mut())
}

/// Write one handshake message. Returns the byte count or -1 on any failure.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn muninn_noise_write_handshake(
    session: *mut MuninnNoiseSession,
    payload: *const u8,
    payload_len: usize,
    output_ptr: *mut u8,
    output_capacity: usize,
) -> isize {
    catch_unwind(AssertUnwindSafe(|| {
        if session.is_null() { return -1 }
        if ranges_overlap(payload, payload_len, output_ptr, output_capacity) { return -1 }
        // SAFETY: pointer/length validity is required by this C ABI.
        let (Some(payload), Some(output)) = (
            unsafe { input(payload, payload_len, MAX_NOISE_MESSAGE) },
            unsafe { output(output_ptr, output_capacity) },
        ) else { return -1 };
        // SAFETY: non-null session is allocated by muninn_noise_new and remains live until free.
        let Ok(mut state) = (unsafe { &*session }).inner.lock() else { return -1 };
        match state.write_handshake(payload, output) {
            Ok(len) => len as isize,
            Err(_) => -1,
        }
    })).unwrap_or(-1)
}

/// Read one handshake message and copy its authenticated payload to `output_ptr`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn muninn_noise_read_handshake(
    session: *mut MuninnNoiseSession,
    message: *const u8,
    message_len: usize,
    output_ptr: *mut u8,
    output_capacity: usize,
) -> isize {
    catch_unwind(AssertUnwindSafe(|| {
        if session.is_null() { return -1 }
        if ranges_overlap(message, message_len, output_ptr, output_capacity) { return -1 }
        // SAFETY: pointer/length validity is required by this C ABI.
        let (Some(message), Some(output)) = (
            unsafe { input(message, message_len, MAX_NOISE_MESSAGE) },
            unsafe { output(output_ptr, output_capacity) },
        ) else { return -1 };
        // SAFETY: non-null session is allocated by muninn_noise_new and remains live until free.
        let Ok(mut state) = (unsafe { &*session }).inner.lock() else { return -1 };
        match state.read_handshake(message, output) {
            Ok(len) => len as isize,
            Err(_) => -1,
        }
    })).unwrap_or(-1)
}

/// Finish the handshake and create transport state. Returns 0 only once the XK handshake is done.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn muninn_noise_finish(session: *mut MuninnNoiseSession) -> i32 {
    if session.is_null() { return -1 }
    // SAFETY: non-null session is allocated by muninn_noise_new and remains live until free.
    status(|| {
        let Ok(mut state) = (unsafe { &*session }).inner.lock() else { return -1 };
        state.finish_handshake().map_or(-1, |_| 0)
    })
}

/// Copy the authenticated remote static identity. Returns 32 or -1; unavailable before XK finishes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn muninn_noise_remote_static(
    session: *const MuninnNoiseSession,
    output_ptr: *mut u8,
    output_capacity: usize,
) -> isize {
    catch_unwind(AssertUnwindSafe(|| {
        if session.is_null() || output_capacity < 32 || output_ptr.is_null() { return -1 }
        // SAFETY: non-null session is allocated by muninn_noise_new and remains live until free.
        let Ok(state) = (unsafe { &*session }).inner.lock() else { return -1 };
        let Some(identity) = state.authenticated_remote_static() else { return -1 };
        if identity.len() != 32 { return -1 }
        // SAFETY: caller guarantees at least 32 writable bytes.
        unsafe { core::ptr::copy_nonoverlapping(identity.as_ptr(), output_ptr, 32) };
        32
    })).unwrap_or(-1)
}

/// Encrypt one application record with Noise transport state.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn muninn_noise_write_transport(
    session: *mut MuninnNoiseSession,
    plaintext: *const u8,
    plaintext_len: usize,
    output_ptr: *mut u8,
    output_capacity: usize,
) -> isize {
    catch_unwind(AssertUnwindSafe(|| {
        if session.is_null() { return -1 }
        if ranges_overlap(plaintext, plaintext_len, output_ptr, output_capacity) { return -1 }
        // SAFETY: pointer/length validity is required by this C ABI.
        let (Some(plaintext), Some(output)) = (
            unsafe { input(plaintext, plaintext_len, MAX_NOISE_MESSAGE) },
            unsafe { output(output_ptr, output_capacity) },
        ) else { return -1 };
        // SAFETY: non-null session is allocated by muninn_noise_new and remains live until free.
        let Ok(mut state) = (unsafe { &*session }).inner.lock() else { return -1 };
        match state.write_transport(plaintext, output) {
            Ok(len) => len as isize,
            Err(_) => -1,
        }
    })).unwrap_or(-1)
}

/// Authenticate/decrypt one transport record. Snow advances its inbound nonce only on success.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn muninn_noise_read_transport(
    session: *mut MuninnNoiseSession,
    ciphertext: *const u8,
    ciphertext_len: usize,
    output_ptr: *mut u8,
    output_capacity: usize,
) -> isize {
    catch_unwind(AssertUnwindSafe(|| {
        if session.is_null() { return -1 }
        if ranges_overlap(ciphertext, ciphertext_len, output_ptr, output_capacity) { return -1 }
        // SAFETY: pointer/length validity is required by this C ABI.
        let (Some(ciphertext), Some(output)) = (
            unsafe { input(ciphertext, ciphertext_len, MAX_NOISE_MESSAGE) },
            unsafe { output(output_ptr, output_capacity) },
        ) else { return -1 };
        // SAFETY: non-null session is allocated by muninn_noise_new and remains live until free.
        let Ok(mut state) = (unsafe { &*session }).inner.lock() else { return -1 };
        match state.read_transport(ciphertext, output) {
            Ok(len) => len as isize,
            Err(_) => -1,
        }
    })).unwrap_or(-1)
}

/// Release the handshake and transport state.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn muninn_noise_free(session: *mut MuninnNoiseSession) {
    if !session.is_null() {
        // SAFETY: pointer must be the unique Box returned from muninn_noise_new, freed once.
        drop(unsafe { Box::from_raw(session) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn key_generation_exports_exact_x25519_lengths() {
        let (private, public) = generate_identity().unwrap();
        assert_eq!(private.len(), 32);
        assert_eq!(public.len(), 32);
    }

    #[test]
    fn rejects_aliased_ffi_buffers_before_creating_rust_slices() {
        let mut shared = [0_u8; 64];
        assert_eq!(unsafe {
            muninn_noise_generate_identity(shared.as_mut_ptr(), shared.as_mut_ptr(), shared.len())
        }, -1);

        let (private, public) = generate_identity().unwrap();
        let session = unsafe {
            muninn_noise_new(0, private.as_ptr(), private.len(), public.as_ptr(), public.len(), b"p".as_ptr(), 1)
        };
        assert!(!session.is_null());
        let mut bytes = [0_u8; 64];
        bytes[..3].copy_from_slice(b"APP");
        assert_eq!(unsafe {
            muninn_noise_write_handshake(session, bytes.as_ptr(), 3, bytes.as_mut_ptr(), bytes.len())
        }, -1);
        unsafe { muninn_noise_free(session) };
    }

    #[test]
    fn transport_is_unavailable_until_finish_handshake() {
        let (private, public) = generate_identity().unwrap();
        let mut session = NoiseSession::new(Role::Initiator, &private, Some(&public), b"p").unwrap();
        let mut frame = [0; MAX_NOISE_MESSAGE];
        assert!(session.write_transport(b"APP", &mut frame).is_err());
        assert!(session.finish_handshake().is_err());
    }
}
