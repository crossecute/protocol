// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ICrossecuteGuard, SafeTx} from "@crossecute/safe-guard/ICrossecuteGuard.sol";
import {SafeHashes} from "@crossecute/safe-guard/SafeHashes.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {TransceiverBase, TransceiverConfig} from "src/messaging/transceiver/TransceiverBase.sol";
import {TransmitterBase} from "src/messaging/outbound/TransmitterBase.sol";
import {IERC7786GatewaySource} from "src/messaging/IErc7786.sol";
import {Envelope} from "src/messaging/Envelope.sol";
import {Call} from "src/messaging/Call.sol";
import {Executor} from "src/messaging/Executor.sol";
import {Erc7930} from "src/addressing/Erc7930.sol";
import {ChainRegistry} from "src/registry/ChainRegistry.sol";
import {IChainRegistryRefs} from "src/registry/IChainRegistryRefs.sol";
import {Provenance} from "src/registry/Provenance.sol";
import {SignedTransmitter} from "src/messaging/outbound/SignedTransmitter.sol";
import {SignedDispatchCalls} from "src/messaging/signed/SignedDispatchCalls.sol";
import {SafeSignaturesUtils} from "src/messaging/signed/SafeSignaturesUtils.sol";
import {DispatchLeaves} from "src/messaging/signed/DispatchLeaves.sol";
import {ISignedTransmitter} from "src/messaging/outbound/ISignedTransmitter.sol";
import {SafeAuthorityRecord} from "src/messaging/signed/types/SafeAuthorityTypes.sol";
import {SafeAuthorityGraph} from "src/messaging/signed/SafeAuthorityGraph.sol";
import {ChildUpdate} from "src/messaging/authority/ChildUpdate.sol";
import {AuthorityUpdate} from "@crossecute/safe-guard/authority/AuthorityUpdateTypes.sol";
import {ISourceAuthorityGuard} from "@crossecute/safe-guard/authority/ISourceAuthorityGuard.sol";
import {AuthorityGraph} from "src/messaging/authority/AuthorityGraph.sol";
import {
    ExecutionLeaf,
    SafeTxEvidence,
    SignedBootstrap,
    NestedSafeApproval,
    WIRE_STANDALONE,
    WIRE_MERKLE,
    WIRE_AUTHORITY
} from "src/messaging/signed/types/SignedDispatchTypes.sol";

import {unseeded} from "test/RegistrySeed.sol";
import {ext} from "test/Harness.sol";
import {HyperlaneFixture} from "test/protocols/hyperlane/HyperlaneFixture.sol";
import {MerkleBuilder, SafeSigs, Sig, Records} from "test/signed/SignedFixtures.sol";
import {StubSafe, StubGuard} from "test/signed/StubSafe.sol";

/// @notice Rejects every refund, to show a failed refund reverts the relay.
contract RefuseEth {
    /// @notice Forward a leaf relay from a contract that cannot receive refunds.
    /// @dev The transmitter test needs refund rejection to originate from the actual relayer
    ///      address.
    function relay(SignedTransmitter st, SafeTxEvidence memory evidence, ExecutionLeaf memory l, bytes32[] memory p)
        external
        payable
    {
        st.relayLeaf{value: msg.value}(evidence, l, p);
    }
}

/// @notice Tries to reenter the same relay when its provider sends a refund directly.
contract ReenterRefund {
    address internal transmitter;
    bytes internal relayData;
    bool public blocked;

    /// @notice Relay while retaining the exact calldata for a refund callback attempt.
    function relay(address target, bytes memory data) external payable {
        transmitter = target;
        relayData = data;
        (bool ok, bytes memory reason) = target.call{value: msg.value}(data);
        if (!ok) {
            assembly ("memory-safe") { revert(add(reason, 32), mload(reason)) }
        }
    }

    /// @notice Record that the transmitter's relay lock rejects provider-refund reentry.
    receive() external payable {
        (bool ok, bytes memory reason) = transmitter.call(relayData);
        blocked = !ok && bytes4(reason) == ISignedTransmitter.RelayReentered.selector;
    }
}

/// @dev The transmitter in signed mode (#108) behind a real Hyperlane transceiver, with a stub
///      Safe whose stub guard stages what the test signs. The Safe's `exec` stands in for
///      `execTransaction` after the guard's pre-hook.
contract SignedTransmitterTest is HyperlaneFixture {
    bytes32 constant SALT = keccak256("user salt");

    TransceiverBase t;
    bytes32 remote;
    StubSafe safe;
    StubGuard guard;
    SignedTransmitter st;
    uint256 safeNonce;

    /// @notice Deploy a routed Hyperlane transmitter for a guarded 2-of-3 stub Safe and fund
    ///         it.
    /// @dev Tests need real transport and fee behavior while controlling which transaction
    ///      evidence the guard stages.
    function setUp() public {
        vm.warp(1_000_000);
        TransceiverConfig memory c = _config();
        c.transmitterImplementation = _transmitterImplementation();
        t = TransceiverBase(payable(_deployTransceiver(c, 0)));
        ChainRegistry registry = new ChainRegistry(address(this), unseeded());
        bytes32 provider = registry.addMessageProvider("under-test");
        remote = registry.addChainKey(Erc7930.encodeEvmChain(REMOTE_CHAIN_ID), Provenance.Predetermined);
        _listAsDeployed(registry, provider, address(t), remote);
        vm.startPrank(t.owner());
        ext(address(t)).setRouting(IChainRegistryRefs(address(registry)), provider, Provenance.Unique);
        ext(address(t)).setRoute(remote, Erc7930.encodeEvmChain(REMOTE_CHAIN_ID));
        vm.stopPrank();
        _configureRemote(address(t), address(t));

        guard = new StubGuard();
        safe = _safe(_addrs(vm.addr(1), vm.addr(2), vm.addr(3)), 2);
        vm.prank(address(safe));
        st = SignedTransmitter(payable(t.createTransmitter(SALT)));
        vm.deal(address(st), 1 ether);
    }

    /// @notice Deploy a stub Safe with selected owners, threshold and the fixture guard.
    /// @dev Nested-owner tests can build children with distinct quorums using the same source
    ///      interfaces.
    function _safe(address[] memory owners, uint256 threshold) internal returns (StubSafe s) {
        s = new StubSafe();
        s.setOwners(owners, threshold);
        s.setGuard(address(guard));
        _select(s);
    }

    function _select(StubSafe s) internal {
        guard.setSelection(
            address(s), bytes32(uint256(1)), Records.graphHash(block.chainid, SafeAuthorityGraph.derive(address(s)))
        );
    }

    function _bootstrapBody(StubSafe s) internal view returns (bytes memory) {
        return
            Records.bootstrap(address(guard), SafeAuthorityGraph.derive(address(s)), st.payloadForCalls(new Call[](0)));
    }

    /// @notice Build a three-address owner array in the supplied order.
    /// @dev The fixture's live owner order is what a bootstrap carries.
    function _addrs(address a, address b, address c) internal pure returns (address[] memory r) {
        r = new address[](3);
        (r[0], r[1], r[2]) = (a, b, c);
    }

    /// @notice Return two authorized fixture EOA signers.
    /// @dev Control cases need valid root authorization before individual tests alter a
    ///      signature or call.
    function _quorum() internal pure returns (Sig[] memory) {
        return SafeSigs.two(SafeSigs.eoa(1), SafeSigs.eoa(2));
    }

    /// @notice Build a source Safe transaction with the supplied target, data and a fresh
    ///         nonce.
    /// @dev Unique nonces keep independently signed fixture operations from accidentally
    ///      sharing transaction identity.
    function _safeTx(StubSafe s, address to, bytes memory data) internal returns (SafeTx memory safeTx) {
        safeTx.to = to;
        safeTx.data = data;
        safeTx.nonce = ++safeNonce;
        s;
    }

    /// @notice Sign a fixture transaction in the selected Safe's current-chain domain.
    /// @dev Transmitter tests need exact source-call evidence that can be staged, quoted and
    ///      carried to a receiver.
    function _delivery(StubSafe s, address to, bytes memory data, Sig[] memory sigs)
        internal
        returns (SafeTxEvidence memory evidence)
    {
        evidence.signedSafeTx.safeTx = _safeTx(s, to, data);
        evidence.signedSafeTx.signatures =
            SafeSigs.blob(sigs, SafeHashes.transactionHash(evidence.signedSafeTx.safeTx, address(s), block.chainid));
    }

    /// @notice Stage the evidence in the guard, then forward its call through the stub Safe.
    /// @dev This models the real guard pre-hook followed by Safe execution so the transmitter
    ///      consumes the expected live record.
    function _exec(StubSafe s, SafeTxEvidence memory evidence) internal {
        guard.stage(address(s), evidence.signedSafeTx.safeTx, evidence.signedSafeTx.signatures);
        s.exec(evidence.signedSafeTx.safeTx.to, 0, evidence.signedSafeTx.safeTx.data);
    }

    /// @notice Encode the predicted remote receiver as a full destination address.
    /// @dev Routing tests must use the signed conduit destination rather than a bare or
    ///      unrelated contract address.
    function _receiverHere() internal view returns (bytes memory) {
        return Erc7930.encodeEvm(REMOTE_CHAIN_ID, _receiverAddress());
    }

    /// @notice Predict the remote receiver from the creation Safe and salt.
    /// @dev The send and bootstrap fixture must agree with the transceiver's derivation.
    function _receiverAddress() internal view returns (address) {
        return address(bytes20(t.predictReceiver(remote, address(safe), SALT)));
    }

    /// @notice Selected authority and empty setup calls for the remote chain.
    function _bootstrapPayload() internal view returns (bytes memory) {
        return st.bootstrapPayload(Erc7930.encodeEvmChain(REMOTE_CHAIN_ID), _bootstrapBody(safe));
    }

    /// @notice The owner's `bootstrap` calldata for `_bootstrapPayload`.
    function _bootstrapCall() internal view returns (bytes memory) {
        return abi.encodeCall(ISignedTransmitter.bootstrap, (_bootstrapPayload(), new bytes[](0)));
    }

    /// @notice Read the last wire message recorded by the mock mailbox.
    /// @dev Assertions can inspect exactly what the transmitter paid to send.
    function _lastBody() internal view returns (bytes memory) {
        return mailbox.sent(mailbox.sentLength() - 1).body;
    }

    /// @notice Sign and execute the default bootstrap, returning its source transaction.
    /// @dev Later relay and send tests need a reachable destination established through the
    ///      real signed path.
    function _bootstrap() internal returns (SafeTxEvidence memory evidence) {
        evidence = _delivery(safe, address(st), _bootstrapCall(), _quorum());
        _exec(safe, evidence);
    }

    function _publishedAuthority() internal returns (bytes memory submission) {
        AuthorityGraph memory graph = Records.graph(SafeAuthorityGraph.derive(address(safe)));
        SafeTxEvidence memory evidence = _delivery(
            safe,
            address(guard),
            abi.encodeCall(
                ISourceAuthorityGuard.selectAuthority,
                (AuthorityUpdate(
                        bytes32(uint256(1)), Records.graphHash(block.chainid, SafeAuthorityGraph.derive(address(safe)))
                    ))
            ),
            _quorum()
        );
        submission = abi.encode(evidence, graph, new ChildUpdate[](0));
        guard.publishAuthority(
            address(safe),
            SafeHashes.transactionHash(evidence.signedSafeTx.safeTx, address(safe), block.chainid),
            submission
        );
    }

    function test_authorityQuotesAndSendsExactPublishedBytesAndAllowsRetries() public {
        _bootstrap();
        bytes memory submission = _publishedAuthority();
        mailbox.setFee(100);
        mailbox.setFeePerByte(2);
        bytes[] memory attributes = new bytes[](0);
        uint256 fee = st.quoteAuthority(_receiverHere(), submission, attributes);
        uint256 balanceBefore = address(st).balance;
        st.relayAuthority{value: fee}(_receiverHere(), submission, attributes);
        assertEq(_lastBody(), abi.encode(WIRE_AUTHORITY, submission));
        assertEq(address(st).balance, balanceBefore);
        st.relayAuthority{value: fee}(_receiverHere(), submission, attributes);
        bytes memory recipient = _receiverHere();
        submission[submission.length - 1] = bytes1(uint8(1));
        vm.expectRevert();
        st.quoteAuthority(recipient, submission, attributes);
        vm.expectRevert();
        st.relayAuthority{value: fee}(recipient, submission, attributes);
    }

    function test_authorityRelayAndQuoteRequireThisConduitsReachableReceiver() public {
        bytes memory submission = _publishedAuthority();
        bytes memory recipient = _receiverHere();
        bytes[] memory attributes = new bytes[](0);
        vm.expectRevert();
        st.quoteAuthority(recipient, submission, attributes);
        _bootstrap();
        recipient = Erc7930.encodeEvm(REMOTE_CHAIN_ID, address(0xBAD));
        vm.expectRevert();
        st.quoteAuthority(recipient, submission, attributes);
        vm.expectRevert();
        st.relayAuthority(recipient, submission, attributes);
    }

    function _relayCall(bool authority) internal returns (bytes memory data, uint256 fee) {
        if (authority) {
            bytes memory submission = _publishedAuthority();
            fee = st.quoteAuthority(_receiverHere(), submission, new bytes[](0));
            data = abi.encodeCall(st.relayAuthority, (_receiverHere(), submission, new bytes[](0)));
        } else {
            ExecutionLeaf memory leaf = _execLeaf(0, new bytes[](0));
            SafeTxEvidence memory evidence = _register(DispatchLeaves.hash(leaf));
            fee = st.quoteLeaf(evidence, leaf, new bytes32[](0));
            data = abi.encodeCall(st.relayLeaf, (evidence, leaf, new bytes32[](0)));
        }
    }

    function testFuzz_relaysSharePaymentAndRefundIsolation(bool authority) public {
        _bootstrap();
        mailbox.setFee(100);
        mailbox.setRefundSurcharge(address(this), 23);
        mailbox.setRefundSurcharge(address(st), 999);
        mailbox.setRefundSurcharge(address(0xF00), 23);
        (bytes memory data, uint256 fee) = _relayCall(authority);
        assertEq(fee, 123);
        uint256 before = address(st).balance;
        (bool ok, bytes memory reason) = address(st).call{value: fee - 1}(data);
        assertFalse(ok);
        assertEq(bytes4(reason), ISignedTransmitter.InsufficientPayment.selector);
        address payer = address(0xF00);
        vm.deal(payer, 1000);
        vm.prank(payer);
        (ok,) = address(st).call{value: fee + 10}(data);
        assertTrue(ok);
        assertEq(payer.balance, 1000 - fee);
        assertEq(address(st).balance, before);
        assertEq(mailbox.sent(mailbox.sentLength() - 1).refundTo, payer);
        mailbox.refundLater(mailbox.sentLength() - 1, 20);
        assertEq(payer.balance, 1000 - fee + 20);
    }

    function testFuzz_relaysShareProviderRefundLock(bool authority) public {
        _bootstrap();
        mailbox.setFee(100);
        mailbox.setSynchronousRebate(20);
        (bytes memory data, uint256 fee) = _relayCall(authority);
        ReenterRefund payer = new ReenterRefund();
        uint256 before = address(st).balance;
        payer.relay{value: fee}(address(st), data);
        assertTrue(payer.blocked());
        assertEq(address(payer).balance, 20);
        assertEq(address(st).balance, before);
    }

    /* ================================== bootstrap ================================ */

    /// @notice The sent bootstrap carries the selected head, graph and setup calls.
    function test_aSignedBootstrapCarriesTheSelectedAuthorityAndTheSetupCalls() public {
        _bootstrap();
        (address owner, bytes32 salt, bytes32 transmitter, bytes memory body) = this.decodeSigned(_lastBody());
        assertEq(owner, address(safe));
        assertEq(salt, SALT);
        assertEq(transmitter, bytes32(uint256(uint160(address(st)))));
        SignedBootstrap memory bootstrap = abi.decode(body, (SignedBootstrap));
        assertEq(bootstrap.updateHead, bytes32(uint256(1)));
        assertEq(bootstrap.authority, abi.encode(Records.graph(SafeAuthorityGraph.derive(address(safe)))));
        assertEq(bootstrap.setupCalls, st.payloadForCalls(new Call[](0)));
        assertTrue(st.isBootstrapped(remote));
        assertEq(st.destinationReceiverOn(remote), abi.encodePacked(_receiverAddress()));
    }

    /// @notice A bootstrap after a selected owner update carries the replacement graph.
    function test_aBootstrapAfterAnOwnerChangeCarriesTheSelectedGraph() public {
        bytes memory atCreation = ext(address(t)).signedAuthority(address(safe));
        safe.setOwners(_addrs(vm.addr(1), vm.addr(2), vm.addr(7)), 2);
        _select(safe);
        bytes memory live = ext(address(t)).signedAuthority(address(safe));
        assertTrue(keccak256(live) != keccak256(atCreation));

        _bootstrap();
        (,,, bytes memory body) = this.decodeSigned(_lastBody());
        assertEq(
            abi.decode(body, (SignedBootstrap)).authority,
            abi.encode(Records.graph(abi.decode(live, (SafeAuthorityRecord[]))))
        );
        assertEq(st.destinationReceiverOn(remote), abi.encodePacked(_receiverAddress()));
    }

    /// @notice Expose signed-bootstrap envelope decoding through an external helper.
    /// @dev Tests can inspect the provider body without duplicating the envelope's decoding
    ///      rules at every assertion.
    function decodeSigned(bytes calldata m) external pure returns (address, bytes32, bytes32, bytes memory) {
        return Envelope.decodeSignedBootstrap(m);
    }

    /// @notice Bootstrap with too little balance for the transport fee.
    /// @dev A failed send reverts the Safe transaction, as in unsigned mode, and records nothing.
    function test_aFailedSendRevertsAndRecordsNothing() public {
        mailbox.setFee(address(st).balance + 1);
        SafeTxEvidence memory evidence = _delivery(safe, address(st), _bootstrapCall(), _quorum());
        guard.stage(address(safe), evidence.signedSafeTx.safeTx, evidence.signedSafeTx.signatures);
        vm.expectPartialRevert(TransmitterBase.InsufficientBalance.selector);
        safe.exec(address(st), 0, evidence.signedSafeTx.safeTx.data);
        assertFalse(st.isBootstrapped(remote));
    }

    /// @notice Quote a signed bootstrap and compare it with the transceiver's price for its body.
    /// @dev The quote prices the same selected authority and setup calls the send carries.
    function test_quoteBootstrapPricesTheSignedBody() public {
        mailbox.setFeePerByte(10);
        bytes memory body = _bootstrapBody(safe);
        assertEq(
            st.quoteBootstrap(_bootstrapPayload(), new bytes[](0)),
            t.quoteBootstrapSigned(remote, address(safe), SALT, body, new bytes[](0))
        );
        uint256 before = address(st).balance;
        uint256 quote = st.quoteBootstrap(_bootstrapPayload(), new bytes[](0));
        _bootstrap();
        assertEq(before - address(st).balance, quote);
    }

    function test_quoteAndBootstrapRejectUnactivatedOrMismatchedAuthority() public {
        for (uint256 scenario = 0; scenario < 4; ++scenario) {
            _select(safe);
            SignedBootstrap memory candidate = abi.decode(_bootstrapBody(safe), (SignedBootstrap));
            bytes memory reason = abi.encodeWithSelector(ISignedTransmitter.BootstrapAuthorityMismatch.selector);
            if (scenario == 0) {
                guard.setSelection(address(safe), bytes32(0), bytes32(0));
                reason = abi.encodeWithSelector(ISignedTransmitter.NoSignedAuthority.selector, address(safe));
            } else if (scenario == 1) {
                candidate.updateHead = bytes32(uint256(2));
            } else if (scenario == 2) {
                AuthorityGraph memory changed = abi.decode(candidate.authority, (AuthorityGraph));
                changed.nodes[0].record.threshold = 3;
                candidate.authority = abi.encode(changed);
            } else {
                candidate.guard = address(0xBAD);
            }
            bytes memory payload = st.bootstrapPayload(Erc7930.encodeEvmChain(REMOTE_CHAIN_ID), abi.encode(candidate));
            vm.expectRevert(reason);
            st.quoteBootstrap(payload, new bytes[](0));
            SafeTxEvidence memory evidence = _delivery(
                safe, address(st), abi.encodeCall(ISignedTransmitter.bootstrap, (payload, new bytes[](0))), _quorum()
            );
            guard.stage(address(safe), evidence.signedSafeTx.safeTx, evidence.signedSafeTx.signatures);
            uint256 balance = address(st).balance;
            vm.expectRevert(reason);
            safe.exec(address(st), 0, evidence.signedSafeTx.safeTx.data);
            assertFalse(st.isBootstrapped(remote));
            assertEq(address(st).balance, balance);
            assertEq(mailbox.sentLength(), 0);
        }
    }

    /// @notice Call signed bootstrap without a guard-staged record.
    /// @dev Only a signed owner transaction stages one, so a call from the owner address alone
    ///      cannot bootstrap.
    function test_aBootstrapWithoutAStagedRecordReverts() public {
        bytes memory data = _bootstrapCall();
        vm.expectRevert(abi.encodeWithSelector(ICrossecuteGuard.NoLiveRecord.selector, address(safe)));
        safe.exec(address(st), 0, data);
    }

    /// @notice Have the owner's `execute` call `bootstrapSigned` with a graph the guard never
    ///         selected.
    /// @dev The transceiver sends any body its conduit passes, so `execute` must not reach it.
    function test_signedExecuteCannotCallTheTransceiver() public {
        SafeAuthorityRecord[] memory unselected = SafeAuthorityGraph.derive(address(safe));
        unselected[0].threshold = 1;
        bytes memory body = Records.bootstrap(address(guard), unselected, st.payloadForCalls(new Call[](0)));
        uint256 fee = t.quoteBootstrapSigned(remote, address(safe), SALT, body, new bytes[](0));
        Call[] memory calls = new Call[](1);
        calls[0] = Call(
            address(t),
            fee,
            abi.encodeCall(TransceiverBase.bootstrapSigned, (remote, address(safe), SALT, body, new bytes[](0)))
        );

        vm.prank(address(safe));
        vm.expectRevert(
            abi.encodeWithSelector(
                Executor.SelectorNotAllowed.selector, address(t), TransceiverBase.bootstrapSigned.selector
            )
        );
        st.execute(calls);
        assertEq(mailbox.sentLength(), 0);
        assertFalse(st.isAllowed(address(t), bytes4(0)));
    }

    /// @notice Run an ordinary call through signed `execute`, and read an unsigned conduit's
    ///         policy for its transceiver.
    function test_signedExecuteRunsOtherCallsAndUnsignedPolicyIsOpen() public {
        address payee = vm.addr(9);
        Call[] memory calls = new Call[](1);
        calls[0] = Call(payee, 1, "");
        vm.prank(address(safe));
        st.execute(calls);
        assertEq(payee.balance, 1);

        SignedTransmitter unsignedTx = SignedTransmitter(payable(t.createTransmitter(keccak256("unsigned"))));
        assertTrue(unsignedTx.isAllowed(address(t), TransceiverBase.bootstrap.selector));
    }

    /// @notice Bootstrap a chain that does not execute `Call[]`.
    /// @dev Signed receivers are created only on EVM destinations the home derives.
    function test_aSignedBootstrapToANonEvmChainReverts() public {
        bytes memory starknet = Erc7930.encodeChainId(Erc7930.CT_STARKNET, hex"534e5f4d41494e");
        bytes memory payload = st.bootstrapPayload(starknet, st.payloadForElements(new bytes[](1)));
        SafeTxEvidence memory evidence = _delivery(
            safe, address(st), abi.encodeCall(ISignedTransmitter.bootstrap, (payload, new bytes[](0))), _quorum()
        );
        guard.stage(address(safe), evidence.signedSafeTx.safeTx, evidence.signedSafeTx.signatures);
        vm.expectPartialRevert(ISignedTransmitter.SignedReceiverNotDerivable.selector);
        safe.exec(address(st), 0, evidence.signedSafeTx.safeTx.data);
    }

    /// @notice Try bootstrap as another caller and attempt to transfer signed ownership.
    /// @dev The fixed creation Safe must remain the only owner-authorized source caller.
    function test_onlyTheOwnerBootstrapsAndOwnershipIsFixed() public {
        bytes memory data = _bootstrapCall();
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, address(this)));
        (bool ok,) = address(st).call(data);
        assertTrue(ok, "expectRevert");

        vm.prank(address(safe));
        vm.expectRevert(ISignedTransmitter.OwnershipFixed.selector);
        st.transferOwnership(address(0x1));
    }

    /// @notice Try renouncing signed ownership, then bootstrap with the retained owner.
    /// @dev The ownership freeze must block permanent owner-only lockout and leave normal
    ///      operations usable.
    function test_signedOwnershipCannotBeRenounced() public {
        vm.prank(address(safe));
        vm.expectRevert(ISignedTransmitter.OwnershipFixed.selector);
        st.renounceOwnership();
        assertEq(st.owner(), address(safe));
        // Refusal leaves the fixed owner able to bootstrap normally.
        _bootstrap();
        assertTrue(st.isBootstrapped(remote));
    }

    /// @notice Renounce ownership of an unsigned-mode transmitter.
    /// @dev Signed-mode restrictions must not change the inherited unsigned ownership behavior.
    function test_unsignedOwnershipCanStillBeRenounced() public {
        SignedTransmitter unsignedTx = SignedTransmitter(payable(t.createTransmitter(keccak256("unsigned"))));
        assertFalse(unsignedTx.isSigned());
        unsignedTx.renounceOwnership();
        assertEq(unsignedTx.owner(), address(0));
    }

    /* ================================= standalone ================================ */

    /// @notice Sign and execute a standalone send to the selected recipient.
    /// @dev Tests can inspect the staged source evidence and the signed wire message.
    function _send(bytes memory recipient, bytes memory payload) internal returns (SafeTxEvidence memory evidence) {
        evidence = _delivery(
            safe,
            address(st),
            abi.encodeCall(IERC7786GatewaySource.sendMessage, (recipient, payload, new bytes[](0))),
            _quorum()
        );
    }

    /// @notice Encode an empty call batch as a nonempty payload.
    /// @dev This provides valid signed message data without unrelated destination-side effects.
    function _payload() internal pure returns (bytes memory) {
        Call[] memory c = new Call[](1);
        c[0] = Call(address(0xCAFE), 0, hex"01");
        return abi.encode(c);
    }

    /// @notice Inspect the standalone wire payload and compare the paid fee with the signed
    ///         quote.
    /// @dev Rebuilding transport data must preserve exact signed calldata and include all
    ///      priced evidence bytes.
    function test_aStandaloneSendWrapsTheExactSignedCallAndPaysItsQuote() public {
        _bootstrap();
        mailbox.setFeePerByte(10);
        SafeTxEvidence memory evidence = _send(_receiverHere(), _payload());
        uint256 quote = st.quoteMessageSigned(evidence);
        uint256 before = address(st).balance;
        address treasury = ext(address(t)).treasury();
        uint256 treasuryBefore = treasury.balance;
        _exec(safe, evidence);

        assertEq(_lastBody(), abi.encode(WIRE_STANDALONE, evidence));
        assertEq(before - address(st).balance, quote);
        uint256 providerFee = 10 * abi.encode(WIRE_STANDALONE, evidence).length;
        assertEq(quote, providerFee + providerFee / 10);
        assertEq(treasury.balance - treasuryBefore, providerFee / 10);
    }

    /// @notice Call the unsigned message quote on a signed transmitter.
    /// @dev A quote without signatures cannot price the signed wire payload and must direct
    ///      callers to the signed API.
    function test_theUnsignedMessageQuoteRefusesInSignedMode() public {
        bytes memory recipient = _receiverHere();
        vm.expectRevert(ISignedTransmitter.SignedQuoteRequired.selector);
        st.quoteMessage(recipient, _payload(), new bytes[](0));
        vm.expectRevert(ISignedTransmitter.SignedQuoteRequired.selector);
        st.quoteMessageBreakdown(recipient, _payload(), new bytes[](0));
    }

    /// @notice Send a signed message before its destination is bootstrapped.
    /// @dev Signature evidence must not bypass the conduit's reachability requirement.
    function test_aStandaloneSendToAnUnbootstrappedChainReverts() public {
        SafeTxEvidence memory evidence = _send(_receiverHere(), _payload());
        guard.stage(address(safe), evidence.signedSafeTx.safeTx, evidence.signedSafeTx.signatures);
        vm.expectRevert(abi.encodeWithSelector(TransmitterBase.NotBootstrapped.selector, remote));
        safe.exec(address(st), 0, evidence.signedSafeTx.safeTx.data);
    }

    /// @notice Stage a blob containing a `v = 1` signature entry and attempt to send.
    /// @dev Unsupported source-state-dependent evidence should be rejected before any provider
    ///      fee is spent.
    function test_anApprovedHashEntryRevertsBeforePaying() public {
        _bootstrap();
        SafeTxEvidence memory evidence = _send(_receiverHere(), _payload());
        evidence.signedSafeTx.signatures = abi.encodePacked(
            bytes32(uint256(uint160(vm.addr(1)))), bytes32(0), uint8(1), SafeSigs.blob(SafeSigs.one(SafeSigs.eoa(2)), 0)
        );
        guard.stage(address(safe), evidence.signedSafeTx.safeTx, evidence.signedSafeTx.signatures);
        uint256 sent = mailbox.sentLength();
        vm.expectRevert(abi.encodeWithSelector(SafeSignaturesUtils.ApprovedHashUnsupported.selector, address(safe)));
        safe.exec(address(st), 0, evidence.signedSafeTx.safeTx.data);
        assertEq(mailbox.sentLength(), sent);
    }

    /* ============================ registration and relay ========================= */

    /// @notice Build an execution leaf with the selected nonce and delivery attributes.
    /// @dev Relay tests need explicit control over both receiver ordering and provider options
    ///      bound into the proof.
    function _execLeaf(uint256 nonce, bytes[] memory attributes) internal view returns (ExecutionLeaf memory l) {
        l.destination = _receiverHere();
        l.nonce = nonce;
        l.validAfter = block.timestamp;
        l.deadline = block.timestamp + 1 days;
        l.calls = _payload();
        l.attributes = attributes;
    }

    /// @notice Build a two-leaf root and its sibling proofs.
    /// @dev Tests can compare distinct leaf relays under one owner-authorized registration.
    function _tree(ExecutionLeaf memory a, ExecutionLeaf memory b)
        internal
        pure
        returns (bytes32 root, bytes32[] memory pa, bytes32[] memory pb)
    {
        bytes32[] memory hashes = new bytes32[](2);
        (hashes[0], hashes[1]) = (DispatchLeaves.hash(a), DispatchLeaves.hash(b));
        return (MerkleBuilder.root(hashes), MerkleBuilder.proof(hashes, 0), MerkleBuilder.proof(hashes, 1));
    }

    /// @notice Sign and execute root registration through the fixture Safe.
    /// @dev Relay tests need both source registration state and the signed evidence that each
    ///      relay must supply.
    function _register(bytes32 root) internal returns (SafeTxEvidence memory evidence) {
        guard.publish(root);
        evidence = _delivery(safe, address(st), abi.encodeCall(ISignedTransmitter.registerRoot, (root)), _quorum());
        safe.exec(address(st), 0, evidence.signedSafeTx.safeTx.data);
    }

    /// @notice Try registration without owner authority, without guard publication and after
    ///         prior registration.
    /// @dev Every root, including zero, must pass the same explicit source authorization and
    ///      uniqueness checks.
    function test_rootRegistrationIsOwnerOnlyPublishedOnlyAndOnce() public {
        vm.prank(address(safe));
        vm.expectRevert(abi.encodeWithSelector(ISignedTransmitter.RootNotPublished.selector, bytes32(0)));
        st.registerRoot(bytes32(0));

        guard.publish(bytes32(0));
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, address(this)));
        st.registerRoot(bytes32(0));

        vm.prank(address(safe));
        st.registerRoot(bytes32(0));
        assertTrue(st.isRootRegistered(bytes32(0)));
        vm.prank(address(safe));
        vm.expectRevert(abi.encodeWithSelector(ISignedTransmitter.RootAlreadyRegistered.selector, bytes32(0)));
        st.registerRoot(bytes32(0));
    }

    /// @notice Supply root registration evidence with nonzero signed transaction value.
    /// @dev Quotes and relays must reject a call that cannot execute against the source's
    ///      nonpayable registration API.
    function test_aValueBearingRegistrationCannotBeQuotedOrRelayed() public {
        _bootstrap();
        ExecutionLeaf memory leaf = _execLeaf(0, new bytes[](0));
        SafeTxEvidence memory evidence = _register(DispatchLeaves.hash(leaf));
        // registerRoot is nonpayable even when called by the owner.
        vm.deal(address(safe), 1);
        vm.expectRevert();
        safe.exec(address(st), 1, evidence.signedSafeTx.safeTx.data);
        evidence.signedSafeTx.safeTx.value = 1;
        evidence.signedSafeTx.signatures = SafeSigs.blob(
            _quorum(), SafeHashes.transactionHash(evidence.signedSafeTx.safeTx, address(safe), block.chainid)
        );
        vm.expectRevert(abi.encodeWithSelector(SignedDispatchCalls.NonzeroRegistrationValue.selector, 1));
        st.quoteLeaf(evidence, leaf, new bytes32[](0));
        vm.expectRevert(abi.encodeWithSelector(SignedDispatchCalls.NonzeroRegistrationValue.selector, 1));
        st.relayLeaf(evidence, leaf, new bytes32[](0));
        assertFalse(st.isLeafRelayed(DispatchLeaves.hash(leaf)));
    }

    /// @notice Relay leaves from an ordinary caller and inspect fees, refunds, balance and used
    ///         marks.
    /// @dev Permissionless sending must preserve conduit funds and prevent a second source
    ///      relay of the same leaf.
    function test_anyoneRelaysEachLeafOncePayingTheQuoteWithTheExcessRefunded() public {
        _bootstrap();
        mailbox.setFee(0.01 ether);
        ExecutionLeaf memory a = _execLeaf(0, new bytes[](0));
        ExecutionLeaf memory b = _execLeaf(1, new bytes[](0));
        (bytes32 root, bytes32[] memory pa, bytes32[] memory pb) = _tree(a, b);
        SafeTxEvidence memory registrationEvidence = _register(root);

        uint256 quote = st.quoteLeaf(registrationEvidence, a, pa);
        uint256 conduitBefore = address(st).balance;
        address relayer = address(0xF00);
        vm.deal(relayer, 1 ether);

        vm.prank(relayer);
        vm.expectRevert(abi.encodeWithSelector(ISignedTransmitter.InsufficientPayment.selector, quote, quote - 1));
        st.relayLeaf{value: quote - 1}(registrationEvidence, a, pa);

        vm.prank(relayer);
        st.relayLeaf{value: quote + 0.5 ether}(registrationEvidence, a, pa);
        assertEq(relayer.balance, 1 ether - quote);
        assertEq(address(st).balance, conduitBefore);
        assertEq(_lastBody(), abi.encode(WIRE_MERKLE, registrationEvidence, a, pa));
        assertTrue(st.isLeafRelayed(DispatchLeaves.hash(a)));

        vm.prank(relayer);
        vm.expectRevert(abi.encodeWithSelector(ISignedTransmitter.LeafAlreadyRelayed.selector, DispatchLeaves.hash(a)));
        st.relayLeaf{value: quote}(registrationEvidence, a, pa);

        vm.prank(relayer);
        st.relayLeaf{value: quote}(registrationEvidence, b, pb);
    }

    /// @notice Price and send a relay with the payer as the provider refund recipient.
    /// @dev A recipient-sensitive fee catches mismatched quote metadata; a delayed refund
    ///      demonstrates that no relay bookkeeping is needed after the send returns.
    function test_providerRefundsBelongToTheRelayerAndQuotesUseItsMetadata() public {
        _bootstrap();
        ExecutionLeaf memory leaf = _execLeaf(0, new bytes[](0));
        SafeTxEvidence memory evidence = _register(DispatchLeaves.hash(leaf));
        address relayer = address(0xF00);
        mailbox.setFee(100);
        mailbox.setRefundSurcharge(relayer, 23);
        mailbox.setRefundSurcharge(address(st), 999);
        vm.deal(relayer, 1000);
        vm.prank(relayer);
        uint256 fee = st.quoteLeaf(evidence, leaf, new bytes32[](0));
        assertEq(fee, 123);
        uint256 balanceBefore = address(st).balance;
        vm.prank(relayer);
        st.relayLeaf{value: fee + 10}(evidence, leaf, new bytes32[](0));
        assertEq(mailbox.sent(mailbox.sentLength() - 1).refundTo, relayer);
        assertEq(relayer.balance, 1000 - fee);
        mailbox.refundLater(mailbox.sentLength() - 1, 20);
        assertEq(relayer.balance, 1000 - fee + 20);
        assertEq(address(st).balance, balanceBefore);
    }

    /// @notice Retain the relay lock while a provider refunds the payer directly.
    /// @dev The callback must not reuse the leaf or change prefunded conduit balance.
    function test_directProviderRefundCannotReenterRelay() public {
        _bootstrap();
        mailbox.setFee(100);
        mailbox.setSynchronousRebate(20);
        ExecutionLeaf memory leaf = _execLeaf(0, new bytes[](0));
        SafeTxEvidence memory e = _register(DispatchLeaves.hash(leaf));
        ReenterRefund relayer = new ReenterRefund();
        uint256 balanceBefore = address(st).balance;
        relayer.relay{value: 100}(address(st), abi.encodeCall(st.relayLeaf, (e, leaf, new bytes32[](0))));
        assertTrue(relayer.blocked());
        assertEq(address(relayer).balance, 20);
        assertEq(address(st).balance, balanceBefore);
        assertTrue(st.isLeafRelayed(DispatchLeaves.hash(leaf)));
    }

    /// @notice Try invalid registration signatures, missing registration and altered delivery
    ///         attributes.
    /// @dev A leaf relay needs all three independent checks: valid live authority, local root
    ///      state and exact proof-bound content.
    function test_aRelayIsRefusedForBadEvidenceAnUnregisteredRootOrChangedAttributes() public {
        _bootstrap();
        ExecutionLeaf memory a = _execLeaf(0, new bytes[](0));
        ExecutionLeaf memory b = _execLeaf(1, new bytes[](0));
        (bytes32 root, bytes32[] memory pa,) = _tree(a, b);

        SafeTxEvidence memory unregisteredEvidence =
            _delivery(safe, address(st), abi.encodeCall(ISignedTransmitter.registerRoot, (root)), _quorum());
        vm.expectRevert(abi.encodeWithSelector(ISignedTransmitter.RootNotRegistered.selector, root));
        st.relayLeaf{value: 1 ether}(unregisteredEvidence, a, pa);

        SafeTxEvidence memory registrationEvidence = _register(root);
        ExecutionLeaf memory reattributed = _execLeaf(0, new bytes[](1));
        vm.expectRevert(DispatchLeaves.InvalidProof.selector);
        st.relayLeaf{value: 1 ether}(registrationEvidence, reattributed, pa);

        safe.setSignaturesFail(true);
        vm.expectRevert(StubSafe.BadSignatures.selector);
        st.relayLeaf{value: 1 ether}(registrationEvidence, a, pa);
        safe.setSignaturesFail(false);

        SafeTxEvidence memory messageEvidence = _send(_receiverHere(), _payload());
        vm.expectRevert();
        st.relayLeaf{value: 1 ether}(messageEvidence, a, pa);
    }

    /// @notice Relay from a refund-rejecting contract with excess payment.
    /// @dev Refund failure must roll back the send and used-leaf mark rather than consume
    ///      authorization or strand a partial relay.
    function test_aRejectedRefundRevertsTheRelayAndItsMark() public {
        _bootstrap();
        ExecutionLeaf memory a = _execLeaf(0, new bytes[](0));
        ExecutionLeaf memory b = _execLeaf(1, new bytes[](0));
        (bytes32 root, bytes32[] memory pa,) = _tree(a, b);
        SafeTxEvidence memory registrationEvidence = _register(root);
        RefuseEth refuser = new RefuseEth();
        vm.deal(address(this), 1 ether);
        vm.expectRevert(ISignedTransmitter.RefundFailed.selector);
        refuser.relay{value: 0.5 ether}(st, registrationEvidence, a, pa);
        assertFalse(st.isLeafRelayed(DispatchLeaves.hash(a)));
    }

    /* ================================ nested evidence ============================= */

    /// @notice Send with an empty child signature payload backed by guard-cached approval
    ///         evidence, after bootstrapping a parent with a nested Safe owner.
    /// @dev The bootstrap carries both records; the standalone wire carries the child
    ///      authorization the receiver cannot read from source storage, and missing evidence
    ///      fails before payment.
    function test_anEmptyNestedSignatureCarriesTheChildsCachedApproval() public {
        StubSafe child = _safe(_addrs(vm.addr(4), vm.addr(5), vm.addr(6)), 1);
        address[] memory owners = new address[](2);
        (owners[0], owners[1]) = (address(child), vm.addr(1));
        StubSafe parent = new StubSafe();
        parent.setOwners(owners, 2);
        parent.setGuard(address(guard));
        _select(parent);
        vm.prank(address(parent));
        SignedTransmitter nested = SignedTransmitter(payable(t.createTransmitter(SALT)));
        vm.deal(address(nested), 1 ether);

        bytes memory bootstrapCall = abi.encodeCall(
            ISignedTransmitter.bootstrap,
            (nested.bootstrapPayload(Erc7930.encodeEvmChain(REMOTE_CHAIN_ID), _bootstrapBody(parent)), new bytes[](0))
        );
        guard.stage(address(parent), _safeTx(parent, address(nested), bootstrapCall), "");
        parent.exec(address(nested), 0, bootstrapCall);
        (,,, bytes memory body) = this.decodeSigned(_lastBody());
        {
            SignedBootstrap memory bootstrap = abi.decode(body, (SignedBootstrap));
            AuthorityGraph memory authority = abi.decode(bootstrap.authority, (AuthorityGraph));
            assertEq(authority.nodes.length, 2);
            assertEq(authority.nodes[1].record.safe, address(child));
        }

        bytes memory recipient =
            Erc7930.encodeEvm(REMOTE_CHAIN_ID, address(bytes20(t.predictReceiver(remote, address(parent), SALT))));
        SafeTxEvidence memory evidence;
        evidence.signedSafeTx.safeTx = _safeTx(
            parent,
            address(nested),
            abi.encodeCall(IERC7786GatewaySource.sendMessage, (recipient, _payload(), new bytes[](0)))
        );
        bytes32 h = SafeHashes.transactionHash(evidence.signedSafeTx.safeTx, address(parent), block.chainid);
        evidence.signedSafeTx.signatures =
            SafeSigs.blob(SafeSigs.two(SafeSigs.nested(address(child), ""), SafeSigs.eoa(1)), h);

        guard.stage(address(parent), evidence.signedSafeTx.safeTx, evidence.signedSafeTx.signatures);
        vm.expectRevert(
            abi.encodeWithSelector(
                ICrossecuteGuard.NestedSafeApprovalNotFound.selector,
                address(child),
                SafeSignaturesUtils.nestedHash(h, address(child), block.chainid)
            )
        );
        parent.exec(address(nested), 0, evidence.signedSafeTx.safeTx.data);

        NestedSafeApproval memory nestedApproval =
            SafeSigs.approval(address(child), h, block.chainid, SafeSigs.one(SafeSigs.eoa(5)), address(0x5161));
        guard.cacheApproval(address(child), nestedApproval.messageHash, nestedApproval.approval);
        guard.stage(address(parent), evidence.signedSafeTx.safeTx, evidence.signedSafeTx.signatures);
        parent.exec(address(nested), 0, evidence.signedSafeTx.safeTx.data);

        (, SafeTxEvidence memory sent) = abi.decode(_lastBody(), (uint256, SafeTxEvidence));
        assertEq(sent.nestedApprovals.length, 1);
        assertEq(sent.nestedApprovals[0].childSafe, address(child));
        assertEq(sent.nestedApprovals[0].messageHash, nestedApproval.messageHash);
        assertEq(sent.nestedApprovals[0].approval.signatures, nestedApproval.approval.signatures);
    }
}
