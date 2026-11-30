# Foundry scripts reference

A file-by-file reference of the SDK's Foundry scripting files: the script base contracts and Forge Attest proposal scripts in `contracts` and the example script in `script`. It is written in the same form as [the naming and function reference](naming-spec.md), and the names follow the same rules, except `_verifyConduit` and `_checkAuthorityRelaySelection`, which are reverting checks not named `require*`. Each file has one sentence on what it is, and each function that another file calls, or that a user can run, has a row saying what it does, who calls it, and whether a user calls it.

The SDK part of the naming reference leaves these files out, and its "Called by" cells do not list their functions. Callers are matched by name and call syntax, not by a compiler.

## Foundry library scripts: `contracts`

### `contracts` (top level)

#### `contracts/AuthorityRelayScript.sol`

Forge Attest producer for the Safe transaction that relays the next published authority update to one receiver, or to several through a multicall's `aggregate3Value`.

| Function | What it does | Called by | User-called? |
|---|---|---|---|
| `aggregate3Value(calls)`<br>_IAuthorityRelayMulticall · external payable_ | Multicall3-style batch entry point that carries several relay calls in one Safe transaction. | AuthorityRelayScript._authorityRelayBatchTx; also tests | Yes, via a multicall contract the Safe calls |
| `run()`<br>_AuthorityRelayScript · external_ | Reads the input, checks every relay and writes the Safe transaction as typed data. | tests only | Yes, run with `forge script`, naming the input in `CROSSECUTE_INPUT` |
| `_authorityRelaysTx(r)`<br>_AuthorityRelayScript · internal_ | Checks each transmitter, successor and destination selection and builds the single or batched Safe transaction. | AuthorityRelayScript.run; also tests | Yes, from a Foundry script (subclasses) |
| `_authorityRelayBatchTx(h, relays, multicall)`<br>_AuthorityRelayScript · internal_ | Builds the multicall Safe transaction, refusing an empty batch or two relays to one receiver. | AuthorityRelayScript._authorityRelaysTx; also tests | Yes, from a Foundry script (subclasses) |
| `_authorityRelayTx(h, relay, quoteAccount)`<br>_AuthorityRelayScript · internal_ | Quotes the relay fee and builds the Safe transaction that calls `relayAuthority` on the transmitter. | AuthorityRelayScript._authorityRelaysTx, AuthorityRelayScript._authorityRelayBatchTx; also tests | Yes, from a Foundry script (subclasses) |
| `_requireSuccessor(relay, index)`<br>_AuthorityRelayScript · internal view_ | Reverts unless the submission is the authority update that directly follows the relay's previous head. | AuthorityRelayScript._authorityRelaysTx; also tests | Yes, from a Foundry script (subclasses) |
| `_enterDestination(relay)`<br>_AuthorityRelayScript · internal_ | Selects the destination fork at the relay's block and returns the source fork. | AuthorityRelayScript._checkAuthorityRelaySelection; also tests | Overridable hook (tests) |
| `_leaveDestination(sourceFork)`<br>_AuthorityRelayScript · internal_ | Switches back to the source fork. | AuthorityRelayScript._checkAuthorityRelaySelection; also tests | Overridable hook (tests) |
| `_authorityRelaysJson(r)`<br>_AuthorityRelayScript · internal pure_ | The canonical text of an authority relay input. | AuthorityRelayScript.run; also tests | Yes, from a Foundry script (subclasses) |

Private helpers: `_checkAuthorityRelaySelection`, `_parseAuthorityRelays`, `_relayJson`.


#### `contracts/CrossecuteScript.sol`

Abstract Foundry script base that forks each destination, simulates batches as the conduit's receiver there, turns them into the owner's home-chain calls and writes them as a plan file, Safe typed data, a Safe batch file or a broadcast.

| Function | What it does | Called by | User-called? |
|---|---|---|---|
| `_useHome(registry, transmitter_)`<br>_internal_ | Takes the `--fork-url` chain as the conduit's home and reverts unless the registry places the transmitter's transceiver and the transceiver's CREATE2 places the transmitter. | Example.run | Yes, from a Foundry script |
| `_useDestination(rpcUrl)`<br>_internal_ | Creates and registers a fork of a destination RPC and returns its chain id (first overload at the latest block, second at a fixed block). | Example.run | Yes, from a Foundry script |
| `_useDestination(rpcUrl, blockNumber)`<br>_internal_ | Creates and registers a fork of a destination RPC and returns its chain id (first overload at the latest block, second at a fixed block). | Example.run | Yes, from a Foundry script |
| `_selectHome()`<br>_internal_ | Switches to the home fork; virtual so a test can run every chain in one EVM. | CrossecuteScript._registerDestination, CrossecuteScript._verifyConduit, CrossecuteScript._receiverOn, CrossecuteScript._plan, CrossecuteScript._safeTx, CrossecuteScript._broadcast, MerklePackageScript._queue, MerklePackageScript._observeReceiver; also tests | Overridable hook (tests); scripts do not call it |
| `_selectDestination(chainId)`<br>_internal_ | Switches to a destination's fork; virtual so a test can run every chain in one EVM. | CrossecuteScript._simulate, MerklePackageScript._observeReceiver; also tests | Overridable hook (tests); scripts do not call it |
| `_verifyConduit(registry)`<br>_internal_ | Selects the home fork and runs `ConduitChecks.verify` on the transmitter. | CrossecuteScript._useHome; also tests | Overridable hook (tests); runs inside `_useHome` |
| `_receiverOn(chainId)`<br>_internal_ | The conduit's receiver on an EVM destination: the recorded one once bootstrapped, else the home transceiver's prediction. | CrossecuteScript._add, MerklePackageScript._observeReceiver; also tests | Yes, from a Foundry script |
| `_add(chainId, calls, attributes)`<br>_internal_ | Simulates calls as the receiver on a destination and queues them; the first batch to an unbootstrapped destination becomes its bootstrap. | Example.run; also tests | Yes, from a Foundry script |
| `_simulate(chainId, receiver, calls)`<br>_internal_ | Runs calls with the receiver as sender on the destination fork, checks its balance, and returns the gas used. | CrossecuteScript._add, MerklePackageScript._queue | Yes, from a Foundry script (subclasses) |
| `_plan()`<br>_internal_ | Builds the owner's home-chain calls for every queued batch and dry-runs them as the owner, then restores the fork. | Example.run; also tests | Yes, from a Foundry script |
| `_writeSafeBatch(plan, path)`<br>_internal_ | Writes the plan as a Safe Transaction Builder file for the owner Safe. | tests only | Yes, from a Foundry script |
| `_writePlan(plan, path)`<br>_internal_ | Writes the plan file the TypeScript SDK reads and `crossecute check` verifies. | Example.run; also tests | Yes, from a Foundry script |
| `_writeSafeTx(plan, nonce, path)`<br>_internal_ | Writes the plan as one Safe transaction at a nonce, as EIP-712 typed data to sign, and returns its hash. | Example.run; also tests | Yes, from a Foundry script |
| `_safeTx(plan, nonce)`<br>_internal_ | Builds the one Safe transaction for a plan (direct call or MultiSendCallOnly) and checks it with `SafeChecks.requireUnspent`. | CrossecuteScript._writeSafeTx; also tests | Yes, from a Foundry script (subclasses) |
| `_multiSendCallOnly(version)`<br>_internal view_ | The MultiSendCallOnly address a Safe of a given version uses on this chain, matched by code hash. | CrossecuteScript._safeTx; also tests | Yes, from a Foundry script (subclasses) |
| `_knownMultiSendCallOnly(version)`<br>_internal view_ | Table of known MultiSendCallOnly deployments and code hash per Safe version; virtual so tests can add one. | CrossecuteScript._multiSendCallOnly; also tests | Overridable hook (tests) |
| `_broadcast(plan)`<br>_internal_ | Sends the plan's calls from an EOA owner with the script's signer. | none found | Yes, from a Foundry script |

Private helpers: `_homeCallFor`, `_multiSendPacked`, `_registerDestination`, `_requireLiveDvn`, `_runAsOwner`, `_toAddress`.


#### `contracts/MerklePackageScript.sol`

Abstract Foundry script base that drafts the Merkle package behind a signed `registerRoot`, adding execution leaves per destination receiver.

| Function | What it does | Called by | User-called? |
|---|---|---|---|
| `_addLeaf(chainId, validAfter, deadline, calls, attributes)`<br>_internal_ | Queues calls for a destination receiver at the next free nonce after simulating them (first overload), or at a given nonce for the same batch under other attributes (second overload). | tests only | Yes, from a Foundry script |
| `_addLeaf(chainId, nonce, validAfter, deadline, calls, attributes)`<br>_internal_ | Queues calls for a destination receiver at the next free nonce after simulating them (first overload), or at a given nonce for the same batch under other attributes (second overload). | tests only | Yes, from a Foundry script |
| `_merklePackage()`<br>_internal view_ | Checks the queued plan and builds its package, reverting with a `MerklePackages` error on a plan the receiver would refuse. | tests only | Yes, from a Foundry script |
| `_writeMerklePackage(pkg, path)`<br>_internal_ | Writes the package as JSON to a path. | tests only | Yes, from a Foundry script |

Private helpers: `_observeReceiver`, `_queue`.


#### `contracts/ProposalScript.sol`

Abstract base of the Forge Attest producers: each reads the committed input `CROSSECUTE_INPUT` names, derives one Safe transaction from it and the pinned fork, and writes it as `safe-eip712` typed data.

| Function | What it does | Called by | User-called? |
|---|---|---|---|
| `_readInput()`<br>_ProposalScript · internal view_ | The input's path and text, refusing an invalid path. | AuthorityRelayScript.run, RegisterRootScript.run, SignedBootstrapScript.run, SignedSendScript.run | Yes, from a Foundry script (subclasses) |
| `_inputPath()`<br>_ProposalScript · internal view_ | The path in `CROSSECUTE_INPUT`. | ProposalScript._readInput; also tests | Overridable hook (tests) |
| `_requireChain(chainId)`<br>_ProposalScript · internal view_ | Reverts unless the fork is the input's chain. | ProposalScript._writeProposal, RegisterRootScript._registerRootTx, SignedBootstrapScript._signedBootstrapTx, SignedSendScript._signedSendTx | Yes, from a Foundry script (subclasses) |
| `_requireSignedConduit(registry, transmitter, safe)`<br>_ProposalScript · internal view_ | `ConduitChecks.verify`, then requires a signed transmitter the Safe owns. | RegisterRootScript._registerRootTx, SignedBootstrapScript._signedBootstrapTx, SignedSendScript._signedSendTx | Yes, from a Foundry script (subclasses) |
| `_topUp(transmitter, fee, bufferBps)`<br>_ProposalScript · internal view_ | The value that tops the transmitter up to the fee plus a buffer. | SignedBootstrapScript._signedBootstrapTx, SignedSendScript._signedSendTx | Yes, from a Foundry script (subclasses) |
| `_quoteEvidence(safe, t)`<br>_ProposalScript · internal view_ | Threshold-sized placeholder signatures for pricing a send before anyone signs. | SignedSendScript._signedSendTx | Yes, from a Foundry script (subclasses) |
| `_writeProposal(inputPath, h, t, signed)`<br>_ProposalScript · internal_ | Checks the transaction against the Safe (version 1.5.0 when `signed`) and writes its typed data. | AuthorityRelayScript.run, RegisterRootScript.run, SignedBootstrapScript.run, SignedSendScript.run | Yes, from a Foundry script (subclasses) |


#### `contracts/RegisterRootScript.sol`

Producer for the owner Safe's signed `registerRoot` of a Merkle package the guard has published.

| Function | What it does | Called by | User-called? |
|---|---|---|---|
| `run()`<br>_RegisterRootScript · external_ | Rebuilds the package from the input and writes the `registerRoot` Safe transaction. | tests only | Yes, run with `forge script`, naming the input in `CROSSECUTE_INPUT` |
| `_registerRootJson(r)`<br>_RegisterRootScript · internal pure_ | The canonical text of a register-root input. | RegisterRootScript.run; also tests | Yes, from a Foundry script (subclasses) |

Private helpers: `_parseRegisterRoot`, `_registerRootTx`.


#### `contracts/SignedBootstrapScript.sol`

Producer for the owner Safe's signed `bootstrap` of one EVM destination, with the guard and update head read from the fork.

| Function | What it does | Called by | User-called? |
|---|---|---|---|
| `run()`<br>_SignedBootstrapScript · external_ | Checks the graph against the guard's selection and writes the `bootstrap` Safe transaction. | tests only | Yes, run with `forge script`, naming the input in `CROSSECUTE_INPUT` |
| `_signedBootstrapJson(b)`<br>_SignedBootstrapScript · internal pure_ | The canonical text of a signed-bootstrap input. | SignedBootstrapScript.run; also tests | Yes, from a Foundry script (subclasses) |

Private helpers: `_graphJson`, `_parseSignedBootstrap`, `_signedBootstrapTx`.


#### `contracts/SignedSendScript.sol`

Producer for a standalone signed `sendMessage` from the owner Safe, with the recipient and fee read from the fork.

| Function | What it does | Called by | User-called? |
|---|---|---|---|
| `run()`<br>_SignedSendScript · external_ | Reads the input and writes the `sendMessage` Safe transaction. | tests only | Yes, run with `forge script`, naming the input in `CROSSECUTE_INPUT` |
| `_signedSendJson(s)`<br>_SignedSendScript · internal pure_ | The canonical text of a signed-send input. | SignedSendScript.run; also tests | Yes, from a Foundry script (subclasses) |

Private helpers: `_parseSignedSend`, `_signedSendTx`.



## Example script: `script`

### `script` (top level)

#### `script/Example.s.sol`

Example Foundry script that simulates ownership transfers on two destinations and writes the plan and the owner Safe's typed-data transaction.

| Function | What it does | Called by | User-called? |
|---|---|---|---|
| `transferOwnership(newOwner)`<br>_IOwnable · external_ | Interface for the example's target contract; the plan calls it as the receiver. | Example._transfer | Target contract's own function |
| `run()`<br>_Example · external_ | Entry point: uses the home chain, forks two destinations, queues a `transferOwnership` batch on each, then writes the plan and Safe transaction files. | none found | Yes, run with `forge script` |

Private helpers: `_transfer`.
