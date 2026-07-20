// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {Test} from "forge-std/Test.sol";
import {GasRefundFactory} from "../src/gas-refund/GasRefundFactory.sol";
import {Errors} from "../src/libs/Errors.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockTarget} from "./mocks/MockTarget.sol";

contract GasRefundFactoryTest is Test {
    address private constant FUNDING_TOKEN = address(0x0809);
    bytes32 private constant EXECUTE_TRANSACTION_TYPEHASH = keccak256(
        "ExecuteTransaction(address target,bytes data,uint256 nonce,uint256 refundAmount,address refundRecipient,uint256 deadline)"
    );

    uint256 private constant ADMIN_KEY = 0xA11CE;
    uint256 private constant MANAGER_KEY = 0xB0B;

    address private admin;
    address private manager;
    address private refundRecipient;
    address private frontRunner;

    GasRefundFactory private factory;
    MockERC20 private fundingToken;
    MockTarget private target;

    function setUp() public {
        vm.warp(1_000_000);
        admin = vm.addr(ADMIN_KEY);
        manager = vm.addr(MANAGER_KEY);
        refundRecipient = makeAddr("refundRecipient");
        frontRunner = makeAddr("frontRunner");

        MockERC20 tokenImplementation = new MockERC20("peaq", "PEAQ");
        vm.etch(FUNDING_TOKEN, address(tokenImplementation).code);
        fundingToken = MockERC20(FUNDING_TOKEN);

        factory = new GasRefundFactory(admin, manager, 1 ether);
        target = new MockTarget();

        vm.startPrank(admin);
        factory.grantRole(factory.REFUNDABLE_TARGET_CALL_ROLE(), address(target));
        factory.setTargetCallPermission(address(target), MockTarget.setValue.selector, true);
        vm.stopPrank();

        fundingToken.mint(address(factory), 100 ether);
    }

    function testFrontRunnerExecutesButCannotRedirectRefund() public {
        bytes memory data = abi.encodeCall(MockTarget.setValue, (123));
        uint256 deadline = block.timestamp + 10 minutes;
        bytes memory signature = _signExecute(data, 1, 0, refundRecipient, deadline);

        vm.prank(frontRunner);
        factory.executeTransaction(address(target), data, 1, 0, refundRecipient, deadline, signature);

        assertEq(target.value(), 123);
        assertEq(fundingToken.balanceOf(refundRecipient), 1 ether);
        assertEq(fundingToken.balanceOf(frontRunner), 0);
    }

    function testAdminControlledRefundLimitCapsManagerSignature() public {
        bytes memory data = abi.encodeCall(MockTarget.setValue, (456));
        uint256 deadline = block.timestamp + 10 minutes;
        bytes memory signature = _signExecute(data, 2, 2 ether, refundRecipient, deadline);

        vm.expectRevert(abi.encodeWithSelector(Errors.RefundAmountExceeded.selector, 1 ether, 2 ether));
        factory.executeTransaction(address(target), data, 2, 2 ether, refundRecipient, deadline, signature);

        vm.prank(admin);
        factory.setMaxRefundAmount(2 ether);
        factory.executeTransaction(address(target), data, 2, 2 ether, refundRecipient, deadline, signature);
        assertEq(fundingToken.balanceOf(refundRecipient), 2 ether);
    }

    function testSelectorPermissionCanBeRevoked() public {
        bytes memory data = abi.encodeCall(MockTarget.setValue, (789));
        uint256 deadline = block.timestamp + 10 minutes;
        bytes memory signature = _signExecute(data, 3, 0, refundRecipient, deadline);

        vm.prank(admin);
        factory.setTargetCallPermission(address(target), MockTarget.setValue.selector, false);

        vm.expectRevert(
            abi.encodeWithSelector(Errors.UnauthorizedSelector.selector, address(target), MockTarget.setValue.selector)
        );
        factory.executeTransaction(address(target), data, 3, 0, refundRecipient, deadline, signature);
    }

    function _signExecute(bytes memory data, uint256 nonce, uint256 refundAmount, address recipient, uint256 deadline)
        private
        view
        returns (bytes memory)
    {
        bytes32 structHash = keccak256(
            abi.encode(
                EXECUTE_TRANSACTION_TYPEHASH, address(target), keccak256(data), nonce, refundAmount, recipient, deadline
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", factory.getDomainSeparator(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(MANAGER_KEY, digest);
        return abi.encodePacked(r, s, v);
    }
}
