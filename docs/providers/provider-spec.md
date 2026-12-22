# Message provider compliance

What a message provider binding must implement to be a fully supported transport for this
protocol, and what the provider protocol itself must be capable of before a binding is
worth writing.

[`message-flow.md`](../architecture/message-flow.md) describes the two paths and
[`encoding.md`](../architecture/encoding.md) the payload formats. This file is the contract between those
designs and a transport: everything a binding MUST satisfy, everything it MUST NOT do, and
the fixed set of tests that decide whether it did.

**This file is normative, and only that.** Everything in it is a requirement on a binding
or on the provider behind one, checkable against this repository. What we know about
transports we do not control, and about standards that are still drafts, lives in
[`provider-research.md`](https://github.com/crossecute/research/blob/main/protocol/provider-research.md). That file goes stale when somebody else
ships a release, not when this protocol changes. Keeping the two apart is what stops the
staleness sitting inside a document people read as a specification. Findings
there that produced obligations are cited from the rules here.

**The core contracts speak ERC-7786 directly.** `TransmitterBase` is an
`IERC7786GatewaySource` and `ReceiverBase` an `IERC7786Recipient`, so a binding attaches a
GATEWAY rather than translating a bespoke send. That narrows what a binding is, and several
rules below narrowed with it;
[the research half](https://github.com/crossecute/research/blob/main/protocol/provider-research.md#3-erc-7786-as-a-transport) records what the
standard gives up in exchange.

Nothing here is LayerZero-specific. LayerZero is used for worked examples because it is the
first binding, and its findings are recorded in
[`provider-research.md`](https://github.com/crossecute/research/blob/main/protocol/provider-research.md#8-layerzero-as-a-native-binding).

Keywords MUST, MUST NOT, SHOULD and MAY are used in the RFC 2119 sense.

## Contents

| | |
| --- | --- |
| [1. Terms](#1-terms) | what a provider, a binding, a conduit, a route and a counterpart are |
| [2. Provider prerequisites](#2-provider-prerequisites-the-go-or-no-go-checklist) | P1-P15, the go or no-go checklist, before any code |
| [3. The contract set](#3-the-contract-set) | the files a binding is |
| [4. The seams](#4-the-seams) | every abstract member to answer, and where |
| [5. Normative rules](#5-normative-rules) | R1 send, R2 quote, R3 receive, R4 byte forms, R5 codec, R6 init, R7 fees, R8 parity, R9 write-once |
| [6. Configuration](#6-configuration-a-compliant-deployment-performs) | the deployment, in order |
| [7. Prohibitions](#7-prohibitions) | the thirteen individually tempting mistakes |
| [8. The compliance suite](#8-the-compliance-suite) | C1-C38, and which four would otherwise be found in production |
| [9. Worked skeleton](#9-worked-skeleton-an-erc-7786-gateway-binding) | a gateway binding, abbreviated to the compliance-relevant lines |
| [10. Checklist](#10-checklist) | every line true, and the binding is done |

---

## 1. Terms

| Term | Meaning |
| --- | --- |
| **provider** | The third-party transport: LayerZero, CCIP, Hyperlane, Wormhole, and OP Stack as two providers, `op-stack-l1-l2` and `op-stack-l2-l2`. |
| **binding** | The contracts in this repo that attach a provider to the protocol. |
| **conduit** | A `Proxy` at `keccak256(abi.encode(owner, salt, homeChainKey))`: a transmitter at home, a receiver everywhere else. One address on every parity chain whose transceiver the same deployer deployed; a chain added after a deployer rotation has another ([R8.5](#r8-storage-and-address-parity)). |
| **transceiver** | The shared contract, one per provider per chain, owned by the governor's own conduit there. It creates transmitters for conduits homed on its chain and receivers for conduits homed elsewhere. |
| **home** | The chain a conduit was created on, chosen by its owner. Part of the conduit's address, and authenticated as the origin of its bootstrap. |
| **route** | A chain's canonical ERC-7930 chain identifier, stored per chainKey by `setRoute`. A provider's own name for the chain (an eid, a selector, a domain) is a separate provider id, in `ProviderChainId`. |
| **counterpart** | The address of the transceiver on the other chain, in that chain's own format. |
| **chainKey** | `keccak256(canonical ERC-7930 chain identifier)`. The protocol's only chain name. |

**Two channels, and both are the binding's responsibility.**

- **Path A**, the steady state: conduit to its own conduit, direct. The transceiver is not
  in this path. Every conduit is therefore its own provider endpoint.
- **Path B**, bootstrap: the home's transceiver to the destination's, once per (conduit,
  chain), plus the destination's report back where it diverges. The transceiver is the
  endpoint here.

That is why a binding is three concrete contracts and not one adapter: the endpoint role
lands on the transmitter, the receiver, and the transceiver independently.

---

## 2. Provider prerequisites: the go or no-go checklist

Before any code is written, the provider must be able to do all fifteen of these. A "no" on
any of P1 through P10 disqualifies the provider outright; P11 through P14 are costs rather
than blockers, and each has a stated fallback. P15 is not about the provider at all: it is a
per-destination check, and a chain that fails it is one this protocol cannot stand a
conduit up on however good the transport is.

| # | Requirement | Why the protocol needs it |
| --- | --- | --- |
| **P1** | Carry an arbitrary `bytes` body, sender-chosen, no schema imposed | `_sendMessage` is the only send primitive and it carries `bytes`. Payloads, bootstrap envelopes, and reports all use it. |
| **P2** | Any contract may be its own endpoint, permissionlessly | Path A is conduit to conduit. If receiving requires provider governance to whitelist an address, every user's conduit needs an approval and the protocol does not work. |
| **P3** | Deliver to an address the sender chose, not one the provider assigns | The conduit address is fixed by CREATE2 before the conduit exists. A provider that mints or assigns the destination address breaks address parity, which is the whole product. |
| **P4** | Report the source chain and source address to the receiving contract | `_onInbound(route, sender, message)` cannot authenticate without both. A provider that reports only "some peer" is not authenticable at our layer. |
| **P5** | Unordered delivery | Ordered lanes turn one permanently-failing message into a halt on that lane. See [Failure handling](../architecture/message-flow.md#failure-handling). |
| **P6** | Permissionless retry of a failed message | Execution runs inside the delivery callback, so a revert must be a retry and not a loss. |
| **P7** | **Exactly-once execution of a message that succeeded** | Path A runs a call array on arrival with no commitment, no nonce, and no id of its own, so a second delivery would run the payload a second time. Nothing in this repo prevents that, and the transport is the only layer that can. It composes with P6 rather than fighting it: mark consumed, then call the receiver with a plain external call, so a success is terminal and a revert rolls the mark back. See [R3.5](#r3-receive) and [the research half](https://github.com/crossecute/research/blob/main/protocol/provider-research.md#1-what-each-transport-guarantees-about-replay). |
| **P8** | Fee payable at source in native currency, from `msg.value` | Signers transact only at home. A provider requiring a fee token per chain reintroduces the funding matrix the protocol exists to remove. |
| **P9** | **Quote that fee at source, as a `view`, on-chain** | The fee is not knowable off-chain from first principles: it depends on payload length, destination gas, and the provider's own price feed. The transmitter prices every send and bootstrap in the same call and pays exactly the answer, so a provider without an on-chain quote cannot be sent through at all. See [R2](#r2-quote). |
| **P10** | No deployment-time registration that changes an address | Anything requiring the conduit to be deployed by a provider factory, or to hold a provider-issued id in its initcode, moves the address and breaks parity. Implementation-level immutables are fine: they never reach `Proxy`'s initcode. |
| **P11** | Send from inside a delivery callback, funded from contract balance | A diverging transceiver's receiver report is sent from inside the bootstrap callback where `msg.value` is zero. Fallback: the report is sent in a separate transaction by a relayer, which weakens the bootstrap to two steps. |
| **P12** | Per-message destination gas or execution options | Carried as ERC-7786 `attributes`. Fallback: the binding hard-codes a default and payloads above it fail on arrival. |
| **P13** | Support for the target chain set, including the non-EVM ones in scope | A provider that reaches only EVM chains is usable, but the Move, Solana, and Starknet work in [`todo.md`](../todo.md#4-post-launch-non-evm-destinations) stays blocked on a second provider. |
| **P14** | An upgradeable-safe SDK: namespaced storage, no constructor-only state on the proxy | Conduits are proxies and transceivers are proxies. An SDK that stores in sequential slots forces a layout freeze on every contract it mixes into. |
| **P15** | **Every destination chain permits contract creation by an arbitrary `tx.origin`** | Not a property of the provider but of the chain, and it is P2 one layer down. A conduit is created inside the inbound delivery callback, so the origin is the provider's relayer, not us and not the owner. A chain that gates creation on an allowlist therefore makes bootstrap work only for allowlisted relayers and takes [P6](#2-provider-prerequisites-the-go-or-no-go-checklist)'s permissionless retry with it. Path A is unaffected, since a send creates nothing. Verified live on two LayerZero destinations, DFK Chain and Dexalot, where the provider's own executor key holds no deploy role and bootstrap therefore cannot happen at all: see [the research half](https://github.com/crossecute/research/blob/main/protocol/provider-research.md#chain-level-deployment-permissioning-which-breaks-bootstrap-and-not-sends). Check it per destination by reading the allowlist for the relayer's signing key, not for any contract. |

**Prefer a provider's native SDK over its ERC-7786 gateway, where it offers both.** A
gateway satisfies P1 through P4 cleanly and would be less code. But ERC-7786 defines no
quote at all, so P9 fails outright and the whole quote surface goes dead for that binding.
See [the research half](https://github.com/crossecute/research/blob/main/protocol/provider-research.md#3-erc-7786-as-a-transport) for how a 7786 binding would map and what
else it gives up.

**P2 and P3 together are the real filter.** They are what "a conduit is its own endpoint"
means, and they are the claim the entire redesign rests on. Verify them against the
provider's actual code, not its documentation, before writing anything else.

Every binding here quotes on-chain with a `view`: LayerZero's `endpoint.quote`, CCIP's
`getFee`, Hyperlane's `quoteDispatch`, and for Wormhole Core's `messageFee` plus the price a
relay provider's signed quote states, which the caller fetches off-chain and passes as an
attribute: the Executor has no on-chain price on these chains (#53). A publish-only send, for
a sender that cannot hold a quote until it lands, has a provider quote of Core's fee alone.
Both OP Stack provider quotes are zero: a deposit is paid in burned gas, and an interop message by its relayer.
The transmitter's public quote adds the Crossecute fee defined in R7.7.

---

## 3. The contract set

A binding is a handful of files under `src/protocols/<provider>/`, plus
`<P>DivergentTransceiver.sol` where the provider reaches zkSync or Tron.

| File | Extends | Role |
| --- | --- | --- |
| `<P>Message.sol` | library | The shared send, quote, and attribute code, called by the transmitter and the transceiver. Public, and so linked, where inlining it would put a transceiver over EIP-170 (`WormholeMessage`, `LzMessage`). |
| `<P>Transmitter.sol` | `SignedTransmitter` (`OwnableTransmitter`, which is `TransmitterBase` + `OwnableUpgradeable`, plus Safe-signed mode) | The per-user conduit at home. Sends on path A. Unsigned or signed, as the transceiver chose at creation ([`safe-signed-dispatch.md`](../safe/safe-signed-dispatch.md#implementation)). |
| `<P>Receiver.sol` | `ProviderReceiver`, or `SignedReceiver` where setup goes beyond the gateway grant; both reach `ReceiverBase` through `SignedReceiver` | The per-user conduit on every other chain. Receives on path A. `ProviderReceiver` supplies `initialize`, which grants `GATEWAY_ROLE` to `_providerGateway()` and then runs `__ReceiverBase_init`; LayerZero and `op-stack-l1-l2` declare their own initializer instead, since they set a peer or take the gateway as an argument. |
| `<P>Transceiver.sol` | `ProviderTransceiver` (`TransceiverBase` + `ProviderChainId`) | Both ends of path B: sends bootstraps and reports, receives both. The provider's wiring is an abstract `<P>TransceiverBase` in the same file, which the standard EVM `<P>Transceiver` and the zkSync/Tron variants share. `ProviderTransceiver` only where a provider-native chain id survives; for `op-stack-l1-l2` the id is the address of the messenger that reaches the chain; `op-stack-l2-l2` names a chain by its chain id, which the recipient carries, so it extends `TransceiverBase` directly, as does a gateway binding under ERC-7786. See [§9](#9-worked-skeleton-an-erc-7786-gateway-binding). Each constructor takes the chain's `TransceiverExtension` and passes it to `TransceiverBase`, which runs every selector it does not declare there (#70). |
| `<P>DivergentTransceiver.sol` | `ZkSyncTransceiver` or `TronTransceiver`, beside `<P>TransceiverBase` | The same transceiver on zkSync or Tron, which derive conduit addresses their own way. Each override only names both bases. Its implementation names `ZkSyncTransceiverExtension` or `TronTransceiverExtension`, which derive alike. |

Where the provider sits, on each path. Path A carries every ordinary message and touches
only the two conduits:

```mermaid
flowchart LR
    Tx[Transmitter] -->|"_sendMessage"| Gw[provider gateway]
    Gw -->|"the SDK's inbound callback"| Rx[Receiver]
```

Path B runs once per chain, between the home's transceiver and the destination's, with the
report coming back only where `addressesDiverge` is set:

```mermaid
flowchart LR
    Home[Transceiver at home] -->|"_sendMessage"| Gw[provider gateway]
    Gw -->|"inbound callback → _onInbound"| Dest[Transceiver at the destination]
    Dest -.->|"_reportReceiver"| Gw
    Gw -.->|"_onInbound"| Home
```

Three contracts, one gateway, and the same two seams on every one of them: `_sendMessage`
outbound and the SDK's callback inbound.

**`<P>Message` is not optional structure, it is the deduplication that keeps them in
agreement.** Fee handling, attribute decoding, the recipient byte form, and the sender byte
form must be identical across the transmitter and the transceiver. Otherwise authentication
silently diverges between path A and path B, and a quote stops predicting its own send.
Writing them once is what makes that structural. It declares no storage of its own, except
where it owns replay (R3.5), in an ERC-7201 slot.

---

## 4. The seams

Every abstract or virtual member a binding must answer, and where.

### 4.1 Required on all three contracts

The receiver does not inherit `OutboundBase` and never sends, so the first two rows bind
the transmitter and the transceiver.

| Seam | Declared in | Obligation |
| --- | --- | --- |
| `_sendMessage(bytes recipient, bytes payload, bytes[] attributes, uint256 value)` | `OutboundBase` | MUST override, returning zero once the provider has the message ([R1](#r1-send)), and MUST pay the provider from `value` rather than from `msg.value`. There is no default: a contract that omits it does not compile. See [R1](#r1-send) and [R7.1](#r7-fees-and-value). |
| `_quoteMessage(bytes recipient, bytes payload, bytes[] attributes)` | `OutboundBase` | MUST override, `view`, same arguments as the send. There is no default; a provider that cannot quote on-chain overrides it to revert `QuoteNotImplemented`, which also reverts every send, since the entry points price themselves. See [R2](#r2-quote). |
| the provider's inbound callback | the SDK | MUST route into exactly one protocol funnel and nothing else. See [R3](#r3-receive). |

### 4.2 Required on the transmitter

| Seam | Declared in | Obligation |
| --- | --- | --- |
| `_checkOwner()` | `TransmitterBase._checkOwner` | Answer from the SDK's own ownership if it brings one, otherwise from `OwnableUpgradeable`. Note `TransmitterBase` uses `onlyConduitOwner`, not `onlyOwner`, precisely so an SDK's `onlyOwner` does not collide. |
| `initialize(address owner, address transceiver, bytes32 salt)` | `ITransmitterInit`, in `TransceiverCore.sol` | MUST exist with that exact signature, or the transceiver's `_conduitInitializer` MUST be overridden to encode a different one. |

### 4.3 Required on the receiver

| Seam | Declared in | Obligation |
| --- | --- | --- |
| `initialize(...)` | `IReceiverInit`, in `ReceiverBase.sol` | Where the only setup is the gateway grant, extend `ProviderReceiver` and answer `_providerGateway()`. Otherwise declare a binding-specific one, do provider setup, then call `__ReceiverBase_init` last so the bootstrap payload runs against a configured provider. Never `super.initialize`; see below. |
| an owner or delegate | none today | If the SDK needs an owner-gated config surface on the conduit, the receiver's initializer MUST carry the owner. `_conduitInitializer` is `virtual` on the transceiver for exactly this. |
| nothing else | | A binding MUST NOT expect the transceiver to reach a receiver after creation. `commit`, `cancel`, and `execute` are gated on the transmitter alone; the initializer is the transceiver's only call, ever. |

### 4.4 Required on the transceiver

| Seam | Declared in | Obligation |
| --- | --- | --- |
| nothing for authority | `OwnableUpgradeable`, via `TransceiverBase` | There is no seam to answer. The owner is derived at initialization (`TransceiverExtension.initializeBase`, which `__TransceiverBase_init` runs and checks) from the config's governor owner, salt, and home: the governor's own conduit on this chain. A binding MUST NOT bring a second ownership implementation: an SDK using OpenZeppelin's own `OwnableUpgradeable` shares this one, which is correct, but two different systems over the same operations would mean an authority gated on one is exercisable through the other. |
| nothing for the roles | `Roles.grantRole` | Named in the config's `gateways`, or granted inside the initializer with `_grantInitialRole(GATEWAY_ROLE, endpoint)`, which is `onlyInitializing`; `ProviderTransceiver.__ProviderTransceiver_init` does it for the provider's own endpoint. A binding MUST NOT add a grant path and MUST NOT expect one: after the arming call no caller of any kind can add a member. |
| `initialize(TransceiverConfig)` | convention | MUST call `__TransceiverBase_init(c)`, or `__DivergentTransceiver_init(c, hash)` on zkSync and Tron. The config carries the gateways, both conduit implementations, the governor's owner, salt, and home, and the chain's treasury. |
| `addressesDiverge` | not an argument | A binding MUST NOT take it from the caller. It has to agree with `_conduitAt`, so the standard EVM initializer stores false and the divergent init true, alongside the conduit bytecode hash its compiler produces. See `LzTransceiver` against `LzZkSyncTransceiver`. |
| `_conduitInitializer(owner, salt, homeChainKey, sourceTransmitter, calls)` | `TransceiverBase._conduitInitializer` | Override to fold provider setup into the transmitter's or receiver's initializer, and to carry the owner if the SDK needs one. `sourceTransmitter` is the address the bootstrap carried, which the receiver must authenticate. There is no second chance: `Proxy` locks in the same call that arms it. |
| the provider id table | `ProviderChainId`, via `ProviderTransceiver` | Each binding's `setProviderId`, typed to its provider's id (eid, selector, domain, Wormhole chain id or messenger address), over `_setProviderId`, write-once. The inbound callback maps the delivery's origin id back to a route with `_onProviderInbound`, so an unmapped origin reverts and a mapped one goes through the base's counterpart check. |
| nothing for routing | | The base's `setRoute(chainKey, identifier)` stores an ERC-7930 chain identifier. `routeFor` / `chainKeyOfRoute` / `hasRoute` / `routeTo` read the routing state. |
| the receiver report | `_reportReceiver`, in the base | Nothing to override. The base sends it from `_bootstrapInbound` when `addressesDiverge` is set, through the same `_sendMessage` the binding already implements. What a binding owes it is [R7.3](#r7-fees-and-value): the nested send is funded from the transceiver's float. |

**Why the receiver's initializer is the shape it is.** `__ReceiverBase_init` is
`internal onlyInitializing` and the external `initialize` is a thin `initializer` wrapper,
and that is the only arrangement a binding can hook. The three alternatives all fail:

- Calling `super.initialize` first runs the payload against an unconfigured provider, which
  is the ordering the guard exists to prevent.
- Configuring first and then calling it reverts, because the SDK's own `onlyInitializing`
  setup would run while `_initializing` is still false.
- Declaring `initializer` on both reverts `InvalidInitialization`, since a nested
  `initializer` on a contract that already has code is not a valid top-level call.

So: own `initialize`, provider setup, `__ReceiverBase_init` last.

**It also carries the conduit's owner where the SDK needs one.** A binding whose SDK wants
an owner-gated config surface declares its own initializer signature carrying it and
overrides `TransceiverBase._conduitInitializer` to encode that selector. No address
moves: initializer calldata is not in the initcode.

### 4.5 Deliberately absent

A binding MUST NOT expect any of these, and MUST NOT add them.

- **No authentication seam.** `_authenticateOrigin` is answered by
  `TransceiverBase._authenticateOrigin`, not by a binding. This is
  deliberate: a transceiver decides which cross-chain payloads are authentic, and leaving
  that per provider is how one provider ships without it.
- **No message-type seam.** A conduit's channel carries one shape. Transceiver envelope
  kinds are defined in `Envelope` and checked by the base decoders; a binding passes the
  message through untouched.
- **No registry pointer on a conduit.** A transmitter holds no registry and knows no
  routes, by design. It resolves through its transceiver: see [R1](#r1-send).
- **No provenance seam.** Grading and suspension are the registry's, applied by the base
  transceiver in `_counterpartOn`.

---

## 5. Normative rules

### R1. Send

`_sendMessage` MUST put `payload` on the wire addressed to `recipient`, and MUST revert if
it cannot. It returns ERC-7786's `sendId`, which is zero once the message is away:
`TransmitterBase.sendMessage` emits `MessageSent` with this value and returns it, and ERC-7786
reads a non-zero id as a further step still owed. A native binding MUST return zero and MUST
NOT return its provider's own message id (LayerZero's guid, CCIP's `messageId`), which stays
in the provider's events; `ProviderSendSpec.test_aCompletedSendReturnsZero` holds this. A
binding over an ERC-7786 gateway returns that gateway's `sendId`, MUST NOT discard a
non-zero one silently, and either performs the second step or refuses gateways that need
one, saying which in its NatSpec ([§9](#9-worked-skeleton-an-erc-7786-gateway-binding)).

**R1.1 The recipient arrives built, and the binding MUST NOT re-derive it.** It is a
binary interoperable address naming its own chain, so there is no chain id to resolve and
no route table to consult inside `_sendMessage`. `OutboundBase._recipientOn` builds
the recipient from the stored ERC-7930 chain identifier and counterpart address.

**R1.2** Governance configures the transceiver's routes. A transmitter records its own
destination identifiers during bootstrap, with no per-conduit route setter. `routeTo`
returns the identifier stored by the contract being queried.

**R1.2.1** Every `bytes` argument on the conduit's own surface MUST have a public builder
that produces it, and a binding MUST NOT remove one. `Erc7930` is a library of `internal`
functions, so an integrator cannot reach it. `recipientOn` (for a destination this conduit
has bootstrapped), `chainIdentifierFor`, `payloadForCalls`, `payloadForElements`, and
`bootstrapPayload` are the only way to construct these values without reimplementing the encoding. A wrong interoperable address is a message addressed
nowhere, not a revert.

**R1.3** The destination on path A is the counterpart the conduit recorded for that chain,
which `TransmitterBase` enforces on every recipient, and a binding MUST NOT substitute its
own notion of a peer. Where the SDK insists on a peer table, the binding SHOULD populate it
from `counterpartOn(chainKey)` rather than from `address(this)`: the two agree only where both
this chain and the destination use Ethereum's CREATE2 formula and their transceivers were
deployed by the same deployer, and differ wherever either is zkSync or Tron, or a deployer
rotation separates them, where deriving the peer names an address that holds no receiver.

**R1.4** The recipient on path B is built by `_recipientOn(chainKey)` from the route and
`_counterpartOn`. A binding MUST NOT assume the address half is 20 bytes without checking
the chain type.

**R1.5** `attributes` are decoded only inside the binding, and without a gas attribute the
binding MUST send `_defaultGas(payload)`: `DeliveryGas.BOOTSTRAP` for a bootstrap,
`REPORT` for a report, `PAYLOAD` for a conduit's payload. Never zero gas, and never the
gateway's own default, which is not sized for a conduit creation (#52). A gas attribute
replaces the default with no floor, and sizing it is the sender's job: a delivery short of
gas reverts whole, and every provider in scope lets anyone retry it at a higher limit
([provider-research §1](https://github.com/crossecute/research/blob/main/protocol/provider-research.md#1-what-each-transport-guarantees-about-replay)).
The optional CCIP V3 attribute uses zero gas to select the bounded protocol default;
its legacy V2 attribute retains its existing gas semantics. Wormhole
requires one of its two attributes: the signed quote, whose gas limit of zero means the
default, or publish-only, which pays no relay provider and so names no gas. A binding MUST answer `supportsAttribute`
honestly, and a gateway that refuses an attribute it does not know is behaving correctly.

**R1.6** A send to an unconfigured destination MUST revert, not succeed. `routeFor` reverts
`NoRouteFor` and `_requireBootstrapped` reverts `NotBootstrapped`; a binding that catches
either and falls back is non-compliant.

**R1.7** Path A is reachable only after path B has run for that destination.
`TransmitterBase` refuses a send to a chainKey it has not recorded a bootstrap for, and
refuses a second bootstrap to one it has. A binding inherits both gates and MUST NOT add a
send entry point that bypasses them: the peer address on an un-bootstrapped chain holds no
code, so such a send is a fee spent on a message that cannot be delivered.

**R1.8** No bootstrap, or quote of one, is accepted for a chain whose transceiver the registry has
not marked live for this provider (`DestinationNotLive`). `TransceiverBase` enforces it. Path A
needs no check of its own: a conduit sends only to a chain it bootstrapped, and its stored
receiver there exists only because that bootstrap passed. `Live` is the registry owner's mark,
set after the deployment is checked without the deployer's help (§6), and is never undone. Until
then the predicted address may hold code the deployer chose, because the implementation is not
part of the CREATE2 address. A binding inherits the gate and MUST NOT add a bootstrap around it.
A receiver report answers a delivery already authenticated from that chain and is not gated.
Inbound authentication is not gated either: it uses the registry's prediction as soon as the
provider is added on a chain, `Pending` included, so a route, id, or peer to a chain MUST wait for
`markLive` (`deploy/README.md`, "Marking a chain live").
`layerzero-oft` has no transceiver and no deployer: its factory is deployed with fixed arguments,
and each receiver address is bound to the OFT and proof root its bootstrap names.

### R2. Quote

Every send has a fee, and the fee is not derivable off-chain from first principles: it is a
function of the payload's exact bytes, the destination gas the payload needs, and the
provider's own price feed at that block. The transmitter therefore asks on-chain, in the
same call as the send ([R2.6](#r2-quote)), and the public quotes let a caller size the
balance it pays from ahead of time.

**R2.1 The seam.** `_quoteMessage` MUST be overridden alongside `_sendMessage` and MUST
mirror it exactly:

```solidity
/// @notice What `_sendMessage` would cost, in this chain's native currency.
function _quoteMessage(
    bytes memory recipient,
    bytes memory payload,
    bytes[] memory attributes
) internal view virtual returns (uint256 nativeFee) {
    revert QuoteNotImplemented();
}
```

**R2.2 It MUST be `view`.** A quote that writes state cannot be called from an off-chain
`eth_call` in the same block as the send it prices, which is the only way it is ever used.
A provider whose quote is not `view` fails [P9](#2-provider-prerequisites-the-go-or-no-go-checklist)
and the binding MUST document the fallback rather than making the seam non-view. Making
`_quoteMessage` mutable would force the whole read surface below to be mutable too, and a
`quoteMessage` that cannot be `eth_call`ed is not a quote.

**R2.2.1 A binding MUST NOT try to derive the fee by simulating its own send, and it could
not if it tried.** The idea is the obvious one and it fails for three independent reasons,
recorded here so nobody rediscovers them:

- `STATICCALL` forbids `LOG`, and every send emits. ERC-7786 requires a `MessageSent`
  event and every native SDK logs too, so the simulation reverts at the first log, before
  reaching anything worth reading.
- `STATICCALL` cannot carry value, so a fee-taking send cannot be simulated at all. The
  question becomes "does this succeed with nothing attached", whose answer is always no.
- There is nothing to read even if it ran. A send returns a message id, not a price. It
  consumes `msg.value`; it never computes a number to hand back.

The mutating variant (perform the send, revert with the answer, call it through `eth_call`
so the state change is discarded) is a real pattern and is how Uniswap's quoter works. It
is still refused here. It requires the gateway to reveal the fee somehow, it needs a
balance override to fund the simulation, and it would make the whole read surface above
non-view, which is the property R2.2 exists to protect.

**R2.2.2 Checking a quote is off-chain, and it measures rather than searches.** The
constraints in R2.2.1 are the EVM's static context, and a simulator is not bound by them. A
Foundry fork test or script can call the actual send against the real endpoint and read the
exact net cost off the paying conduit's balance:

```solidity
uint256 snap = vm.snapshotState();
vm.deal(address(transmitter), 100 ether);
uint256 before = address(transmitter).balance;

bytes memory recipient = transmitter.recipientOn(destinationChainId);
bytes memory payload = transmitter.payloadForCalls(calls);   // or payloadForElements

vm.prank(owner);
transmitter.sendMessage(recipient, payload, attributes);

uint256 fee = before - address(transmitter).balance;   // charged minus refunded, exactly
vm.revertToState(snap);
```

That is one call and an exact number, not a bound from bisection, because the refund lands
back on `_refundTo()` and the delta is therefore the net, including the Crossecute fee on
fee-aware transmitters. [C11](#8-the-compliance-suite) checks the provider-only quote against
its provider send seam. Receiver reports use that provider-only quote too when an operator
sizes the float under [R7.5](#r7-fees-and-value).

It is not a substitute for a missing quote. The transmitter prices each send on-chain
([R2.6](#r2-quote)), so a binding whose `_quoteMessage` reverts `QuoteNotImplemented` can
send nothing, and its provider fails [P9](#2-provider-prerequisites-the-go-or-no-go-checklist).

**R2.3 It MUST price the exact bytes the send would carry.** The quote is taken over
`Payload.encodeCalls(calls)` or `_bootstrapEnvelope(owner, salt, transmitter, calls)`, the same
function `sendMessage` puts on the wire, not over an estimate of the length. LayerZero and
CCIP price per byte. Hyperlane's default interchain gas paymaster prices the gas limit the
sender names and never reads the length, but `quoteDispatch` hands the body to every hook, so
a configured hook can. Wormhole's Executor and the two OP Stack providers do not, and the rule
costs them nothing. This is what makes a quote a number the send can pay rather than a number it must
pad, and it is why the public surface below takes exactly `sendMessage`'s arguments.

**R2.4 It MUST use the same route, destination, and options resolution as the send.** Any
divergence between `_quoteMessage` and `_sendMessage` is a quote that prices a different
message than the one that goes out. In practice this means both call one shared internal
helper for recipient construction and one for attribute decoding, which is
[§3](#3-the-contract-set)'s argument for `<P>Message` restated.

**R2.5 It MUST revert exactly where the send would.** An unconfigured route, an
unroutable destination, or a counterpart below the provenance bar MUST fail the quote too.
A quote that succeeds where the send fails tells a caller the operation is ready when it is
not, which is worse than no quote at all.

**R2.6 The entry point consults it; `_sendMessage` MUST NOT.** `sendMessage` and each
bootstrap call the quote in the same call as the send and pay exactly its answer from the
transmitter's balance, reverting `InsufficientBalance` when the balance cannot cover it.
Taken in the same transaction, the price cannot move between quote and send, so a signer
approves a payload and never a price, and `msg.value` only tops the balance up. The cost is
one extra provider read per message. `_sendMessage` stays a plain spend of the `value` it is
handed, so a binding implements the same seam either way. A transceiver's receiver report
prices itself the same way.

**R2.7 It MUST NOT be cached on-chain.** A stored quote is a stale quote.

**R2.8 The native fee MUST be the whole answer.** Where a provider supports paying in its
own token (LayerZero's `lzTokenFee`), the binding MUST quote the native-only path, because
the protocol's funding model is native currency at home. A binding MAY expose a second,
clearly-named function for the token path; the compliance surface below is native.

**The public read surface is one function.** ERC-7786 gives the send a single shape, so the
quote has one too:

```solidity
/// @notice What `sendMessage` would cost, in this chain's native currency.
/// @dev Its arguments are `sendMessage`'s. A caller builds the recipient and the payload
///      once, prices them to fund the conduit, and sends the same three arguments; the
///      send prices itself again and pays from the conduit's balance.
function quoteMessage(
    bytes calldata recipient,
    bytes calldata payload,
    bytes[] calldata attributes
) external view returns (uint256 nativeFee);
```

It carries the same gates the send does, for the reason in R2.5: an unbootstrapped
destination and a recipient that is not this conduit fail here too. It is ungated, unlike
the send, because a signer reviewing a payload, or anyone funding the conduit for it, has
to be able to call it.

On fee-aware transmitters, `quoteMessage` returns the provider quote plus the Crossecute fee.
`quoteMessageBreakdown(bytes,bytes,bytes[])` returns `(providerFee, crossecuteFee)` and applies
these same checks. Both public quotes and `sendMessage` share that calculation. The internal
`_quoteMessage` remains provider-only, as do transceiver quotes for receiver reports.

`quoteBootstrap` takes `bootstrap`'s payload, and both decode it through one helper into the
`Call[]` or `bytes[]` form the transceiver takes, because path B's envelope is built by the
transceiver rather than handed to it.

**R2.9 The send and quote surfaces are 1:1, and a binding MUST keep them so.**
`sendMessage`/`quoteMessage` and `bootstrap`/`quoteBootstrap`, each pair with identical
arity. That is R2.3 made structural rather than promised: `attributes`
carries destination gas, which changes the price, so there is no no-attributes send that
would have no quote to price it. A binding MUST NOT add a convenience overload that breaks
the pairing.

**A receiver has no quote and cannot acquire one.** `ReceiverBase` does not inherit
`OutboundBase`, so the absence is structural rather than a gate someone could widen: a
receiver never sends, and pricing a message that has no path is not a thing to expose.

**The payload builders are shared, not duplicated.** Each quote calls the same
`Payload.encodeCalls` / `Payload.encodeElements` / `_bootstrapEnvelope` its sending
twin calls. "The quote prices the exact bytes that go out" is therefore a property of there
being one builder, rather than a promise two code paths make separately.

**The transceiver's quote.** `TransceiverBase` MUST expose the path B quote it is asked
for, matching its `bootstrap` and `bootstrapElements` entry points:

```solidity
function quoteBootstrap(
    bytes32 destinationChainKey,
    address owner,
    bytes32 salt,
    Call[] calldata calls,
    bytes[] calldata attributes
) external view returns (uint256 nativeFee);
```

It MUST apply `_requireRoutable` first, exactly as `bootstrap` does, so the provenance bar
is enforced identically on the quote and on the send ([R2.5](#r2-quote)). It MUST NOT
apply `bootstrap`'s `predictConduit(owner, salt, localChainKey) == msg.sender` check: a quote is
taken by a UI or a signer before the conduit exists, and gating it on being the conduit
would make it uncallable in exactly the case it is needed. The check protects the send from
standing up somebody else's conduit, and there is nothing to protect on a `view`.

### R3. Receive

The provider's delivery callback MUST route into exactly one funnel per contract, and MUST
do nothing else with the message.

| Contract | Entry point | Then |
| --- | --- | --- |
| receiver | `receiveMessage(receiveId, sender, payload)` over an ERC-7786 gateway, or the binding's callback | `_onMessageFrom(origin, sender, payload)`, which checks the home origin and the source transmitter and calls `_onMessage(payload)` |
| transceiver | the binding's callback | `_onInbound(route, sender, message)`, through `_onProviderInbound` where the provider names the origin by its own id |
| transmitter | none | MUST revert |

**R3.0 `ReceiverBase.receiveMessage` is `external`, so it carries its own gate.** Two
checks, and they are not the same check. `onlyRole(GATEWAY_ROLE)` says the message came
through transport this conduit trusts, which the binding establishes by granting the role.
The sender's address must equal the conduit's `sourceTransmitter`, which says it came from
this conduit on the other side; that one needs no configuration and is therefore answered in
the base. An honest but shared gateway would otherwise let one conduit's payload land in
another's receiver. The sender's chain must also be the conduit's home, `homeOrigin`, which
the transceiver arms the receiver with in the transport's own naming (the provider's id for
the home, or its chainKey over a gateway): the transmitter's address on another chain is not
always this conduit's, since wherever the provider's transceiver is not yet deployed its
deployer can place code there (#61). R1.8 keeps any message from being sent to such a chain: it
is sent to only once the registry has marked the transceiver there live. Inbound is not gated
(R1.8).

**R3.0.1 A conduit MUST be granted its gateway during initialization, and there is no
later chance.** Every grant is `onlyInitializing`, so after the arming call there is
nobody a grant could come from. Not the transceiver that created it, not the governor, and not
the conduit's own owner. A binding therefore calls `_grantInitialRole(GATEWAY_ROLE, endpoint)`
from its own `initialize`, ahead of `__ReceiverBase_init`, where the rest of its provider setup
already goes. The public `grantRole` accepts only the contract's own call: the window is still
open while `__ReceiverBase_init` runs the bootstrap payload, and every contract that payload
reaches would otherwise be inside it (#68). The same applies to a transmitter, and to a transceiver, whose gateways normally arrive
in its initializer's `gateways` argument instead.

**R3.0.2 A binding MUST NOT add a grant path, and MUST NOT expect one.** The only membership
change that survives initialization anywhere in this protocol is
`ReceiverBase.revokeGateway`, gated on the source transmitter, and it only subtracts. A
dropped transport cannot be replaced, so the conduit goes deaf and stays that way. A
transceiver has no equivalent at all, since it is shared by every owner on its chain. A
binding that needs two transports names both while arming.

**R3.1 The transmitter MUST reject inbound messages.** There is no path in which a
transmitter receives. If the SDK's base contract provides a receive entry point, the
binding MUST override it to revert. A transmitter is driven by its owner alone; a receive
path would give a transport a second way to make it act.

**R3.2 The binding MUST NOT authenticate in place of `_onInbound`.** Translating the SDK's
callback into three arguments is the binding's entire inbound job. Any check the binding
performs is additive.

**R3.3 An SDK that authenticates before our code runs is acceptable and MUST be
documented.** LayerZero's `lzReceive` checks `msg.sender == endpoint` and then
`peer[srcEid] == origin.sender` before `_lzReceive` is reached. For a 1:1 pairing there is
nothing extra to verify, so this is defensible, but it contradicts the rule stated in
`TransceiverBase._onInbound` and MUST appear as a written exception in the binding's NatSpec
rather than as an omission. LayerZero is the only binding that takes it (see
[the research half](https://github.com/crossecute/research/blob/main/protocol/provider-research.md#8-layerzero-as-a-native-binding)).

**R3.4** The receiver's funnel is `_onMessage`, which is `nonReentrant` and executes on
arrival. The binding MUST NOT decode the payload itself: `Payload.decodeCalls` happens
inside `_onMessage`, so every provider gets the same decoder and the same failure mode.

**R3.5 Replay protection on path A is the transport's, and a binding whose transport does
not provide it MUST supply it.** This is the one protocol-level guarantee that is imported
rather than enforced here. It is worth stating precisely, because it is invisible in this
repo's source.

An execute-on-arrival payload carries no commitment and no identifier, so a second delivery
of the same message runs it again. Bootstrap and the receiver report are both structurally
single-shot and need nothing (`Proxy` arms exactly once, `initialize` is single-shot,
and the conduit refuses a second receiver report), but path A has no such property, and it is the path
every message after the first takes.

Most candidate transports guarantee it, and there the binding does nothing. The exceptions
are the raw signature primitives, Wormhole's core layer and Avalanche's Warp precompile,
which prove a message was authorised and stop there. On either, a binding MUST dedupe inside
`<P>Message` before reaching `_onMessage`, keyed on whatever that transport makes unique
per message: Wormhole's VAA digest, or `(emitterChain, emitterAddress, sequence)`. See [the research half](https://github.com/crossecute/research/blob/main/protocol/provider-research.md#1-what-each-transport-guarantees-about-replay)
for what each provider actually does.

**R3.6 The dedupe MUST be per receiving conduit, not global to the binding.** Conduits are
their own endpoints, so one conduit's replay record must not be exhaustible by another's
traffic. Every transport that provides this already keys it correctly (LayerZero by
`[receiver][srcEid][sender][nonce]`, Hyperlane by a message id covering the recipient); a
binding supplying its own MUST match that shape.

**R3.7 A binding MUST NOT swallow a failing delivery**, with `try/catch` or otherwise. The
retry property in P6 exists because the mark-consumed write is rolled back by the same
revert that failed the payload. Catching the failure would consume the message and drop the
payload, converting a retry into a loss. `_execute` being all-or-nothing is the other half
of that: a partially applied payload could not be safely retried.

### R4. The byte forms, which are the authentication

This is the rule most likely to be got wrong, and it fails at runtime rather than at
compile time.

**R4.1** The `route` bytes passed to `_onInbound` MUST be byte-identical to what `setRoute`
stored for that chain. `chainKeyOfRoute` keys on `keccak256(route)`, so a one-byte
difference is an `UnknownRoute` revert. The binding MUST produce both directions from the
same codec function. Never hand-encode at one end.

**R4.2** The `sender` bytes MUST be byte-identical to what the counterpart lookup returns.
For an EVM counterpart that is 20 raw bytes: `TransceiverBase.counterpartOn` returns
what `setCounterpart` stored, which is `Erc7930.parseStrict(interop).addr`, and the fallback
returns `abi.encodePacked(_parityAddress(chainKey))`, the registry's prediction for that chain
(`predictTransceiver`, from the deployer recorded for it). Both are 20 bytes. A provider reporting a 32-byte
left-padded sender MUST be narrowed by the binding.

```solidity
// Wrong: 32 bytes, will never equal the registry's 20.
bytes memory sender = abi.encode(origin.sender);

// Right: the same 20 raw bytes the registry stores.
bytes memory sender = abi.encodePacked(address(uint160(uint256(origin.sender))));
```

**R4.3** The narrowing MUST reject a non-EVM sender rather than truncate one. A 32-byte
Solana pubkey cast down to 20 bytes is a forgery primitive, not a formatting bug.

**R4.4** The governor home's route is given at initialization as a chain identifier, and
the initializer refuses one that is not the canonical form of its key (`RouteKeyMismatch`):
it names the home the owner is derived for, so a wrong one makes a transceiver nobody owns.

### R5. The route codec

**R5.1** A route is the chain's canonical ERC-7930 chain identifier, and `setRoute` refuses
any other form of it (`RouteKeyMismatch`). A binding that keeps a provider-native value in
`bytes` of its own MUST encode it with fixed-width `abi.encode`, never `encodePacked`, so a
value at the wrong width fails loudly in `abi.decode` rather than silently reinterpreting.
Provider ids need none of this: `ProviderChainId` stores them as `uint256` (R5.3).

**R5.2** The provider's native type MUST appear only in the binding's own files: the
transceiver's typed setter and initializer argument over `ProviderChainId`, and an SDK peer
entry. It MUST NOT appear in any base contract or in the registry.

**R5.3** `ProviderChainId` stores ids as `uint256`, write-once and injective both ways. The
typed setter bounds an id on the way in; readers get `uint256` from `providerIdFor` and
narrow it to the provider's type themselves.

### R6. Conduit initialization

**R6.1** Everything the provider needs configured on a conduit MUST be folded into
`_conduitInitializer`. A transceiver has no authority over a conduit after creating it:
`Proxy` upgrades, initializes, and stops accepting arming in one call, and the conduit's
own configuration is gated on its owner, which the transceiver is not.

**R6.2** The initializer MUST configure the provider before the bootstrap payload runs. A
payload can itself send, and it can call arbitrary targets.

**R6.3** `__ReceiverBase_init` initializes the reentrancy guard before it runs the payload. A
proxy runs no constructor, so the guard is uninitialized until then, and a binding's provider
setup, which runs earlier, MUST NOT call back into the conduit.

**R6.4 Any provider-side authority over a conduit MUST be the conduit itself.** Where an
SDK takes a delegate, an owner, or a configurator at initialization, the binding passes
`address(this)`, which inside `upgradeInitializeAndLock`'s delegatecall is the conduit. It
MUST NOT be the transceiver, the governor, or an operator.

The conduit locks in the same call that arms it and its own configuration is owner-gated, so
any address named here is an authority nobody can revoke and the conduit cannot override.
Naming the transceiver would hand the contract that authenticates every inbound message a
standing power to reconfigure every conduit it created, which is the arrangement
`ReceiverBase.isAuthorizedCaller` refuses one level up. Naming the conduit costs nothing:
a conduit that needs to change its own provider configuration can, because a payload it
executes runs as itself.

A transceiver is its own delegate the same way, and that delegate cannot move: LayerZero's
`setDelegate` is refused (`DelegateIsFixed`), so its endpoint config changes only through
`setDvn`, write-once per eid, or at birth for the governor home's pathway. A receiver it creates
inherits the DVN pinned for its home's eid. A transmitter's owner sets the DVN stack its sends
use with `setDvn(eid, required, optional, optionalThreshold)`, which replaces the pathway's
default and any earlier call and leaves the conduit its own delegate; nothing constrains the
stack. A conduit's bootstrap is its transceiver's send, over the transceiver's pin, so only a
message after it depends on that call. The owner may also name itself delegate through OApp's `setDelegate`, which is its own
authority over its own sends (#51, #94).

**R6.5** A binding SHOULD conduit for the per-conduit provider cost and state it.
LayerZero's `__OAppCore_init` calls `endpoint.setDelegate`, so every conduit creation
touches the endpoint. That is real gas on the bootstrap path and the concrete form of
"peers and send-side security configuration are per-user rather than shared". It is also a
cost the bootstrap quote must include, which is [R2.3](#r2-quote) applied to path B.

### R7. Fees and value

**R7.1 The binding is told how much it may spend, and MUST NOT read `msg.value`.**
`_sendMessage` takes the amount as its fourth argument, and that is the number to pay the
provider. It is never `msg.value`: on a transmitter it is the provider quote and `msg.value` only
tops up the balance, the transceiver takes its bootstrap fee off the top, and on a nested send
`msg.value` is zero. In every case the payment comes from the sending contract's balance. A
binding reading `msg.value` overpays the provider, or refunds the fee to the sender, or
sends nothing.

**R7.2** Refunding the excess is the binding's job, because only the binding knows the
provider's refund convention. The address it refunds to is not the binding's choice: it
MUST be `OutboundBase._refundTo()`, and a binding MUST NOT read a refund address out of the
attributes or substitute one of its own.

The rule is one sentence: a fee is overpaid by whoever paid it, so the remainder goes back
to the party that sent the value. That is the conduit on both paths. On path A the
transmitter paid from its own balance, so `TransmitterBase` overrides `_refundTo()` to
`address(this)`. On path B the base answers `msg.sender`, and `bootstrap` refuses any
caller that is not `predictConduit(owner, salt, localChainKey)`, so `msg.sender` is the conduit. The
one exception is a receiver report, which a transceiver pays from its own float inside a
delivery, where `msg.sender` is the relayer: its overpayment returns to that float. A
shared transceiver refunding a bootstrap to `address(this)` would pool every user's excess
into infrastructure with no per-user way out, so it refunds to itself only while it is
sending a report.

Both halves of a conduit declare `receive`, which on `TransmitterBase` is load-bearing
rather than decorative: a provider's refund is a plain value transfer, and one to a
contract that cannot accept it reverts the send that earned it.

A binding MUST NOT put a refund address in the attributes instead. That leaves
`_sendMessage` with no correct default on a bootstrap, since the owner is inside the encoded
envelope and the binding would have to decode `Envelope` to find it. The refund address is
the one value a binding cannot be handed, which is why it is a function on the base rather
than an argument; the send value is the opposite case, and is passed (see
[R7.1](#r7-fees-and-value)).

**R7.3** A nested send (the receiver report, sent from inside a delivery callback) has
`msg.value == 0` and MUST be funded from the sending contract's balance. A binding whose
provider cannot do this MUST say so and the report path MUST fall back to a separately
funded transaction. Each transceiver's float is funded for it out of band
([§6](#6-configuration-a-compliant-deployment-performs)).

**R7.4** The transmitter's `bootstrap` forwards exactly the transceiver's `quoteBootstrap`,
from its balance. A binding MUST NOT retain a remainder on the transceiver.

**R7.5** Where the report is sent from a contract balance, the binding SHOULD expose the
report's own quote (`reportPayload` with `quoteMessage`) so an operator can size that
float. A transceiver that runs dry fails every bootstrap on its chain at the return leg, and
the failure is invisible from home until someone finds the conduit unreachable there. The
bootstrap stays retryable at the provider, and where the provider forwards a retry's
`msg.value` (Hyperlane, LayerZero) the retry can bring its own report's cost
([path B](../architecture/message-flow.md#b-bootstrap-no-receiver-on-the-destination-yet)).

**R7.6 The float pays only for a completed report, at the report's fixed gas, after a
bootstrap that paid a fee.** A report's gas is `DeliveryGas.REPORT`, which no attribute
changes. A bootstrap to a destination that reports is refused, and so is its quote, while
`bootstrapFee` for it is zero (`NoBootstrapFee`), which is also how the owner or its operator
halts bootstraps to it. A delivery that runs out of gas reverts
whole, the report's payment with it. The fee's size relative to the report's cost is
governance's to keep.

**R7.7 Routine outbound Crossecute fee.** Each successful `sendMessage` MUST charge 10% of
its provider's native-currency quote, rounded down to the smallest native unit. The two
OP Stack bindings MUST instead charge 0.0001 ETH per message. This exception is by binding;
a zero provider quote elsewhere MUST yield a zero Crossecute fee. Source transaction gas
and value encoded in the payload are outside the fee base. A multi-call payload pays once;
separate messages, even in one transaction, each pay.

The transmitter MUST debit both fees from its balance, forward exactly the provider quote
to `_sendMessage`, and transfer the Crossecute fee to its transceiver's fixed treasury
(the factory's fixed treasury for `layerzero-oft`). Fees accumulate there for `Treasury.withdraw`,
outside the owner-controlled transmitter and the receiver-report float. `CrossecuteFeePaid`
records the transfer. A failed treasury transfer or provider send MUST revert the whole send.
Provider refunds MUST return to the transmitter without reducing the Crossecute fee. A later
destination failure MUST NOT reverse collection. Bootstrap fees and receiver-report funding
remain separate; bootstrap, reports, destination execution, local finalization and delivery
retries MUST NOT collect another Crossecute fee.

This applies to fee-aware deployments. Already-armed proxies remain locked to their existing
implementations; migrating them is separate work. No message encoding, selector or storage
layout changes are required. A nonzero fee adds a treasury lookup, a native transfer and a
fee event to the source transaction; it adds no bytes to the cross-chain payload.

### R8. Storage and address parity

**R8.1** The binding MUST NOT add constructor arguments to `Proxy`. Its initcode is one
constant byte string and every conduit address on every chain depends on it. Provider state
belongs on the implementation, where an `immutable` never reaches the proxy's initcode. A
per-chain endpoint address is exactly what an implementation-level immutable is for.

**R8.2** The SDK's storage MUST be ERC-7201 namespaced, or the binding MUST pin the
inheritance order and document the resulting layout. The bases use sequential storage with
no gaps, so a binding that appends sequential slots to a base freezes that base's layout.
Conduits and transceivers are upgraded once, onto a blank proxy, and then locked, so no later
version has to match it. `ChainRegistry` has no proxy at all.

**R8.3** The binding MUST NOT change `PROXY_INIT_CODE_HASH`, and MUST NOT change
compiler settings. `bytecode_hash = "none"` and `cbor_metadata = false` are pinned in
`foundry.toml` because solc's default trailer carries an IPFS hash of the source, comments
included, which would otherwise put every derived address one comment edit away from moving.

**R8.4** `ChainRegistry.setProviderDeployment`'s `proxyInitCodeHash` MUST equal
`TransceiverCore.PROXY_INIT_CODE_HASH` as built by solc, and the deployer the registry
records for a chain (`deployedBy(chainKey, provider)`) MUST be the account that broadcast
`ProxyDeployer.deploy` for the provider's transceiver there. That account is an address
that can call the deployer, not a conduit. The shared deploy asserts this for every binding
(`script/deploy/TransceiverDeploy.sol`) rather than transcribing it. A diverging transceiver
predicts its receivers on parity chains from this record, since its own constant comes from
zksolc or TRON-solc.

**R8.5** A transceiver's address is `CREATE2(ProxyDeployer, keccak256(deployer, salt),
initcode)`, so a rotated deployer puts a chain's transceiver, and every conduit receiver under
it, at another address. A transceiver MUST therefore take a remote counterpart from the
registry (`_parityAddress` is `predictTransceiver`), never from `address(this)`, and a
bootstrap MUST be refused unless its carried transmitter is the one the home's transceiver,
as the registry records it, derives for that conduit (`SourceTransmitterMismatch`). A conduit
has one address on the chains of one deployer, and a receiver on a chain of another is at
`predictConduit`'s answer, not at its transmitter's address. Chains already deployed never
move: the deployer is write-once per (provider, chain), changed only for a chain still
`Pending`.

### R9. Write-once discipline

**R9.1** The binding MUST NOT add a setter for any value the base makes write-once:
`setRoute`, `setCounterpart`, the provider id table, `setRouting`'s registry and provider,
`setProviderDeployment`, a chain's grade, `receiverImplementation`,
`transmitterImplementation`, `treasury`, `addressesDiverge`, a resolved ref slot.

**R9.2** A typed wrapper around a write-once setter is the
correct shape and inherits the write-once behavior. It MUST NOT add its own storage.

**R9.3** The binding MUST NOT expose an upgrade path that survives installation.
Neither `TransceiverBase` nor the `TransceiverExtension` it names in an immutable has an upgrade function, and the `Proxy` it runs in accepts no further arming once
`ProxyDeployer` has armed it, so a binding has nothing to lock. If the SDK carries its own upgrade mechanism, the
binding MUST disable it: the base cannot close an upgrade path it does not know about.

---

## 6. Configuration a compliant deployment performs

A binding is not compliant until its deployment story is expressible. Every chain runs the
same steps, and the order matters: a chain other than the governor's home has no owner
until a bootstrap from that home creates the governor's receiver there, so everything that
bootstrap needs is fixed at deployment and everything else comes after it.

| # | Where | Call | Notes |
| --- | --- | --- | --- |
| 1 | every chain | Deploy the chain's `TimelockController`, then `ChainRegistry(timelock, seed)` and `Treasury(timelock)` | The seed registers the governor's home with its grade, each provider with its salt and initcode hash (`setProviderDeployment`'s inputs, write-once), and the first deployer, which is the registry's `currentDeployer` and the deployer of every provider on the home, recorded `Live`. The home must be `Predetermined` and not suspended: step 2 refuses a home whose counterpart does not resolve, since only the owner the bootstrap creates could set one, and its transceivers must sit where the record predicts through `ProxyDeployer`, as on every `Predetermined` chain. Deployed through Arachnid's factory with identical arguments, each sits at one address on every standard EVM chain. The timelock's design is 48 hours, the governor's conduits under two providers as proposers, execution open. |
| 2 | every chain | Deploy `ProxyDeployer` and `TransceiverExtension` through Arachnid's factory once per chain, then each provider's transceiver implementation, naming that extension, and the transceiver with `ProxyDeployer.deploy(salt, implementation, initialize(config, governorHomeId))`, by the deployer the registry records for this chain (the seed's, or `currentDeployer` once rotated) and the salt the deployment record names | One call deploys, initializes, and locks the transceiver. The config names the gateways, both conduit implementations, the governor's owner, salt, and home (an identifier), the chain's treasury, and the registry, provider, and bar. `governorHomeId` is the provider's id for the governor's home; LayerZero also sets that eid's peer and pins its DVN. zkSync and Tron pass the conduit bytecode hash too, and name their own extension variant. Wormhole's and LayerZero's contracts link `WormholeMessage` (#29) and `LzMessage`. Signed implementations use `SignedTransmitterLib`, `ReceiverAuthority`, `AuthorityRecognition` and `AuthorityTransport`; `forge script` deploys linked libraries first through Arachnid's factory. Configure both immutable receiver authority pins before enabling signed routes, as described in the deployment runbook. Nothing else may be needed before step 4. |
| 3 | governor's home | The governor creates its transmitter with `createTransmitter` and, through it, configures that chain's transceiver and proposes registry entries to its timelock for every other chain | The only chain whose owner exists at deployment. The governor's Safe must have no `ICrossecuteGuard`-compatible transaction guard installed when it calls `createTransmitter`: the governance deployment flow builds unsigned bootstraps, whereas a guarded Safe selects signed mode and requires staged source execution with a selected-authority witness. Signed mode uses the same conduit salt and address derivation. |
| 4 | every other chain | The governor's transmitter bootstraps the chain | The transceiver accepts it as born, and the receiver it creates is that transceiver's owner. |
| 5 | every chain | Through payloads from the home: `<P>Transceiver.setRoute`, the typed id setter, `setCounterpart` or `resolveCounterpart` where the registry cannot default it, and LayerZero's `setPeer`, which must name that counterpart (#62), for every chain this one talks to; `setBootstrapFee` where the destination reports | Write-once. Most EVM chains need no counterpart: the default is the provider's address there, and a counterpart recorded on a `Predetermined` chain must equal it (#60). Every chain's tables have to agree about every other chain, an N × N check whose source is `contracts/evm/deploy/`, which `script/GovernancePayloads.s.sol` turns into payloads for the parity chains. |
| 6 | every chain | Through the timelock: `addChainKey(identifier, provenance)` for every chain, `addProviderOnChain(chainKey, provider, deployer)` for every provider deployed there, then `markLive` once that deployment is verified without the deployer (R1.8), `setLocalTransceiver`, plugins (`setValidator`, `setDeriver`, `setDeriveParams`, `setCommitmentScheme`), and `setQualifier` per provider on a Move chain | The grade and a qualifier are write-once. Only an `eip155` chain whose transceivers are deployed through `ProxyDeployer` can be `Predetermined`; zkSync, Tron, and any chain without Arachnid's factory are `Unique`, which is also what turns `isReceiverCallbackRequired` on. A chain without it grades every other chain `Unique` in its own registry, since none shares its addresses. |
| 7 | every chain | Fund each transceiver's float for its return reports | Sized from [R7.5](#r7-fees-and-value)'s quote, on the chains whose destinations report. |
| n/a | | no lock step | There is nothing to call. Step 2's `deploy` arms each transceiver's `Proxy`, which locks in the same call, and the transceiver has no upgrade function, so it is fixed before it is ever configured. Later steps are storage writes. |

Step 1 is scripted for a standard EVM chain: `script/DeployChain.s.sol` takes every argument
from `deploy/governance.toml`, so the three contracts sit at one address on every such chain,
and reads the design above back from chain.

Step 2 is scripted for each provider on a standard EVM chain: `script/Deploy<Provider>.s.sol`
reads the governor and step 1's addresses from `deploy/governance.toml` and its endpoints from
the environment, and deploys through `script/deploy/`, which the test suites deploy through
too, so every check a deployment makes also runs in every test.
Those shared checks hold the proxy to its predicted address, locked on its implementation;
the transceiver to its configuration, gateways, and governor's home; and, where the registry
records the provider's deployment, R8.4. The production script adds what holds only on chain:
the salt is the record's and the broadcaster the deployer recorded for the chain; the chain, the governor's home, and the provider ids are
in `deploy/`; and the registry has the home and grades every chain as `deploy/` does. 

Steps 3 to 6 are scripted for the parity chains: `script/GovernancePayloads.s.sol` computes them
from `deploy/` alone, with every address predicted, and writes them as Safe Transaction Builder
batches for the governor's owner, with the timelock executions anyone may submit, in the order
above. No parity chain reports, so step 7 funds nothing among them. zkSync and Tron, and every
lane to them, are not scripted ([todo §3](../todo.md#3-infrastructure)).

**Rotating the deployer.** If the deployer's key is compromised, the protocol keeps running
and adds chains under a new one; the procedure is in
[`deploy/README.md`](../../contracts/evm/deploy/README.md#rotating-the-deployer), with
`script/RotateDeployer.s.sol` writing the payloads for the parity chains. The registry holds
one slot per (provider, chain), a 20-byte deployer and a status, written once when the
provider is added on the chain: about 22,100 gas at the timelock, and 32 bytes of state per
pair. `markLive` writes the same slot again. Reads add no storage to a conduit.

---

## 7. Prohibitions

Collected, because each of these is individually tempting.

1. **No authentication in the binding** in place of `_onInbound`. ([R3.2](#r3-receive))
2. **No inbound path to a transmitter.** ([R3.1](#r3-receive))
3. **No message-type tag on a payload**, and no second shape on a conduit's channel. The
   only kinds are `Envelope`'s, and a binding adds none.
4. **No registry read from a conduit.** The chainKey derivation is pure; keeping the
   directory dependency on the transceiver is what makes a transmitter a pure
   commit-and-forward contract.
5. **No provider id outside the codec.** ([R5.2](#r5-the-route-codec))
6. **No new write-once setters.** ([R9.1](#r9-write-once-discipline))
7. **No second ownership authority** on a transceiver or a conduit. ([§4.4](#44-required-on-the-transceiver))
8. **No silent send.** `_sendMessage` either delivers to the provider or reverts.
9. **No `encodePacked` on a route.** ([R5.1](#r5-the-route-codec))
10. **No constructor arguments on `Proxy`,** and no compiler settings change. ([R8.1](#r8-storage-and-address-parity), [R8.3](#r8-storage-and-address-parity))
11. **No truncation of a wide sender.** ([R4.3](#r4-the-byte-forms-which-are-the-authentication))
12. **No ordered lanes.** ([P5](#2-provider-prerequisites-the-go-or-no-go-checklist))
13. **No quote inside a send,** no cached quote, and no quote that prices anything but the
    exact bytes its twin would send. ([R2.3](#r2-quote), [R2.6](#r2-quote), [R2.7](#r2-quote))

---

## 8. The compliance suite

A binding is compliant when it passes the shared specs in
`test/protocols/ProviderBindingSpec.t.sol`. Each is an abstract Foundry contract that a
binding's suite inherits together with the binding's one fixture: a `<Provider>Fixture`
extending `ProviderFixture` (`test/protocols/ProviderFixture.sol`), which says how to deploy
the provider's contracts against its mocks, how it delivers, and what it charges. The specs
about conduits alone (`ProviderTransmitterSpec`, `ProviderReceiveSpec`,
`ProviderWideSenderSpec`) need only `ProviderConduitFixture`, the part of it about the
conduit logic and the delivery path, so `layerzero-oft`, which has no transceiver, runs them
through `LzOftFixture`. A suite adds
only what its specs ask of the provider beyond that, such as what its mocks were paid or
which revert it expects. Properties that hold for only some providers are mixins applied only
to those, rather than flags:

| Spec | Applies to | Covers |
| --- | --- | --- |
| `ProviderSendSpec` | all six | C1, C2, C13, C14; an unknown or malformed attribute is refused |
| `ProviderFeeSpec` | all but the two OP Stack providers (no provider source fee) | C11 against mocks, C16, C26; `value` is spent even below `msg.value` |
| `ProviderTransmitterFixture` | all six | R7.7 total quotes, fee breakdowns, treasury settlement, binding-specific zero-price behavior, and bootstrap separation |
| `ProviderPayloadPricedSpec` | LayerZero, CCIP, Hyperlane | C12; the payload reaches the provider unchanged |
| `ProviderRefundSpec` | LayerZero, Hyperlane, Wormhole | C25 |
| `ProviderIdTableSpec` | the five transceivers with an id table (all but `op-stack-l2-l2`) | C1 (transmitter lookup), C5 (transceiver), C28 |
| `ProviderDefaultGasSpec` | the five whose sends carry a gas limit (all but `op-stack-l2-l2`) | C32 |
| `ProviderDeliveryGasSpec` | the five whose sends carry a gas limit (all but `op-stack-l2-l2`) | Each `DeliveryGas` default is at least 10% above what its delivery measures through the binding's fixture ([deploy/CHECKS.md §4](../../contracts/evm/deploy/CHECKS.md#4-destination-gas)) |
| `ProviderEvmRecipientSpec` | all but LayerZero (delivers to its peer) | R4.3 for recipients |
| `ProviderTransmitterSpec` | all six, and `layerzero-oft` | C9 |
| `ProviderTransmitterSendSpec` | the five whose sends carry a gas limit (all but `op-stack-l2-l2`) | A conduit's own send through the binding's real transmitter is paid from its balance whatever `msg.value` is ([R7.1](#r7-fees-and-value), #55), at `DeliveryGas.PAYLOAD` (C32) |
| `ProviderReceiveSpec` | all six, and `layerzero-oft` | C4, C5, C6 (conduit), C18, C24 (conduit); the receiver grants the gateway its role |
| `ProviderWideSenderSpec` | all but the two OP Stack providers (sender is an address), and `layerzero-oft` | C10 |
| `ProviderInboundSpec` | all six | C4, C6, C7, C24 (transceiver), C33; only the provider delivers |
| `ProviderGatewayRoleSpec` | CCIP, Hyperlane, Wormhole, `op-stack-l2-l2` (LayerZero's OApp and `op-stack-l1-l2`'s messenger table check the caller themselves) | The transceiver's initializer grants the provider `GATEWAY_ROLE` |
| `ProviderGovernorHomeSpec` | the five transceivers with an id table | The governor home's id and route are set at initialization (#28) |
| `ProviderDivergentSpec` | CCIP, Hyperlane, and LayerZero zkSync and Tron transceivers on Forge's EVM | The initializer assigns the governor home's id and route and applies the provider's gateway role policy. Addresses diverge. Receiver reports spend from the float at `DeliveryGas.REPORT`, with the float named as the refund recipient for Hyperlane and LayerZero. |

Protocol-level properties no binding can change are covered once, by the core tests named
below. The column says where each line is held.

| # | Property | Asserts | Covered by |
| --- | --- | --- | --- |
| C1 | `send_reachesTheProviderWithTheRightRoute` | The provider was handed the destination the recipient's chain resolves to: its id for that chain, which for `op-stack-l1-l2` is the messenger that reaches it. | `ProviderSendSpec`; transmitter lookup `ProviderIdTableSpec` |
| C2 | `send_toUnconfiguredDestinationReverts` | Reverts rather than falling back to a default. | `ProviderSendSpec` |
| C3 | `send_addressesTheRecordedCounterpart` | Path A's destination is `counterpartOn(chainKey)`, which equals `address(this)` only on a parity chain of the same deployer. | core `Transport.t.sol` `test_aRecipientThatIsNotThisConduitIsRefused` |
| C4 | `inbound_fromTheConfiguredOriginExecutes` | Round trip through `_onInbound`. | `ProviderInboundSpec`, `ProviderReceiveSpec` |
| C5 | `inbound_fromAnUnknownRouteReverts` | `UnknownRoute`, or the id table's refusal of an unmapped origin. | `ProviderIdTableSpec` (transceiver), `op-stack-l1-l2`'s `test_nothingIsAcceptedFromAMessengerWhoseChainIsUnrouted`, `ProviderReceiveSpec` (conduit) |
| C6 | `inbound_fromTheWrongSenderReverts` | `NotCounterpart` on a transceiver. | `ProviderInboundSpec`, `ProviderReceiveSpec` |
| C7 | `inbound_senderBytesMatchTheRegistryExactly` | The [R4.2](#r4-the-byte-forms-which-are-the-authentication) trap, directly. | `ProviderInboundSpec` (asserts the chain key authentication accepted) |
| C8 | `inbound_routeBytesRoundTripThroughTheCodec` | `chainKeyOfRoute(routeFor(k)) == k` for every configured chain. | core `DestinationNaming.t.sol`: the route is the chain identifier and the chainKey its hash |
| C9 | `inbound_toATransmitterReverts` | [R3.1](#r3-receive). | `ProviderTransmitterSpec` |
| C10 | `inbound_aWideSenderIsRejectedNotTruncated` | [R4.3](#r4-the-byte-forms-which-are-the-authentication). | `ProviderWideSenderSpec` |
| C11 | `quote_equalsWhatTheSendActuallyConsumes` | Quote, send with exactly that value, assert the provider was paid it and nothing refunded. The central test. | `ProviderFeeSpec` against mocks. Real deployments: `CcipForkTest` on Ethereum's CCIP Router; `LzOftForkTest` `test_frxUsdComposeCanRetryAfterTheDestinationCallReverts` and `LzOftSignedForkTest` through frxUSD on LayerZero's endpoint; `HyperlaneForkTest` on Ethereum's Hyperlane Mailbox, which also asserts the treasury receives exactly the Crossecute fee. Others: fork test not built ([todo §3](../todo.md#3-infrastructure)) |
| C12 | `quote_isTakenOverTheExactPayloadBytes` | Two payloads of different lengths quote differently, and the longer one's quote matches a send of the longer one. [R2.3](#r2-quote). | `ProviderPayloadPricedSpec` |
| C13 | `quote_revertsWhereTheSendWouldRevert` | Unconfigured route, unroutable destination, below the provenance bar. [R2.5](#r2-quote). | `ProviderSendSpec` |
| C14 | `quote_isView` | Called through `staticcall` and succeeds. [R2.2](#r2-quote). | `ProviderSendSpec` |
| C15 | `quote_bootstrapDoesNotRequireTheCallerToBeTheConduit` | The quote is callable before the conduit exists. [R2](#r2-quote). | core `Transport.t.sol` `test_bootstrapQuoteDoesNotRequireTheCallerToBeTheConduit` |
| C16 | `quote_underfundedSendReverts` | Sending less than the quote fails rather than half-delivering. | `ProviderFeeSpec` |
| C17 | `bootstrap_createsTheConduitAtThePredictedAddress` | `predictConduit` at home equals the deployed address on the destination. | core `CommitFinalize.t.sol` `test_arrivalDeploysReceiverAtPredictedAddressHoldingTheCommitment` |
| C18 | `bootstrap_conduitIsProviderConfiguredBeforeThePayloadRuns` | A payload whose first call sends must succeed. | `ProviderReceiveSpec` |
| C19 | `bootstrap_belowTheProvenanceBarReverts` | The bar refuses every message a transceiver sends to or accepts from a chain graded below it: a bootstrap, a receiver report, an inbound delivery. | core `CounterpartRouting.t.sol` `test_counterpartBelowProvenanceBarIsRefused`, `ReceiverReport.t.sol` `test_aReportToAHomeBelowTheBarIsRefused`, `InboundAuth.t.sol` `test_theProvenanceBarAppliesToInbound` |
| C20 | `bootstrap_forSomebodyElsesConduitReverts` | `NotTheConduit`. | core `Transport.t.sol` `test_bootstrapRefusesACallerThatIsNotTheConduit` |
| C21 | `parity_proxyInitCodeHashMatchesTheRegistryRecord` | [R8.4](#r8-storage-and-address-parity). | core `SaltedDeployment.t.sol` `test_theRecordedDerivationStatesItsInputs`; script side, `script/deploy/TransceiverDeploy.sol`, tested by `test/deploy/DeployChecks.t.sol` |
| C22 | `parity_everyTransceiverSharesInitcode` | The claim that puts a provider's transceivers at one address on every chain of one deployer. | core `SaltedDeployment.t.sol` `test_anOwnerHasOneAddressOnBothSides`, `Proxy.t.sol` `test_twoImplementationsShareOneAddress` |
| C23 | `parity_theBindingAddsNoConstructorArguments` | `type(Proxy).creationCode` unchanged. | core `Proxy.t.sol` `test_theAddressIsPredictedFromTheInitCodeForEveryAdmin`, `test_theInitCodeHashIsPinned` |
| C24 | `storage_noSlotCollisionAcrossTheInheritanceGraph` | Configure and deliver under state-diff recording: no call changes a storage byte that was already nonzero before it, so a second field written into a first one's slot fails. Blind to a collision inside one call, such as an initializer. | `ProviderInboundSpec`, `ProviderReceiveSpec`, through `SlotReuse` |
| C25 | `fees_excessRefundsToTheConduitNotTheTransceiver` | [R7.2](#r7-fees-and-value). | `ProviderRefundSpec` (transceiver), core `Transport.t.sol` `test_pathARefundsToTheConduit` (transmitter). CCIP keeps an overpayment; OP Stack takes no value |
| C26 | `fees_nestedSendIsFundedFromBalance` | [R7.3](#r7-fees-and-value), or an explicit documented skip. | `ProviderFeeSpec` |
| C27 | `lock_upgradesAreRefusedAfterLock` | The SDK brought no second upgrade path. | core `Proxy.t.sol` `test_theDeployerCannotUpgradeAgain`, `test_theInitializerCannotArmTheProxyAgain`, `testFuzz_afterTheLockNoCallerChangesTheImplementation` (conduits), `ProxyDeployer.t.sol` `test_itArmsAndLocksInTheDeployingCall` (transceivers) |
| C28 | `writeOnce_everySetterRefusesASecondDistinctValue` | Enumerated over all of [R9.1](#r9-write-once-discipline). | core setters (`DestinationNaming.t.sol`, `SaltedDeployment.t.sol`, `ProviderChainId.t.sol`); the binding's typed setter `ProviderIdTableSpec` |
| C29 | `replay_aSecondDeliveryOfTheSameMessageIsRefused` | Deliver one payload twice through the binding's own callback. The second MUST NOT execute. The only test of [R3.5](#r3-receive), and the only thing standing between a duplicated delivery and a payload that runs twice. | Wormhole, which owns replay: `test_aReplayedVaaIsRejected`. `layerzero-oft`: LayerZero's real endpoint refuses a second `lzCompose` in `LzOftForkTest` `test_frxUsdComposeCanRetryAfterTheDestinationCallReverts`. CCIP: its OffRamp binary, not a fork, in `CcipOffRampTest` `test_noExecCanBeExecutedLaterPermissionlesslyWithFundingRetryAndReplayProtection`. Hyperlane: Ethereum's real Mailbox refuses a second `process` in `HyperlaneReplayForkTest` `test_aSecondDeliveryIsRefusedByTheMailbox`, with only the ISM's `verify` mocked, so not validator security. Others: the transport's, fork test not built |
| C30 | `replay_aFailedDeliveryIsStillRetryable` | Deliver a payload that reverts, fix the cause, deliver again: it MUST succeed. Asserts the transport marked and rolled back rather than marked and kept, which is what makes C29 safe to rely on. | Wormhole: `test_aFailedDeliveryIsStillRetryable`. `layerzero-oft`: the same `LzOftForkTest` test. CCIP: its OffRamp binary, not a fork, in `CcipOffRampTest` `test_receiverFailureCanBeRetriedAfterTheTargetIsRepaired`. Hyperlane: `HyperlaneReplayForkTest` `test_aFailedDeliveryIsStillRetryable`, ISM `verify` mocked. Others: fork test not built |
| C31 | `replay_theDedupeIsPerConduit` | Two conduits, the same source and nonce shape. One consuming a message MUST NOT stop the other receiving its own. [R3.6](#r3-receive). | Wormhole: `test_theDedupeIsPerConduit`. Hyperlane: `HyperlaneReplayForkTest` `test_theDedupeIsPerRecipient`, ISM `verify` mocked. Others: fork test not built |
| C32 | `gas_noAttributeMeansThePayloadsDefault` | Without a gas attribute a bootstrap carries `DeliveryGas.BOOTSTRAP` and a report `REPORT`; an attribute replaces it; a conduit's payload carries `PAYLOAD`. [R1.5](#r1-send). The float side of [R7.6](#r7-fees-and-value) is core `ReceiverReport.t.sol` (`test_aReportingDestinationWithNoFeeIsRefused`, `testFuzz_aDeliveryOutOfGasPaysNothing`) and the stateful `invariant/FeesAndFloat.t.sol`. | `ProviderDefaultGasSpec`; the payload, `ProviderTransmitterSendSpec` |
| C33 | `gas_aDeliveryShortOfGasIsRetriedWithMore` | Deliver a bootstrap with too little gas, then the same bootstrap with enough: the first MUST revert and create nothing, the second MUST create the conduit. Our half of [R1.5](#r1-send)'s no-floor rule; the provider's half, that a retry may raise the gas, is read from source in [provider-research §1](https://github.com/crossecute/research/blob/main/protocol/provider-research.md#1-what-each-transport-guarantees-about-replay). | `ProviderInboundSpec` `test_aBootstrapCutShortByGasSucceedsOnRetryWithMore` |
| C34 | `live_aBootstrapToAnUnlistedDestinationReverts` | A bootstrap and its quote revert `DestinationNotLive` until the registry marks the provider live on that chain, and succeed after; a send to a chain still pending reverts `NotBootstrapped`. [R1.8](#r1-send). | core `DeployerRotation.t.sol` `test_aBootstrapAndItsQuoteAreRefusedUntilTheChainIsLive`, `test_aTransmitterCannotBootstrapOrSendToAPendingChain` |
| C35 | `rotation_chainsOfTwoDeployersAuthenticateEachOther` | A chain deployed before a rotation and one deployed after it bootstrap each other and are authenticated at their own generation's address; the wrong generation's address is refused. [R8.5](#r8-storage-and-address-parity). | core `DeployerRotation.t.sol` `test_aFirstGenerationChainBootstrapsASecondGenerationOne`, `test_aSecondGenerationChainBootstrapsAFirstGenerationOne`, `test_aSenderAtTheWrongGenerationsAddressIsRefused`, `test_aCarriedTransmitterFromTheWrongGenerationIsRefused` |
| C36 | `rotation_registryPredictionsMatchDeployments` | The registry's transceiver and conduit predictions equal what each generation deploys; a `Live` entry is never re-keyed and a `Pending` one is. | core `SaltedDeployment.t.sol` `test_aRotatedDeployerMovesOnlyTheChainsAddedAfterIt`, `RegistryDeployer.t.sol` |
| C37 | `live_aReceiverReportIsNotGated` | A report to a home the registry has not marked live is sent. [R1.8](#r1-send). | core `DeployerRotation.t.sol` `test_aReceiverReportIsSentToAHomeThatIsNotLive` |
| C38 | `live_inboundIsNotGatedOnStatus` | A record of today's behaviour, not a requirement: a `Pending` chain's predicted address is authenticated inbound, and a chain the provider was never added on is refused (`NotOnChain`). [R1.8](#r1-send). | core `DeployerRotation.t.sol` `test_todayAPendingChainsPredictedAddressIsAuthenticatedInbound`, `test_aChainTheProviderWasNeverAddedOnIsRefusedInbound` |

**C11 and C29 to C31 want fork tests, against the real endpoint.** A mock provider does
whatever the harness makes it do. Exercising a binding against one proves the harness
dedupes, prices, and retries. It proves nothing about the transport, which is where those
properties actually live. Run them against a forked chain with the provider's real
deployment, or accept that P7 and P9 remain documented assumptions.

**C29 is the one nobody writes.** It tests a property of somebody else's contract, which
feels out of scope until you notice that no line in this repo enforces it and path A has no
other defence. On a transport that provides it the test is three lines and passes
immediately; on one that does not, it is the only thing that fails before mainnet.

**C7, C8, C10, and C11 are the ones that would otherwise be found in production.** The
first three are the only defence on the byte forms, and no unit test of either side alone
catches them. C11 is the only thing that ties the quote to the send: a binding where the
two drift compiles, deploys, passes every other test, and overcharges or underfunds every
message it ever carries.

The suite is separate from, and does not replace, the `test/vectors/` corpus planned for the
commitment half, which is
[load-bearing for the scheme plugins](../todo.md#4-post-launch-non-evm-destinations) and not
built yet.

---

## 9. Worked skeleton: an ERC-7786 gateway binding

Abbreviated to the compliance-relevant lines. The core contracts already speak the
standard, so a binding is thinner than it was: it names a gateway, decides who may deliver,
and answers the quote the standard does not define.

```solidity
abstract contract GatewayEndpoint {
    /// R8.1: on the implementation, so it never reaches Proxy's initcode. Every
    /// conduit on a chain uses the same gateway, which is what an immutable expresses.
    IERC7786GatewaySource public immutable gateway;

    constructor(address gateway_) {
        gateway = IERC7786GatewaySource(gateway_);
    }
}

contract GatewayTransmitter is TransmitterBase, GatewayEndpoint {
    /// R1: the recipient arrives built and checked. Nothing to resolve, nothing to encode.
    function _sendMessage(
        bytes memory recipient,
        bytes memory payload,
        bytes[] memory attributes,
        uint256 value
    ) internal override returns (bytes32 sendId) {
        // R7.1: pay from `value`, never from msg.value.
        sendId = gateway.sendMessage{value: value}(recipient, payload, attributes);
        // R1: a non-zero id means the gateway has not sent it yet. Refuse rather than
        // report success for a message still sitting in a queue somebody else must poke.
        if (sendId != bytes32(0)) revert TwoStepGatewayUnsupported(sendId);
    }

    /// R2: ERC-7786 defines no quote, so this is the gateway's own extension or nothing.
    /// Reverting is the honest answer, and it reverts every send too (R2.6): a gateway with
    /// no quote extension fails P9.
    function _quoteMessage(bytes memory, bytes memory, bytes[] memory)
        internal
        view
        override
        returns (uint256)
    {
        revert QuoteNotImplemented();
    }

    function supportsAttribute(bytes4 selector) external view override returns (bool) {
        return gateway.supportsAttribute(selector);
    }
}

contract GatewayReceiver is ReceiverBase, GatewayEndpoint {
    /// R3.0.1: the binding names which gateway, once, in the call that arms the conduit.
    /// The base answers whether the sender is this conduit, because that half needs no
    /// configuration. Granting precedes `__ReceiverBase_init` so it is in place before the
    /// bootstrap payload runs.
    function initialize(address transmitter_, bytes32 homeOrigin_, Call[] calldata calls)
        external
        override
        initializer
    {
        _grantInitialRole(GATEWAY_ROLE, address(gateway));
        __ReceiverBase_init(transmitter_, homeOrigin_, calls);
    }
}

contract GatewayTransceiver is TransceiverBase, GatewayEndpoint {
    constructor(address gateway_, address extension_) GatewayEndpoint(gateway_) TransceiverBase(extension_) {}

    /// R3.2: translating the callback into three arguments is the whole inbound job.
    /// `_authenticateOrigin` is the base's.
    function receiveMessage(bytes32, bytes calldata sender, bytes calldata payload)
        external
        payable
        returns (bytes4)
    {
        if (msg.sender != address(gateway)) revert NotAuthorizedGateway(msg.sender);
        Erc7930.Interop memory io = Erc7930.parseStrict(sender);
        _onInbound(
            Erc7930.toChainIdentifier(sender),   // the route: a bare chain identifier
            io.addr,                             // the sender: raw address bytes, R4.2
            payload
        );
        return IERC7786Recipient.receiveMessage.selector;
    }
}
```

That split is why `_authenticateOrigin` needs no override.
`Erc7930.toChainIdentifier` reduces the sender envelope to exactly the bytes `setRoute`
stored, so `chainKeyOfRoute` matches byte for byte
([R4.1](#r4-the-byte-forms-which-are-the-authentication)). And `io.addr` is exactly the raw
form the counterpart lookup returns
([R4.2](#r4-the-byte-forms-which-are-the-authentication)).

Note what is absent. There is no codec, because a recipient names its own chain and the
route slot holds that chain's identifier. There is no peer table, because a conduit's peer
is the receiver it recorded at bootstrap, and `TransmitterBase` checks it. There is no inbound authentication,
because `receiveMessage` performs both halves before `_onMessage` runs. What remains is a
gateway address, a policy about two-step sends, and a quote the standard did not define.

## 10. Checklist

A binding is done when every line is true.

**Contracts**
- [ ] The files of [§3](#3-the-contract-set) under `src/protocols/<provider>/`, with the shared
      code in `<P>Message` or the inherited SDK
- [ ] `_sendMessage` overridden on the transmitter and the transceiver
- [ ] `_quoteMessage` overridden on the same two, `view`, sharing the send's resolver
- [ ] `supportsAttribute` answered on the transmitter, `quoteBootstrap` on the transceiver
- [ ] The transceiver's constructor takes the chain's extension and passes it to
      `TransceiverBase`, which refuses one without code; the `<P>Deploy` library builds it
      with `transceiverExtension()`
- [ ] `script/check-selectors.sh` passes: no transceiver function shares a selector with an
      extension function of another signature
- [ ] Every provider endpoint a constructor takes refused at zero
      (`ProviderAddress.ZeroEndpoint`), with the standard EVM receiver, transmitter, and transceiver
      deployed against zero in `test/protocols/ZeroEndpoint.t.sol`. The
      existing bindings follow one of three shapes: the inherited SDK holds the endpoint and
      the binding adds only the check (LayerZero's OApp `endpoint`); each contract holds it as
      an immutable (CCIP's `router`, Hyperlane's `mailbox`, Wormhole's `coreBridge` and
      `executor`); or no constructor takes one, because the id table or the receiver's
      initializer supplies it (`op-stack-l1-l2`) or it is a predeploy constant
      (`op-stack-l2-l2`)
- [ ] `GATEWAY_ROLE` granted in every receiver's initializer (`ProviderReceiver` does it where
      that is the only setup), and inbound routed into `_onInbound` on the transceiver
- [ ] Inbound reverts on the transmitter
- [ ] Initialized with the governor's owner, salt, and home, the chain's `Treasury`, the
      registry and provider, the governor home's provider id, and every transport the
      deployment needs in `gateways`, none grantable afterwards
- [ ] No second ownership implementation in the tree, and no grant path added
- [ ] `_conduitInitializer` overridden wherever a conduit's initializer needs provider
      arguments the base shape does not carry
- [ ] `ProviderChainId` and a typed setter on the transceiver, only where a provider-native id
      survives, with inbound mapped through `_onProviderInbound`

**Byte forms**
- [ ] Inbound origin mapped through `routeFor`, or `_onProviderInbound` for a provider id,
      never a hand-built route
- [ ] Sender narrowed to the registry's exact form, wide senders rejected
- [ ] Fixed-width `abi.encode` for any provider-native value kept in `bytes`

**Value**
- [ ] The `value` argument pays the fee, never `msg.value`, and excess refunds to `_refundTo()`
- [ ] Quote priced over the exact payload bytes, never cached, never called by `_sendMessage`
- [ ] Nested send funded from balance, or the gap documented, and its quote exposed

**Parity**
- [ ] `Proxy` initcode unchanged, compiler settings unchanged
- [ ] Deployed through `script/deploy/`, which asserts R8.4
- [ ] SDK storage namespaced or layout pinned

**Process**
- [ ] Every SDK-side authentication documented as a written exception
- [ ] No new setter for any write-once value
- [ ] A `<P>Deploy` library under `script/deploy/` over `TransceiverDeploy`, a production
      script over `DeployProvider`, and the provider's ids in `deploy/providers/`, in the
      order of [§6](#6-configuration-a-compliant-deployment-performs)
- [ ] The §8 specs that apply to it pass, with the binding's suite inheriting each one

### CCIP 2.0 optional configuration

The [CCIP 2.0 options guide](ccip-v2.md) defines the binding's V2 defaults, V3 lane
gate, inbound policies, and execution options. Its
[storage section](ccip-v2.md#storage-size-and-validation) describes how the settings
preserve R8.2.
