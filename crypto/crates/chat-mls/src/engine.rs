//! High-level OpenMLS operations shared by all Chat clients.
//!
//! This module operates on real RFC 9420 OpenMLS objects and is shared by the
//! native C ABI and optional WebAssembly adapter. It deliberately does not
//! provide durable persistence or account/device attestation.

use openmls::prelude::{
    CredentialWithKey, KeyPackageIn, MlsGroup, MlsGroupCreateConfig, MlsGroupJoinConfig,
    MlsMessageBodyIn, MlsMessageIn, OpenMlsProvider, ProcessedMessageContent, ProtocolVersion, StagedWelcome,
    tls_codec::{Deserialize, DeserializeBytes, Serialize},
};
use openmls_basic_credential::SignatureKeyPair;
use openmls_rust_crypto::OpenMlsRustCrypto;

use crate::identity::{
    build_key_package, create_basic_credential, serialize_key_package, IdentityError,
    MAX_KEY_PACKAGE_BYTES,
};
use crate::{MAX_APPLICATION_MESSAGE_BYTES, MLS_CIPHERSUITE_ID};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EngineError {
    Identity(IdentityError),
    GroupCreation,
    KeyPackageCreation,
    KeyPackageSerialization,
    WelcomeSerialization,
    CommitSerialization,
    InvalidWelcome,
    GroupJoin,
    MessageTooLarge,
    MessageSerialization,
    InvalidMlsMessage,
    NotApplicationMessage,
    MessageProcessing,
    PendingCommitMerge,
    RatchetTreeSerialization,
}

impl From<IdentityError> for EngineError {
    fn from(value: IdentityError) -> Self { Self::Identity(value) }
}

/// Owns the cryptographic provider and the local signing identity.
/// The caller is responsible for keeping this object and the provider's
/// private storage alive for the lifetime of the group.
pub struct MlsEngine {
    provider: OpenMlsRustCrypto,
    signer: SignatureKeyPair,
    credential: CredentialWithKey,
}

impl MlsEngine {
    /// Creates a fresh local MLS identity for an authenticated account/device
    /// identifier. This BasicCredential is not a server-attested identity.
    pub fn new(identity: &[u8]) -> Result<Self, EngineError> {
        let provider = OpenMlsRustCrypto::default();
        let (credential, signer) = create_basic_credential(&provider, identity)?;
        Ok(Self { provider, signer, credential })
    }

    pub fn provider(&self) -> &OpenMlsRustCrypto { &self.provider }
    pub fn signer(&self) -> &SignatureKeyPair { &self.signer }
    pub fn credential(&self) -> &CredentialWithKey { &self.credential }

    /// Produces a real OpenMLS KeyPackage in MLS TLS wire format.
    pub fn create_key_package(&self) -> Result<Vec<u8>, EngineError> {
        let bundle = build_key_package(
            &self.provider,
            &self.signer,
            self.credential.clone(),
        ).map_err(|_| EngineError::KeyPackageCreation)?;
        serialize_key_package(&bundle).map_err(|_| EngineError::KeyPackageSerialization)
    }

    /// Creates a fresh epoch-zero group with the pinned ciphersuite.
    pub fn create_group(&self) -> Result<MlsGroup, EngineError> {
        MlsGroup::new(
            &self.provider,
            &self.signer,
            &MlsGroupCreateConfig::default(),
            self.credential.clone(),
        ).map_err(|_| EngineError::GroupCreation)
    }

    /// Adds a peer using its already authenticated, validated KeyPackage.
    /// Returns serialized Welcome and Commit messages. The caller MUST persist
    /// the resulting group state before reporting the membership change.
    pub fn add_member(
        &self,
        group: &mut MlsGroup,
        key_package_tls: &[u8],
    ) -> Result<MembershipMessages, EngineError> {
        if key_package_tls.is_empty() || key_package_tls.len() > MAX_KEY_PACKAGE_BYTES {
            return Err(EngineError::KeyPackageCreation);
        }
        // A KeyPackage is serialized as its own TLS structure, not wrapped
        // in an MLSMessage framing envelope. Parse the dedicated input type,
        // then verify its signature, lifetime and ciphersuite locally.
        let incoming = KeyPackageIn::tls_deserialize_exact_bytes(key_package_tls)
            .map_err(|_| EngineError::InvalidMlsMessage)?;
        let key_package = incoming
            .validate(self.provider.crypto(), ProtocolVersion::Mls10)
            .map_err(|_| EngineError::InvalidMlsMessage)?;
        let (commit, welcome, _group_info) = group
            .add_members(&self.provider, &self.signer, &[key_package])
            .map_err(|_| EngineError::GroupCreation)?;
        let welcome_tls = welcome.tls_serialize_detached()
            .map_err(|_| EngineError::WelcomeSerialization)?;
        let commit_tls = commit.tls_serialize_detached()
            .map_err(|_| EngineError::CommitSerialization)?;
        if welcome_tls.is_empty() || commit_tls.is_empty()
            || welcome_tls.len() > MAX_APPLICATION_MESSAGE_BYTES
            || commit_tls.len() > MAX_APPLICATION_MESSAGE_BYTES {
            return Err(EngineError::MessageTooLarge);
        }
        Ok(MembershipMessages { welcome_tls, commit_tls })
    }

    /// Exports the current public ratchet tree in MLS TLS wire format.
    pub fn export_ratchet_tree(&self, group: &MlsGroup) -> Result<Vec<u8>, EngineError> {
        let bytes = group.export_ratchet_tree().tls_serialize_detached()
            .map_err(|_| EngineError::RatchetTreeSerialization)?;
        if bytes.is_empty() || bytes.len() > crate::MAX_MLS_STATE_BYTES {
            return Err(EngineError::RatchetTreeSerialization);
        }
        Ok(bytes)
    }

    /// Merges the locally staged membership Commit after its bytes have been
    /// durably queued by the caller.
    pub fn merge_pending_commit(&self, group: &mut MlsGroup) -> Result<(), EngineError> {
        group.merge_pending_commit(&self.provider)
            .map_err(|_| EngineError::PendingCommitMerge)
    }

    /// Joins a group from a serialized Welcome and the inviter's ratchet tree.
    pub fn join_from_welcome(
        &self,
        welcome_tls: &[u8],
        ratchet_tree_tls: &[u8],
    ) -> Result<MlsGroup, EngineError> {
        if welcome_tls.is_empty() || welcome_tls.len() > MAX_APPLICATION_MESSAGE_BYTES
            || ratchet_tree_tls.is_empty() || ratchet_tree_tls.len() > crate::MAX_MLS_STATE_BYTES {
            return Err(EngineError::InvalidWelcome);
        }
        let incoming = MlsMessageIn::tls_deserialize_exact(welcome_tls)
            .map_err(|_| EngineError::InvalidWelcome)?;
        let welcome = match incoming.extract() {
            MlsMessageBodyIn::Welcome(welcome) => welcome,
            _ => return Err(EngineError::InvalidWelcome),
        };
        let tree = openmls::prelude::RatchetTreeIn::tls_deserialize_exact(ratchet_tree_tls)
            .map_err(|_| EngineError::InvalidWelcome)?;
        let staged = StagedWelcome::new_from_welcome(
            &self.provider,
            &MlsGroupJoinConfig::default(),
            welcome,
            Some(tree),
        ).map_err(|_| EngineError::GroupJoin)?;
        staged.into_group(&self.provider).map_err(|_| EngineError::GroupJoin)
    }

    /// Protects application plaintext using the current MLS epoch.
    pub fn encrypt(
        &self,
        group: &mut MlsGroup,
        plaintext: &[u8],
    ) -> Result<Vec<u8>, EngineError> {
        if plaintext.is_empty() || plaintext.len() > MAX_APPLICATION_MESSAGE_BYTES {
            return Err(EngineError::MessageTooLarge);
        }
        let message = group.create_message(&self.provider, &self.signer, plaintext)
            .map_err(|_| EngineError::MessageProcessing)?;
        message.tls_serialize_detached().map_err(|_| EngineError::MessageSerialization)
    }

    /// Authenticates and decrypts an incoming MLS application message.
    /// Control messages are rejected here and must use explicit group APIs.
    pub fn decrypt(
        &self,
        group: &mut MlsGroup,
        serialized_message: &[u8],
    ) -> Result<Vec<u8>, EngineError> {
        if serialized_message.is_empty() || serialized_message.len() > MAX_APPLICATION_MESSAGE_BYTES {
            return Err(EngineError::MessageTooLarge);
        }
        let incoming = MlsMessageIn::tls_deserialize_exact(serialized_message)
            .map_err(|_| EngineError::InvalidMlsMessage)?;
        let protocol_message = incoming.try_into_protocol_message()
            .map_err(|_| EngineError::InvalidMlsMessage)?;
        let processed = group.process_message(&self.provider, protocol_message)
            .map_err(|_| EngineError::MessageProcessing)?;
        match processed.into_content() {
            ProcessedMessageContent::ApplicationMessage(message) => {
                Ok(message.into_bytes().to_vec())
            }
            _ => Err(EngineError::NotApplicationMessage),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MembershipMessages {
    pub welcome_tls: Vec<u8>,
    pub commit_tls: Vec<u8>,
}

/// Exposes the selected wire profile to FFI adapters without duplicating IDs.
pub const fn engine_ciphersuite_id() -> u16 { MLS_CIPHERSUITE_ID }
