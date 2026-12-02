# Adding a chain

What it takes to bring a new EVM chain into the protocol, in order. A chain that is not EVM
also needs a [chain type](../../../docs/operator-guide.md#adding-a-chain-type) first.

Most of what is set below is write-once on chain: a chain's grade in each registry, each
transceiver's route, provider id, and counterpart for it, and LayerZero's peers. A wrong value
is fixed only by redeploying. The steps follow
[spec §6](../../../docs/providers/provider-spec.md#6-configuration-a-compliant-deployment-performs),
which is their specification.

## 1. Decide how the chain places contracts

Every grade follows from this, so it comes first. It is the chain's `derivation` in
[`chains.toml`](chains.toml):

| Derivation | What it is | Graded by others | Grades others | Consequences |
| --- | --- | --- | --- | --- |
| `parity` | Standard EVM; Arachnid's factory places `ProxyDeployer` at `0x4973…249C` | `Predetermined` by every chain but `other` | `Predetermined` if they are parity | Conduits share their address with every parity chain of the same deployer; the deploy scripts support it |
| `zksync` | EraVM's CREATE2 | `Unique` | `Predetermined` if they are parity; otherwise `Unique`, itself included | Its transceivers report every receiver home, paid from a float; no production script yet |
| `tron` | TVM's CREATE2 (`0x41` prefix) | `Unique` | as zkSync | As zkSync |
| `other` | EVM without Arachnid's factory | `Unique` | `Unique`, itself included | Its transceivers cannot be born configured (the governor's home is not `Predetermined` from it, which `initialize` refuses); unsupported until the home's counterpart can be seeded ([todo §2](../../../docs/todo.md#2-chain-checks-before-mainnet)) |

A chain is `Predetermined` from another exactly when it is a parity chain and the grading chain
is not `other` (`ChainConfig.gradeOf`): a zkSync or Tron transceiver finds a parity chain's
transceiver from the registry's prediction, as every transceiver does, but a standard EVM transceiver on
an `other` chain sits off the shared address and can use no parity address (#33). Code at Arachnid's address does not settle it: zkSync Era returns
the same 69 bytes there as Ethereum, but EraVM's CREATE2 would put `ProxyDeployer`
elsewhere. Classify a chain by its VM, then let the deploy's own check confirm it:
`proxyDeployer()` refuses a chain where the deployer does not land where Ethereum's
formula predicts.

The governor's home must be a parity chain: every chain's transceiver is born accepting the
home, which requires the home to be `Predetermined` from there.

## 2. Check the chain

Run every check in [CHECKS.md](CHECKS.md) against the new chain and each chain it will talk
to: where contracts land, EIP-152, each provider's lanes, destination gas, the destination's
verification, and OP Stack's messengers. None spends gas. It also records each provider's
endpoint addresses, which the deploy scripts take from the environment.

## 3. Add it to `deploy/`

- [`chains.toml`](chains.toml): one table, keyed by a short name the provider files use, with
  `chain_id` and `derivation`.
- [`providers/<provider>.toml`](providers): one line per provider that reaches the chain, keyed
  by that name. Take each id from the provider's own registry; the header of each file names
  it. Leave a provider out where it does not reach the chain. `op-stack-l1-l2`'s ids are
  messenger addresses, which depend on the chain they are read from, so its file has its own
  shape: add the chain's `L1CrossDomainMessenger` under `[l1_messengers]` if it is an OP Stack
  chain. `op-stack-l2-l2` has no ids; add the chain to its `chains` list once interop is live
  on it.

  A provider that reaches the chain but not every pair lists the pairs it does not carry under
  `[blocked]`, keyed by the sending chain, as `ccip.toml` does for Fraxtal and Arbitrum or
  Optimism; the plan and the CCIP preflight skip them. `layerzero.toml` lists a chain whose
  pathways all default to the dead DVN under `pinned`, and every chain's LayerZero Labs messaging
  DVN under `[dvns]`.

Then run `forge test`. `test/deploy/ChainConfig.t.sol` reads both and refuses a duplicate
chain id, an unknown derivation, a provider key that is not a configured chain, and an id that
is zero, repeated, or wider than the provider's `id_bits`, and a `[blocked]` or `pinned` name that
is not configured. Deployments run the same checks.

Never change a deployed chain's ids. Transceivers hold them write-once.

## 4. Deploy on the new chain

**Step 1:**

```
forge script script/DeployChain.s.sol --rpc-url <rpc> --broadcast
```

It deploys the chain's `TimelockController`, then `ChainRegistry(timelock, seed)` and
`Treasury(timelock)`, through Arachnid's factory. Every argument comes from
[`governance.toml`](governance.toml), so each lands at one address on every parity chain: the
seed names the governor's home, graded `Predetermined`, each provider's salt and initcode hash,
and the first deployer (`deployed_by`), which it records live on the home. The timelock's proposers are the governor's conduits under the two providers it names. Any
conduit may broadcast, and a rerun deploys nothing. It refuses a chain that is not parity, a
`governance.toml` with an owner, `deployed_by`, or salt unset, and a build whose `Proxy` initcode
hash is not the one `governance.toml` records, since every registry records that value for
every provider (R8.4). Never change `governance.toml` once a chain is deployed: every address
derives from it.

**Step 2, per provider:**

For signed deployments, set the [receiver pins](#signed-receiver-implementations) to the release
addresses before running the provider script. The [source guard](#source-guard-for-signed-mode) is
deployed only on the chains where a Safe signs, so a receiver's chain can have no guard code.

```
forge script script/Deploy<Provider>.s.sol --rpc-url <rpc> --broadcast --sender <deployer>
```

The broadcaster must be the deployer the registry records for this chain: the entry for its own
chain if governance added one, otherwise `currentDeployer`, which is `deployed_by` until a
rotation. The salt is read from the provider's record. The
governor's owner, salt, and home, and `min_counterpart_provenance`, the lowest grade the
transceiver accepts for a counterpart chain, come from [`governance.toml`](governance.toml), so
every chain's transceiver starts with the same bar. The registry and treasury are step 1's, at
the addresses it predicts. The rest comes from the
environment, listed in [`DeployProvider.s.sol`](../script/DeployProvider.s.sol) and each
provider's script (its endpoint addresses). `GATEWAYS` is fixed here: a transceiver's gateways
cannot be added later. Provider ids come from this directory.

Before deploying, the script refuses a chain missing from `chains.toml` or not parity, a
governor's home that is not `Predetermined` from it, and a registry that has not registered
the home or whose grades disagree with this configuration. Every deployment then checks the proxy's address and lock, the
transceiver's configuration, and the registry's record (R8.4). The deployer chooses the
implementation behind the proxy, and nothing on chain checks it, so no registry marks the
transceiver live because the script passed: see "Marking a chain live".

CCIP, Wormhole and LayerZero link `CcipMessage`, `WormholeMessage` (#29) and `LzMessage`. Every
binding's signed implementation, including LayerZero OFT's, uses `SignedTransmitterLib`,
`ReceiverAuthority`, `AuthorityRecognition` and `AuthorityTransport`. OFT send/quote/parameter
encoding also links `LzOftMessage`. `forge script` deploys linked libraries before their callers,
through Arachnid's factory, so
it has one address on every parity chain.

### Source guard for signed mode

The Safe's signed home chain runs `CrossecuteGuard` and the canonical Safe 1.5.0 contracts. The
guard and its archive launch on Ethereum only; a Safe on another chain needs the guard installed
there and its own `archive sync` config before it uses signed mode.
[`safe-guard.toml`](safe-guard.toml) records the release address and the CREATE2 salt that places
the guard there, all five canonical Safe 1.5.0 addresses and runtime hashes, and the shared `AllowPolicy` that Safes map their allowed calls to. Each Safe has zero policy configuration delay and no expiry
by default. A Safe can choose its own timing at the shared address. See
[policy configuration timing](../../safe-guard/README.md#policy-configuration-timing)
for the Safe's setup and update calls.

From `contracts/safe-guard`, using the pinned Solidity 0.8.30, via-IR and Cancun settings:

```sh
forge script script/DeploySafeGuard.s.sol --sig 'predict()'
forge script script/DeploySafeGuard.s.sol --sig 'predictAllowPolicy()'
forge script script/DeploySafeGuard.s.sol --rpc-url "$RPC"
forge script script/DeploySafeGuard.s.sol --rpc-url "$RPC" --account "$DEPLOYER" --broadcast
forge script script/DeploySafeGuard.s.sol --sig 'verify()' --rpc-url "$RPC"
```

For a new guard release, mine a salt for the new initcode (`cast create2 --init-code-hash` with
Arachnid's factory as the deployer), then record the salt and the prediction in `safe-guard.toml`
before pinning the address in receivers. For an existing release, the prediction must match the
recorded address. The script
checks Arachnid's factory and all five Safe runtime hashes before broadcasting, then deploys
the guard at the recorded salt and the policy-engine's `AllowPolicy` at salt zero. `AllowPolicy` holds no state, so
one copy serves every Safe. Forge also deploys any missing linked libraries deterministically. A rerun checks
the existing guard.
`verify()` checks the address and all five guard pins against the release file, and that the
recorded `AllowPolicy` has this build's runtime code.
To read the pins directly, set `GUARD` to the release address and run:

```sh
cast call "$GUARD" 'safePins()((address,address,address,address,address))' --rpc-url "$RPC"
```

The tuple contains MultiSendCallOnly, SignMessageLib, Safe, SafeL2 and
CompatibilityFallbackHandler, in that order.

Use [the signed home Safe preflight](../../safe-guard/README.md#prepare-a-signed-home-safe)
to check EIP-1153 and the Safe configuration before preparing the installation transaction.

### Signed receiver implementations

Set `CROSSECUTE_AUTHORITY_GUARD` to the verified address from `safe-guard.toml` and
`CROSSECUTE_MULTISEND_CALL_ONLY` to that file's `multi_send_call_only.address`. The provider
deploy helpers, including OFT, pass both as constructor immutables. The scripts refuse a
partial pair, and pins that are not that file's guard and MultiSendCallOnly addresses. A receiver
needs no guard code on its own chain, since the pin names the guard on the chain a Safe signs on.
Both unset deploy a receiver implementation for unsigned mode only. For OFT the pins also
decide the factory's address, since the factory is built with the receiver's address and is not
a proxy: a pin set on one chain and unset or different on another puts the factory, and every
conduit it derives, at another address there, and bootstraps to that chain revert. Run
`forge script script/DeployLzOft.s.sol --sig 'predict()'` with the release's bytecode, library
links, canonical treasury configuration and pins. Record the address and set
`CROSSECUTE_OFT_FACTORY` to it on every chain.
The script refuses to deploy at a different address. A signed bootstrap names
its source guard and must match the destination implementation's guard pin; the helper
address must be the one that source guard recognizes. Receiver verification uses those two
addresses as pins. See [signed chain roles](../../../docs/safe/safe-signed-dispatch.md#signed-chain-roles)
for where the guard has code and where it does not, including the Fraxtal case. Before enabling a signed route,
compare the receiver implementation's `SOURCE_AUTHORITY_GUARD()` and `MULTISEND_CALL_ONLY()`
with the release inputs. Source Safes must activate before signed bootstrap can be quoted or sent.

Every transceiver implementation names the chain's `TransceiverExtension` (#70), which
`script/deploy/` deploys on first use through Arachnid's factory, so one serves every provider
on the chain and it has one address on every parity chain.

LayerZero's DVN for the governor home's pathway comes from `providers/layerzero.toml`: set only
where either end is in `pinned`, whose pathways default to the dead DVN, and then this chain's
LayerZero Labs DVN from `[dvns]` ([CHECKS §5](CHECKS.md#5-verification-on-the-destination)).

CCIP takes `CCIP_ROUTER`. Before it broadcasts anything, `DeployCcip` runs `CcipPreflight` on this
chain: for every other parity chain CCIP reaches, the router must resolve the outbound OnRamp
and an inbound OffRamp to a version in `providers/ccip.toml`'s `versions`, and a fee quote
with the options the bindings send (default bootstrap and payload gas) must succeed. A legacy
lane, a missing or unreadable ramp, or a reverting quote aborts with the chains, router, ramp
addresses, observed versions and expected versions. Before deploying anywhere, run
`forge script script/PreflightCcip.s.sol` with `RPC_URL_<NAME>` and `CCIP_ROUTER_<NAME>` for each
parity chain (`<NAME>` is the `chains.toml` name in capitals): it checks both ends of every
directional route and reports every failure together. A failing direction blocks the topology until
the scope is decided; it is not left out.

The CCIP, Hyperlane, and LayerZero provider tests deploy zkSync and Tron transceiver proxies
on Forge's EVM. Native deployments require artifacts from zksolc or TRON-solc, including the
`ChainRegistry` from step 1. The production scripts do not drive those native builds.

`op-stack-l2-l2` deploys only to a chain its configuration lists, with a governor's home on an
L2 it lists too, and only where the `L2ToL2CrossDomainMessenger` predeploy has code. Where the
chain's registry was seeded with another home, register the L2 home there first. It lists none
until interop is live ([todo §5](../../../docs/todo.md#5-post-launch-superchain-interop)).

## 5. Bring it into the protocol

Everything here is governance, and it runs in both directions: the new chain learns about
every existing chain, and every existing chain learns about the new one. That is the N × N
part. The order is forced. A bootstrap and a counterpart both need the chain registered
first, and the new chain has no owner, and its timelock no proposer, until the governor's
bootstrap creates the governor's conduits there.

1. **Prepare the home** (§6 step 3). On the governor's home, through its timelock,
   `addChainKey(newChain, grade)` with `ChainConfig.gradeOf(home, newChain)`, then
   `addProviderOnChain(newChain, provider, currentDeployer)` for each provider deployed on the
   new chain and, once those deployments are verified ("Marking a chain live"), `markLive`:
   the bootstrap below is refused until the home's registry has the chain live. Then, by the
   governor, configure each home transceiver for the new chain (the calls in step 4 below).
   The new chain's transceivers were born accepting the home, so nothing is needed there yet.
2. **Bootstrap it** (§6 step 4). The governor's transmitter on the home bootstraps the new
   chain. The receiver it creates is the owner of each transceiver there.
3. **Register chains** (§6 step 6), through each chain's timelock, which waits out its delay:
   - on every other existing chain, `addChainKey(newChain, grade)` graded from that chain, then
     `addProviderOnChain` and, after verification, `markLive` for each provider on the new
     chain, in the same batch;
   - on the new chain, `addChainKey` for every existing chain, graded from the new chain,
     `addProviderOnChain` and `markLive` for each provider on each (the home's entries are
     seeded live), and `setLocalTransceiver` for each provider.
4. **Configure transceivers** (§6 step 5), by payload from the home, on every chain for every
   other chain it will talk to, once the chain it names is registered there and marked live (a
   chain that is only `Pending` is already authenticated inbound at its predicted address, so
   no route or peer to it before `markLive`):
   - `setRoute`;
   - the provider's id setter (`setProviderId`),
     with the id from `providers/`;
   - `setCounterpart` or `resolveCounterpart` where the destination is not `Predetermined`;
   - LayerZero's `setPeer`, after the two above: it refuses a peer other than the counterpart
     on the chain the eid maps to (#62);
   - `setBootstrapFee` where the destination reports its receivers (a zkSync or Tron
     destination);
   - `setOperator`, naming a key on this chain that may reprice or halt bootstraps without a
     cross-chain governance message, if the chain has one.
5. **Fund floats** (§6 step 7) on chains whose transceivers report, sized from
   [R7.5](../../../docs/providers/provider-spec.md#r7-fees-and-value)'s quote.

For the parity chains, these payloads come from this directory, so every chain's tables agree:

```
forge script script/GovernancePayloads.s.sol
```

It reads nothing on chain, so a commit always writes the same files to `out/governance/`, Safe
Transaction Builder batches numbered in the order they are submitted:

1. `1-prepare-home.json`, by the governor's owner on the home: create its transmitter under each
   provider, set the home transceivers' routes and ids, and schedule the home registry.
2. `2-execute-registry-<home>.json`, by anyone after the timelock delay.
3. `3-bootstrap.json`, by the governor's owner: the home's LayerZero peers, then a bootstrap of
   every other chain under every provider that reaches it. Each payload sets that transceiver's
   routes and ids, and the first proposer's also schedules that chain's registry. Each
   transmitter pays from its own balance, so send it its quotes first. Wormhole's go
   publish-only, and wait for a deliverer ([todo §3](../../../docs/todo.md#3-infrastructure)).
4. `4-execute-registry-<chain>.json` for every other chain, by anyone there once its bootstrap
   has arrived and the delay has passed.
5. `5-connect.json`, by the governor's owner once every file 4 has executed: each chain's
   LayerZero peers, which need its registry.

`3-bootstrap.json` and the registry batches add each provider on every chain it was deployed to
(`addProviderOnChain`, under `deployed_by`) and mark it live (`markLive`), except on the home,
which the seed already records live. Schedule a batch only after step 2 is verified for every
chain it lists (next section): the timelock delay is the review window, and `markLive` is
never undone.

The files are for the first deployment. For a chain added later, a rerun writes every entry
again, and creating a transmitter or bootstrapping a chain a second time reverts, so submit only
the entries that name the new chain. zkSync and Tron are left out: their transceivers
are not at a predicted address, so neither they nor any lane to them is in these files.

### Attesting the governance payloads

Each file is checked with [forge-attest](https://github.com/crossecute/forge-attest) before it is
signed or sent. [`governance.attest.toml`](governance.attest.toml) claims every file the script
writes. forge-attest clones this repository at the release commit, reruns the script, and compares
each file with its pins:

- Files 1, 3 and 5 pin the file's sha256, the sha256 of the Safe transaction it becomes on the
  owner's Safe at its nonce, and that transaction's `safeTxHash`, which the signer's device
  shows. Once one is queued, forge-attest also compares it with what the Safe Transaction
  Service holds at that nonce.
- Files 2 and 4 pin the two sha256s only. No one signs them: anyone calls the timelock's
  `executeBatch`, which runs only an operation file 1 or 3 scheduled, so the pin covers the
  executor's own transaction rather than what governance does. forge-attest reads a batch only
  once it is bound to a Safe, and its Solidity cross-check refuses the zero address, so they are
  bound to `0x…dEaD`, which is no Safe, with `live = false`.

At release:

1. Merge the final `deploy/`, `governance.toml` and every other file the script reads. That
   commit is the release commit.
2. Fill each `<...>` in `governance.attest.toml`: the release commit, the forge version, the
   owner's Safe address and version, and the nonces of files 1, 3 and 5, the owner Safe's next
   three if it executes nothing in between.
3. From a forge-attest checkout at the commit
   [`governance-attest.yml`](../../../.github/workflows/governance-attest.yml) pins, run
   `./attest.sh --config <path to governance.attest.toml>`. With the pins blank it prints every
   hash, and each call's target and selector, and reports `NOT ATTESTED`. Review each
   transaction, write the hashes into the config, and merge it as a reviewed change.
4. Before each submission, run it again; it must print `ATTESTED`. Submit only a file whose
   sha256 is its pin. For files 1, 3 and 5, import it into the Safe Transaction Builder and check
   that the device shows the pinned `safeTxHash`. Once it is queued, run again and check that
   its claim reports the queued transaction matches. `--require-live` fails every claim not yet
   queued, so leave it out until file 5 is; a different transaction at the nonce fails without
   it.
5. If the owner's Safe executes another transaction first, re-pin the nonce, canonical sha256 and
   `safeTxHash` of each file still to come. A file's own sha256 does not move.

Do not run `--attest` with this config: it proposes every claim at once, so files 3 and 5 would
be queued alongside file 1.

forge-attest v1.4.1 has two limits here:

- It runs `forge` at the clone's root. `producer_setup` copies `contracts/evm` there and
  `contracts/safe-guard/src` beside it, so every source path relative to the project root is a
  checkout's, and the files are byte for byte the ones a checkout writes.
- It does not require every file under forge's `out/` to be claimed. `GovernanceAttestTest`
  checks that the script writes exactly the files both configs name.

[`governance-placeholder.attest.toml`](../test/deploy/config/governance-placeholder.attest.toml)
is the same config on placeholder inputs, anvil's public test accounts as owner and deployer,
with every hash pinned. The `governance-attest` workflow runs it on every change under
`contracts/evm/`, and `GovernanceAttestTest` checks its files' sha256 in `forge test`. A change
that moves the payloads fails both until its pins move with it. To read the new values, commit
the change and run, from the repository root:

```
sed -e "s|^producer_repo .*|producer_repo   = \"file://$PWD\"|" \
    -e "s|^producer_commit .*|producer_commit = \"$(git rev-parse HEAD)\"|" \
    contracts/evm/test/deploy/config/governance-placeholder.attest.toml >/tmp/placeholder.attest.toml
<forge-attest checkout>/attest.sh --config /tmp/placeholder.attest.toml --json 2>/dev/null \
  | jq -r '.claims[] | [.output_path, .hashes.output_sha256, .hashes.canonical_sha256, .hashes.safe_tx] | @tsv'
```

A failing workflow run also prints them in its log.

## Marking a chain live

A registry refuses every bootstrap, and its quote, to a chain until its owner, the timelock,
calls `markLive(chainKey, provider)`. A send follows only a bootstrap, so none reaches an
unmarked chain either. The check the proposers make before scheduling it must not
rely on the deployer, whose script checks (`checkTransceiver`) are its own. Read each of these
from the chain, with an RPC the deployer does not control:

1. Code at `registry.predictTransceiver(chainKey, provider)`, and the implementation in its
   EIP-1967 slot has the code hash the build produces. That slot being set is what locks the
   proxy.
2. `owner()` is the governor's conduit on that chain (`predictConduit` of the governor's
   owner, salt, and home), `chainRegistry()` is that chain's registry, and `messageProvider()` is the
   provider's id.
3. The treasury, gateways, and conduit implementations are the configured ones.

Any other result leaves the entry `Pending`.

Three rules keep the review meaningful:

- **Add and mark live in one batch, or mark live first.** A `Pending` entry already gets its
  predicted address authenticated on inbound (`_authenticateOrigin` reads the prediction, not the
  status), so an address nobody has verified can originate messages once a route to its chain
  exists. Set no route, id, or peer to a chain until it is `Live`. The generated payloads add and
  mark in one batch, so they never leave a chain `Pending` with a route. A chain the provider was
  never added on is refused.
- **`markLive` names no deployer.** It marks whatever the entry holds when it executes. Schedule it
  with the operation that holds any `rekeyPending` or `addProviderOnChain` for the pair as its
  `predecessor`, and read `deployedBy` and `predictTransceiver` again on the day it executes: a
  re-key that lands between your review and the mark moves the address you reviewed.
- **The seeded home is live with no review.** The first deployer's transceivers on the home are
  not checked by any registry. Deploy them and run this list before relying on the seed.

## Rotating the deployer

Use this when the account that broadcasts `ProxyDeployer.deploy` is compromised, or retired.
Chains already `Live` keep their addresses: the deployer is write-once per (provider, chain).

1. Pick the new deployer: any address that can call `ProxyDeployer.deploy` on every chain
   to be added, a plain key or a contract at one address everywhere. It needs no role.
2. Schedule `setCurrentDeployer(new)` on every registry. Schedule every later call with this
   operation as its `predecessor`, so it executes first on every chain. For the parity chains
   this is scripted, with step 3 in the same timelock batch (see below).
3. For each (provider, chain) that is `Pending`, schedule `rekeyPending(chainKey, provider, new)`.
   Until then the compromised key can still deploy at the old address. It cannot be marked live,
   so nothing is sent there, but a `Pending` entry is still authenticated inbound (previous
   section), which is why the re-key should be scheduled with step 2 and routes to a `Pending`
   chain should wait. A `Live` entry cannot be re-keyed.
4. For each chain added after the rotation, schedule `addProviderOnChain(chainKey, provider, new)`. A
   registry that applied step 2 later than this reverts `DeployerMismatch` and can be retried
   once it has.
5. Deploy each new chain's contracts with `--sender <new>`, verify them (previous section), then
   `markLive`.

```
NEW_DEPLOYER=<address> PENDING_CHAINS=<chain,...> PENDING_PROVIDERS=<provider,...> \
  forge script script/RotateDeployer.s.sol
```

It reads nothing on chain and writes Safe Transaction Builder batches to `out/rotation/`: 1.
`1-schedule-home.json` and 2. `2-schedule-remote.json`, both by the governor's owner (the second
is one message per other chain, from the first proposer's transmitter to its receiver there, a
proposer of that chain's timelock), then 3. `3-execute-<chain>.json` on each chain, by anyone once
its delay has passed. Each registry gets one batch: `setCurrentDeployer(new)`, then `rekeyPending`
for every pair named by `PENDING_CHAINS` and `PENDING_PROVIDERS` (equal-length lists of the names
used in `deploy/`). Name only pairs that are `Pending` in the registries: a `Live` pair makes the
whole batch revert, and the script cannot tell, because it reads nothing on chain. It refuses a
zero `NEW_DEPLOYER` and `governance.toml`'s `deployed_by`, and covers chains the first deployer
deployed.

A chain deployed under another deployer has a different transceiver address, so every conduit
homed elsewhere has a different receiver address there than its transmitter's, and
`predictConduit` gives it. Every transceiver reads each remote chain's transceiver from the
registry, so a chain's peers (LayerZero's `setPeer`, Wormhole's emitters) are that prediction. The
generated payloads in `out/governance/` cover the first generation only.

zkSync, Tron, and `other` chains take their counterparts from the registry's deriver params, not
from the deployer, so `rekeyPending` does not change what a transceiver derives there. Re-key
such a chain with `setDeriveParams` as before, and gate it the same way: `addProviderOnChain`
then `markLive`. Nothing tests this path.

One deployer serves every provider, so one `setCurrentDeployer` and a `rekeyPending` for each
`Pending` pair retire a compromised key for all of them before any replacement transceiver is
deployed. A pair is exposed only until those operations execute, one timelock delay after they are
scheduled, so schedule them together. Provider salts must differ (the scripts check; a registry
does not).

The registry stores one 32-byte slot per (provider, chain).
