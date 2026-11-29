// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {ChainRegistry, RegistrySeed, ProviderSeed} from "src/registry/ChainRegistry.sol";
import {ProviderDeployment} from "src/registry/IChainRegistryRefs.sol";
import {Provenance} from "src/registry/Provenance.sol";
import {Treasury} from "src/treasury/Treasury.sol";
import {Erc7930} from "src/addressing/Erc7930.sol";
import {ChainKey} from "src/addressing/ChainKey.sol";
import {AddressDerive} from "src/derivation/AddressDerive.sol";
import {PROXY_DEPLOYER, proxySalt} from "src/conduit/ProxyDeployer.sol";
import {VM, DeployCheck, check, arachnidAddress, arachnidDeploy} from "script/deploy/ProxyDeploy.sol";
import {ChainConfig, ChainEntry, Derivation} from "script/deploy/ChainConfig.sol";

/// @notice `deploy/governance.toml`.
struct Governance {
    ChainEntry home;
    address owner;
    bytes32 salt;
    /// The account that calls `ProxyDeployer.deploy` for every provider's transceiver on
    /// the chains of the first generation: the seed's `deployer`.
    address deployer;
    uint256 timelockDelay;
    /// The providers whose governor conduits propose and cancel on every timelock.
    string[2] proposers;
    bytes32 proxyInitCodeHash;
    /// The bar every provider's transceiver applies to counterpart chains.
    Provenance minCounterpartProvenance;
    /// In the file's key order, which every chain reads identically.
    ProviderSeed[] providers;
}

/// @notice A chain's step-1 contracts.
struct ChainContracts {
    TimelockController timelock;
    ChainRegistry registry;
    Treasury treasury;
}

/// @title GovernanceConfig
/// @notice Reads `deploy/governance.toml`, checking its shape. Unset values (a zero owner or
///         deployer, or a zero salt in a provider's record) parse, and are refused by `requireSet`, so the
///         file can be checked before they are decided.
library GovernanceConfig {
    function defaultFile() internal view returns (string memory) {
        return string.concat(ChainConfig.defaultDir(), "/governance.toml");
    }

    function read(string memory file, ChainEntry[] memory cs) internal view returns (Governance memory g) {
        string memory toml = ChainConfig.read(file);
        string memory homeName = VM.parseTomlString(toml, ".home");
        g.home = ChainConfig.chainNamed(cs, homeName);
        check(g.home.derivation == Derivation.Parity, "the governor's home is a parity chain");
        g.owner = VM.parseTomlAddress(toml, ".owner");
        g.salt = VM.parseTomlBytes32(toml, ".salt");
        g.deployer = VM.parseTomlAddress(toml, ".deployed_by");
        g.timelockDelay = VM.parseTomlUint(toml, ".timelock_delay");
        check(g.timelockDelay != 0, "the timelock has a delay");
        g.proxyInitCodeHash = VM.parseTomlBytes32(toml, ".proxy_init_code_hash");
        check(g.proxyInitCodeHash != bytes32(0), "proxy_init_code_hash is set");
        g.minCounterpartProvenance = grade(VM.parseTomlString(toml, ".min_counterpart_provenance"));

        string[] memory names = VM.parseTomlKeys(toml, ".providers");
        g.providers = new ProviderSeed[](names.length);
        for (uint256 i; i < names.length; ++i) {
            string memory key = string.concat(".providers['", names[i], "']");
            g.providers[i] = ProviderSeed({
                name: names[i],
                salt: VM.parseTomlBytes32(toml, string.concat(key, ".salt")),
                proxyInitCodeHash: g.proxyInitCodeHash
            });
        }

        string[] memory proposers = VM.parseTomlStringArray(toml, ".proposers");
        check(proposers.length == 2, "two proposer providers");
        check(keccak256(bytes(proposers[0])) != keccak256(bytes(proposers[1])), "the proposer providers differ");
        for (uint256 i; i < 2; ++i) {
            providerSeed(g, proposers[i]);
            g.proposers[i] = proposers[i];
        }
    }

    /// @notice The values a deployment hashes into addresses are decided. One deployer serves every
    ///         provider, so each provider's salt must differ.
    function requireSet(Governance memory g) internal pure {
        check(g.owner != address(0), "governance.toml: owner is set");
        check(g.deployer != address(0), "governance.toml: deployed_by is set");
        for (uint256 i; i < g.providers.length; ++i) {
            check(g.providers[i].salt != bytes32(0), "governance.toml: every provider salt is set");
            for (uint256 j; j < i; ++j) {
                check(g.providers[j].salt != g.providers[i].salt, "governance.toml: each provider's salt is its own");
            }
        }
    }

    function grade(string memory name) internal pure returns (Provenance) {
        bytes32 h = keccak256(bytes(name));
        if (h == keccak256("unknown")) return Provenance.Unknown;
        if (h == keccak256("unique")) return Provenance.Unique;
        if (h == keccak256("predetermined")) return Provenance.Predetermined;
        revert DeployCheck("governance.toml: min_counterpart_provenance names a grade");
    }

    function providerSeed(Governance memory g, string memory name) internal pure returns (ProviderSeed memory) {
        for (uint256 i; i < g.providers.length; ++i) {
            if (keccak256(bytes(g.providers[i].name)) == keccak256(bytes(name))) return g.providers[i];
        }
        revert DeployCheck("governance.toml: provider has a record");
    }
}

/// @title ChainDeploy
/// @notice Step 1 of `docs/providers/provider-spec.md` §6 on a parity chain: the timelock, then the registry
///         and treasury it owns, each through Arachnid's factory with arguments taken only from
///         `deploy/`, so each sits at one address on every parity chain.
library ChainDeploy {
    function homeIdentifier(Governance memory g) internal pure returns (bytes memory) {
        return Erc7930.encodeEvmChain(g.home.chainId);
    }

    /// @notice Where the governor's conduit under `provider` sits on a parity chain: the
    ///         transceiver from its record, then the conduit from the transceiver, as
    ///         `ChainRegistry.predictConduit` derives them.
    /// @dev On the home this is the governor's transmitter, elsewhere the receiver its bootstrap
    ///      creates, which is each of that provider's transceivers' owner.
    function governorConduit(Governance memory g, string memory provider) internal pure returns (address) {
        return AddressDerive.create2(
            transceiver(g, provider),
            keccak256(abi.encode(g.owner, g.salt, ChainKey.forEvm(g.home.chainId))),
            g.proxyInitCodeHash
        );
    }

    /// @notice `provider`'s transceiver, at its record's address on every chain of the first
    ///         generation: those deployed by `g.deployer`.
    function transceiver(Governance memory g, string memory provider) internal pure returns (address) {
        ProviderSeed memory p = GovernanceConfig.providerSeed(g, provider);
        return AddressDerive.create2(PROXY_DEPLOYER, proxySalt(g.deployer, p.salt), g.proxyInitCodeHash);
    }

    function proposers(Governance memory g) internal pure returns (address[] memory ps) {
        ps = new address[](2);
        ps[0] = governorConduit(g, g.proposers[0]);
        ps[1] = governorConduit(g, g.proposers[1]);
    }

    function seed(Governance memory g) internal pure returns (RegistrySeed memory) {
        return RegistrySeed({
            governorHome: homeIdentifier(g),
            governorHomeGrade: Provenance.Predetermined,
            deployer: g.deployer,
            providers: g.providers
        });
    }

    function timelockInitCode(Governance memory g) internal pure returns (bytes memory) {
        address[] memory executors = new address[](1); // zero: execution is open
        return abi.encodePacked(
            type(TimelockController).creationCode, abi.encode(g.timelockDelay, proposers(g), executors, address(0))
        );
    }

    function registryInitCode(Governance memory g, address timelock) internal pure returns (bytes memory) {
        return abi.encodePacked(type(ChainRegistry).creationCode, abi.encode(timelock, seed(g)));
    }

    function treasuryInitCode(address timelock) internal pure returns (bytes memory) {
        return abi.encodePacked(type(Treasury).creationCode, abi.encode(timelock));
    }

    /// @notice Where `deploy` puts them, before it runs.
    function predict(Governance memory g) internal pure returns (ChainContracts memory c) {
        address timelock = arachnidAddress(timelockInitCode(g));
        c.timelock = TimelockController(payable(timelock));
        c.registry = ChainRegistry(arachnidAddress(registryInitCode(g, timelock)));
        c.treasury = Treasury(payable(arachnidAddress(treasuryInitCode(timelock))));
    }

    /// @notice Deploy what is missing and check all three. Rerunning deploys nothing.
    function deploy(Governance memory g) internal returns (ChainContracts memory c) {
        address timelock = arachnidDeploy(timelockInitCode(g));
        c.timelock = TimelockController(payable(timelock));
        c.registry = ChainRegistry(arachnidDeploy(registryInitCode(g, timelock)));
        c.treasury = Treasury(payable(arachnidDeploy(treasuryInitCode(timelock))));
        checkChain(g, c);
    }

    /// @notice The design `docs/providers/provider-spec.md` §6 step 1 states, read back from chain.
    /// @dev Only the timelock itself may hold its admin role. Roles cannot be enumerated, so
    ///      that rests on the constructor arguments, which `predict` fixes: a timelock at the
    ///      predicted address was built with no admin.
    function checkChain(Governance memory g, ChainContracts memory c) internal view {
        ChainContracts memory p = predict(g);
        check(address(c.timelock) == address(p.timelock), "the timelock is where governance.toml predicts");
        check(address(c.registry) == address(p.registry), "the registry is where governance.toml predicts");
        check(address(c.treasury) == address(p.treasury), "the treasury is where governance.toml predicts");

        TimelockController t = c.timelock;
        check(t.getMinDelay() == g.timelockDelay, "the timelock's delay");
        address[] memory ps = proposers(g);
        for (uint256 i; i < ps.length; ++i) {
            check(t.hasRole(t.PROPOSER_ROLE(), ps[i]), "a governor conduit proposes");
            check(t.hasRole(t.CANCELLER_ROLE(), ps[i]), "a governor conduit cancels");
        }
        check(t.hasRole(t.EXECUTOR_ROLE(), address(0)), "execution is open");

        check(c.registry.owner() == address(t), "the timelock owns the registry");
        check(c.treasury.owner() == address(t), "the timelock owns the treasury");
        bytes32 home = ChainKey.forEvm(g.home.chainId);
        check(c.registry.hasChainKey(home), "the registry has the governor's home");
        check(c.registry.provenanceFor(home) == Provenance.Predetermined, "the governor's home is Predetermined");
        check(c.registry.currentDeployer() == g.deployer, "the registry's current deployer is governance.toml's");
        for (uint256 i; i < g.providers.length; ++i) {
            bytes32 provider = keccak256(bytes(g.providers[i].name));
            ProviderDeployment memory r = c.registry.providerDeployment(provider);
            check(
                r.salt == g.providers[i].salt && r.proxyInitCodeHash == g.proxyInitCodeHash,
                "the registry records each provider as governance.toml does"
            );
            check(
                c.registry.deployedBy(home, provider) == g.deployer && c.registry.isLive(home, provider),
                "the registry records each provider live on the home under the deployer"
            );
        }
    }
}
