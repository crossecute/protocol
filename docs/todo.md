# Outstanding

Everything known to be missing, undecided, or wrong, in one place. Ordered by what blocks
what rather than by size.

[`message-flow.md`](architecture/message-flow.md) and [`encoding.md`](architecture/encoding.md) describe the design;
this file is the gap between that design and the tree.
[`provider-spec.md`](providers/provider-spec.md) is what the six bindings under
`contracts/evm/src/protocols/` are held to, and [`layerzero-oft-spec.md`](providers/layerzero-oft-spec.md)
the seventh. The [operator guide](operator-guide.md#message-providers) covers provider setup
and trust assumptions.

---

## 1. Measurements before mainnet

[`deploy/CHECKS.md`](../contracts/evm/deploy/CHECKS.md) holds the checks and their results
(2026-10-07; §4's mock EVM destination gas, 2026-11-08; its fork gas and §7's
`layerzero-oft` checks, 2026-10-25; its EraVM gas, 2026-10-20).

- **EraVM's pubdata cost is not measured.** The `DeliveryGas` defaults (1,000,000 for a
  bootstrap, 250,000 for a report) come from Forge's EVM, where a conduit creation costs
  about 442,000 to 497,000 with no calls. On a local EraVM node a bootstrap's execution needs
  about 385,000 to 389,000 ([CHECKS §4](../contracts/evm/deploy/CHECKS.md#4-destination-gas)), but that node
  publishes no pubdata. zkSync Sepolia can measure what pubdata adds, and whether it counts
  against the gas limit a provider calls the transceiver with. A report arriving at a zkSync
  home is not measured either.
- **Wormhole's VAA verification is not measured.** `ProviderDeliveryGasSpec` measures a
  Wormhole delivery against a mock Core that checks no guardian signatures, so the cost of a
  real VAA's verification is missing from every Wormhole number in
  [CHECKS §4](../contracts/evm/deploy/CHECKS.md#4-destination-gas). It counts against the
  same gas limit as the payload's calls. A fork test against a real Core and a signed VAA
  can measure it.
- **The report float is not sized.** A zkSync or Tron transceiver pays every return report
  from its own float, in its own currency, for conduits homed on any chain, while each home
  charges its bootstrap fee in the home's currency. Nothing moves the fee to the chain that
  pays; the float is funded out of band, and how much it needs depends on traffic from every
  home. Mass bootstrapping can also spend it down on purpose (#78, pinned by
  `test/invariant/FeesAndFloat.t.sol`): the fee floor is only nonzero, and the cheapest home
  sets the price. An empty float refuses bootstraps to that chain from every home, but strands
  none: anyone can retry one and bring its report's cost, so until a refill every user of that
  chain pays their own report. A fee of at least one report's cost makes the attacker pay for
  every report the float pays ([path B](architecture/message-flow.md#b-bootstrap-no-receiver-on-the-destination-yet)
  gives the cost), which needs the report's measured cost on each reporting chain. Each home's
  owner, or the operator it names, can halt bootstraps to a reporting chain by setting its fee
  there to zero, and the owner can limit which conduits bootstrap with an allowlist.

## 2. Chain checks before mainnet

- **Fraxtal is configured but not deployed.** Its LayerZero pathways default to the dead DVN, so
  every one is pinned ([CHECKS §5](../contracts/evm/deploy/CHECKS.md#5-verification-on-the-destination),
  #94), and a conduit's owner must call `LzTransmitter.setDvn` before its first message there
  after the bootstrap, which the transceiver sends over its own pin. CCIP carries Fraxtal only to and from Ethereum and Base (`[blocked]` in
  `ccip.toml`), so Fraxtal to Arbitrum or Optimism has LayerZero and Hyperlane alone.
  `layerzero-oft` delivery into Fraxtal fits its gas on a fork
  ([CHECKS §4](../contracts/evm/deploy/CHECKS.md#4-destination-gas)); the transceiver providers'
  delivery gas on Fraxtal is not measured, and `layerzero-oft` has not been deployed there
  outside the fork test.

- **LayerZero's zkSync side is unverified.** Its pathways default to the dead DVN, so both
  ends pin LayerZero Labs' DVN (#51, [CHECKS §5](../contracts/evm/deploy/CHECKS.md#5-verification-on-the-destination)).
  The Ethereum side quotes on a fork; the zkSync side needs a zkSync Sepolia run.
- **One conduit deployed on zkSync Era and on Shasta.** The formulas are checked: zkSync's
  matches `ContractDeployer.getNewAddressCreate2` on mainnet, and Tron's `0x41` preimage is
  java-tron's own (`WalletUtil.generateContractAddress2`), which settles the docs
  contradiction. On a local EraVM node, a zkSync transceiver born with the hash read from a
  deployed `Proxy` created its conduit where it predicted (2026-10-20, CHECKS §4). Still
  unverified is the `conduitBytecodeHash` of the production zksolc and TRON-solc builds,
  which needs a funded deployment. It fails closed if wrong (`ConduitAddressMismatch` on
  every conduit creation), so the cost is a redeploy.
- **A chain without Arachnid's factory is unsupported.** It is `Unique` in every registry and
  grades every other chain `Unique` in its own (#33), so its transceivers cannot be born
  configured: the governor's home is not `Predetermined` from there, and `initialize` refuses
  that (#32). Supporting one needs a way to seed the home's counterpart on that chain, such as
  an explicit counterpart in the registry seed.
- **zkSync and Tron cannot compute BLAKE2b commitments.** EraVM has no EIP-152, and Tron's
  `0x09` is `BatchValidateSign`, with BLAKE2F off on mainnet; `Blake2b256` fails closed on
  both. A conduit homed there cannot use the BLAKE2b scheme.
- **Hyperlane's verification can change.** Each destination's default ISM is mapped per origin
  in [CHECKS §5](../contracts/evm/deploy/CHECKS.md#5-verification-on-the-destination); the
  Mailbox owner can replace it, so it is rechecked before mainnet.

## 3. Infrastructure

- **Deploy scripts cover parity chains only**
  ([spec §6](providers/provider-spec.md#6-configuration-a-compliant-deployment-performs)). Steps 1 to 6
  are scripted for them, the N × N tables as payloads from `contracts/evm/deploy/`. Not
  scripted: `op-stack-l2-l2`'s lanes, which the payload script refuses to skip once a chain is
  listed; registry plugins, which no parity chain needs (a commitment scheme only previews);
  and a chain added after the first deployment, whose files repeat what is already set. The
  payloads omit zkSync, Tron, and every lane to them. The shared provider tests deploy
  CCIP, Hyperlane, and LayerZero transceiver proxies for both variants on Forge's EVM.
  Native builds use zksolc and TRON-solc for the transceivers, conduits, and matching
  `TransceiverExtension` variants, with any required libraries linked. zksolc 1.5.18, with ZKsync's solc
  0.8.28-1.0.2, compiles the zkSync transceivers and extensions (checked by hand 2026-10-19).
  zksolc 1.5.15, with 0.8.28-1.0.1, compiles `ChainRegistry` (2026-10-20, #82), but not
  `VmDeriver`, whose Bitcoin schemes use `ripemd160`. CI runs neither. Tron's remaining checks
  are in [#66](https://github.com/crossecute/protocol/issues/66).
- **Size and price signed delivery per live lane.** Use the
  [signed dispatch gas guidance](benchmarks/safe-signed-dispatch-measurements.md#delivery-gas-decision)
  to simulate the exact delivery, check the lane's configured payload limit, and quote the fee.
- **Published leaves need an archive that runs.** The [SDK Merkle package](https://github.com/crossecute/sdk/pull/13)
  and the guard tests check the same three-leaf publication vector. The SDK's [evidence archive](https://github.com/crossecute/sdk/blob/main/docs/evidence-archive.md#archive-guard-evidence) stores the
  guard's `LeafPublished` logs, and `EvidenceSource.publication` and `crossecute archive leaf` recover
  the ordered leaves from them and build proofs and delivery calldata. We run one archive instance for
  the Ethereum source guard from the SDK's `examples/archive-operator` template before any Safe
  activates. Its schedule, its backups and a second independent copy remain to be set up. See
  [Merkle leaf publication](safe/safe-guard-design.md#merkle-leaf-publication).
- **Wormhole publish-only messages need a deliverer.** A multisig cannot carry a relay
  provider's quote, which expires an hour after it is issued (deploy/CHECKS.md), so its
  Wormhole sends and bootstraps take the publish-only attribute: the transaction publishes
  and pays no relay provider. Nothing delivers those messages yet. The tooling needs a job
  that watches `LogMessagePublished` from every governor transmitter and Wormhole
  transceiver, fetches each signed VAA from Wormholescan once the guardians sign it, and
  calls `executeVAAv1` on the destination, paying its gas. Anyone may run one; delivery
  needs no role.
- **Retrying a bootstrap stuck on an empty float needs tooling.** For LayerZero and Hyperlane
  it is the provider's own retry (`EndpointV2.lzReceive`, `Mailbox.process`) sent with the
  report's quote as `msg.value`. For CCIP it needs a contract that transfers the quote to the
  float and calls manual execution in one transaction, since a separate top-up can be spent by
  another retry first (#78). Neither is written.
- **The compliance suite's gaps** ([spec §8](providers/provider-spec.md#8-the-compliance-suite) says
  where every line is held). C11 and C29 to C31 against real endpoints are the fork tests
  below. C24's check cannot see a collision inside a single call, so two fields an
  initializer sets together are covered only by the suites that read them back.
- **Fork tests cover LayerZero, CCIP and Hyperlane only.** Every binding is tested against a
  mock of its provider. The suites in `test/fork` add LayerZero's, CCIP's and Hyperlane's real
  deployments: DVN pins (#51) and a native conduit on Ethereum's LayerZero endpoint,
  `layerzero-oft` conduits through frxUSD (unsigned and signed, with delivery gas and compose
  retry), a bootstrap and message through Ethereum's CCIP Router, and a bootstrap, a message
  and deliveries through Ethereum's Hyperlane Mailbox. The
  [provider forks workflow](../.github/workflows/provider-forks.yml)
  runs them with `script/check-provider-forks.sh` ([deploy/CHECKS.md](../contracts/evm/deploy/CHECKS.md#pinned-provider-checks-for-a-release-candidate)).
  C11, and C29 to C31 for every provider but Wormhole, test the transport rather than the
  binding. Against a real deployment, C11 runs for CCIP, `layerzero-oft` and Hyperlane, C29 and
  C30 for `layerzero-oft`'s compose, and C29 to C31 for Hyperlane's Mailbox with only the ISM's
  `verify` mocked, so not its validator security
  ([spec §8](providers/provider-spec.md#8-the-compliance-suite)); the other providers' C11, C29
  and C30, and their C31, have none, so for those P7 and P9 remain documented assumptions.
- **`deploy/governance.toml` is unset.** The governor's owner and salt, `deployed_by`, and each
  provider's salt, are zero, and the deploy scripts refuse them. Its proposers,
  LayerZero and CCIP, are a default to confirm: they must be two providers that reach every
  chain from the home, which rules out both OP Stack providers, and Wormhole until its
  deliverer exists.
- **A check that a deployment is the one to mark live.** Before `markLive`, the proposers read
  code at the predicted address, the implementation's code hash, `owner()`, `chainRegistry()`,
  `messageProvider()`, and the proxy's implementation slot, with an RPC the deployer does not control
  (`contracts/evm/deploy/README.md`). It is a manual list; `GovernancePlan` marks live without
  reading the chain. A script that performs it and refuses the batch otherwise would close that.
- **Governance payloads for later deployer generations.** `out/governance/` adds every provider
  under the first deployer, and `script/RotateDeployer.s.sol` rotates away from it, for the
  chains it deployed, with the pending pairs named by the operator. A second rotation, and a
  chain added after the first, need the generation that deployed each chain (the governor's
  receivers sit at other addresses there), and reading the pending pairs from the registries
  would replace naming them.
- **forge-attest runs `forge` only at a repository's root.** The governance attest configs'
  `producer_setup` copies the Foundry project there. Running it in `contracts/evm` instead needs
  a forge-attest release
  ([deploy README](../contracts/evm/deploy/README.md#attesting-the-governance-payloads)).
- **Gating inbound on `Live`, or binding `markLive` to a deployer.** Inbound authentication uses
  the registry's prediction for a `Pending` entry, and `markLive` marks whatever the entry holds
  when it executes. Operators cover both in the deployment procedure (README, "Marking a
  chain live"). An `isLive` check in the default-counterpart branch and a `markLive(chainKey, provider,
  expectedDeployer)` would handle them in code.
- **A handshake in place of `markLive`.** The destination transceiver confirms itself with a
  message the source registry records. It needs a first message to a chain with no live
  counterpart, so a bootstrap path to define.

## 4. Post-launch: non-EVM destinations

Launch is EVM-only. No chain here is reachable until its vectors exist, so none of this
blocks it.

- **`test/vectors/`.** [`encoding.md`](architecture/encoding.md) specifies the corpus and the
  "assert fields, not bytes" rule. Foundry can verify the commitment half for every VM with
  no non-EVM tooling: cheap, and the only defence on the execute-on-arrival path where
  there is no commitment at all. The vectors also validate scheme plugins. An
  `ICommitmentScheme` is only as good as the evidence that its primitive matches what the
  destination's own receiver applies, and a wrong one leaves an approval that can never be
  discharged. The corpus is what turns "we believe this is Blake2b" into a
  check.

  **Built per chain, as each non-EVM chain enters launch scope.** The gate: no
  `ChainRegistry.setCommitmentScheme` or `setDeriveParams` for a non-EVM chain until its
  vectors are in `test/vectors/`, produced by that chain's own tooling. EVM destinations are
  covered by the keccak and CREATE2 tests.
- **Starknet bytes↔felt packing.** Bridges deliver Starknet payloads as `Array<felt252>`,
  not bytes. Before any container format can be parsed there has to be an agreed packing
  rule. Unspecified, needed in either container format, and the kind of value that is wrong
  once and wrong forever.
- **A Move receiver model.** Move has no general dynamic dispatch, so a receiver can verify
  a commitment perfectly and have no way to perform the approved calls. It also has no
  per-owner deployment, so the one-conduit-per-owner model and its single address do not
  survive. The largest unresolved piece of non-EVM support: see
  [`encoding.md`](architecture/encoding.md#commitments-off-the-evm).
- **A Cardano receiver model, or a decision that Cardano is out of scope.** eUTxO
  validators approve spending; they do not execute.
- **Poseidon for Starknet commitments.** `Scheme.Poseidon` is declared and reverts
  `SchemeNotComputable`. Porting it needs the exact round constants and MDS matrix over the
  Starknet field: a vector-checked task, not one to write from memory. Until then a
  Starknet commitment is computed off-chain and carried in an opaque element that calls
  that receiver's own `commit`.

  It lands as an `ICommitmentScheme` plugin through `ChainRegistry.setCommitmentScheme`,
  with no redeploy.
- **The opaque container off the EVM**: ABI framing or a length-prefixed one. Not blocking
  until a non-EVM receiver exists, because the commitment never sees the container.
- **The Solana account list belongs inside the committed element.** Argued in
  [`encoding.md`](architecture/encoding.md); worth marking settled when the first vector is written.
- **Owner-writable non-EVM locations**: allowed directly, or only through the graded
  resolution paths?

## 5. Post-launch: Superchain interop

`op-stack-l2-l2` is built over the `L2ToL2CrossDomainMessenger` predeploy and tested against a
mock, and deploys with an interop L2 as its governor's home. It is not deployable until interop
is live: `deploy/providers/op-stack-l2-l2.toml` lists no chain. Before listing one:

- **Dependency sets are not recorded.** A message executes only if its source is in the
  destination's dependency set, so a chain may be routed only within its set. Which chains
  share a set is not in `deploy/`.
- **Someone must relay.** `sendMessage` is non-payable and `relayMessage` permissionless, so
  delivery depends on an autorelayer or on this protocol relaying.
- **Expiry is unverified.** Whether a source log expires after some window, ending its retry,
  is not settled. [Failure handling](architecture/message-flow.md#failure-handling) assumes indefinite
  retry, so this is the provider checklist's work
  ([spec §2](providers/provider-spec.md#2-provider-prerequisites-the-go-or-no-go-checklist)).

## 6. Safe-signed dispatch

The signature-enabled transmitter and receiver
([#108](https://github.com/crossecute/protocol/issues/108)) are built;
[`safe-signed-dispatch.md`](safe/safe-signed-dispatch.md) holds the decisions and, under
"Implementation", what the build leaves out. Outstanding:

- **Signed receivers on diverging chains.** zkSync and Tron refuse a signed bootstrap; supporting
  them is outside #108's scope.
- **Signed OFT deployment validation.** Bootstrap, dispatch and authority relay are implemented;
  each intended OFT lane still needs the [signed-route checks](../contracts/evm/deploy/CHECKS.md#signed-layerzero-oft-routes)
  for zero-amount compose compatibility, exact gas/fees, payload limits and receiver authority pins.
- **Live validation of authority updates.** The archive that holds their evidence is the one in
  [§3](#3-infrastructure). Live-provider validation is tracked in the
  [authority verification plan](planning/safe-authority-verification-review.md#implementation-coverage-and-remaining-work).

- **Fraxtal as a signed home** ([#169](https://github.com/crossecute/protocol/issues/169)). It has
  no Safe 1.5.0, so a Safe there cannot use signed mode. Its receivers can verify a signed
  operation from a supported home.
- **Passkey owners** ([#146](https://github.com/crossecute/protocol/issues/146)). A receiver accepts
  EOA and nested-Safe owners only, so a Safe with a passkey (WebAuthn) owner cannot use signed
  mode. Deferred past the first release.

## 7. A provider per destination

A conduit uses one provider for every destination. Whether one transmitter can use a different
provider for each, with every receiver still at its address, is an open design question
([#205](https://github.com/crossecute/protocol/issues/205)).

## CCIP 2.0 production enablement

Before enabling V3, complete the
[deployment checks](../contracts/evm/deploy/CHECKS.md#ccip-20-options) for lane versions,
native VM deployment and delivery gas, and production executors and verifiers. Track
results in [deployment issue #118](https://github.com/crossecute/protocol/issues/118).
