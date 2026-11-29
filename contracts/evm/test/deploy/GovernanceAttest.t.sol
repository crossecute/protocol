// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {ChainConfig, ChainEntry} from "script/deploy/ChainConfig.sol";
import {Governance, GovernanceConfig} from "script/deploy/ChainDeploy.sol";
import {PlaceholderGovernancePayloads} from "test/deploy/PlaceholderGovernancePayloads.s.sol";
import {skipUnderCoverage} from "test/deploy/TestGovernance.sol";

/// @notice Holds the forge-attest configs for the governance payloads to the files the script writes.
///         forge-attest skips files under forge's `out/` when it checks that a run's every file is
///         claimed or unclaimed, so that set is checked here.
contract GovernanceAttestTest is Test {
    string internal constant RELEASE = "deploy/governance.attest.toml";
    string internal constant PLACEHOLDER = "test/deploy/config/governance-placeholder.attest.toml";
    string internal constant PLACEHOLDER_INPUTS = "test/deploy/config/governance-placeholder.toml";
    string internal constant RELEASE_DIR = "out/governance/";
    string internal constant PLACEHOLDER_DIR = "out/governance/placeholder/";

    /// @dev The placeholder `3-bootstrap.json`'s, which the placeholder config leaves unclaimed
    ///      while forge-attest v1.4.0 cannot attest it.
    bytes32 internal constant BOOTSTRAP_SHA256 = 0xf039112f5873da3c8760d270d5111590eab53f010b992eca8b61366ef25fc63a;

    /// @dev Optimized bytecode fixes the addresses the payloads name; coverage builds without it.
    function test_thePlaceholderRunWritesItsPinnedFiles() public {
        skipUnderCoverage();
        string memory dir = _path(PLACEHOLDER_DIR);
        if (vm.isDir(dir)) vm.removeDir(dir, true);
        new PlaceholderGovernancePayloads().run();

        string memory toml = _read(PLACEHOLDER);
        string[] memory files = _files(toml);
        assertEq(vm.readDir(dir).length, files.length, "the run writes only the files the config names");
        for (uint256 i; i < files.length; ++i) {
            assertTrue(vm.isFile(_path(files[i])), files[i]);
        }
        for (uint256 i; vm.keyExistsToml(toml, _claim(i)); ++i) {
            string memory pin = vm.parseTomlString(toml, string.concat(_claim(i), ".expected_output_sha256"));
            assertEq(_sha256(files[i]), vm.parseBytes32(string.concat("0x", pin)), files[i]);
        }
        assertEq(_sha256(string.concat(PLACEHOLDER_DIR, "3-bootstrap.json")), BOOTSTRAP_SHA256, "3-bootstrap.json");
    }

    function test_theReleaseConfigNamesTheSameFiles() public view {
        string[] memory release = _files(_read(RELEASE));
        string[] memory placeholder = _files(_read(PLACEHOLDER));
        assertEq(release.length, placeholder.length, "as many files");
        for (uint256 i; i < release.length; ++i) {
            assertTrue(vm.contains(release[i], RELEASE_DIR), release[i]);
            string memory twin = vm.replace(release[i], RELEASE_DIR, PLACEHOLDER_DIR);
            bool found;
            for (uint256 j; j < placeholder.length; ++j) {
                found = found || keccak256(bytes(placeholder[j])) == keccak256(bytes(twin));
            }
            assertTrue(found, release[i]);
        }
    }

    function test_bothConfigsSetUpTheProducerAlike() public view {
        assertEq(
            vm.parseTomlString(_read(RELEASE), ".producer_setup"),
            vm.parseTomlString(_read(PLACEHOLDER), ".producer_setup")
        );
    }

    /// @dev Its owner, deployer and salts are placeholders; the rest must be what the release uses.
    function test_thePlaceholderInputsAreDeploysElsewhere() public view {
        ChainEntry[] memory cs = ChainConfig.chains(ChainConfig.defaultDir());
        Governance memory p = GovernanceConfig.read(_path(PLACEHOLDER_INPUTS), cs);
        Governance memory d = GovernanceConfig.read(GovernanceConfig.defaultFile(), cs);
        assertEq(p.home.chainId, d.home.chainId, "home");
        assertEq(p.timelockDelay, d.timelockDelay, "timelock_delay");
        assertEq(p.proxyInitCodeHash, d.proxyInitCodeHash, "proxy_init_code_hash");
        assertEq(p.proposers[0], d.proposers[0], "proposers");
        assertEq(p.proposers[1], d.proposers[1], "proposers");
        assertEq(p.providers.length, d.providers.length, "providers");
        for (uint256 i; i < p.providers.length; ++i) {
            assertEq(p.providers[i].name, d.providers[i].name, "providers");
        }
    }

    /// @dev Each claim's `output_path`, in order, then each unclaimed file.
    function _files(string memory toml) internal view returns (string[] memory files) {
        assertFalse(vm.keyExistsToml(toml, ".run[1]"), "one run");
        uint256 n;
        while (vm.keyExistsToml(toml, _claim(n))) ++n;
        string[] memory unclaimed = vm.keyExistsToml(toml, ".run[0].unclaimed")
            ? vm.parseTomlStringArray(toml, ".run[0].unclaimed")
            : new string[](0);
        files = new string[](n + unclaimed.length);
        for (uint256 i; i < n; ++i) {
            files[i] = vm.parseTomlString(toml, string.concat(_claim(i), ".output_path"));
        }
        for (uint256 i; i < unclaimed.length; ++i) {
            files[n + i] = unclaimed[i];
        }
    }

    function _claim(uint256 i) internal pure returns (string memory) {
        return string.concat(".run[0].claim[", vm.toString(i), "]");
    }

    function _sha256(string memory file) internal view returns (bytes32) {
        // forge-lint: disable-next-line(unsafe-cheatcode) reads a batch the script wrote
        return sha256(vm.readFileBinary(_path(file)));
    }

    function _read(string memory file) internal view returns (string memory) {
        // forge-lint: disable-next-line(unsafe-cheatcode) reads a forge-attest config
        return vm.readFile(_path(file));
    }

    function _path(string memory file) internal view returns (string memory) {
        return string.concat(vm.projectRoot(), "/", file);
    }
}
