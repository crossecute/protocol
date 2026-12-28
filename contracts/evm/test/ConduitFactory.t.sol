// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test, console2} from "forge-std/Test.sol";
import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";

import {ConduitFactory} from "src/conduit/ConduitFactory.sol";
import {Conduits} from "src/conduit/Conduits.sol";
import {Proxy, IProxy} from "src/conduit/Proxy.sol";
import {ChainKey} from "src/addressing/ChainKey.sol";
import {OrderedMerkle} from "src/messaging/OrderedMerkle.sol";
import {IChainRegistryRefs} from "src/registry/IChainRegistryRefs.sol";

contract MockRegistry {
    mapping(bytes32 => address) public localTransceiver;

    function set(bytes32 provider, address transceiver) external {
        localTransceiver[provider] = transceiver;
    }
}

/// @dev Stands in for the `setRegistry` a later change adds.
contract FactoryHarness is ConduitFactory {
    function setRegistry(address registry) external {
        _registry = IChainRegistryRefs(registry);
    }
}

/// @dev Records what its initializer saw, and counts every call it has no function for.
contract Logic {
    bytes public seen;
    address public self;
    address public sender;
    uint256 public unknownCalls;

    error InitFailed(uint256 code);

    function initialize(uint256, bytes calldata) external {
        seen = msg.data;
        self = address(this);
        sender = msg.sender;
    }

    function fail() external pure {
        revert InitFailed(42);
    }

    fallback() external {
        ++unknownCalls;
    }
}

contract ConduitFactoryTest is Test {
    uint256 constant DEST = 42161;
    uint256 constant OTHER_DEST = 10;
    bytes32 constant SALT = keccak256("acct");
    address constant OWNER = address(0xA11CE);
    address constant OWNER_B = address(0xB0B);
    bytes32 homeKey = ChainKey.forEvm(8453);

    MockRegistry registry;
    FactoryHarness factory;
    Logic logic;

    function setUp() public {
        vm.chainId(DEST);
        registry = new MockRegistry();
        factory = new FactoryHarness{salt: bytes32(0)}();
        factory.setRegistry(address(registry));
        logic = new Logic();
        for (uint256 i; i < 16; ++i) {
            registry.set(_provider(i), _transceiver(i));
        }
    }

    function _provider(uint256 i) internal pure returns (bytes32) {
        return bytes32(i + 1);
    }

    function _transceiver(uint256 i) internal pure returns (address) {
        return address(uint160(0x1000 + i));
    }

    /// @dev Leaves for providers `from` to `from + n - 1`, in ascending id order.
    function _leaves(uint256 from, uint256 n) internal pure returns (bytes32[] memory leaves) {
        leaves = new bytes32[](n);
        for (uint256 i; i < n; ++i) {
            leaves[i] = OrderedMerkle.leafHash(abi.encode(_provider(from + i)));
        }
    }

    function _id(address owner, bytes32 root) internal view returns (ConduitFactory.ConduitId memory) {
        return ConduitFactory.ConduitId(owner, SALT, homeKey, root);
    }

    function _predict(address owner, bytes32 root) internal view returns (address) {
        return factory.predictConduit(owner, SALT, homeKey, root);
    }

    function _create(address caller, ConduitFactory.ConduitId memory id, bytes32 provider, bytes32[] memory proof)
        internal
        returns (address)
    {
        vm.prank(caller);
        return factory.createReceiver(id, provider, proof, address(logic), "");
    }

    /// @dev Member `i` of the set of the first `n` providers creates `OWNER`'s receiver.
    function _createAs(uint256 i, uint256 n) internal returns (address) {
        bytes32[] memory leaves = _leaves(0, n);
        ConduitFactory.ConduitId memory id = _id(OWNER, OrderedMerkle.root(leaves));
        return _create(_transceiver(i), id, _provider(i), OrderedMerkle.proof(leaves, i));
    }

    /// @dev External, so `expectRevert` applies to the factory call inside it.
    function createAs(uint256 i, uint256 n) external {
        _createAs(i, n);
    }

    function _expectNotInSet(bytes32 provider) internal {
        vm.expectRevert(abi.encodeWithSelector(ConduitFactory.NotInProviderSet.selector, provider));
    }

    function _expectNotTransceiver(bytes32 provider, address caller) internal {
        vm.expectRevert(abi.encodeWithSelector(ConduitFactory.NotLocalTransceiver.selector, provider, caller));
    }

    /* ================================== the set ================================ */

    function test_providerOutsideTheSetIsRefused() public {
        bytes32[] memory leaves = _leaves(0, 4);
        ConduitFactory.ConduitId memory id = _id(OWNER, OrderedMerkle.root(leaves));
        bytes32[] memory proof = OrderedMerkle.proof(leaves, 1);

        // Registered, not a member, replaying member 1's valid proof.
        _expectNotInSet(_provider(4));
        _create(_transceiver(4), id, _provider(4), proof);

        // Claiming a member id that belongs to another transceiver.
        _expectNotTransceiver(_provider(1), _transceiver(4));
        _create(_transceiver(4), id, _provider(1), proof);

        assertEq(_predict(OWNER, id.providersRoot).code.length, 0);
    }

    function test_memberCreatesAtThePredictedAddressOnce() public {
        bytes32 root = OrderedMerkle.root(_leaves(0, 3));
        address predicted = _predict(OWNER, root);
        assertEq(factory.conduitSalt(OWNER, SALT, homeKey, root), keccak256(abi.encode(OWNER, SALT, homeKey, root)));

        vm.expectEmit(true, true, true, true, address(factory));
        emit ConduitFactory.ConduitCreated(OWNER, predicted, SALT, homeKey, root);
        assertEq(_createAs(1, 3), predicted);
        assertGt(predicted.code.length, 0);

        bytes memory exists = abi.encodeWithSelector(Conduits.ConduitExists.selector, OWNER, SALT, predicted);
        vm.expectRevert(exists);
        this.createAs(1, 3);
        vm.expectRevert(exists);
        this.createAs(2, 3);
    }

    function test_sameSetSameAddressAcrossChainsWhicheverMemberCreates() public {
        uint256 world = vm.snapshotState();
        (address factoryA, bytes32 keyA, address a) = _onChain(DEST, 0);
        vm.revertToState(world);
        (address factoryB, bytes32 keyB, address b) = _onChain(OTHER_DEST, 2);

        assertEq(factoryA, factoryB, "one factory address");
        assertNotEq(keyA, keyB, "two chains");
        assertNotEq(keyA, homeKey);
        assertNotEq(keyB, homeKey);
        assertEq(a, b, "one conduit address");
    }

    /// @dev A fresh factory at one CREATE2 address, so it reads this chain's id.
    function _onChain(uint256 chainId, uint256 member) internal returns (address, bytes32, address) {
        vm.chainId(chainId);
        factory = new FactoryHarness{salt: bytes32(uint256(1))}();
        factory.setRegistry(address(registry));
        address conduit = _createAs(member, 3);
        assertGt(conduit.code.length, 0);
        return (address(factory), factory.localChainKey(), conduit);
    }

    function test_differentSetDifferentAddressAndProofsDoNotCrossOwners() public {
        bytes32[] memory leavesA = _leaves(0, 2);
        bytes32 rootA = OrderedMerkle.root(leavesA);
        bytes32 rootB = OrderedMerkle.root(_leaves(2, 2));
        bytes32[] memory proofA = OrderedMerkle.proof(leavesA, 0);
        assertNotEq(_predict(OWNER, rootA), _predict(OWNER, rootB));

        // A's member and proof, used for owner B, can only reach B under A's root.
        address conduit = _create(_transceiver(0), _id(OWNER_B, rootA), _provider(0), proofA);
        assertEq(conduit, _predict(OWNER_B, rootA));
        assertEq(_predict(OWNER_B, rootB).code.length, 0);

        _expectNotInSet(_provider(0));
        _create(_transceiver(0), _id(OWNER_B, rootB), _provider(0), proofA);
    }

    function test_oneProviderSetTakesAnEmptyProof() public {
        bytes32 root = OrderedMerkle.leafHash(abi.encode(_provider(0)));
        assertEq(OrderedMerkle.root(_leaves(0, 1)), root);
        address conduit = _create(_transceiver(0), _id(OWNER, root), _provider(0), new bytes32[](0));
        assertEq(conduit, _predict(OWNER, root));
        assertGt(conduit.code.length, 0);
    }

    /// @dev The outsider is a registered transceiver, so only the membership check stops it.
    function testFuzz_membersAcceptedAndOutsidersRefused(
        uint256 seed,
        uint256 size,
        uint256 index,
        bytes32[] memory forged
    ) public {
        size = bound(size, 1, 16);
        index = bound(index, 0, size - 1);
        // `size` member ids and one outsider, strictly ascending.
        bytes32[] memory ids = new bytes32[](size + 1);
        bytes32[] memory leaves = new bytes32[](size);
        uint256 next;
        for (uint256 i; i <= size; ++i) {
            next += 1 + uint64(uint256(keccak256(abi.encode(seed, i))));
            ids[i] = bytes32(next);
            if (i < size) leaves[i] = OrderedMerkle.leafHash(abi.encode(ids[i]));
        }
        address member = address(0x2000);
        address outsider = address(0x3000);
        registry.set(ids[index], member);
        registry.set(ids[size], outsider);
        ConduitFactory.ConduitId memory id = _id(OWNER, OrderedMerkle.root(leaves));
        bytes32[] memory proof = OrderedMerkle.proof(leaves, index);

        _expectNotInSet(ids[size]);
        _create(outsider, id, ids[size], forged);
        _expectNotInSet(ids[size]);
        _create(outsider, id, ids[size], proof);

        assertEq(_create(member, id, ids[index], proof), _predict(OWNER, id.providersRoot));
    }

    /* ================================= registry ================================ */

    function test_noRegistryRefused() public {
        factory = new FactoryHarness{salt: bytes32(uint256(2))}();
        vm.expectRevert(ConduitFactory.NoRegistry.selector);
        this.createAs(0, 1);
    }

    function test_unregisteredCallerRefused() public {
        bytes32 root = OrderedMerkle.root(_leaves(0, 1));
        _expectNotTransceiver(_provider(0), address(0xDEAD));
        _create(address(0xDEAD), _id(OWNER, root), _provider(0), new bytes32[](0));
    }

    function test_replacedTransceiverIsFollowedAndDroppedOneRefused() public {
        ConduitFactory.ConduitId memory id = _id(OWNER, OrderedMerkle.root(_leaves(0, 1)));
        bytes32[] memory proof = new bytes32[](0);
        address replacement = address(0x4000);

        registry.set(_provider(0), address(0));
        _expectNotTransceiver(_provider(0), _transceiver(0));
        _create(_transceiver(0), id, _provider(0), proof);

        registry.set(_provider(0), replacement);
        _expectNotTransceiver(_provider(0), _transceiver(0));
        _create(_transceiver(0), id, _provider(0), proof);
        assertEq(_create(replacement, id, _provider(0), proof), _predict(OWNER, id.providersRoot));
    }

    /* ================================== inputs ================================= */

    function test_localHomeRefused() public {
        homeKey = ChainKey.forEvm(DEST);
        vm.expectRevert(abi.encodeWithSelector(ConduitFactory.IsLocalChain.selector, homeKey));
        this.createAs(0, 1);
    }

    function test_zeroOwnerRefused() public {
        bytes32 root = OrderedMerkle.root(_leaves(0, 1));
        vm.expectRevert(ConduitFactory.ZeroOwner.selector);
        _create(_transceiver(0), _id(address(0), root), _provider(0), new bytes32[](0));
    }

    /* =================================== arming ================================ */

    function _implOf(address proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(proxy, ERC1967Utils.IMPLEMENTATION_SLOT))));
    }

    function test_factoryIsTheAdminAndNobodyReArms() public {
        address conduit = _createAs(0, 1);

        // The admin is an immutable in the runtime code.
        vm.prank(address(factory));
        address asFactory = address(new Proxy());
        assertEq(conduit.code, asFactory.code);
        assertNotEq(conduit.code, address(new Proxy()).code);

        bytes memory rearm = abi.encodeCall(IProxy.upgradeInitializeAndLock, (address(new Logic()), ""));
        address[2] memory callers = [address(factory), _transceiver(0)];
        for (uint256 i; i < 2; ++i) {
            vm.prank(callers[i]);
            (bool ok,) = conduit.call(rearm);
            assertTrue(ok, "delegated to the logic's fallback");
            assertEq(_implOf(conduit), address(logic));
        }
        assertEq(Logic(conduit).unknownCalls(), 2);
    }

    function test_initializerRunsAsTheConduit() public {
        bytes32 root = OrderedMerkle.root(_leaves(0, 1));
        bytes memory init = abi.encodeCall(Logic.initialize, (7, hex"c0ffee"));

        vm.prank(_transceiver(0));
        address conduit = factory.createReceiver(_id(OWNER, root), _provider(0), new bytes32[](0), address(logic), init);

        assertEq(Logic(conduit).seen(), init);
        assertEq(Logic(conduit).self(), conduit);
        assertEq(Logic(conduit).sender(), address(factory));
        assertEq(_implOf(conduit), address(logic));
        assertEq(logic.self(), address(0), "the logic's own storage is untouched");
    }

    function test_failingInitializerLeavesTheAddressFree() public {
        bytes32 root = OrderedMerkle.root(_leaves(0, 1));
        bytes memory init = abi.encodeCall(Logic.fail, ());

        vm.expectRevert(abi.encodeWithSelector(Logic.InitFailed.selector, 42));
        vm.prank(_transceiver(0));
        factory.createReceiver(_id(OWNER, root), _provider(0), new bytes32[](0), address(logic), init);
        assertEq(_predict(OWNER, root).code.length, 0);

        assertEq(_createAs(0, 1), _predict(OWNER, root));
        assertGt(_predict(OWNER, root).code.length, 0);
    }

    /* ===================================== gas ================================= */

    /// @dev The call from the transceiver with the factory, registry, initcode store and logic
    ///      cold, and an empty initializer. No transaction base or calldata gas.
    function test_gasOfCreateReceiver() public {
        uint256[3] memory sizes = [uint256(1), 2, 16];
        for (uint256 k; k < 3; ++k) {
            bytes32[] memory leaves = _leaves(0, sizes[k]);
            ConduitFactory.ConduitId memory id = _id(OWNER, OrderedMerkle.root(leaves));
            bytes32[] memory proof = OrderedMerkle.proof(leaves, 0);
            vm.cool(address(factory));
            vm.cool(address(registry));
            vm.cool(address(logic));
            vm.cool(vm.computeCreateAddress(address(factory), 1));

            vm.prank(_transceiver(0));
            uint256 before = gasleft();
            factory.createReceiver(id, _provider(0), proof, address(logic), "");
            console2.log("createReceiver gas, providers:", sizes[k], before - gasleft());
        }
    }
}
