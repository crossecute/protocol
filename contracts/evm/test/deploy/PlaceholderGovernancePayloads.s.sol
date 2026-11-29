// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {GovernancePayloads} from "script/GovernancePayloads.s.sol";

/// @notice `GovernancePayloads` run on the placeholder governance inputs, which are not
///         production's, so `forge-attest` can pin its output before the real inputs are set.
contract PlaceholderGovernancePayloads is GovernancePayloads {
    function _governanceFile() internal view override returns (string memory) {
        return string.concat(vm.projectRoot(), "/test/deploy/config/governance-placeholder.toml");
    }

    function _outDir() internal view override returns (string memory) {
        return string.concat(vm.projectRoot(), "/out/governance/placeholder");
    }
}
