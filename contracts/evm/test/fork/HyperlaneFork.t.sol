// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {IMailbox} from "@hyperlane/interfaces/IMailbox.sol";
import {IInterchainSecurityModule} from "@hyperlane/interfaces/IInterchainSecurityModule.sol";
import {TypeCasts} from "@hyperlane/libs/TypeCasts.sol";

import {HyperlaneFixture} from "test/protocols/hyperlane/HyperlaneFixture.sol";
import {ProviderConduitSetup} from "test/protocols/ProviderBindingSpec.t.sol";
import {Switch} from "test/protocols/wormhole/WormholeBinding.t.sol";
import {defaultReceiverInit} from "test/protocols/ProviderFixture.sol";
import {deployConduit} from "test/DeployProxy.sol";
import {bootstrapPayload} from "test/Harness.sol";
import {createRpcFork} from "test/fork/ForkBlock.sol";
import {Call} from "src/messaging/Call.sol";
import {Payload} from "src/messaging/Payload.sol";
import {Executor} from "src/messaging/Executor.sol";
import {TransmitterBase, IConduitTransceiver} from "src/messaging/outbound/TransmitterBase.sol";
import {HyperlaneDeploy} from "script/deploy/HyperlaneDeploy.sol";

address constant MAILBOX = 0xc005dc82818d67AF737725bD4bf75435d065D239;

/// @notice Sends a bootstrap and a payload through Ethereum's deployed Hyperlane Mailbox toward Base.
contract HyperlaneForkTest is ProviderConduitSetup, HyperlaneFixture {
    uint256 internal bootstrapFee;

    function setUp() public override {
        string memory rpc = vm.envOr("ETH_RPC_URL", string(""));
        if (bytes(rpc).length == 0) vm.skip(true);
        vm.selectFork(createRpcFork(vm, rpc, "ETH_FORK_BLOCK"));
        vm.setEvmVersion("cancun");
        assertEq(block.chainid, 1);
        assertEq(IMailbox(MAILBOX).localDomain(), 1);
        uint32 beforeBootstrap = IMailbox(MAILBOX).nonce();
        super.setUp();
        assertEq(IMailbox(MAILBOX).nonce(), beforeBootstrap + 1);
    }

    function _mailbox() internal pure override returns (address) {
        return MAILBOX;
    }

    function _prepareConduit(address transmitter, address) internal override {
        bootstrapFee = TransmitterBase(payable(transmitter))
            .quoteBootstrap(bootstrapPayload(REMOTE_CHAIN_ID, new Call[](0)), _attributes());
        assertGt(bootstrapFee, 0);
    }

    /// @dev C11: the conduit pays the quote, no more, and nothing comes back to it. The quote is
    ///      the Mailbox's fee plus the Crossecute fee, a tenth of it
    ///      (`TransmitterBase._crossecuteFee`), which goes to the treasury.
    function test_messagePaysExactlyItsQuoteAndIsNotRefunded() public {
        TransmitterBase transmitter = TransmitterBase(conduit);
        assertTrue(transmitter.isBootstrappedOn(REMOTE_CHAIN_ID));
        assertEq(1 ether - conduit.balance, bootstrapFee, "bootstrap consumed exactly its quote");

        bytes memory recipient = transmitter.recipientOn(REMOTE_CHAIN_ID);
        bytes memory payload = transmitter.payloadForCalls(new Call[](0));
        uint256 quote = transmitter.quoteMessage(recipient, payload, _attributes());
        assertGt(quote, 0);
        (uint256 providerFee,) = transmitter.quoteMessageBreakdown(recipient, payload, _attributes());
        uint256 crossecuteFee = providerFee / 10;
        assertEq(quote, providerFee + crossecuteFee, "the quote is the Mailbox's fee plus a tenth");

        uint256 conduitBefore = conduit.balance;
        uint256 ownerBefore = CONDUIT_OWNER.balance;
        uint256 mailboxBefore = MAILBOX.balance;
        address treasury = IConduitTransceiver(transmitter.transceiver()).treasury();
        uint256 treasuryBefore = treasury.balance;
        vm.startStateDiffRecording();
        vm.prank(CONDUIT_OWNER);
        transmitter.sendMessage(recipient, payload, _attributes());
        Vm.AccountAccess[] memory accesses = vm.stopAndReturnStateDiff();

        assertEq(conduitBefore - conduit.balance, quote, "conduit paid exactly the quote");
        assertEq(CONDUIT_OWNER.balance, ownerBefore, "owner balance unchanged");
        assertEq(MAILBOX.balance, mailboxBefore, "mailbox keeps nothing");
        assertEq(treasury.balance - treasuryBefore, crossecuteFee, "treasury received exactly the Crossecute fee");
        bytes4 dispatchSelector = bytes4(keccak256("dispatch(uint32,bytes32,bytes,bytes)"));
        uint256 dispatched;
        uint256 toTreasury;
        for (uint256 i; i < accesses.length; ++i) {
            Vm.AccountAccess memory a = accesses[i];
            bool refund = a.account == conduit && a.accessor != conduit && a.value > 0;
            assertFalse(refund, "no value sent back to the conduit");
            if (a.reverted || a.accessor != conduit) continue;
            if (a.account == MAILBOX && bytes4(a.data) == dispatchSelector) dispatched += a.value;
            if (a.account == treasury) toTreasury += a.value;
        }
        assertEq(dispatched, providerFee, "the Mailbox was paid its fee");
        assertEq(toTreasury, crossecuteFee, "the conduit sent the treasury the Crossecute fee");
        assertEq(dispatched + toTreasury, quote, "the Mailbox and the treasury took exactly the quote");
    }
}

/// @notice Delivers real messages through Ethereum's deployed Mailbox to a real receiver.
/// @dev Validator signatures cannot be produced on a fork, so the ISM's `verify` is mocked, and
///      nothing else. The Mailbox is Ethereum's deployed one, the receiver is this repo's
///      implementation deployed on the fork, and the messages are built by hand.
///      `Mailbox.process` records the delivery before it calls `verify`, so the dedupe and retry
///      these tests check are the Mailbox's own. They do not cover the ISM or validator security.
contract HyperlaneReplayForkTest is Test {
    address internal constant SOURCE = address(0xABCD);
    uint32 internal constant BASE_DOMAIN = 8453;

    address internal receiver;

    function setUp() public {
        string memory rpc = vm.envOr("ETH_RPC_URL", string(""));
        if (bytes(rpc).length == 0) vm.skip(true);
        vm.selectFork(createRpcFork(vm, rpc, "ETH_FORK_BLOCK"));
        vm.setEvmVersion("cancun");
        assertEq(block.chainid, 1);
        assertEq(IMailbox(MAILBOX).localDomain(), 1);
        receiver = _deployReceiver();
    }

    function _deployReceiver() internal returns (address r) {
        r = deployConduit(
            HyperlaneDeploy.receiverImplementation(MAILBOX), defaultReceiverInit(SOURCE, BASE_DOMAIN, new Call[](0))
        );
        // The only mock: the ISM's `verify`. The ISM is read at runtime from
        // Mailbox.recipientIsm(receiver), so latest-mode runs follow ISM changes. Never hardcode
        // its address.
        vm.mockCall(
            address(IMailbox(MAILBOX).recipientIsm(r)),
            abi.encodeWithSelector(IInterchainSecurityModule.verify.selector),
            abi.encode(true)
        );
    }

    function _message(uint32 nonce, address to, Call[] memory calls) internal pure returns (bytes memory) {
        return abi.encodePacked(
            uint8(3),
            nonce,
            BASE_DOMAIN,
            TypeCasts.addressToBytes32(SOURCE),
            uint32(1),
            TypeCasts.addressToBytes32(to),
            Payload.encodeCalls(calls)
        );
    }

    /// @dev C29: the Mailbox itself refuses a second delivery of the same message.
    function test_aSecondDeliveryIsRefusedByTheMailbox() public {
        bytes memory message = _message(0, receiver, new Call[](0));
        IMailbox(MAILBOX).process("", message);
        assertTrue(IMailbox(MAILBOX).delivered(keccak256(message)));
        vm.expectRevert(bytes("Mailbox: already delivered"));
        IMailbox(MAILBOX).process("", message);
    }

    /// @dev C30: a delivery that reverts leaves the message undelivered, so it succeeds once fixed.
    function test_aFailedDeliveryIsStillRetryable() public {
        Switch sw = new Switch();
        Call[] memory calls = new Call[](1);
        calls[0] = Call({target: address(sw), value: 0, data: abi.encodeCall(Switch.run, ())});
        bytes memory message = _message(0, receiver, calls);

        vm.expectRevert(
            abi.encodeWithSelector(Executor.CallFailed.selector, 0, abi.encodeWithSignature("Error(string)", "broken"))
        );
        IMailbox(MAILBOX).process("", message);
        assertFalse(IMailbox(MAILBOX).delivered(keccak256(message)));
        sw.fix();
        IMailbox(MAILBOX).process("", message);
        assertTrue(sw.ran());
        assertTrue(IMailbox(MAILBOX).delivered(keccak256(message)));
    }

    /// @dev C31: the Mailbox id covers the recipient, so one receiver's delivery does not block
    ///      another's message with the same origin and nonce.
    function test_theDedupeIsPerRecipient() public {
        address other = _deployReceiver();
        bytes memory first = _message(0, receiver, new Call[](0));
        bytes memory second = _message(0, other, new Call[](0));
        IMailbox(MAILBOX).process("", first);
        assertFalse(IMailbox(MAILBOX).delivered(keccak256(second)));
        IMailbox(MAILBOX).process("", second);
        assertTrue(IMailbox(MAILBOX).delivered(keccak256(second)));
    }
}
