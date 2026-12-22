// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {HyperlaneReceiver} from "src/protocols/hyperlane/HyperlaneReceiver.sol";
import {GasAttribute} from "script/deploy/GasAttribute.sol";
import {IMessageRecipient} from "@hyperlane/interfaces/IMessageRecipient.sol";

import {
    HyperlaneZkSyncTransceiver,
    HyperlaneTronTransceiver
} from "src/protocols/hyperlane/HyperlaneDivergentTransceiver.sol";
import {TronTransceiverExtension} from "src/messaging/transceiver/DivergentTransceiver.sol";
import {
    TransceiverDeployment,
    transceiverExtension,
    zkSyncTransceiverExtension
} from "script/deploy/TransceiverDeploy.sol";
import {HyperlaneDeploy} from "script/deploy/HyperlaneDeploy.sol";
import {Call} from "src/messaging/Call.sol";
import {HyperlaneTransceiver} from "src/protocols/hyperlane/HyperlaneTransceiver.sol";

import {MockHyperlaneMailbox} from "test/protocols/hyperlane/MockHyperlaneMailbox.sol";
import {ProviderGasFixture, defaultReceiverInit} from "test/protocols/ProviderFixture.sol";

/// @notice Exposes the send seam for the shared send suite, and marks each message it handles.
contract HyperlaneTransceiverHarness is HyperlaneTransceiver {
    event InboundHandled(bytes32 chainKey);

    constructor(address mailbox_) HyperlaneTransceiver(mailbox_, transceiverExtension()) {}

    function sendMessagePublic(bytes memory recipient, bytes memory payload, bytes[] memory attributes, uint256 value)
        external
        payable
        returns (bytes32)
    {
        return _sendMessage(recipient, payload, attributes, value);
    }

    function quoteMessagePublic(bytes memory recipient, bytes memory payload, bytes[] memory attributes)
        external
        view
        returns (uint256)
    {
        return _quoteMessage(recipient, payload, attributes);
    }

    function _handleInbound(bytes32 origin, bytes calldata message) internal override {
        emit InboundHandled(origin);
        super._handleInbound(origin, message);
    }
}

/// @notice Exposes the report seam.
contract HyperlaneTronHarness is HyperlaneTronTransceiver {
    constructor(address gateway) HyperlaneTronTransceiver(gateway, address(new TronTransceiverExtension())) {}

    function reportPublic(bytes32 home, address owner, bytes32 salt, address receiver) external {
        _reportReceiver(home, owner, salt, receiver);
    }
}

/// @notice Exposes the report seam.
contract HyperlaneZkSyncHarness is HyperlaneZkSyncTransceiver {
    constructor(address mailbox_) HyperlaneZkSyncTransceiver(mailbox_, zkSyncTransceiverExtension()) {}

    function reportPublic(bytes32 home, address owner, bytes32 salt, address receiver) external {
        _reportReceiver(home, owner, salt, receiver);
    }
}

uint32 constant HYPERLANE_BASE_DOMAIN = 8453;

/// @notice `Mailbox.process` asserts nothing about the source-chain sender: the Mailbox's
///         gateway role admits the call, and the binding's own check refuses a wrong sender.
abstract contract HyperlaneFixture is ProviderGasFixture {
    uint32 internal constant BASE_DOMAIN = HYPERLANE_BASE_DOMAIN;

    MockHyperlaneMailbox internal mailbox = new MockHyperlaneMailbox();

    function _mailbox() internal view virtual returns (address) {
        return address(mailbox);
    }

    function _transceiverImplementation() internal override returns (address) {
        return address(new HyperlaneTransceiverHarness(_mailbox()));
    }

    function _receiverImplementation() internal override returns (address) {
        return HyperlaneDeploy.receiverImplementation(_mailbox());
    }

    function _signedReceiverImplementation(address guard, address multiSendCallOnly)
        internal
        override
        returns (address)
    {
        return address(new HyperlaneReceiver(_mailbox(), guard, multiSendCallOnly));
    }

    function _transmitterImplementation() internal override returns (address) {
        return HyperlaneDeploy.transmitterImplementation(_mailbox());
    }

    function _deploy(TransceiverDeployment memory d, uint256 homeId) internal override returns (address) {
        return HyperlaneDeploy.transceiver(d, _mailbox(), uint32(homeId));
    }

    function _initializeReceiver(address sourceTransmitter, Call[] memory calls)
        internal
        pure
        override
        returns (bytes memory)
    {
        return defaultReceiverInit(sourceTransmitter, _remoteProviderId(), calls);
    }

    function _attributes() internal pure override returns (bytes[] memory) {
        return new bytes[](0);
    }

    function _gateway() internal view override returns (address) {
        return _mailbox();
    }

    function _remoteProviderId() internal pure override returns (uint256) {
        return BASE_DOMAIN;
    }

    function _setProviderId(address t, bytes32 chainKey, uint256 providerId) internal override {
        HyperlaneTransceiver(payable(t)).setProviderId(chainKey, uint32(providerId));
    }

    function _configureRemote(address t, address) internal override {
        _setRemoteProviderId(t);
    }

    function _deliver(address to, uint256 originId, bytes32 sender, bytes memory message) internal override {
        vm.prank(_mailbox());
        IMessageRecipient(to).handle(uint32(originId), sender, message);
    }

    function _deliverBypassingGateway(address to, bytes32 sender, bytes memory message) internal override {
        IMessageRecipient(to).handle(BASE_DOMAIN, sender, message);
    }

    function _setProviderFee(uint256 fee) internal override {
        mailbox.setFee(fee);
    }

    function _expectedQuoteFor(uint256 providerFee) internal pure override returns (uint256) {
        return providerFee == 0 ? 1 : providerFee;
    }

    /// @dev `StandardHookMetadata`: variant (2), msgValue (32), then the gas limit (32).
    function _lastGasLimit() internal view override returns (uint256) {
        return _uintAt(mailbox.sent(mailbox.sentLength() - 1).metadata, 34, 32);
    }

    function _gasAttribute(uint256 gas) internal pure override returns (bytes memory) {
        return GasAttribute.hyperlane(gas);
    }
}
