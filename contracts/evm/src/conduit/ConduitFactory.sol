// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Create2} from "@openzeppelin/contracts/utils/Create2.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {Conduits} from "src/conduit/Conduits.sol";
import {ProxyInitCode} from "src/conduit/ProxyInitCode.sol";
import {ChainKey} from "src/addressing/ChainKey.sol";
import {OrderedMerkle} from "src/messaging/OrderedMerkle.sol";
import {IChainRegistryRefs} from "src/registry/IChainRegistryRefs.sol";

/// @title ConduitFactory
/// @notice Creates a receiver when the local transceiver of a provider the conduit chose asks
///         for it. Nothing calls it yet; `setRegistry` and `createTransmitter` come later.
///
/// @dev The CREATE2 salt commits to the provider set, as `providersRoot`: an `OrderedMerkle`
///      root whose leaves are `OrderedMerkle.leafHash(abi.encode(provider))`. A provider outside
///      the set can then create only under another root, which is another address.
///
/// @dev A member of the set is trusted: it picks the implementation and the initializer. It can
///      also create a receiver under its set's root for an owner who never chose that set, at an
///      address that owner does not use. So derive an address from the owner's own root, and do
///      not trust a conduit because this factory made it.
///
/// @dev Members are provider ids, and the registry names each one's transceiver at the time of
///      the call. So a conduit whose receiver is not yet created here follows a transceiver the
///      registry replaces. A receiver already created is not affected.
///
/// @dev Only the root is seen here, so the set cannot be checked to be sorted or free of
///      duplicates.
contract ConduitFactory {
    /// @dev What a conduit's address is derived from.
    struct ConduitId {
        address owner;
        bytes32 salt;
        bytes32 homeChainKey;
        bytes32 providersRoot;
    }

    /// @dev Read at deployment, so each chain's copy knows its own chain.
    bytes32 public immutable localChainKey;
    /// @notice What every CREATE2 prediction of a conduit hashes.
    bytes32 public immutable PROXY_INIT_CODE_HASH = ProxyInitCode.hash();
    address internal immutable _proxyInitCode;

    /// @dev Nothing here writes it yet, so no creation can succeed: `NoRegistry`.
    IChainRegistryRefs internal _registry;

    event ConduitCreated(
        address indexed owner, address indexed conduit, bytes32 salt, bytes32 homeChainKey, bytes32 providersRoot
    );

    error ZeroOwner();
    error IsLocalChain(bytes32 chainKey);
    error NoRegistry();
    error NotLocalTransceiver(bytes32 provider, address caller);
    error NotInProviderSet(bytes32 provider);

    constructor() {
        localChainKey = ChainKey.local();
        _proxyInitCode = ProxyInitCode.store();
    }

    /* ================================= addresses =============================== */

    function conduitSalt(address owner, bytes32 salt, bytes32 homeChainKey, bytes32 providersRoot)
        public
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(owner, salt, homeChainKey, providersRoot));
    }

    function predictConduit(address owner, bytes32 salt, bytes32 homeChainKey, bytes32 providersRoot)
        public
        view
        returns (address)
    {
        return Create2.computeAddress(conduitSalt(owner, salt, homeChainKey, providersRoot), PROXY_INIT_CODE_HASH);
    }

    /* =============================== destination ============================== */

    /// @notice Create the receiver `id` names, armed with `implementation` and `initializer`.
    /// @dev The caller must be this chain's transceiver for `provider`, and `proof` must put
    ///      `provider` in `id.providersRoot`. The initializer is passed through unread.
    function createReceiver(
        ConduitId calldata id,
        bytes32 provider,
        bytes32[] calldata proof,
        address implementation,
        bytes calldata initializer
    ) external returns (address conduit) {
        if (id.owner == address(0)) revert ZeroOwner();
        if (id.homeChainKey == localChainKey) revert IsLocalChain(id.homeChainKey);
        if (address(_registry) == address(0)) revert NoRegistry();
        if (_registry.localTransceiver(provider) != msg.sender) revert NotLocalTransceiver(provider, msg.sender);
        if (!MerkleProof.verify(proof, id.providersRoot, OrderedMerkle.leafHash(abi.encode(provider)))) {
            revert NotInProviderSet(provider);
        }

        conduit = predictConduit(id.owner, id.salt, id.homeChainKey, id.providersRoot);
        Conduits.requireVacant(conduit, id.owner, id.salt);

        bytes32 s = conduitSalt(id.owner, id.salt, id.homeChainKey, id.providersRoot);
        Conduits.requireLanded(conduit, Conduits.deploy(s, _proxyInitCode));

        Conduits.arm(conduit, implementation, initializer);

        emit ConduitCreated(id.owner, conduit, id.salt, id.homeChainKey, id.providersRoot);
    }
}
