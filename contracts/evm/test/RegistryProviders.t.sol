// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";

import {unseeded} from "test/RegistrySeed.sol";
import {ChainRegistry} from "src/registry/ChainRegistry.sol";

/// @notice Which transceiver serves each provider on this chain, and what removing a provider
///         clears.
contract RegistryProvidersTest is Test {
    ChainRegistry registry;
    address owner = address(0xA11CE);
    address transceiver = address(0x7777);
    bytes32 provider;

    function setUp() public {
        registry = new ChainRegistry(owner, unseeded());
        vm.startPrank(owner);
        provider = registry.addMessageProvider("layerzero");
        registry.setLocalTransceiver(provider, transceiver);
    }

    function test_removingAProviderRetiresItsLocalTransceiver() public {
        vm.expectEmit(address(registry));
        emit ChainRegistry.LocalTransceiverSet(provider, address(0));
        vm.expectEmit(address(registry));
        emit ChainRegistry.MessageProviderRemoved(provider);
        registry.removeMessageProvider(provider);

        assertEq(registry.localTransceiver(provider), address(0));
        assertEq(registry.providerOfTransceiver(transceiver), bytes32(0));
    }

    function test_aProviderAddedBackHasNoLocalTransceiverUntilSet() public {
        registry.removeMessageProvider(provider);
        assertEq(registry.addMessageProvider("layerzero"), provider);
        assertEq(registry.localTransceiver(provider), address(0));

        registry.setLocalTransceiver(provider, transceiver);
        assertEq(registry.localTransceiver(provider), transceiver);
        assertEq(registry.providerOfTransceiver(transceiver), provider);
    }

    function test_removingAProviderWithNoLocalTransceiverReportsOnlyTheRemoval() public {
        bytes32 bare = registry.addMessageProvider("bare");
        vm.recordLogs();
        registry.removeMessageProvider(bare);
        assertEq(vm.getRecordedLogs().length, 1);
    }

    /// @dev The reverse entry belongs to whichever provider the transceiver was recorded for last.
    function test_removingAProviderKeepsAnotherProvidersTransceiver() public {
        bytes32 other = registry.addMessageProvider("ccip");
        registry.setLocalTransceiver(other, transceiver);

        registry.removeMessageProvider(provider);

        assertEq(registry.localTransceiver(provider), address(0));
        assertEq(registry.localTransceiver(other), transceiver);
        assertEq(registry.providerOfTransceiver(transceiver), other);
    }

    function test_retiringOrReplacingATransceiverKeepsAnotherProvidersEntry() public {
        bytes32 other = registry.addMessageProvider("ccip");
        registry.setLocalTransceiver(other, transceiver);

        registry.setLocalTransceiver(provider, address(0x8888));
        assertEq(registry.providerOfTransceiver(transceiver), other);
        assertEq(registry.providerOfTransceiver(address(0x8888)), provider);

        registry.setLocalTransceiver(provider, address(0));
        assertEq(registry.providerOfTransceiver(address(0x8888)), bytes32(0));
        assertEq(registry.providerOfTransceiver(transceiver), other);
    }
}
