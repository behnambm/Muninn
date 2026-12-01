//! Thin Muninn adapter over the maintained `snow` Noise implementation.
//!
//! The application must keep identity private keys in platform-protected storage, pin the QR
//! responder key on the initiator, and only enter transport mode after all handshake messages are
//! authenticated. This module contains no application-level pairing policy.

use snow::{Builder, HandshakeState, TransportState};

pub mod ffi;

#[cfg(feature = "jni")]
pub mod jni;

pub const XK_PROTOCOL: &str = "Noise_XK_25519_ChaChaPoly_SHA256";
pub const MAX_NOISE_MESSAGE: usize = 65_535;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Role {
    Initiator,
    Responder,
}

#[derive(Debug)]
pub enum NoiseError {
    InvalidInput,
    InvalidState,
    Protocol(snow::Error),
}

impl From<snow::Error> for NoiseError {
    fn from(error: snow::Error) -> Self {
        Self::Protocol(error)
    }
}

/// An XK handshake and its resulting Noise transport state.
pub struct NoiseSession {
    handshake: Option<HandshakeState>,
    transport: Option<TransportState>,
    authenticated_remote: Option<Vec<u8>>,
}

impl NoiseSession {
    /// Construct an initiator pinned to the responder public key supplied by the QR, or a
    /// responder using the Mac's long-term private identity. The prologue must be identical on
    /// both sides and is bound into the handshake hash.
    pub fn new(
        role: Role,
        local_private: &[u8],
        remote_public: Option<&[u8]>,
        prologue: &[u8],
    ) -> Result<Self, NoiseError> {
        if local_private.len() != 32 || prologue.len() > 1024 {
            return Err(NoiseError::InvalidInput);
        }
        let params = XK_PROTOCOL.parse().map_err(|_| NoiseError::InvalidInput)?;
        let mut builder = Builder::new(params).local_private_key(local_private)?;
        builder = builder.prologue(prologue)?;
        let handshake = match role {
            Role::Initiator => {
                let remote = remote_public.ok_or(NoiseError::InvalidInput)?;
                if remote.len() != 32 {
                    return Err(NoiseError::InvalidInput);
                }
                builder.remote_public_key(remote)?.build_initiator()?
            }
            Role::Responder => {
                if remote_public.is_some() {
                    return Err(NoiseError::InvalidInput);
                }
                builder.build_responder()?
            }
        };
        Ok(Self { handshake: Some(handshake), transport: None, authenticated_remote: None })
    }

    pub fn is_handshake_finished(&self) -> bool {
        self.handshake.as_ref().is_some_and(HandshakeState::is_handshake_finished)
    }

    /// Remote static identity becomes usable only after the final XK handshake message validates.
    pub fn authenticated_remote_static(&self) -> Option<&[u8]> {
        if let Some(identity) = self.authenticated_remote.as_deref() {
            return Some(identity);
        }
        let handshake = self.handshake.as_ref()?;
        handshake.is_handshake_finished().then(|| handshake.get_remote_static()).flatten()
    }

    pub fn write_handshake(&mut self, payload: &[u8], output: &mut [u8]) -> Result<usize, NoiseError> {
        self.handshake.as_mut().ok_or(NoiseError::InvalidState)?.write_message(payload, output).map_err(Into::into)
    }

    pub fn read_handshake(&mut self, input: &[u8], payload: &mut [u8]) -> Result<usize, NoiseError> {
        self.handshake.as_mut().ok_or(NoiseError::InvalidState)?.read_message(input, payload).map_err(Into::into)
    }

    /// Convert to transport state exactly once and only after Snow reports the XK handshake done.
    pub fn finish_handshake(&mut self) -> Result<(), NoiseError> {
        let handshake = self.handshake.as_ref().ok_or(NoiseError::InvalidState)?;
        if !handshake.is_handshake_finished() {
            return Err(NoiseError::InvalidState);
        }
        let identity = handshake.get_remote_static().ok_or(NoiseError::InvalidState)?.to_vec();
        let handshake = self.handshake.take().ok_or(NoiseError::InvalidState)?;
        self.transport = Some(handshake.into_transport_mode()?);
        self.authenticated_remote = Some(identity);
        Ok(())
    }

    pub fn write_transport(&mut self, plaintext: &[u8], output: &mut [u8]) -> Result<usize, NoiseError> {
        self.transport.as_mut().ok_or(NoiseError::InvalidState)?.write_message(plaintext, output).map_err(Into::into)
    }

    pub fn read_transport(&mut self, ciphertext: &[u8], output: &mut [u8]) -> Result<usize, NoiseError> {
        self.transport.as_mut().ok_or(NoiseError::InvalidState)?.read_message(ciphertext, output).map_err(Into::into)
    }
}

/// Generate the Mac's static X25519 identity keypair through Snow's selected crypto provider.
pub fn generate_identity() -> Result<(Vec<u8>, Vec<u8>), NoiseError> {
    let params = XK_PROTOCOL.parse().map_err(|_| NoiseError::InvalidInput)?;
    let pair = Builder::new(params).generate_keypair()?;
    Ok((pair.private, pair.public))
}

#[cfg(test)]
mod tests {
    use super::*;

    const PROLOGUE: &[u8] = b"muninn-pairing-v1";

    fn pair(
        pinned_mac_key: Option<&[u8]>,
    ) -> (NoiseSession, NoiseSession, Vec<u8>, Vec<u8>) {
        let (mac_private, mac_public) = generate_identity().unwrap();
        let (phone_private, phone_public) = generate_identity().unwrap();
        let pinned = pinned_mac_key.unwrap_or(&mac_public);
        let initiator = NoiseSession::new(Role::Initiator, &phone_private, Some(pinned), PROLOGUE).unwrap();
        let responder = NoiseSession::new(Role::Responder, &mac_private, None, PROLOGUE).unwrap();
        (initiator, responder, mac_public, phone_public)
    }

    fn complete(
        initiator: &mut NoiseSession,
        responder: &mut NoiseSession,
        invitation: &[u8],
    ) {
        let mut frame = [0_u8; MAX_NOISE_MESSAGE];
        let mut payload = [0_u8; MAX_NOISE_MESSAGE];
        let len = initiator.write_handshake(&[], &mut frame).unwrap();
        assert_eq!(responder.read_handshake(&frame[..len], &mut payload).unwrap(), 0);
        let len = responder.write_handshake(&[], &mut frame).unwrap();
        assert_eq!(initiator.read_handshake(&frame[..len], &mut payload).unwrap(), 0);
        assert!(initiator.is_handshake_finished() == false);
        let len = initiator.write_handshake(invitation, &mut frame).unwrap();
        let payload_len = responder.read_handshake(&frame[..len], &mut payload).unwrap();
        assert_eq!(&payload[..payload_len], invitation);
        assert!(initiator.is_handshake_finished());
        assert!(responder.is_handshake_finished());
    }

    #[test]
    fn xk_pins_mac_key_authenticates_phone_and_encrypts_transport_both_directions() {
        let (mut initiator, mut responder, mac_public, phone_public) = pair(None);
        complete(&mut initiator, &mut responder, b"single-use invitation");
        assert_eq!(initiator.authenticated_remote_static(), Some(mac_public.as_slice()));
        assert_eq!(responder.authenticated_remote_static(), Some(phone_public.as_slice()));
        initiator.finish_handshake().unwrap();
        responder.finish_handshake().unwrap();
        assert_eq!(initiator.authenticated_remote_static(), Some(mac_public.as_slice()));
        assert_eq!(responder.authenticated_remote_static(), Some(phone_public.as_slice()));

        let sms = b"SMS queued payload";
        let ack = b"ACK message-id";
        let mut cipher = [0_u8; MAX_NOISE_MESSAGE];
        let mut plain = [0_u8; MAX_NOISE_MESSAGE];
        let len = initiator.write_transport(sms, &mut cipher).unwrap();
        let sent_sms = cipher[..len].to_vec();
        let read = responder.read_transport(&sent_sms, &mut plain).unwrap();
        assert_eq!(&plain[..read], sms);
        let len = responder.write_transport(ack, &mut cipher).unwrap();
        let read = initiator.read_transport(&cipher[..len], &mut plain).unwrap();
        assert_eq!(&plain[..read], ack);
        assert!(responder.read_transport(&sent_sms, &mut plain).is_err(), "replayed transport frame rejected");
    }

    #[test]
    fn wrong_qr_public_key_fails_during_xk_authentication() {
        let (mac_private, _) = generate_identity().unwrap();
        let (phone_private, _) = generate_identity().unwrap();
        let (_, wrong_qr_key) = generate_identity().unwrap();
        let mut initiator = NoiseSession::new(Role::Initiator, &phone_private, Some(&wrong_qr_key), PROLOGUE).unwrap();
        let mut responder = NoiseSession::new(Role::Responder, &mac_private, None, PROLOGUE).unwrap();
        let mut frame = [0_u8; MAX_NOISE_MESSAGE];
        let mut payload = [0_u8; MAX_NOISE_MESSAGE];
        let len = initiator.write_handshake(&[], &mut frame).unwrap();
        assert!(responder.read_handshake(&frame[..len], &mut payload).is_err());
    }

    #[test]
    fn mismatched_prologue_fails_and_no_transport_state_is_created() {
        let (mac_private, mac_public) = generate_identity().unwrap();
        let (phone_private, _) = generate_identity().unwrap();
        let mut initiator = NoiseSession::new(Role::Initiator, &phone_private, Some(&mac_public), PROLOGUE).unwrap();
        let mut responder = NoiseSession::new(Role::Responder, &mac_private, None, b"wrong-prologue").unwrap();
        let mut frame = [0_u8; MAX_NOISE_MESSAGE];
        let mut payload = [0_u8; MAX_NOISE_MESSAGE];
        let len = initiator.write_handshake(&[], &mut frame).unwrap();
        assert!(responder.read_handshake(&frame[..len], &mut payload).is_err());
        assert!(initiator.finish_handshake().is_err());
        assert!(!initiator.is_handshake_finished());
    }
}
