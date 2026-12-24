# Safe-signed dispatch measurements

Measured 2026-12-24 at code commit `1c9e8fd` (Forge 1.8.1). These are execution-gas
observations, not live provider fee quotes.
No fork RPC was configured; no transaction was broadcast.

These tables describe the named code commit. The receiver's selected-head/graph bootstrap
and linked authority verification are specified in [safe-authority-updates.md](../safe/safe-authority-updates.md),
with measurements in [updates.md](authority-109/updates.md). OFT runtime
and bootstrap sizes are recorded under
[signed OFT transport](../safe/safe-signed-dispatch.md#layerzero-oft-signed-transport).

## Production Paris receiver

`contracts/evm/test/signed/SignedDispatchGas.t.sol` compiles the real Hyperlane receiver
and shared authority verifier with production Solidity 0.8.28, Paris, optimizer 200,
without via-IR or metadata. Owner signatures are genuine ECDSA signatures. Child
approval evidence is independently signed. The real-Safe source integration is measured
separately below because its guard needs a different compiler/EVM target.

Before each sample, `vm.cool` resets account and storage access warmth for the receiver,
its implementation, the authority library and the application target. Figures include
an external call and ABI encoding/decoding, but exclude transaction intrinsic/calldata
charges, transport verification and relayer transaction overhead. `initializeSigned`
excludes CREATE2, the base initializer, transceiver address validation and setup
application calls. The bootstrap body is the authority records and empty setup calls; it
carries no signatures or evidence (#148), so inline and cached graphs bootstrap alike. Its
size excludes the 192-byte outer signed envelope.
Standalone/Merkle sizes are complete protocol wire bundles, including evidence.

All baseline cases use one application call and an empty proof/attribute list. The
large parent is 2-of-2, owning a 10-of-13 child and a 5-of-7 child. The combined case adds
ten application calls, eight proof siblings and one 256-byte attribute. Other variants
change only the named dimension. Merkle is measured after standalone, so the sink's
state is already nonzero: the two gas columns are not an isolated comparison of formats.

| Graph / variant | initializeSigned gas | Standalone gas | Merkle gas | Bootstrap body bytes | Standalone bytes | Merkle bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 2-of-3 EOA | 434,181 | 208,547 | 197,210 | 800 | 1,376 | 1,600 |
| One inline child | 669,278 | 240,537 | 229,234 | 1,088 | 1,472 | 1,696 |
| One cached approval | 669,278 | 256,038 | 244,745 | 1,088 | 2,208 | 2,432 |
| Two nested levels | 904,382 | 274,505 | 263,165 | 1,376 | 1,568 | 1,792 |
| Shared child | 1,187,739 | 336,507 | 325,264 | 1,728 | 1,888 | 2,112 |
| 10-of-13 + 5-of-7 inline | 1,385,964 | 440,677 | 429,558 | 2,464 | 2,400 | 2,624 |
| 10-of-13 + 5-of-7 cached | 1,385,964 | 470,728 | 459,725 | 2,464 | 3,872 | 4,096 |
| 2-of-10 EOA | 631,721 | 241,433 | 230,096 | 1,248 | 1,376 | 1,600 |
| EOA, proof depth 8 | 434,181 | 208,547 | 204,575 | 800 | 1,376 | 1,856 |
| EOA, 10 calls | 434,181 | 284,341 | 267,532 | 800 | 3,968 | 4,192 |
| EOA, 256-byte attribute | 434,181 | 214,111 | 201,465 | 800 | 1,696 | 1,920 |
| Large cached, 10 calls, depth 8, attribute | 1,385,964 | 553,308 | 542,714 | 2,464 | 6,784 | 7,264 |

An eight-sibling proof adds 256 wire bytes; ten calls add 2,592 bytes in this fixture.
A 256-byte attribute adds 320 bytes including array/element framing. Increasing the
stored EOA owner count from 3 to 10 adds 448 bootstrap bytes and about 198k initialization
gas while keeping the 2-signature quorum, and about 33k gas to each later verification.
Nesting adds stored records and message-domain checks. In standalone and Merkle wires, cached
approvals replace inline child payloads with complete signed Safe transactions, increasing
the size.

## Source integration with Safe 1.5.0

`contracts/safe-guard/test/SignedDispatchIntegration.t.sol` uses actual Safe proxies,
the actual Crossecute guard (its inspection harness adds no overrides), actual
Hyperlane transceivers, transmitters and receivers, and a mock mailbox only. Source chain
10 and destination chains 8453/42161 use separately registered deployers so all three
chains' contract state can coexist in one test EVM. The stateless deployer is copied to
its canonical address for this test build; this does not assert production deployment
bytecode parity. Each endpoint derives real signed conduit addresses from its registry.

The guard project uses Solidity 0.8.30, Cancun, via-IR, optimizer 200. Source numbers
include Safe signature checks, guard staging/consumption, nested-evidence collection,
and the mock mailbox's persistent journal of every payload byte. They exclude intrinsic
transaction gas, prior leaf publication/child approvals, and real provider infrastructure.
They are reproducible fixture observations with ordinary within-test access warmth,
not production provider gas budgets. The source fixture's sink calldata is shorter than
the Paris fixture's, hence its standalone bundles differ by 96 bytes.

| Graph | Safe bootstrap gas | Safe send gas | Safe register gas | relayLeaf gas | Full bootstrap envelope bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| 2-of-3 EOA | 1,266,378 | 1,126,487 | 145,018 | 1,260,918 | 992 |
| One inline child | 1,497,873 | 1,203,730 | 168,554 | 1,335,782 | 1,280 |
| One cached approval | 1,479,307 | 1,643,957 | 151,792 | 1,781,701 | 1,280 |
| Two nested levels | 1,727,115 | 1,298,837 | 189,743 | 1,428,467 | 1,568 |
| Shared child | 2,029,260 | 1,603,360 | 234,503 | 1,725,151 | 1,920 |

Integration assertions cover: one-transaction staging/consumption/delivery and replay;
real cached `signMessage` approval collection and destination verification; nested/shared
child message domains; published two-destination tree parity and independent relay;
Safe nonces 42/43 in one batch, destination binding, and complete rollback on the second
source failure; an owner rotation followed by a bootstrap to a new chain that stores the
rotated graph, rejects the previous quorum and executes the new one; direct standalone and leaf submission
without source execution/publication; and source acceptance followed by destination
out-of-gas, unchanged destination nonce and a successful exactly-once direct retry.
`SafeBatchExecutorTest` separately covers Safe's `false` return path; the
installed guard refuses the nonzero payment-gas setting required to reach that path.

## Delivery gas decision

**The inherited 200,000 payload and 1,000,000 bootstrap defaults are unsuitable as
general signed-delivery defaults. Always supply an explicit gas attribute for signed
provider delivery.** Every standalone sample exceeds 200k. `initializeSigned` alone exceeds
the 1m bootstrap default for the shared-child graph (1,188k) and the large graph (1,386k),
before deployment, transceiver work and setup calls. An unbounded
authority graph and arbitrary application calls admit no universally sufficient constant.
#108 intentionally adds neither resource caps nor a minimum gas floor.

Simulate the exact bundle against the destination's provider entry point and current
state. For bootstrap, simulate the entire destination transceiver call, not just
`initializeSigned`. Budget a margin for provider framing, chain-specific costs and the
application, and recheck the provider's own lane gas cap. A limit such as 700,000 covers
the measured Paris payload samples, the largest at 553k, with some margin, but is not a
guarantee for another application or provider. Use `GasAttribute.forMultisig(provider, estimatedGas)` from
`contracts/evm/script/deploy/GasAttribute.sol`:

| Binding | Explicit gas input |
| --- | --- |
| LayerZero | `GasAttribute.layerZero(gas)`; Type-3 lzReceive options |
| CCIP | `GasAttribute.ccip(gas)`; EVMExtraArgsV2 gasLimit |
| Hyperlane | `GasAttribute.hyperlane(gas)`; hook gas-limit metadata |
| OP Stack L1/L2 | `GasAttribute.opStack(gas)`; messenger minimum gas |
| Wormhole | Signed executor quote plus gas in its execution attribute, or publish-only and manually deliver with enough gas |
| OP Stack L2/L2 | Relayer selects execution gas; this binding accepts no gas attributes |

For Merkle delivery these attributes must be committed in the leaf before signing the
root; changing them requires a new leaf/root authorization. Direct submission ignores
provider options and is the bridge-independent retry path. Reverting destination
execution rolls back its replay state, but a successful source send stays marked used.

## Provider size and per-byte fee checks

The largest tested Merkle wire is 7,264 bytes, its standalone wire 6,784 bytes, and the
large bootstrap envelope is 2,656 bytes (2,464 + 192). These are a concrete realistic
sizing case, not upper bounds. There is no Crossecute payload cap. Further nesting,
approvals, signatures, calls or proofs can exceed any provider's configured limits.

| Provider | Size check against the measured case | Per-byte pricing / additional framing |
| --- | --- | --- |
| LayerZero V2 | 7,264 fits a lane configured for 10,000 bytes; query the actual send library's `getExecutorConfig(oapp, dstEid).maxMessageSize` before sending | Executor `getFee` takes message size. Pricing depends on lane/executor/options and treasury; no universal wei-per-byte rate. Use Endpoint `quote` with the exact bundle. |
| CCIP V1 EVM | 7,264 is below the documented 30-kilobyte service limit; the lane's actual `maxDataBytes` is authoritative | FeeQuoter uses destination payload-byte gas rates (including a high-rate threshold in v1.6.3), DA-byte gas, gas/token prices and multipliers. Call Router `getFee` on the exact `EVM2AnyMessage`. |
| Hyperlane EVM | Current upstream Mailbox has no universal body-size cap; deployed hooks, ISM and relayer policy can impose one. The 2-KiB cap in the Fuel implementation is not an EVM limit | The packed Hyperlane header adds 77 bytes; hook metadata is separate. Query `quoteDispatch` with the exact body and refund metadata. |
| Wormhole Core + Executor | No universal cap asserted for all Core/executor deployments; validate the selected route and relay provider's acceptance of the complete payload | Binding adds 34 destination bytes. A VAA adds 57 header bytes plus 66 per guardian signature; executor quote and Core messageFee determine price. |
| OP Stack L1/L2 | Check the deployed portal/messenger's transaction/resource limits; no single cross-chain byte cap is assumed | Recipient calldata is 68 bytes plus the 32-byte-padded wire; L1 data/resource metering contributes to source gas. Binding's native fee quote is zero. |
| OP Stack L2/L2 | Check the chain's actual interop configuration, transaction limit and relayer acceptance; not asserted deployed | Same 68-byte recipient-call framing. Binding quote is zero; relayer transaction costs remain. |

A provider cap is a configuration/deployment property. This local run does not certify
any live lane. To obtain a **numeric marginal fee per byte**, quote the same lane/options
at wire lengths `n` and `n + 32` in one block and compute `(fee(n+32)-fee(n))/32`, in source
native wei. Account for step thresholds and re-quote at each actual size. No fixed
numeric LayerZero or CCIP fee is invented from mock fees or from an unspecified lane.

Primary references checked 2026-11-11:

- [LayerZero SendLibBase: configured size cap and size-dependent executor quote](https://github.com/LayerZero-Labs/LayerZero-v2/blob/main/packages/layerzero-v2/evm/messagelib/contracts/SendLibBase.sol).
- [CCIP V1 EVM service limits](https://docs.chain.link/ccip/v1/evm/service-limits) and [v1.6.3 FeeQuoter configuration](https://docs.chain.link/ccip/v1/evm/api-reference/v1.6.3/fee-quoter).
- [Hyperlane EVM Mailbox](https://github.com/hyperlane-xyz/hyperlane-monorepo/blob/main/solidity/contracts/Mailbox.sol).
- OP Stack/Wormhole framing above follows the pinned local `OpStackMessage`,
  `OpStackInteropMessage` and `WormholeMessage` implementations.

## Sizes and reproduction

| Production contract | Runtime bytes | EIP-170 headroom |
| --- | ---: | ---: |
| CcipReceiver | 24,359 | 217 |
| LzOftTransmitter | 24,354 | 222 |
| LzTransmitter | 24,322 | 254 |
| ReceiverAuthority | 23,636 | 940 |
| LzReceiver | 23,576 | 1,000 |
| HyperlaneTransmitter | 23,389 | 1,187 |
| CcipTransmitter | 22,815 | 1,761 |
| SignedTransmitterLib | 12,483 | 12,093 |
| CrossecuteGuard (Cancun) | 23,763 | 813 |
| SafeBatchExecutor (Cancun) | 699 | 23,877 |

CI fails if `forge build --sizes src` finds a production contract over the limit.

```bash
# Run each group from the repository root.
(cd contracts/evm && forge test --match-contract SignedDispatchGasTest -vv)
(cd contracts/evm && forge build --sizes src)
(cd contracts/safe-guard && forge test --match-contract SignedDispatchIntegrationTest -vv)
```
