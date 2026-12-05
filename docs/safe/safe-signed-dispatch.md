# Safe-signed dispatch

How a signature-enabled transmitter sends a standalone Safe-signed dispatch or relays a leaf
from a registered Merkle root, and how a receiver verifies and executes it. Tracked in
[issue #108](https://github.com/crossecute/protocol/issues/108). The source guard is
[#107](https://github.com/crossecute/protocol/issues/107) (implemented in
[PR #117](https://github.com/crossecute/protocol/pull/117)); authority changes are
[#109](https://github.com/crossecute/protocol/issues/109).

**Status.** Implemented under
[`contracts/evm/src/messaging/signed/`](../../contracts/evm/src/messaging/signed/); see
[Implementation](#implementation) for where each part lives and what it leaves out. Gas/payload measurements and real Safe 1.5.0/guard/conduit integration tests are recorded in
[safe-signed-dispatch-measurements.md](../benchmarks/safe-signed-dispatch-measurements.md), completing #134.
The inherited delivery-gas defaults are unsuitable for general signed delivery: use explicit
provider gas attributes derived from an exact destination simulation. This file describes
application dispatch; the [authority design](safe-authority-updates.md) owns bootstrap
selection and linked authority updates. Root registration stores no signatures.

**Labels.** D items record decisions, C items record resolved design conflicts, Q items
describe protocol details, and O items record operational notes and remaining work. IDs
(D3, C2, Q4.6, R10) remain stable for discussion. Outstanding tooling and deployment
work is identified explicitly.

## Signed chain roles

A signed home runs the owner's Safe 1.5.0, its canonical Safe helpers and the release
`CrossecuteGuard`. It must support EIP-1153. Use the [installation preflight](../../contracts/safe-guard/README.md#prepare-a-signed-home-safe)
to prepare the Safe, then activate its authority before bootstrapping a receiver. The source
guard and its archive launch on Ethereum only. A Safe on another chain needs the guard installed
there and its own `archive sync` config before it uses signed mode.

A signed destination verifies against the authority recorded by its receiver. Receiver
verification uses the source guard and MultiSendCallOnly addresses as immutable pins. The
deployment scripts check that the pins are the release addresses in `safe-guard.toml`, the same
on every chain. They require no guard code on the destination chain, since the guard has code
only where a Safe signs.

The [Fraxtal check](https://github.com/crossecute/protocol/issues/169) found no canonical
Safe 1.5.0 release at the pinned addresses. The guard cannot deploy there, and a Fraxtal Safe
cannot serve as a signed home, until those contracts exist. Receivers on Fraxtal pin the same
release addresses without guard code on Fraxtal and can verify signed operations from a
supported home, subject to provider route validation.

## Authority-update integration (#109)

`SignedReceiver` inherits the
[receiver authority wrapper](../../contracts/evm/src/messaging/authority/ReceiverAuthorityTemplate.sol).
The [authority design](safe-authority-updates.md) defines how bootstrap selects each
receiver's graph and head and how direct and provider-delivered updates advance them.

## Decisions

Envelope and routing:

- **D1.** A standalone Safe transaction signs `sendMessage(bytes,bytes,bytes[])` calldata
  for one destination. The recipient, application payload and attributes use the same
  encoding in both modes. The transmitter consumes the guard-staged authorization and
  sends in the same source transaction, wrapping the exact calldata with Safe context,
  signatures and any nested approval evidence. The standalone message has no Merkle root,
  leaf or proof.
- **D2.** The owner Safe can register any `bytes32` root. The transmitter records the root as
  registered and stores no signatures: the signed registration is in the source guard's
  `RootRegistrationPublished` event, and each relay or direct submission supplies it. Registration
  needs no leaf data. A zero root can be registered once. Registering an existing root reverts
  with `RootAlreadyRegistered(bytes32 root)`.
- **D3.** The signed Safe `to` must equal the receiver's configured source transmitter.
- **D4.** A locked receiver deployment uses fixed, distinct standalone and Merkle envelope
  formats. The receiver checks the signed selector for the path being executed.
- **D5.** Anyone can call `relayLeaf` with the signed registration of a registered root, one
  execution leaf and its proof. Each leaf commits to its provider attributes, including any
  LayerZero execution options. The transmitter checks that the registration is
  `registerRoot(root)` addressed to itself, verifies its signatures against the Safe's live
  authority with Safe 1.5.0's `checkSignatures`, verifies membership and the route, then quotes
  and sends one message using those attributes, with the registration, leaf and proof.
  The relayer pays the full provider fee from `msg.value` and receives any excess.
  A successful relay preserves the transmitter's pre-call native balance.
  The receiver reconstructs the signed root registration, verifies the Safe quorum and
  proof, and checks that the decoded leaf names this chain and receiver before executing it.

Only the signed target can consume the guard's staged record, once. The guard clears it in
the Safe post-hook. A batch of standalone sends uses separately signed, top-level Safe
executions. A signed MultiSend or module call does not stage its inner calls.

Trees and leaves:

- **D6.** One registered root can cover multiple destinations and multiple local nonces on
  the same receiver. Each `relayLeaf` call sends one leaf to one destination. A leaf can
  contain an ordered batch of calls that executes atomically on that destination.
- **D7.** The transmitter tracks used state by the full leaf hash, including attributes,
  across all roots. It marks the hash before calling the provider and rolls it back if
  the send reverts. The Safe can register a new root with changed attributes for the same
  batch. The new leaf can be sent independently of the first delivery's outcome, which
  the transmitter does not track. Direct execution writes only receiver state.
- **D8.** Each Merkle leaf commits to its receiver's local nonce. The Safe nonce stays in the
  signed transaction context. A standalone send has the same application payload as the
  unsigned path and uses the Safe digest as its replay identity.

Verification and replay:

- **D9.** Every dispatch verifies before changing state, including a commit-only message.
  For each format, provider delivery and direct submission share the verifier and replay
  state. Provider delivery also requires an enabled gateway and authenticated origin and
  sender matching the configured source chain and transmitter. Direct submission uses
  the signed Safe domain and target without provider metadata. In signed mode, a bare
  call from the local address matching `sourceTransmitter` grants no authority to
  `execute`, `commit`, `cancel`, or `revokeGateway`. Protected self-calls must run
  within verified signed execution or bootstrap setup calls, or through `finalize` of a
  commitment established by signed authorization. Existing
  function-specific checks still apply.
- **D10.** Each receiver starts Merkle execution at `nextNonce = 0` and requires `leaf.localNonce == nextNonce` for a
  new execution. It records the execution ID, which excludes delivery attributes, and
  advances before external calls. It rejects overflow and rolls both writes back if
  execution reverts.
- **D11.** After authenticating the root and full leaf, a receiver that already executed
  the same execution ID returns silently without an event, calls or nonce advance. This
  applies across direct and provider delivery, roots and attribute changes. A different
  execution ID at a consumed nonce reverts. Standalone duplicates retain
  `DuplicateMessage()`.
- **D12.** A replacement leaf at the current nonce may carry revised calls or an empty batch.
  If the original leaf is still valid, either may consume the nonce first.
- **D13.** A verified standalone signed message or Merkle leaf can self-call
  `commit(bytes32)`, `cancel(bytes32)`, or `revokeGateway(address)` with the same
  effects as in unsigned mode. Verify Safe authorization before executing any of these
  calls. A commit-only leaf consumes its nonce when the commitment is recorded.
  `finalize` consumes the commitment later without touching the nonce. A revoked
  gateway cannot deliver provider messages. Direct submission remains available.
- **D14.** A new Merkle execution requires `validAfter <= deadline` and
  `validAfter <= block.timestamp <= deadline` on destination time, inclusive. An invalid
  window consumes nothing. An authenticated repeat of an executed batch succeeds silently
  even after the deadline.

Authority:

- **D15.** One receiver is bound to one parent Safe and source chain. The receiver stores the
  owner and Safe composition, including nested Safes with thresholds preserved; nested Safes
  are required in the first release and must be Safe 1.5.0.
- **D16.** Nested signatures, including cached direct-approval evidence, verify against the
  child's current receiver-stored composition. Only children used to reach the parent's quorum
  are traversed.
- **D17.** Empty nested payloads count only with independently verified signed direct-approval
  evidence. The receiver does not check the signing library's address or code hash. `v = 1`
  is rejected at every level. `v = 27/28` and `v = 31/32` are supported, including mixed sets.
- **D18.** Bootstrap seeds the source guard's selected graph and update head. Under #109,
  a receiver advances them only through authenticated linked updates. The transmitter still
  accepts sends and root registrations authorized by the live Safe. A delivery that fails
  the receiver's selected quorum reverts without consuming receiver state; it can be retried
  after the receiver applies the required update. A child rotation does not change its
  parent's selected snapshot without the parent's adoption.
- **D19.** Standalone sends and Merkle leaves can execute directly at the destination.
  A direct Merkle submission supplies the signed root registration, leaf and proof. The
  receiver authenticates it locally using the same rules as a provider delivery. Direct
  execution requires neither a source registration receipt nor a source used record.
- **D20.** One transmitter and one receiver implementation per provider support both modes.
  At creation, the transceiver discovers the owner's installed transaction guard and probes
  `supportsInterface(type(ICrossecuteGuard).interfaceId)`. An affirmative response selects
  signed mode. An absent guard, unsupported interface or failed discovery selects unsigned mode.
  The deployment records its mode. A signed transmitter still consumes a fresh staged record
  from the current compatible guard on every signed owner operation and reverts if that record
  is unavailable. Installing or removing a guard later does not change an existing conduit.
- **D21.** The destination transceiver uses `BOOTSTRAP` or `SIGNED_BOOTSTRAP` to select
  the bootstrap path. The source transceiver sends each kind only for a conduit in the
  matching mode (Q4.7). The receiver persists the mode before executing setup calls. A receiver in signed mode requires signed authorization for every
  dispatch.
- **D22.** Signed bootstrap trusts the configured provider and the source transceiver to pass
  the Safe's selected authority head and graph. The destination stores them without checking a
  signature, since signatures cannot prove the owners who did not sign, owner kinds or
  thresholds (#148). The source admits only a signed owner transaction, by consuming the
  guard's staged record, so a bootstrap needs its source transaction to execute. `bootstrap`
  is the only path that sends one: a signed transmitter's `execute` cannot call its
  transceiver, and a `layerzero-oft` transmitter's cannot call its OFT's `send`. Owners
  confirm a receiver's `authorityRecords()` before relying on it. Receiver creation and setup
  are atomic.
- **D23.** The Safe is responsible for choosing provider execution attributes appropriate
  to each leaf. The transmitter verifies and uses the approved attributes and records
  provider acceptance. Only the receiver records execution. #108 adds no separate
  signed minimum-gas field or receiver gas-floor check (O7).

## Resolved design conflicts

- **C1. Duplicate acknowledgment after an authority change.** A duplicate still requires
  the receiver's applied authority. #109 owns duplicate and retry behavior across applied
  updates.
- **C2. #109 fields in the bootstrap snapshot.** #109 owns the fields and rules for
  later explicit Safe-scoped graph replacement, without authority counters.
- **C3.** #109 uses the selected graph for fresh verification and explicitly enforced
  transaction replay state, not an authority counter. Exact graph/cache context and
  linked predecessor rules are in its verification plan.
- **C4. One transmitter per signed root registration.** The signed Safe transaction
  binds the root to its target transmitter (D3). Leaves may target different destinations
  served by that transmitter. Using another provider's transmitter requires a separate
  signed registration.
- **C5. Source-side policy does not gate destination effects.** Accepted. Under D19, valid
  Safe authorization is sufficient for dispatch execution even if the source transaction has
  yet to execute. A bootstrap needs source execution (D22). Source guard policy and delays
  apply to source execution.
- **C6. Destination execution after signing.** Before each signer signs, proposal tooling
  must show a notice and require acknowledgment to continue. Once the signed bundle meets
  the destination quorum, anyone with the complete evidence can submit it directly without
  waiting for source execution, subject to the destination's execution checks. Canceling
  the source Safe transaction at the same nonce does not invalidate the signed bundle or
  undo a root registration that already executed.

## Protocol details

### Q1. Signed calldata and delivery envelope

[`SignedDispatchTypes.sol`](../../contracts/evm/src/messaging/signed/types/SignedDispatchTypes.sol) declares a
shared `SafeTxEvidence` containing a
[`SignedSafeTx`](../../contracts/safe-guard/src/ICrossecuteGuard.sol) in `signedSafeTx`
(the exact `SafeTx` and its signatures), and nested approval evidence. For a standalone
delivery, decode the recipient and application payload from the signed `sendMessage`
calldata. For a Merkle delivery, decode the root from the signed `registerRoot` calldata
and use the separately supplied leaf and proof.

- **Q1.1** Use the configured source Safe and chain ID for the EIP-712 domain. Check the
  signed target and require `operation == CALL` and zero `safeTxGas` and `gasPrice`.
- **Q1.2** Carry all SafeTx fields in Safe 1.5.0 EIP-712 order. Restore `safeTx.data` from
  `msg.data` after consuming the staged record.
- **Q1.3** Check the signed selector before decoding. Hash exact calldata and test parity
  with Safe 1.5.0 `getTransactionHash`.
- **Q1.4** Verify the Safe signature over the exact signed calldata. Check the expected
  selector and use the source call's decoding and validation rules. Accept calldata that
  passes those checks without requiring it to match a canonical re-encoding.
- **Q1.5** The standalone quote and send use the signed `recipient`. The Merkle quote and
  relay use the leaf destination. Each pair prices the same final wire bytes.
- **Q1.6** For an owner transaction calling `registerRoot(bytes32)`, the guard reverts unless
  it previously recorded the root through Q8.4, emits the signed registration, and stages
  nothing. Reject that selector on the
  module path. The transmitter checks publication on the current guard too and records only
  the root, so a relayer supplies the signed registration along with the leaf and proof.
- **Q1.7** Direct Merkle submission can execute a leaf when the provider is unavailable.
  It leaves the transmitter's used state unchanged. A later provider delivery of that
  leaf follows D11.
- **Q1.8** The leaf supplies the exact attributes for both quote and send. The relayer
  funds the full fee in that call. Record `balanceBefore = address(this).balance - msg.value`
  at entry. Require `msg.value >= fee` and send only the quoted fee to the provider. Where the
  adapter takes a provider refund address, use the relayer. Refund `msg.value - fee` and
  any synchronous provider refund returned to the transmitter to the relayer. Require
  `address(this).balance == balanceBefore` after settlement. Protect settlement against reentrancy. A failed refund or balance mismatch
  reverts the relay, including the used mark. Direct submission proves membership using
  the full leaf and executes without applying its provider attributes.
- **Q1.9** Provider envelope costs, including nested evidence, and provider-limit checks are
  recorded in [the measurements](../benchmarks/safe-signed-dispatch-measurements.md). Leaf data, proofs and attributes are variable length because the
  number of calls, tree depth and provider options vary.
- **Q1.10** A repeat `registerRoot` reverts with `RootAlreadyRegistered(root)`, including
  when the Safe signs it at a new nonce. The original registration and used-leaf records
  stay intact. New leaf attributes require a new root.

### Q2. Leaf and tree encoding

What fields and byte encoding define an execution leaf? How does it commit to the ordered
calls with the existing EVM `Call[]` codec, and how are leaves and internal nodes hashed? Specify proof ordering and the single-leaf tree.

Frame the leaf with
`abi.encode(destination, localNonce, validAfter, deadline, callPayload, attributes)`.
The leaf hash is the double Keccak-256 of those bytes. The execution ID is the double
Keccak-256 of the same fields through `callPayload`. Double hashing means hashing the
32-byte digest again. The destination and call payload are `bytes`, the nonce and timestamps
are `uint256`, and the attributes are `bytes[]`. An empty attribute array adds 64 ABI bytes
for the offset and length. Each entry adds an offset, a length and its padded bytes.
EVM call payloads retain `abi.encode(Call[])`. Internal nodes hash sorted sibling pairs.
Carry an unpaired hash to the next level unchanged.

Cases:

- **Q2.1** #109 owns authority selection and replay checks for root registration,
  without a separate authority counter. Reapproving identical
  fields preserves both hashes. Changing only the attributes changes the leaf hash and
  preserves the execution ID.
- **Q2.2** An empty replacement leaf carries the normal encoding of an empty `Call[]`.
- **Q2.3** The leaf hash includes the exact encoded call payload bytes. A call to `commit`
  still takes the existing commitment hash for the batch to be finalized later.
- **Q2.4** The destination is ERC-7930 bytes: `Erc7930.parseStrict`, eip155 only, a 20-byte
  address. The full destination bytes are included in the leaf encoding.
- **Q2.5** The signed `registerRoot` selector identifies Merkle execution. #109 owns
  separation of management authorizations. A locked receiver uses its deployed format.
- **Q2.6** Double hashing keeps a 64-byte internal node from decoding as a leaf.
- **Q2.7** Sorted pairs carry no index; duplicate leaves are harmless.
- **Q2.8** A single-leaf tree has the leaf node as its root and an empty proof.
- **Q2.9** Proof verification has no separate length cap (Q7).
- **Q2.10** D13 preserves `commit`, `cancel`, and `revokeGateway` self-calls after
  authorization. A self-call to #109's update entry point would combine update and
  execute and must be blocked. The dispatch entry points use the reentrancy lock.
- **Q2.11** Two leaves for the same receiver and nonce in one tree are both signed; the first
  delivered wins. The outstanding Q8.1 builder must refuse to produce that conflict.
- **Q2.12** A nonce gap inside one tree is allowed; another tree fills it.

### Q3. Owner graph

How are EOA owners, nested Safes, thresholds and shared child references canonically encoded?
Are owner kinds explicit, how are owners and nodes ordered, and what does the receiver store?

Each Safe address has one record. Nested owner entries reference that record by source
Safe address.

Cases:

- **Q3.1** Owner kind is a `uint8`: `0` for EOA and `1` for nested Safe. Reject a
  nested owner if its record is missing.
- **Q3.2** Preserve each Safe's `getOwners()` order. Signature verification separately
  requires ascending signer addresses.
- **Q3.3** Canonical traversal starts at the root, follows owner order depth first,
  emits each Safe record on first visit and rejects cycles. Live derivation and selected
  authority validation share that traversal.
- **Q3.4** Bootstrap carries the guard's selected head and graph. Each receiver applies later
  linked updates independently through submitAuthority; there is no authority counter.
- **Q3.5** Reject invalid thresholds, zero and sentinel owners, duplicate owners, duplicate
  or unreachable records, and inconsistent owner kinds.
- **Q3.6** Classify empty code and the EIP-7702 delegation indicator as EOA. For other
  owner addresses, require valid Safe owner and threshold data.
- **Q3.7** The authority hash is `AuthorityUpdateEncoding.graphHash(sourceChainId, graph)`,
  covering the canonical record hashes and selected child positions. No conduit address
  commits to it (Q4.7).
- **Q3.8** The root node is the transmitter's owner Safe.
- **Q3.9** ReceiverAuthority stores content-addressed records and graph entries, selected
  separately by each receiver. SafeQuorum reads that selected graph for fresh dispatch.
  A child mutation alone cannot alter a parent's graph. The SignedReceiver ERC-7201
  namespace stores the source identity and replay state. ReceiverAuthority uses its
  own ERC-7201 namespace (see [R8.2](../providers/provider-spec.md#r8-storage-and-address-parity)).
- **Q3.10** Transmitter creation derives live owners to fail early for a graph that cannot
  derive, in every binding: the registry transceivers and `LzOftConduitFactory` both call
  `SafeViewer.signedAuthority`, so one owner is accepted or refused alike. Bootstrap instead takes a supplied selected graph and checks its hash and head
  against the guard. It never refreshes nested snapshots from live owners.

### Q4. Authenticated receiver bootstrap

Signed bootstrap uses the configured authenticated provider path. The Safe signs
`bootstrap(bytes,bytes[])` with `bootstrapPayload(destinationChainIdentifier,
abi.encode(SignedBootstrap))`; the guard stages it and the transmitter consumes the record, so only
a signed owner transaction can bootstrap (Q4.4). The body carries the guard, selected head,
encoded selected graph and setup calls, which the destination takes on the provider's authentication
(D22).

- **Q4.1** Verify the signed source transmitter address with the shared derivation and the
  registered source deployment inputs (Q4.7).
- **Q4.2** The EIP-155 source chain ID in the Safe domain must match the authenticated
  origin and source chain key.
- **Q4.3** The signed envelope carries
  `(SIGNED_BOOTSTRAP, owner, userSalt, sourceTransmitter, body)`, with
  `body = abi.encode(SignedBootstrap(guard, updateHead, abi.encode(graph), setupCalls))`.
  Setup calls are `abi.encode(Call[])`. Quote and send require the guard, head and graph
  hash to match the installed guard's current selection. The transmitter retains its
  creation-time user salt. Destination initialization checks the guard pin, source
  transmitter binding and canonical graph, requires its root to be owner, seeds the
  selection and runs setup atomically. It checks no Safe signature (D22). Failed sends
  revert the source transaction.
- **Q4.4** The guard stages the `bootstrap(bytes,bytes[])` selector for owner transactions
  and rejects it in the installed module guard
  ([#133](https://github.com/crossecute/protocol/pull/133)), so signed bootstrap consumes its
  record as `sendMessage` does.
- **Q4.5** An initialized receiver can accept direct signed application dispatch before the source
  receives a readiness report. A second delivery for an existing receiver reverts.
- **Q4.6** Bootstrap carries no historical authority updates. Initialized receivers apply
  later updates in sequence under #109.
- **Q4.7** Signed and unsigned conduits share one outer CREATE2 salt preimage.

  ```solidity
  conduitSalt = keccak256(abi.encode(owner, userSalt, homeChainKey));
  ```

  A transmitter's receivers sit at its address wherever both transceivers share a deployer.
  The source transceiver sends a `SIGNED_BOOTSTRAP` envelope only for a conduit in signed
  mode and a `BOOTSTRAP` envelope only for one in unsigned mode, so the envelope kind carries
  the mode. Use the authenticated home chain key and the registered source transceiver and
  deployment inputs to derive the expected source transmitter. Check it against the
  envelope before initialization. Signed mode requires a derivable source. Derive the
  receiver with the same salt and the destination's deployment inputs. Both modes use the
  shared implementation.
- **Q4.8** A signed bootstrap body occupies `320 + 224n + 64m + s` bytes, where
  `n` is the graph's node count, `m` is the total number of owner entries across those nodes,
  and `s` is the setup-call byte length rounded up to a multiple of 32.
  `SignedReceiverTest.test_bootstrapEncodingSize` checks the formula.
  `SignedDispatchGas.t.sol` measures bootstrap fixtures. Deployment requires simulation
  of the exact release payload and graph.

### Q5. Recursive signature verification

Which Safe 1.5.0 fallback handler behavior is reproduced? Specify ordering, dynamic offsets and
lengths, and the parent's trailing policy extension. Check whether current-authority checks
affect acknowledgment of an executed leaf after an authority change (C1).

The parent level reproduces Safe 1.5.0 `checkNSignatures` with no executor, so
`v = 1` never passes. Children reproduce `CompatibilityFallbackHandler.isValidSignature(bytes32,
bytes)`: the child message hash is `keccak256(0x1901 ‖ childDomain ‖ keccak256(abi.encode(
SAFE_MSG_TYPEHASH, keccak256(abi.encode(dataHash)))))`, checked against the child's threshold
with executor zero.

For each entry `i < t`, with `t` the stored threshold of the node:

- **Q5.1** A blob shorter than `t * 65` bytes rejects.
- **Q5.2** `v = 0`: owner is `r` and must be Safe-kind; require `s >= t * 65`, `s + 32 <= len`
  and `s + 32 + L <= len`. `L = 0` takes the evidence path (Q6). `L > 0` recurses into the
  child with its message hash.
- **Q5.3** `v = 1` rejects at every level.
- **Q5.4** `v` of 27 or 28 recovers over the hash; 31 or 32 over the eth_sign-prefixed hash with
  `v - 4`. Every other `v` rejects by name.
- **Q5.5** A recovered zero address rejects; the owner must be EOA-kind.
- **Q5.6** Owners strictly ascending across all entry kinds.
- **Q5.7** Match Safe's offset rules for contract signatures. Payloads may share or overlap
  bytes, and an offset may point into entries beyond the threshold. Each referenced
  payload must pass the offset and length checks in Q5.2 and verify independently.
- **Q5.8** Carry the parent's signature blob byte for byte as returned by `consume`.
  Verify the quorum entries and their referenced signature payloads without parsing a
  trailing policy extension.
- **Q5.9** A child payload is a full child blob with its own threshold and possibly trailing
  bytes; the same rule applies.
- **Q5.10** Recursion depth is bounded by graph depth and uses memory, not call depth.
- **Q5.11** A shared child under two groups is evaluated twice, over different hashes.
- **Q5.12** #109 specifies selected-hash, signature, nonce and authenticated duplicate
  checks after graph replacement; no authority counter is introduced.
- **Q5.13** An EIP-7702 account signing with ECDSA is an EOA owner; contract-style signatures
  from it are unsupported.

### Q6. Nested approval evidence

How does the transmitter find the guard holding an empty-signature child's cached approval, and
how is the evidence packaged for recursive verification? What does a direct submitter obtain
independently? The cache key is the child Safe and message hash.

For a source send or root registration, collect evidence using live source Safe authority.
The receiver applies its own stored quorum on delivery. Look up the child's current
transaction guard with `GuardDiscovery`, then `getApproval(child, messageHash)`. The current guard returns `SignedSafeTx`
with the full approval calldata and the child's signatures with its policy extension removed.
Wrap it in a `NestedSafeApproval` keyed by child Safe and message hash. Carry one item per key
in an unsorted flat array and look it up by linear scan.

Cases:

- **Q6.1** For an empty nested signature, the child Safe must have a Crossecute guard installed
  with the matching cached signed approval. If its current guard cannot supply the evidence,
  revert during source evidence collection, before paying the provider. An approval cached on
  a previous guard stays there. The child can reapprove on its current Crossecute guard or
  provide an inline signature. Anyone with complete signed evidence can still submit directly
  to the receiver for independent verification.
- **Q6.2** The child Safe approves by calling `signMessage(bytes)` with
  `abi.encode(parentDataHash)`. Its guard computes the child-domain Safe message digest
  from those bytes and caches the signed approval under the child Safe and that digest.
  The transmitter derives the same digest and passes it to `getApproval(childSafe, childMessageHash)`.
- **Q6.3** Follow Safe's digest at each nested verification step. For an inline child
  signature, recurse with the child's Safe message digest. For a cached child approval,
  recurse into the approval's signatures with the child Safe transaction digest. Use that
  transaction digest as the input to Q6.2 for any empty nested signature in the approval.
- **Q6.4** Reject `v = 1` in every signature entry used for authorization, including entries
  in cached approvals. Validate this during source evidence collection, including for the
  signed registration supplied to `relayLeaf`, before paying the provider. The receiver also rejects these entries, since the original
  caller and source Safe's approved-hash state cannot be verified from the signed bundle.
- **Q6.5** The receiver rebuilds the child transaction hash with `operation = DELEGATECALL` and
  the child domain, verifies its signatures under the current child node, checks the
  `signMessage(bytes)` selector and exact decoded message `abi.encode(parentHash)`. The
  signed target is part of the digest. There is no signing-library allowlist.
- **Q6.6** Missing required evidence reverts. The receiver ignores unused approval records.
  An approval can contribute to quorum only when an empty nested signature requires its
  exact child Safe and message digest and the approval verifies.
- **Q6.7** Use one approval record per `(childSafe, messageHash)`. If multiple
  verification paths reach the same child Safe and message hash, reuse that record.
  Different message hashes for the same child Safe require separate records.
- **Q6.8** Reapproval replaces the guard's record for the same child Safe and message hash
  for future lookups. A provider bundle already sent retains the evidence it captured. A
  registered root holds no evidence; each relay collects it. A direct submitter can attach replacement evidence to
  the original signed dispatch if it matches the same child Safe and digest and meets the
  receiver's stored quorum.
- **Q6.9** Direct submission can use a fully signed child approval before that transaction
  executes on the source chain. The receiver verifies the exact approval calldata and
  signatures against its stored authority. A submitter can obtain evidence from
  `getApproval`, the signed child transaction (including confirmations from the Safe
  Transaction Service), or a prior provider payload.
- **Q6.10** Size the full encoded provider payload, including the signed authorization,
  any leaf and proof, and the nested evidence with its lookup keys and array framing.
  Quote and send with the same encoded bytes, destination and provider attributes. Pay
  the provider the fee returned by the quote for that send. The [guard measurements](../../contracts/safe-guard/README.md#child-approval-evidence-sizing)
  cover guard return data.

### Q7. Resource limits

Which limits come from the provider or chain, and what should be measured?

Cases:

- **Q7.1** #109 caps each Safe at 16 immediate owners in a selected graph or child record
  and at every ownership-mutation step. There is no aggregate-owner, graph-depth, proof,
  call-batch, signature-blob or nested-evidence cap. Chain and provider limits still apply.
- **Q7.2** Creation-time source derivation validates live owner groups and canonical
  traversal. Signed bootstrap checks the supplied graph hash and head against an activated
  source guard. The receiver validates the carried selected graph, including canonicality
  and the 16-owner cap. Bootstrap never derives fresh child snapshots from live owners.
- **Q7.3** The provider enforces its payload size limit. Quote and send the full encoded
  payload under Q6.10.
- **Q7.4** The transmitter adds no payload size cap, including for standalone sends (O3).
- **Q7.5** Local signature, evidence, bootstrap and payload measurements are recorded in
  [the dispatch report](../benchmarks/safe-signed-dispatch-measurements.md) and
  [authority update measurements](../benchmarks/authority-109/updates.md). CI checks runtime
  size against EIP-170. Live provider message-size and destination-gas limits require
  per-route validation in [#118](https://github.com/crossecute/protocol/issues/118).

### Q8. Permissionless bundle availability

What does proposal tooling export so an independent submitter can obtain the signed Safe
transaction, signatures, leaves and proofs, and nested evidence? How does that work before
source execution and when the provider is unavailable?

Cases:

- **Q8.1** Export an off-chain bundle with a schema version, all Safe transaction fields,
  the Safe address and home chain ID, signatures, and recursive approval evidence. For Merkle
  dispatch, include the root, each receiver's Merkle nonce at build time, and the full leaf
  data, including calls and attributes, with proofs or the ordered tree data needed to
  reconstruct them. A versioned package generates the Merkle leaves and root using the
  protocol's encoding and hashing rules. D4 applies to the on-chain payload.
- **Q8.2** Before source execution, signatures exist only with signers or in the Safe
  Transaction Service. A partial set is useless until it meets the receiver's thresholds.
- **Q8.3** The transmitter stores only which roots are registered. `relayLeaf` takes the
  signed registration from its caller, who reads it from the source guard's
  `RootRegistrationPublished` event, and collects nested evidence from the child guards. Neither
  holds leaf data.
- **Q8.4** Publish the complete ordered, encoded leaves in calldata to a guard entry
  point in a prior source transaction. The guard computes and records the Merkle root
  and emits one event per leaf with its indexed leaf hash and its bytes. An indexer can
  recover the leaves from those events and build proofs, as the SDK's `EvidenceSource.publication`
  does.
  The Safe then signs and executes `registerRoot(bytes32)`. Its guard reverts unless the
  root was published, emits the signed registration, and stages nothing. Relay uses the
  registered root, one leaf and its proof.
  Anyone can publish. Records are keyed by root on the guard and shared by Safes
  using that guard. Each Safe authorizes registration separately. Guard work is tracked
  in [#131](https://github.com/crossecute/protocol/issues/131) for PR #117.
- **Q8.5** Anyone can check a bundle against the Safe hash, root and proofs, so its source
  needs no trust.
- **Q8.6** Signers need the bundle to review other leaves, since the Safe UI shows an opaque
  payload.
- **Q8.7** Merkle relayers read the transmitter's used state and the receiver's `nextNonce`
  to pick a leaf to relay.
- **Q8.8** #109 requires availability of graph/authentication witnesses for intended
  updates. Cached content does not prove historical child positions. Retained children
  advance from positions in the selected graph through supplied forward links; intermediate
  positions are not reusable checkpoints. Late destinations start from their bootstrap's
  head and selected graph.
- **Q8.9** Retryable destination failures include early delivery, a future Merkle nonce,
  insufficient funds or gas, and some target reverts. An expired or conflicting leaf, invalid
  signatures, `v = 1`, missing evidence or a wrong destination needs a corrected submission
  or new authorization.

## Operational notes and follow-ups

- **O1.** Resolved in D9. Signed receivers derive execution authority from verified
  Safe authorization, including previously approved commitments. Equality with the
  source transmitter address grants no authority to a bare destination call.
- **O2.** Resolved in D9. Signed provider delivery retains the existing gateway, origin
  and sender checks and always routes to the signed verifier.
- **O3.** Standalone send fee drain. Whoever executes a fully signed Safe transaction
  controls the bytes after the threshold entries (#117). LayerZero and CCIP price the
  byte-exact parent blob. The provider enforces its payload cap (Q7.3). Permissionless
  `relayLeaf` is caller-funded.
- **O4.** Quote and send parity is resolved in Q6.10.
- **O5.** `MessageSent` reports the signed recipient for a standalone send and the leaf
  destination for `relayLeaf`. Root registration creates no provider message.
- **O6.** One receiver reentrancy lock covers provider delivery, direct application and
  authority submission, bootstrap, `finalize` and `execute`. Application calls cannot
  enter `finalize` or apply authority updates while that lock is held; reentry regressions
  cover these shared routes.
- **O7.** Resolved in D23. `Executor` reverts the batch if a top-level call fails. A
  target that handles an internal failure and returns successfully is treated as a
  successful call. Signers account for that behavior when reviewing calls and sizing
  provider execution gas.
- **O8.** Deadlines must cover provider latency (OP Stack L2 to L1 waits out the challenge
  period). The window does not bound `finalize` of a commitment. Anyone chooses the execution
  moment within the window, so narrow windows limit MEV on parameter changes.
- **O9.** Resolved in D18. Each receiver keeps its selected graph until an authenticated
  update is applied. A new chain starts from the parent's currently selected head and
  graph, including child snapshots that may lag those children's live owners.
- **O10.** #109 owns applying parent and child authority changes before retrying pending
  messages, including selected-graph, nonce and validity rules for that retry.
- **O11.** No atomicity across destinations: a two-chain upgrade can stay half applied.
- **O12.** EVM destinations only in the first release. No leaf can target the home chain.
- **O13.** Receiver verification and authority codecs use fixed linked libraries. CI
  enforces EIP-170 for production source artifacts; deployment must use the reviewed
  linked-library addresses.
- **O14.** The receiver deduplicates, so the exactly-once transport requirement
  ([P7](../providers/provider-spec.md#2-provider-prerequisites-the-go-or-no-go-checklist),
  [R3.5](../providers/provider-spec.md#r3-receive)) can be relaxed for signed mode. Check each provider's retry path for
  failed deliveries; the CCIP ordering preflight is
  [#118](https://github.com/crossecute/protocol/issues/118).
- **O15.** Direct standalone submission uses payable `submitMessage`. Direct Merkle
  submission uses payable `submitLeaf`. Attached native value tops up the receiver.
  Execution spends only the authorized call values and leaves any surplus in the
  receiver. An authenticated Merkle duplicate keeps the top-up without executing
  again. A revert rolls back the top-up.

## Receiver check order

The sequence `SignedReceiver` follows for standalone and Merkle delivery. "Retryable" means the same bytes can succeed
later; "permanent" means a replacement leaf or new signatures are needed.

| # | Check | On failure |
| --- | --- | --- |
| R1 | Entry: enabled gateway with the configured source chain and transmitter, or direct submission | revert |
| R2 | Reentrancy lock | revert |
| R3 | Rebuild the Safe digest from exact calldata and check the expected signed selector | revert, permanent |
| R4 | Decode the signed standalone recipient and payload, or the registered root and supplied leaf | revert, permanent |
| R5 | Destination is (`block.chainid`, `address(this)`) | revert, permanent |
| R6 | Merkle only: verify the leaf proof against the root in signed registration calldata | revert, permanent |
| R8 | #109 uses Safe-scoped selected graph hashes and linked management replay checks, without authority counters | |
| R9 | Verify signatures and nested evidence | revert, permanent |
| R10 | Standalone digest or Merkle execution ID at the nonce already executed | succeed silently for Merkle, emit `DuplicateMessage()` for standalone |
| R11 | Merkle only: nonce already used by a different execution ID | revert, conflicting batch, permanent |
| R12 | Merkle only: require the next nonce and check the signed execution window | revert |
| R15 | Record the standalone digest or Merkle execution ID. For a new batch, increment `nextNonce`, rejecting overflow | revert, permanent |
| R16 | Execute the calls atomically; an empty batch is allowed | revert undoes R15, retryable |

A nonce below `nextNonce` always has a record, because nonces advance only through execution,
so R10 to R12 cover every case and a lower nonce with no record is an invariant failure.

## Transmitter send and relay order

| # | Check |
| --- | --- |
| T1 | Only the owner Safe may call `sendMessage`, `bootstrap` or `registerRoot`. Anyone may call `relayLeaf` |
| T2 | For `sendMessage`, consume the staged guard record and restore `safeTx.data` from `msg.data`. For `bootstrap`, consume it and use nothing from it |
| T3 | For `sendMessage`, validate the recipient and application payload, and wrap the signed authorization |
| T4 | For `registerRoot`, require the root published on the current guard, reject an existing root with `RootAlreadyRegistered(root)`, and record it |
| T5 | For `relayLeaf`, require the supplied registration to be `registerRoot(root)` to this transmitter for a registered root, verify the proof, require an unused leaf hash, and validate the destination route |
| T6 | Reject `v = 1` and collect nested evidence before paying; for `relayLeaf`, also run Safe's `checkSignatures` against the live authority |
| T7 | Build the Merkle wire message from the supplied registration, leaf and proof |
| T8 | Quote using the final wire message, destination and verified leaf attributes. Use those same inputs for send and require the quoted fee from this call's `msg.value` |
| T9 | Mark the leaf hash used, send, refund excess to the relayer, and assert the transmitter's final native balance equals its pre-call balance |

## Implementation

Where the design lives in code, and what #108's implementation leaves out.

| Part | Where |
| --- | --- |
| Dispatch payload types and wire format tags | [`signed/types/SignedDispatchTypes.sol`](../../contracts/evm/src/messaging/signed/types/SignedDispatchTypes.sol) |
| Shared Safe owners, authority records and owner-kind constants | [`signed/types/SafeAuthorityTypes.sol`](../../contracts/evm/src/messaging/signed/types/SafeAuthorityTypes.sol) |
| Transmitter interface and initialization interface | [`outbound/ISignedTransmitter.sol`](../../contracts/evm/src/messaging/outbound/ISignedTransmitter.sol) |
| Receiver interface and initialization interface | [`inbound/ISignedReceiver.sol`](../../contracts/evm/src/messaging/inbound/ISignedReceiver.sol) |
| `ISignedTransmitter.bootstrap` and `registerRoot`, whose selectors the guard reads | [`outbound/ISignedTransmitter.sol`](../../contracts/evm/src/messaging/outbound/ISignedTransmitter.sol) |
| Leaf hash, execution ID, proof check (Q2) | [`signed/DispatchLeaves.sol`](../../contracts/evm/src/messaging/signed/DispatchLeaves.sol) |
| Live graph derivation and canonical check (Q3) | [`signed/SafeAuthorityGraph.sol`](../../contracts/evm/src/messaging/signed/SafeAuthorityGraph.sol) |
| Selected authority storage, hashing and recursive verification (Q5, Q6) | [`authority/ReceiverAuthority.sol`](../../contracts/evm/src/messaging/authority/ReceiverAuthority.sol), [`AuthorityUpdateEncoding.sol`](../../contracts/evm/src/messaging/authority/AuthorityUpdateEncoding.sol), [`SafeQuorum.sol`](../../contracts/evm/src/messaging/signed/SafeQuorum.sol), [`SafeSignaturesUtils.sol`](../../contracts/evm/src/messaging/signed/SafeSignaturesUtils.sol) |
| Source evidence collection under live thresholds (Q6.1, Q6.4) | [`signed/NestedApprovalCollector.sol`](../../contracts/evm/src/messaging/signed/NestedApprovalCollector.sol) |
| Signed calldata decoding shared by both ends (Q1.4) | [`signed/SignedDispatchCalls.sol`](../../contracts/evm/src/messaging/signed/SignedDispatchCalls.sol) |
| Mode at creation (D20) | [`signed/SafeViewer.sol`](../../contracts/evm/src/messaging/signed/SafeViewer.sol) (`signedAuthority`), `TransceiverExtension.signedAuthority`, `TransceiverBase.createTransmitter`, `LzOftConduitFactory.createTransmitter` |
| Signed bootstrap send and arrival (Q4) | `TransceiverBase.bootstrapSigned` and `_signedBootstrapInbound` |
| Transmitter (T1 to T9) | [`outbound/SignedTransmitter.sol`](../../contracts/evm/src/messaging/outbound/SignedTransmitter.sol), with its builders in [`SignedTransmitterLib.sol`](../../contracts/evm/src/messaging/outbound/SignedTransmitterLib.sol) |
| Receiver (R1 to R16) | [`inbound/SignedReceiver.sol`](../../contracts/evm/src/messaging/inbound/SignedReceiver.sol) |
| Atomic source batch | [`SafeBatchExecutor.sol`](../../contracts/safe-guard/src/SafeBatchExecutor.sol) |

How the pieces fit:

- **One implementation per provider.** Every binding's transmitter extends `SignedTransmitter`
  and its receiver `SignedReceiver`, including LayerZero OFT. A conduit is unsigned until
  the transceiver or OFT factory calls `initializeSigned`, right after arming it with the base
  initializer and no calls, in the same transaction. Provider setup has one path for both modes.
  `LzOftConduitFactory` selects signed mode with the same creation check
  (`SafeViewer.signedAuthority`: the guard capability probe, then live owner derivation).
- **Conduit salt.** `TransceiverCore._conduitSalt` is the same for both modes (Q4.7). Every
  chain-specific address formula overrides `_conduitAt(bytes32)`. The source transceiver's
  bootstrap caller check also holds the envelope kind to the conduit's `isSigned()`. A
  `layerzero-oft` destination takes the kind from the compose, so a signed `LzOftTransmitter`
  refuses `execute` calls to its OFT's `send` (D22).
- **Wire formats.** A signed provider message leads with one word: `WIRE_STANDALONE` before
  `SafeTxEvidence`, or `WIRE_MERKLE` before `(SafeTxEvidence, ExecutionLeaf, bytes32[])` (D4).
  Authority delivery uses `abi.encode(WIRE_AUTHORITY, submission)` with tag 3;
  `submission` is `abi.encode(SafeTxEvidence, AuthorityGraph, ChildUpdate[])`.
  Each route recognizes its signed source call before applying authorization.
- **Quotes.** In signed mode `quoteMessage` and `quoteMessageBreakdown` require the signed quote API.
  `quoteMessageSigned`, `quoteBootstrap`, `quoteLeaf` and `quoteAuthority` price the same bytes
  as their send paths (Q6.10). The standalone quote includes the [outbound Crossecute fee](../providers/provider-spec.md#r7-fees-and-value)
  paid to the treasury. Bootstrap, leaf relay and authority relay quote provider fees.
- **Size.** `ReceiverAuthority`, `AuthorityRecognition` and `SignedTransmitterLib` are linked
  libraries, deployed as `WormholeMessage` and `LzMessage` are, to keep transmitters and
  receivers under EIP-170.
- **Settlement.** `relayLeaf` and `quoteLeaf` select the caller as the provider refund
  recipient (LayerZero, LayerZero OFT, Hyperlane and Wormhole support that plumbing). Delayed provider
  refunds can return directly to the payer. Any synchronous refund received by the transmitter
  is forwarded with excess payment before its final balance check. The relay lock covers
  provider callbacks and refund settlement. Safe-funded sends retain refunds in the conduit.
  This creates no refund entitlement where the provider offers none (for example CCIP unused
  execution gas); providers without a recipient field cannot be redirected.

### LayerZero OFT signed transport

`LzOftConduitFactory` uses the same creation check as the registry. A compatible guard selects
signed mode, and the owner's live graph must be derivable. The receiver's authority is selected
at bootstrap. The conduit stores its creation-time mode, deployer and salt.
`isSigned(conduit)` reports that mode for registered source conduits.
`signedConduitBootstrap` takes the calling conduit's deployer and salt and checks that they
derive its address from the stored route, as `conduitBootstrap` does. Both modes use
`keccak256(abi.encode(owner, salt, homeChainKey, homeEid, homeOft, destRoot))` as their CREATE2 salt.
The six-argument `predictConduit` exposes derivation; `isSigned(conduit)` and
`SignedConduitCreated` expose the selected source mode. The route root authenticates OFT routing.

The Safe must activate its authority with the source guard before bootstrap. The transmitter
checks the supplied `SignedBootstrap` against that selection, then sends it through its home
OFT so that `composeFrom` remains the conduit. The factory builds the same bytes for quote and
send: `abi.encode(SIGNED_BOOTSTRAP, LzOftMessage.Bootstrap, sourceChainId, signedBody)`, where
`SIGNED_BOOTSTRAP = uint256(keccak256("crossecute.layerzero-oft.signed-bootstrap.v1"))` and
`signedBody = abi.encode(SignedBootstrap)`. The header's legacy `calls` field is empty and
ignored for signed initialization; the body's `setupCalls` supply setup.
The destination checks `ChainKey.forEvm(sourceChainId) == homeChainKey`, the local OFT's route
proof, endpoint, source eid, current peer and route-bound conduit derivation. It arms with no
calls before initializing authority and setup atomically on the provider's authentication.
A second bootstrap delivery reverts `ConduitExists`. Failed source transport reverts the Safe's
bootstrap execution; the Safe can execute another bootstrap after the transport is repaired.

Ordinary compose payloads use the shared standalone/Merkle/authority wire formats and replay
state. Direct message, leaf and authority submissions remain available without OFT delivery.
Bootstrap creation itself uses authenticated OFT delivery. Fully signed dispatch evidence can
authorize destination execution before the corresponding source Safe transaction executes.
Relayer-funded leaf and authority sends name the relayer as the OFT refund recipient;
Safe-funded sends retain conduit refunds. No tokens are moved: OFT amounts remain zero.
The real Safe fixture's one-route, three-owner, empty-setup bootstrap is 1,280 bytes,
928 bytes larger than the corresponding unsigned header encoding. Proofs, graph nodes, owners
and setup calls change the complete wire size; signatures are absent from bootstrap.
The Paris/solc 0.8.28 OFT transmitter runtime is 24,176 bytes (400 bytes of EIP-170 headroom),
the receiver is 22,021 bytes, and the factory is 18,625 bytes.

The focused OFT tests are in
`contracts/evm/test/protocols/layerzero/LzOftSigned.t.sol`; real Safe 1.5.0/guard staging is
covered by `contracts/safe-guard/test/SignedOftIntegration.t.sol`. Live lane fees, payload limits,
compose gas and zero-amount OFT compatibility still need deployment validation per #118.

Not in #108's implementation:

- **Archive operation and live deployment validation.** See
  [outstanding work](../todo.md#6-safe-signed-dispatch) for archive operation
  and live-provider requirements.
- **Diverging chains.** A signed receiver is not created where addresses diverge (zkSync,
  Tron), which is outside #108's scope. The source refuses a signed bootstrap to a
  destination that reports its receiver. Non-EVM destinations are [#128](https://github.com/crossecute/protocol/issues/128).
Completed #134 measurements and real-Safe integration evidence are in
[safe-signed-dispatch-measurements.md](../benchmarks/safe-signed-dispatch-measurements.md). Those measurements
predate the OFT integration above; zkSync/Tron signed support remains separate work.

## Tests

#108's acceptance criteria list the required tests; the suites are in
[`contracts/evm/test/signed/`](../../contracts/evm/test/signed/) and
[`contracts/safe-guard/test/SafeBatchExecutor.t.sol`](../../contracts/safe-guard/test/SafeBatchExecutor.t.sol).
These cases follow from the items above and are not in the acceptance criteria:

- the transceiver selects signed mode for a compatible installed guard and unsigned mode
  for an absent or incompatible guard. Both modes use the same implementation.
  Installing or removing the guard later does not flip mode or allow a signed
  transmitter to send without fresh staged authorization;
- standalone signed sends use the shared recipient and application payload formats,
  execute once across both delivery routes, and never read the registered roots;
- after a source owner change, a live-quorum standalone send or root registration succeeds
  on the source. A delivery that fails the stored receiver quorum leaves its execution
  record and nonce unchanged. Applying the update and retrying belong to #109;
- only the owner can register a root. Anyone can relay two leaves from the same root in two
  calls by supplying its signed registration;
- a second registration at a new Safe nonce reverts with `RootAlreadyRegistered(root)`
  and preserves the registration and used marks. Cover a registered zero root as well;
- source relay and destination execution each reject altered calls or a proof from another
  root. A standalone authorization cannot serve as root approval or vice versa;
- altering only the attributes invalidates the proof. Quote and send use the exact verified
  attributes, and underpayment reverts even when the transmitter is funded;
- exact payment and overpayment preserve a prefunded transmitter's native balance.
  Overpayment and any synchronous provider fee refund go to the relayer. A rejected
  refund or balance mismatch reverts both the provider send and source used mark;
- new attributes under a newly approved root allow another relay. If the first batch
  succeeded, the second delivery is silent. If it failed, the new delivery can execute it;
- failed provider sends roll back the source mark. Successful sends reject another relay
  of the same leaf. Destination failure leaves the receiver unmarked, and a retry succeeds
  once without another source send;
- direct Merkle execution leaves the source unused. A later `relayLeaf` marks it used on
  the transmitter and delivers successfully, with no destination event, calls or nonce
  advance, including after the deadline;
- a forged or invalid proof still rejects after the leaf has already executed;
- a valid signed bundle delivered through an enabled gateway with the wrong origin or
  sender reverts without writing receiver state. The same bundle can execute through
  direct submission;
- bare calls to `execute`, `commit`, `cancel`, and `revokeGateway` from the matching local
  transmitter address revert and leave receiver state unchanged. Verified signed execution
  and finalization of a signed commitment retain their existing effects;
- a signed DELEGATECALL dispatch rejects (Q1.1);
- replay through the same Safe and transmitter addresses on another chain (Q4.2);
- non-canonical calldata and ERC-7930 encodings (Q1.4, Q2.4);
- `v = 1` executor signatures in the parent blob and in cached evidence (Q5.3, Q6.4);
- signature blob padding by the Safe executor and its fee effect (O3);
- a bootstrap naming a wrong transmitter or home rejects (Q4.1, Q4.2);
- the source transceiver refuses a bootstrap kind that does not match the conduit's mode;
- a bootstrap without a staged record, including a module call, rejects at the source;
- after an owner change, a bootstrap to a new chain stores the changed graph; the previous
  quorum is rejected there and the new quorum's dispatches execute;
- a malformed graph or a reverting setup call leaves the receiver undeployed, and a second
  delivery reverts;
- verified standalone messages and Merkle leaves self-call `commit`, `cancel`, and
  `revokeGateway` through provider and direct delivery. Invalid signatures leave
  commitments and gateway roles unchanged. Anyone can finalize an outstanding commitment
  under the existing rules. A revoked gateway fails delivery even with valid signatures,
  and the same authorization can still be submitted directly;
- leaves calling #109's update entry point and `finalize` (Q2.10, O6);
- a provider accepts a relay whose destination call later runs out of gas. The source
  used mark persists, the destination execution ID and nonce roll back, and an authorized
  retry can execute the batch once;
- a tree spanning two providers' conduits rejects (C4);
- for large blobs, quote and send use identical encoded payloads, destinations and attributes,
  and the provider receives the quoted fee (Q6.10);
- a duplicate submitted after a parent rotation and after a child rotation (C1).
