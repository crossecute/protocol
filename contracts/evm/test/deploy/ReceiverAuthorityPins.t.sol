// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {SignedReceiver} from "src/messaging/inbound/SignedReceiver.sol";
import {DeployCheck} from "script/deploy/ProxyDeploy.sol";
import {CcipDeploy} from "script/deploy/CcipDeploy.sol";
import {HyperlaneDeploy} from "script/deploy/HyperlaneDeploy.sol";
import {LzDeploy} from "script/deploy/LzDeploy.sol";
import {WormholeDeploy} from "script/deploy/WormholeDeploy.sol";
import {OpStackDeploy} from "script/deploy/OpStackDeploy.sol";
import {OpStackInteropDeploy} from "script/deploy/OpStackInteropDeploy.sol";
import {LzOftDeploy} from "script/deploy/LzOftDeploy.sol";
import {checkReceiverAuthorityDeployment, receiverAuthorityPins} from "script/deploy/TransceiverDeploy.sol";

contract ReceiverAuthorityPinsTest is Test {
    function deployReceivers() external returns (address[7] memory receivers) {
        address endpoint = address(0xBEEF);
        receivers = [
            CcipDeploy.receiverImplementation(endpoint),
            HyperlaneDeploy.receiverImplementation(endpoint),
            LzDeploy.receiverImplementation(endpoint),
            WormholeDeploy.receiverImplementation(WormholeDeploy.Endpoints(endpoint, endpoint)),
            OpStackDeploy.receiverImplementation(),
            OpStackInteropDeploy.receiverImplementation(),
            LzOftDeploy.factory(address(0x7EA5)).receiverImplementation()
        ];
    }

    function test_allProvidersUseTheSameDeploymentPins() public {
        (address guard, address multiSend) = receiverAuthorityPins();
        address[7] memory receivers = this.deployReceivers();
        for (uint256 i; i < receivers.length; ++i) {
            SignedReceiver receiver = SignedReceiver(payable(receivers[i]));
            assertEq(receiver.SOURCE_AUTHORITY_GUARD(), guard);
            assertEq(receiver.MULTISEND_CALL_ONLY(), multiSend);
        }
    }

    function validatePins(address guard, address multiSend) external pure returns (address, address) {
        return receiverAuthorityPins(guard, multiSend);
    }

    function checkPins(address guard, address multiSend) external view {
        checkReceiverAuthorityDeployment(guard, multiSend);
    }

    function _release() internal view returns (address guard, address multiSend) {
        // forge-lint: disable-next-line(unsafe-cheatcode) reads the checked-in release file
        string memory toml = vm.readFile(string.concat(vm.projectRoot(), "/deploy/safe-guard.toml"));
        guard = vm.parseTomlAddress(toml, ".address");
        multiSend = vm.parseTomlAddress(toml, ".multi_send_call_only.address");
    }

    /// @dev The guard has code only where a Safe signs, so a receiver chain without it still deploys.
    function test_releasePinsAreAcceptedWithoutGuardCodeOnTheChain() public view {
        (address guard, address multiSend) = _release();
        assertEq(guard.code.length, 0);
        this.checkPins(guard, multiSend);
    }

    function test_unsetPinsAreAccepted() public view {
        this.checkPins(address(0), address(0));
    }

    function test_partialPinPairIsRejectedBeforeTheReleaseCheck() public {
        (address guard, address multiSend) = _release();
        vm.expectRevert(abi.encodeWithSelector(DeployCheck.selector, "both receiver authority pins are set or unset"));
        this.checkPins(address(0), multiSend);
        vm.expectRevert(abi.encodeWithSelector(DeployCheck.selector, "both receiver authority pins are set or unset"));
        this.checkPins(guard, address(0));
    }

    function test_guardPinOtherThanTheReleaseIsRejected() public {
        (address guard, address multiSend) = _release();
        vm.expectRevert(abi.encodeWithSelector(DeployCheck.selector, "receiver guard pin is the release guard"));
        this.checkPins(address(uint160(guard) ^ 1), multiSend);
    }

    function test_multiSendPinOtherThanTheReleaseIsRejected() public {
        (address guard, address multiSend) = _release();
        vm.expectRevert(
            abi.encodeWithSelector(
                DeployCheck.selector, "receiver MultiSendCallOnly pin is the release MultiSendCallOnly"
            )
        );
        this.checkPins(guard, address(uint160(multiSend) ^ 1));
    }

    /// @dev With `CROSSECUTE_AUTHORITY_GUARD` and `CROSSECUTE_MULTISEND_CALL_ONLY` set to the release
    ///      addresses, as CI sets them, the scripts' check passes on this chain with no guard code.
    function test_configuredPinsMatchTheRelease() public view {
        (address guard,) = receiverAuthorityPins();
        if (guard == address(0)) return;
        checkReceiverAuthorityDeployment();
    }

    function test_pinPairValidation() public {
        for (uint256 combination; combination < 4; ++combination) {
            address guard = combination & 1 == 0 ? address(0) : address(0x1234);
            address multiSend = combination & 2 == 0 ? address(0) : address(0x5678);
            if (combination == 1 || combination == 2) {
                vm.expectRevert(
                    abi.encodeWithSelector(DeployCheck.selector, "both receiver authority pins are set or unset")
                );
                this.validatePins(guard, multiSend);
            } else {
                (address actualGuard, address actualMultiSend) = this.validatePins(guard, multiSend);
                assertEq(actualGuard, guard);
                assertEq(actualMultiSend, multiSend);
            }
        }
    }
}
