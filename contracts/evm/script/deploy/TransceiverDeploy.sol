// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {TransceiverBase, TransceiverConfig} from "src/messaging/transceiver/TransceiverBase.sol";
import {TransceiverExtension} from "src/messaging/transceiver/TransceiverExtension.sol";
import {ZkSyncTransceiverExtension} from "src/messaging/transceiver/DivergentTransceiver.sol";
import {IChainRegistryRefs, ProviderDeployment} from "src/registry/IChainRegistryRefs.sol";
import {AddressDerive} from "src/derivation/AddressDerive.sol";
import {PROXY_DEPLOYER, proxySalt} from "src/conduit/ProxyDeployer.sol";
import {IProviderIdTable} from "src/protocols/ProviderChainId.sol";
import {VM, check, deployProxy, arachnidDeploy} from "script/deploy/ProxyDeploy.sol";
import {ChainConfig} from "script/deploy/ChainConfig.sol";

/// @notice Fixed source-authority pins; both unset disables signed receiver initialization.
function receiverAuthorityPins() view returns (address guard, address multiSendCallOnly) {
    guard = VM.envOr("CROSSECUTE_AUTHORITY_GUARD", address(0));
    multiSendCallOnly = VM.envOr("CROSSECUTE_MULTISEND_CALL_ONLY", address(0));
    return receiverAuthorityPins(guard, multiSendCallOnly);
}

function receiverAuthorityPins(address guard, address multiSendCallOnly) pure returns (address, address) {
    check((guard == address(0)) == (multiSendCallOnly == address(0)), "both receiver authority pins are set or unset");
    return (guard, multiSendCallOnly);
}

/// @notice Signed release deployments pin the release guard and MultiSendCallOnly from
///         `deploy/safe-guard.toml`, on every chain. The pins are immutable and feed the OFT
///         factory address, so a different pin on one chain splits that address. The guard has code
///         only on chains where a Safe signs; a receiver needs none on its own.
function checkReceiverAuthorityDeployment() view {
    (address guard, address multiSendCallOnly) = receiverAuthorityPins();
    checkReceiverAuthorityDeployment(guard, multiSendCallOnly);
}

function checkReceiverAuthorityDeployment(address guard, address multiSendCallOnly) view {
    receiverAuthorityPins(guard, multiSendCallOnly);
    if (guard == address(0)) return;
    string memory release = ChainConfig.read(string.concat(ChainConfig.defaultDir(), "/safe-guard.toml"));
    check(guard == VM.parseTomlAddress(release, ".address"), "receiver guard pin is the release guard");
    check(
        multiSendCallOnly == VM.parseTomlAddress(release, ".multi_send_call_only.address"),
        "receiver MultiSendCallOnly pin is the release MultiSendCallOnly"
    );
}

/// @notice The extension every provider's transceiver implementation on this chain names, deployed
///         on first use. It takes no constructor arguments, so it has one address on every parity
///         chain.
function transceiverExtension() returns (address) {
    return arachnidDeploy(type(TransceiverExtension).creationCode);
}

/// @notice `transceiverExtension` for the zkSync variants these libraries build for tests; Era
///         itself is built by zksolc.
function zkSyncTransceiverExtension() returns (address) {
    return arachnidDeploy(type(ZkSyncTransceiverExtension).creationCode);
}

/// @notice What every provider's transceiver deploy is given. The implementation is deployed
///         by the caller: production's, or a test's harness around it.
struct TransceiverDeployment {
    address deployedBy;
    bytes32 salt;
    address implementation;
    TransceiverConfig config;
}

/// @notice Deploy a provider's transceiver through `ProxyDeployer` and check what its
///         initializer must have established.
/// @param providerGateway The provider contract the initializer grants `GATEWAY_ROLE`, or zero
///        for a binding that checks its endpoint itself (LayerZero).
function deployTransceiverProxy(TransceiverDeployment memory d, bytes memory initData, address providerGateway)
    returns (address t)
{
    t = deployProxy(d.deployedBy, d.salt, d.implementation, initData);
    checkTransceiver(t, d, providerGateway);
}

function checkTransceiver(address t, TransceiverDeployment memory d, address providerGateway) view {
    TransceiverBase tb = TransceiverBase(payable(t));
    TransceiverExtension te = TransceiverExtension(t);
    TransceiverConfig memory c = d.config;
    bytes32 home = keccak256(c.governorHome);

    check(
        tb.owner() == te.predictConduit(c.governorOwner, c.governorSalt, home),
        "owner is the governor's conduit on its home"
    );
    check(te.treasury() == c.treasury, "treasury");
    check(te.transmitterImplementation() == c.transmitterImplementation, "transmitter implementation");
    check(te.receiverImplementation() == c.receiverImplementation, "receiver implementation");
    for (uint256 i; i < c.gateways.length; ++i) {
        if (c.gateways[i] != address(0)) {
            check(tb.hasRole(tb.GATEWAY_ROLE(), c.gateways[i]), "listed gateway holds GATEWAY_ROLE");
        }
    }
    if (providerGateway != address(0)) {
        check(IAccessControl(t).hasRole(tb.GATEWAY_ROLE(), providerGateway), "provider gateway holds GATEWAY_ROLE");
    }
    if (home != tb.localChainKey()) {
        check(keccak256(tb.routeFor(home)) == home, "the governor's home is routed");
    }
    if (address(c.chainRegistry) != address(0)) {
        check(address(te.chainRegistry()) == address(c.chainRegistry), "registry");
        check(te.messageProvider() == c.messageProvider, "message provider");
        _checkDeploymentRecord(tb, te, d);
    }
}

/// @notice R8.4 and C21: where the registry records this provider's deployment, the
///         transceiver was deployed from exactly that record and sits where it predicts.
/// @dev A diverging chain derives addresses its own way and records solc's initcode hash,
///      not its own compiler's (#30), so neither comparison applies there.
function _checkDeploymentRecord(TransceiverBase tb, TransceiverExtension te, TransceiverDeployment memory d) view {
    IChainRegistryRefs registry = te.chainRegistry();
    ProviderDeployment memory r = registry.providerDeployment(d.config.messageProvider);
    if (r.salt == bytes32(0) || te.addressesDiverge()) return;
    check(
        expectedDeployer(registry, d.config.messageProvider, tb.localChainKey()) == d.deployedBy,
        "deployedBy is the deployer recorded for this chain"
    );
    check(r.salt == d.salt, "salt is the recorded one");
    check(r.proxyInitCodeHash == tb.PROXY_INIT_CODE_HASH(), "recorded initcode hash is solc's (R8.4)");
    check(
        AddressDerive.create2(PROXY_DEPLOYER, proxySalt(d.deployedBy, r.salt), r.proxyInitCodeHash) == address(tb),
        "transceiver is where its record and deployer predict"
    );
}

/// @notice Who must deploy `provider`'s transceiver on `chainKey`, this chain: the deployer the
///         registry records for it, or, where it has no entry for its own chain yet, its current
///         one. Other registries add this chain under their `currentDeployer` when it is
///         added, so the two agree unless a rotation is still being applied.
function expectedDeployer(IChainRegistryRefs registry, bytes32 provider, bytes32 chainKey) view returns (address) {
    address recorded = registry.deployedBy(chainKey, provider);
    return recorded != address(0) ? recorded : registry.currentDeployer();
}

/// @notice For a binding with a provider id table: the governor home's id is named at birth.
function checkGovernorHomeId(address t, TransceiverConfig memory c, uint256 homeId) view {
    if (homeId == 0) return;
    check(IProviderIdTable(t).providerIdFor(keccak256(c.governorHome)) == homeId, "the governor home's provider id");
}
