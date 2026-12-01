//! JNI surface for the Android app. Each handle is a `jlong` wrapping a `*mut MuninnNoiseSession`.
//! Byte arrays are copied into JVM-owned memory; errors return -1 / null without logging secrets.

use crate::ffi::MuninnNoiseSession;
use crate::{generate_identity, NoiseSession, Role, MAX_NOISE_MESSAGE};
use jni::objects::{JByteArray, JClass};
use jni::sys::{jbyteArray, jint, jlong};
use jni::JNIEnv;
use std::ptr;

const HANDLE_NULL: jlong = 0;

unsafe fn boxed(handle: jlong) -> Option<&'static mut MuninnNoiseSession> {
    if handle == HANDLE_NULL {
        return None;
    }
    // SAFETY: handle is a unique pointer produced by native_new and is not yet freed.
    Some(unsafe { &mut *(handle as *mut MuninnNoiseSession) })
}

/// Generate a new static X25519 identity. Returns 64 bytes `private‖public`, or null on failure.
/// The caller must wrap the private half with Android Keystore and clear its copy promptly.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_muninn_noise_NoiseBridge_nativeGenerateIdentity<'local>(
    env: JNIEnv<'local>,
    _class: JClass<'local>,
) -> jbyteArray {
    let Ok((mut private, public)) = generate_identity() else { return ptr::null_mut() };
    if private.len() != 32 || public.len() != 32 {
        return ptr::null_mut();
    }
    let mut out = Vec::with_capacity(64);
    out.extend_from_slice(&private);
    out.extend_from_slice(&public);
    private.fill(0);
    match env.byte_array_from_slice(&out) {
        Ok(array) => array.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

/// Create a Noise handshake. `role` is 0 (initiator/Android, QR-pinned remote) or 1 (responder).
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_muninn_noise_NoiseBridge_nativeNew<'local>(
    env: JNIEnv<'local>,
    _class: JClass<'local>,
    role: jint,
    local_private: JByteArray<'local>,
    remote_public: JByteArray<'local>,
    prologue: JByteArray<'local>,
) -> jlong {
    let Ok(local_private) = env.convert_byte_array(&local_private) else { return HANDLE_NULL };
    let Ok(remote_public) = env.convert_byte_array(&remote_public) else { return HANDLE_NULL };
    let Ok(prologue) = env.convert_byte_array(&prologue) else { return HANDLE_NULL };

    let (role, known_remote) = match role {
        0 if remote_public.len() == 32 => (Role::Initiator, Some(remote_public.as_slice())),
        1 if remote_public.is_empty() => (Role::Responder, None),
        _ => return HANDLE_NULL,
    };
    match NoiseSession::new(role, &local_private, known_remote, &prologue) {
        Ok(session) => Box::into_raw(Box::new(MuninnNoiseSession {
            inner: std::sync::Mutex::new(session),
        })) as jlong,
        Err(_) => HANDLE_NULL,
    }
}

/// Write one handshake message; returns the output bytes or null on failure.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_muninn_noise_NoiseBridge_nativeWriteHandshake<'local>(
    env: JNIEnv<'local>,
    _class: JClass<'local>,
    handle: jlong,
    payload: JByteArray<'local>,
) -> jbyteArray {
    let Some(session) = (unsafe { boxed(handle) }) else { return ptr::null_mut() };
    let Ok(payload) = env.convert_byte_array(&payload) else { return ptr::null_mut() };
    let mut output = vec![0_u8; MAX_NOISE_MESSAGE];
    let Ok(mut state) = session.inner.lock() else { return ptr::null_mut() };
    let Ok(len) = state.write_handshake(&payload, &mut output) else { return ptr::null_mut() };
    drop(state);
    match env.byte_array_from_slice(&output[..len]) {
        Ok(array) => array.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

/// Read one handshake message; returns the authenticated payload bytes or null on failure.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_muninn_noise_NoiseBridge_nativeReadHandshake<'local>(
    env: JNIEnv<'local>,
    _class: JClass<'local>,
    handle: jlong,
    message: JByteArray<'local>,
) -> jbyteArray {
    let Some(session) = (unsafe { boxed(handle) }) else { return ptr::null_mut() };
    let Ok(message) = env.convert_byte_array(&message) else { return ptr::null_mut() };
    let mut payload = vec![0_u8; MAX_NOISE_MESSAGE];
    let Ok(mut state) = session.inner.lock() else { return ptr::null_mut() };
    let Ok(len) = state.read_handshake(&message, &mut payload) else { return ptr::null_mut() };
    drop(state);
    match env.byte_array_from_slice(&payload[..len]) {
        Ok(array) => array.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

/// Finish the handshake and enter transport state. Returns 0 on success, -1 otherwise.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_muninn_noise_NoiseBridge_nativeFinish(
    _env: JNIEnv<'_>,
    _class: JClass<'_>,
    handle: jlong,
) -> jint {
    let Some(session) = (unsafe { boxed(handle) }) else { return -1 };
    let Ok(mut state) = session.inner.lock() else { return -1 };
    state.finish_handshake().map_or(-1, |_| 0)
}

/// Copy the authenticated remote static identity, or null before the handshake finishes.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_muninn_noise_NoiseBridge_nativeRemoteStatic<'local>(
    env: JNIEnv<'local>,
    _class: JClass<'local>,
    handle: jlong,
) -> jbyteArray {
    let Some(session) = (unsafe { boxed(handle) }) else { return ptr::null_mut() };
    let Ok(state) = session.inner.lock() else { return ptr::null_mut() };
    let Some(identity) = state.authenticated_remote_static() else { return ptr::null_mut() };
    let identity = identity.to_vec();
    drop(state);
    match env.byte_array_from_slice(&identity) {
        Ok(array) => array.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

/// Encrypt one application record; returns the ciphertext or null on failure.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_muninn_noise_NoiseBridge_nativeWriteTransport<'local>(
    env: JNIEnv<'local>,
    _class: JClass<'local>,
    handle: jlong,
    plaintext: JByteArray<'local>,
) -> jbyteArray {
    let Some(session) = (unsafe { boxed(handle) }) else { return ptr::null_mut() };
    let Ok(plaintext) = env.convert_byte_array(&plaintext) else { return ptr::null_mut() };
    let mut output = vec![0_u8; MAX_NOISE_MESSAGE];
    let Ok(mut state) = session.inner.lock() else { return ptr::null_mut() };
    let Ok(len) = state.write_transport(&plaintext, &mut output) else { return ptr::null_mut() };
    drop(state);
    match env.byte_array_from_slice(&output[..len]) {
        Ok(array) => array.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

/// Authenticate/decrypt one transport record; returns the plaintext or null on failure.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_muninn_noise_NoiseBridge_nativeReadTransport<'local>(
    env: JNIEnv<'local>,
    _class: JClass<'local>,
    handle: jlong,
    ciphertext: JByteArray<'local>,
) -> jbyteArray {
    let Some(session) = (unsafe { boxed(handle) }) else { return ptr::null_mut() };
    let Ok(ciphertext) = env.convert_byte_array(&ciphertext) else { return ptr::null_mut() };
    let mut plaintext = vec![0_u8; MAX_NOISE_MESSAGE];
    let Ok(mut state) = session.inner.lock() else { return ptr::null_mut() };
    let Ok(len) = state.read_transport(&ciphertext, &mut plaintext) else { return ptr::null_mut() };
    drop(state);
    match env.byte_array_from_slice(&plaintext[..len]) {
        Ok(array) => array.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

/// Release the session handle exactly once.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_muninn_noise_NoiseBridge_nativeFree(
    _env: JNIEnv<'_>,
    _class: JClass<'_>,
    handle: jlong,
) {
    if handle == HANDLE_NULL {
        return;
    }
    // SAFETY: handle is the unique pointer from native_new; freed once.
    unsafe {
        drop(Box::from_raw(handle as *mut MuninnNoiseSession));
    }
}
