// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {Test} from "forge-std/Test.sol";
import {MachineSmartAccount} from "../src/machine-station/MachineSmartAccount.sol";
import {MachineStationFactory} from "../src/machine-station/MachineStationFactory.sol";
import {Errors} from "../src/libs/Errors.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockNoopMachine, MockTarget} from "./mocks/MockTarget.sol";

contract EndToEndTest is Test {
    address private constant FUNDING_TOKEN = address(0x0809);

    bytes32 private constant DEPLOY_MACHINE_TYPEHASH =
        keccak256("DeployMachineSmartAccount(address machineOwner,uint256 nonce)");
    bytes32 private constant EXECUTE_TRANSACTION_TYPEHASH = keccak256(
        "ExecuteTransaction(address target,bytes data,uint256 nonce,uint256 refundAmount,address refundRecipient,uint256 deadline)"
    );
    bytes32 private constant EXECUTE_MACHINE_TRANSACTION_TYPEHASH = keccak256(
        "ExecuteMachineTransaction(address machineAddress,address target,bytes data,uint256 nonce,uint256 refundAmount,address refundRecipient,uint256 deadline,bytes machineOwnerSignature)"
    );
    bytes32 private constant EXECUTE_MACHINE_BATCH_TRANSACTIONS_TYPEHASH = keccak256(
        "ExecuteMachineBatchTransactions(address[] machineAddresses,address[] targets,bytes[] data,uint256 nonce,uint256 refundAmount,address refundRecipient,uint256 deadline,uint256[] machineNonces,bytes[] machineOwnerSignatures)"
    );
    bytes32 private constant MACHINE_EXECUTE_TYPEHASH =
        keccak256("Execute(address target,bytes data,uint256 nonce,uint256 deadline)");
    bytes32 private constant MACHINE_EXECUTE_BATCH_TYPEHASH =
        keccak256("ExecuteBatch(address[] targets,bytes[] data,uint256 nonce,uint256 deadline)");

    uint256 private constant ADMIN_KEY = 0xA11CE;
    uint256 private constant MANAGER_KEY = 0xB0B;
    uint256 private constant MACHINE_OWNER_KEY = 0xC0FFEE;

    address private admin;
    address private manager;
    address private machineOwner;
    address private refundRecipient;
    address private attacker;

    MachineStationFactory private factory;
    MockERC20 private fundingToken;
    MockTarget private target;

    function setUp() public {
        vm.warp(1_000_000);

        admin = vm.addr(ADMIN_KEY);
        manager = vm.addr(MANAGER_KEY);
        machineOwner = vm.addr(MACHINE_OWNER_KEY);
        refundRecipient = makeAddr("refundRecipient");
        attacker = makeAddr("attacker");

        MockERC20 tokenImplementation = new MockERC20("peaq", "PEAQ");
        vm.etch(FUNDING_TOKEN, address(tokenImplementation).code);
        fundingToken = MockERC20(FUNDING_TOKEN);

        factory = new MachineStationFactory(admin, manager, 1 ether);
        target = new MockTarget();

        vm.startPrank(admin);
        factory.grantRole(factory.EXECUTABLE_TARGET_ROLE(), address(target));
        factory.setTargetCallPermission(address(target), MockTarget.setValue.selector, true);
        vm.stopPrank();

        fundingToken.mint(address(factory), 10_000 ether);
    }

    function testRefundRecipientCannotBeReplacedByFrontRunner() public {
        bytes memory data = abi.encodeCall(MockTarget.setValue, (42));
        uint256 nonce = 1;
        uint256 deadline = block.timestamp + 10 minutes;
        bytes memory signature = _signFactoryExecute(data, nonce, 0, refundRecipient, deadline);

        vm.prank(attacker);
        factory.executeTransaction(address(target), data, nonce, 0, refundRecipient, deadline, signature);

        assertEq(target.value(), 42);
        assertEq(target.lastCaller(), address(factory));
        assertEq(fundingToken.balanceOf(refundRecipient), 1 ether);
        assertEq(fundingToken.balanceOf(attacker), 0);
    }

    function testDirectExecutionRequiresTargetAndSelectorPermission() public {
        MockTarget unapprovedTarget = new MockTarget();
        bytes memory data = abi.encodeCall(MockTarget.setValue, (7));
        uint256 deadline = block.timestamp + 10 minutes;

        vm.expectRevert(abi.encodeWithSelector(Errors.UnauthorizedTarget.selector, address(unapprovedTarget)));
        factory.executeTransaction(address(unapprovedTarget), data, 2, 0, refundRecipient, deadline, hex"");

        bytes memory unapprovedData = abi.encodeCall(MockTarget.fail, ());
        vm.expectRevert(
            abi.encodeWithSelector(Errors.UnauthorizedSelector.selector, address(target), MockTarget.fail.selector)
        );
        factory.executeTransaction(address(target), unapprovedData, 3, 0, refundRecipient, deadline, hex"");
    }

    function testRefundCapAndDeadlineAreEnforced() public {
        bytes memory data = abi.encodeCall(MockTarget.setValue, (9));
        uint256 deadline = block.timestamp + 10 minutes;
        bytes memory excessiveRefundSignature = _signFactoryExecute(data, 4, 2 ether, refundRecipient, deadline);

        vm.expectRevert(abi.encodeWithSelector(Errors.RefundAmountExceeded.selector, 1 ether, 2 ether));
        factory.executeTransaction(
            address(target), data, 4, 2 ether, refundRecipient, deadline, excessiveRefundSignature
        );

        uint256 expiredDeadline = block.timestamp - 1;
        bytes memory expiredSignature = _signFactoryExecute(data, 5, 0, refundRecipient, expiredDeadline);
        vm.expectRevert(abi.encodeWithSelector(Errors.SignatureExpired.selector, expiredDeadline));
        factory.executeTransaction(address(target), data, 5, 0, refundRecipient, expiredDeadline, expiredSignature);
    }

    function testMachineSignatureReplacementCannotConsumeFactoryNonce() public {
        MachineSmartAccount machine = _deployMachine(10);
        bytes memory data = abi.encodeCall(MockTarget.setValue, (77));
        uint256 nonce = 11;
        uint256 deadline = block.timestamp + 10 minutes;
        bytes memory machineSignature = _signMachineExecute(machine, data, nonce, deadline);
        bytes memory factorySignature =
            _signFactoryMachineExecute(machine, data, nonce, 0, refundRecipient, deadline, machineSignature);

        bytes memory replacementSignature = hex"010203";
        vm.expectPartialRevert(Errors.InvalidOwnerSignature.selector);
        vm.prank(attacker);
        factory.executeMachineTransaction(
            address(machine),
            address(target),
            data,
            nonce,
            0,
            refundRecipient,
            deadline,
            factorySignature,
            replacementSignature
        );

        vm.prank(attacker);
        factory.executeMachineTransaction(
            address(machine),
            address(target),
            data,
            nonce,
            0,
            refundRecipient,
            deadline,
            factorySignature,
            machineSignature
        );

        assertEq(target.value(), 77);
        assertEq(target.lastCaller(), address(machine));
        assertEq(fundingToken.balanceOf(refundRecipient), 1 ether);
    }

    function testFactoryBatchSupportsPartialSuccessAndRefundsOnlySuccesses() public {
        MachineSmartAccount successfulMachine = _deployMachine(20);
        MachineSmartAccount failedMachine = _deployMachine(24);
        uint256 deadline = block.timestamp + 10 minutes;

        vm.startPrank(admin);
        factory.grantRole(factory.REQUIRED_STORAGE_DEPOSIT_FEE_ROLE(), address(target));
        vm.stopPrank();

        address[] memory machines = new address[](2);
        machines[0] = address(successfulMachine);
        machines[1] = address(failedMachine);
        address[] memory targets = new address[](2);
        targets[0] = address(target);
        targets[1] = address(target);
        bytes[] memory data = new bytes[](2);
        data[0] = abi.encodeCall(MockTarget.setValue, (101));
        data[1] = abi.encodeCall(MockTarget.setValue, (202));
        uint256[] memory machineNonces = new uint256[](2);
        machineNonces[0] = 21;
        machineNonces[1] = 22;
        bytes[] memory machineSignatures = new bytes[](2);
        machineSignatures[0] = _signMachineExecute(successfulMachine, data[0], machineNonces[0], deadline);
        machineSignatures[1] = hex"010203";

        bytes memory stationSignature = _signFactoryBatch(
            machines, targets, data, 23, 0, refundRecipient, deadline, machineNonces, machineSignatures
        );

        vm.prank(attacker);
        uint256 successCount = factory.executeMachineBatchTransactions(
            machines,
            targets,
            data,
            23,
            0,
            refundRecipient,
            deadline,
            machineNonces,
            stationSignature,
            machineSignatures
        );

        assertEq(successCount, 1);
        assertEq(target.value(), 101);
        assertEq(fundingToken.balanceOf(refundRecipient), 1 ether);
        assertEq(fundingToken.balanceOf(address(successfulMachine)), 0.05 ether);
        assertEq(fundingToken.balanceOf(address(failedMachine)), 0);
    }

    function testFactoryBatchRevertsWhenEveryMachineCallFails() public {
        MachineSmartAccount machine = _deployMachine(30);
        uint256 deadline = block.timestamp + 10 minutes;

        address[] memory machines = new address[](1);
        machines[0] = address(machine);
        address[] memory targets = new address[](1);
        targets[0] = address(target);
        bytes[] memory data = new bytes[](1);
        data[0] = abi.encodeCall(MockTarget.setValue, (303));
        uint256[] memory machineNonces = new uint256[](1);
        machineNonces[0] = 31;
        bytes[] memory invalidMachineSignatures = new bytes[](1);
        invalidMachineSignatures[0] = hex"010203";

        bytes memory stationSignature = _signFactoryBatch(
            machines, targets, data, 32, 0, refundRecipient, deadline, machineNonces, invalidMachineSignatures
        );

        vm.expectRevert(Errors.AllBatchTransactionsFailed.selector);
        factory.executeMachineBatchTransactions(
            machines,
            targets,
            data,
            32,
            0,
            refundRecipient,
            deadline,
            machineNonces,
            stationSignature,
            invalidMachineSignatures
        );

        vm.expectRevert(Errors.AllBatchTransactionsFailed.selector);
        factory.executeMachineBatchTransactions(
            machines,
            targets,
            data,
            32,
            0,
            refundRecipient,
            deadline,
            machineNonces,
            stationSignature,
            invalidMachineSignatures
        );
    }

    function testMachineBatchIsAtomic() public {
        MachineSmartAccount machine = _deployMachine(40);
        uint256 nonce = 41;
        uint256 deadline = block.timestamp + 10 minutes;

        address[] memory targets = new address[](2);
        targets[0] = address(target);
        targets[1] = address(target);
        bytes[] memory data = new bytes[](2);
        data[0] = abi.encodeCall(MockTarget.setValue, (404));
        data[1] = abi.encodeCall(MockTarget.fail, ());
        bytes memory signature = _signMachineBatch(machine, targets, data, nonce, deadline);

        vm.expectPartialRevert(Errors.TargetCallFailed.selector);
        vm.prank(attacker);
        machine.executeBatch(targets, data, nonce, deadline, signature);

        assertEq(target.value(), 0);
        assertFalse(machine.usedNonces(nonce));
    }

    function testMachineExecutionRemainsPermissionlessWithOwnerApproval() public {
        MachineSmartAccount machine = _deployMachine(50);
        bytes memory data = abi.encodeCall(MockTarget.setValue, (505));
        uint256 nonce = 51;
        uint256 deadline = block.timestamp + 10 minutes;
        bytes memory signature = _signMachineExecute(machine, data, nonce, deadline);

        vm.prank(attacker);
        machine.execute(address(target), data, nonce, deadline, signature);

        assertEq(target.value(), 505);
        assertEq(target.lastCaller(), address(machine));
    }

    function testMachinePathsRejectUnregisteredContracts() public {
        MockNoopMachine noopMachine = new MockNoopMachine();
        bytes memory data = abi.encodeCall(MockTarget.setValue, (606));
        uint256 deadline = block.timestamp + 10 minutes;

        vm.expectRevert(abi.encodeWithSelector(Errors.UnregisteredMachineSmartAccount.selector, address(noopMachine)));
        factory.executeMachineTransaction(
            address(noopMachine), address(target), data, 60, 0, refundRecipient, deadline, hex"", hex""
        );

        address[] memory machines = new address[](1);
        machines[0] = address(noopMachine);
        address[] memory targets = new address[](1);
        targets[0] = address(target);
        bytes[] memory batchData = new bytes[](1);
        batchData[0] = data;
        uint256[] memory machineNonces = new uint256[](1);
        machineNonces[0] = 61;
        bytes[] memory machineSignatures = new bytes[](1);
        machineSignatures[0] = hex"";

        vm.expectRevert(abi.encodeWithSelector(Errors.UnregisteredMachineSmartAccount.selector, address(noopMachine)));
        factory.executeMachineBatchTransactions(
            machines, targets, batchData, 62, 0, refundRecipient, deadline, machineNonces, hex"", machineSignatures
        );

        vm.prank(manager);
        vm.expectRevert(abi.encodeWithSelector(Errors.UnregisteredMachineSmartAccount.selector, address(noopMachine)));
        factory.executeMachineTransferBalance(address(noopMachine), refundRecipient, 63, deadline, hex"", hex"");
    }

    function testStorageFundingLimitsConstrainManagerConfig() public {
        uint256 requestedFunding = 2 ether;
        bytes32 fundingAmountKey = factory.FUNDING_AMOUNT_KEY();

        vm.prank(manager);
        vm.expectRevert(
            abi.encodeWithSelector(Errors.StorageFundingAmountExceeded.selector, 0.05 ether, requestedFunding)
        );
        factory.updateConfigs(fundingAmountKey, requestedFunding);

        vm.prank(admin);
        factory.setStorageFundingLimits(requestedFunding, requestedFunding * 2);

        vm.prank(manager);
        factory.updateConfigs(fundingAmountKey, requestedFunding);
        assertEq(factory.configs(fundingAmountKey), requestedFunding);
    }

    function testBatchStorageFundingLimitIsEnforcedBeforeExecution() public {
        MachineSmartAccount firstMachine = _deployMachine(80);
        MachineSmartAccount secondMachine = _deployMachine(81);
        uint256 deadline = block.timestamp + 10 minutes;

        vm.startPrank(admin);
        factory.grantRole(factory.REQUIRED_STORAGE_DEPOSIT_FEE_ROLE(), address(target));
        factory.setStorageFundingLimits(0.05 ether, 0.05 ether);
        vm.stopPrank();

        address[] memory machines = new address[](2);
        machines[0] = address(firstMachine);
        machines[1] = address(secondMachine);
        address[] memory targets = new address[](2);
        targets[0] = address(target);
        targets[1] = address(target);
        bytes[] memory data = new bytes[](2);
        data[0] = abi.encodeCall(MockTarget.setValue, (801));
        data[1] = abi.encodeCall(MockTarget.setValue, (802));
        uint256[] memory machineNonces = new uint256[](2);
        machineNonces[0] = 82;
        machineNonces[1] = 83;
        bytes[] memory machineSignatures = new bytes[](2);
        machineSignatures[0] = _signMachineExecute(firstMachine, data[0], machineNonces[0], deadline);
        machineSignatures[1] = _signMachineExecute(secondMachine, data[1], machineNonces[1], deadline);
        bytes memory stationSignature = _signFactoryBatch(
            machines, targets, data, 84, 0, refundRecipient, deadline, machineNonces, machineSignatures
        );

        vm.expectRevert(
            abi.encodeWithSelector(Errors.BatchStorageFundingAmountExceeded.selector, 0.05 ether, 0.1 ether)
        );
        factory.executeMachineBatchTransactions(
            machines,
            targets,
            data,
            84,
            0,
            refundRecipient,
            deadline,
            machineNonces,
            stationSignature,
            machineSignatures
        );

        assertEq(target.callCount(), 0);
        assertEq(fundingToken.balanceOf(address(firstMachine)), 0);
        assertEq(fundingToken.balanceOf(address(secondMachine)), 0);
    }

    function testIsolatedBatchHelperIsFactoryOnly() public {
        MachineSmartAccount machine = _deployMachine(70);

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Errors.NotAuthorized.selector, attacker));
        factory.executeMachineTransactionIsolated(
            address(machine),
            address(target),
            abi.encodeCall(MockTarget.setValue, (707)),
            71,
            block.timestamp + 10 minutes,
            hex"",
            0,
            0
        );
    }

    function _deployMachine(uint256 nonce) private returns (MachineSmartAccount machine) {
        bytes32 structHash = keccak256(abi.encode(DEPLOY_MACHINE_TYPEHASH, machineOwner, nonce));
        bytes memory signature = _sign(ADMIN_KEY, factory.getDomainSeparator(), structHash);

        vm.prank(manager);
        machine = MachineSmartAccount(factory.deployMachineSmartAccount(machineOwner, nonce, signature));
        assertTrue(factory.isMachineSmartAccount(address(machine)));
    }

    function _signFactoryExecute(
        bytes memory data,
        uint256 nonce,
        uint256 refundAmount,
        address recipient,
        uint256 deadline
    ) private view returns (bytes memory) {
        bytes32 structHash = keccak256(
            abi.encode(
                EXECUTE_TRANSACTION_TYPEHASH, address(target), keccak256(data), nonce, refundAmount, recipient, deadline
            )
        );
        return _sign(MANAGER_KEY, factory.getDomainSeparator(), structHash);
    }

    function _signMachineExecute(MachineSmartAccount machine, bytes memory data, uint256 nonce, uint256 deadline)
        private
        view
        returns (bytes memory)
    {
        bytes32 structHash =
            keccak256(abi.encode(MACHINE_EXECUTE_TYPEHASH, address(target), keccak256(data), nonce, deadline));
        return _sign(MACHINE_OWNER_KEY, machine.getDomainSeparator(), structHash);
    }

    function _signFactoryMachineExecute(
        MachineSmartAccount machine,
        bytes memory data,
        uint256 nonce,
        uint256 refundAmount,
        address recipient,
        uint256 deadline,
        bytes memory machineSignature
    ) private view returns (bytes memory) {
        bytes32 structHash = keccak256(
            abi.encode(
                EXECUTE_MACHINE_TRANSACTION_TYPEHASH,
                address(machine),
                address(target),
                keccak256(data),
                nonce,
                refundAmount,
                recipient,
                deadline,
                keccak256(machineSignature)
            )
        );
        return _sign(MANAGER_KEY, factory.getDomainSeparator(), structHash);
    }

    function _signFactoryBatch(
        address[] memory machines,
        address[] memory targets,
        bytes[] memory data,
        uint256 nonce,
        uint256 refundAmount,
        address recipient,
        uint256 deadline,
        uint256[] memory machineNonces,
        bytes[] memory machineSignatures
    ) private view returns (bytes memory) {
        bytes32 structHash = keccak256(
            abi.encode(
                EXECUTE_MACHINE_BATCH_TRANSACTIONS_TYPEHASH,
                keccak256(abi.encodePacked(machines)),
                keccak256(abi.encodePacked(targets)),
                _hashData(data),
                nonce,
                refundAmount,
                recipient,
                deadline,
                keccak256(abi.encodePacked(machineNonces)),
                _hashData(machineSignatures)
            )
        );
        return _sign(MANAGER_KEY, factory.getDomainSeparator(), structHash);
    }

    function _signMachineBatch(
        MachineSmartAccount machine,
        address[] memory targets,
        bytes[] memory data,
        uint256 nonce,
        uint256 deadline
    ) private view returns (bytes memory) {
        bytes32 structHash = keccak256(
            abi.encode(
                MACHINE_EXECUTE_BATCH_TYPEHASH, keccak256(abi.encodePacked(targets)), _hashData(data), nonce, deadline
            )
        );
        return _sign(MACHINE_OWNER_KEY, machine.getDomainSeparator(), structHash);
    }

    function _hashData(bytes[] memory data) private pure returns (bytes32) {
        bytes32[] memory hashes = new bytes32[](data.length);
        for (uint256 i; i < data.length; ++i) {
            hashes[i] = keccak256(data[i]);
        }
        return keccak256(abi.encodePacked(hashes));
    }

    function _sign(uint256 privateKey, bytes32 domainSeparator, bytes32 structHash)
        private
        pure
        returns (bytes memory)
    {
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, digest);
        return abi.encodePacked(r, s, v);
    }
}
