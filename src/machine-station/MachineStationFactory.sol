// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {IERC20, SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {MachineSmartAccount} from "./MachineSmartAccount.sol";
import {Errors} from "../libs/Errors.sol";
import {Events} from "../libs/Events.sol";
import {Constants} from "../libs/Constants.sol";

contract MachineStationFactory is EIP712, AccessControl, ReentrancyGuard {
    using SafeERC20 for IERC20;

    bytes32 public constant STATION_ADMIN_ROLE = keccak256("STATION_ADMIN_ROLE");
    bytes32 public constant STATION_MANAGER_ROLE = keccak256("STATION_MANAGER_ROLE");
    bytes32 public constant REQUIRED_STORAGE_DEPOSIT_FEE_ROLE = keccak256("REQUIRED_STORAGE_DEPOSIT_FEE_ROLE");
    bytes32 public constant EXECUTABLE_TARGET_ROLE = keccak256("EXECUTABLE_TARGET_ROLE");
    bytes32 public constant TX_FEE_REFUND_AMOUNT_KEY = keccak256("TX_FEE_REFUND_AMOUNT");
    bytes32 public constant IS_REFUND_ENABLED_KEY = keccak256("IS_REFUND_ENABLED");
    bytes32 public constant CHECK_REFUND_MIN_BALANCE_KEY = keccak256("CHECK_REFUND_MIN_BALANCE");
    bytes32 public constant MIN_BALANCE_KEY = keccak256("MIN_BALANCE");
    bytes32 public constant FUNDING_AMOUNT_KEY = keccak256("FUNDING_AMOUNT");

    bytes4 private constant PEAQ_STORAGE_ADD_ITEM_SELECTOR = bytes4(keccak256("addItem(bytes,bytes)"));
    bytes4 private constant PEAQ_DID_ADD_ATTRIBUTE_SELECTOR =
        bytes4(keccak256("addAttribute(address,bytes,bytes,uint32)"));

    // EIP-712 type hashes
    bytes32 private constant DEPLOY_MACHINE_TYPEHASH =
        keccak256("DeployMachineSmartAccount(address machineOwner,uint256 nonce)");

    bytes32 private constant TRANSFER_BALANCE_TYPEHASH =
        keccak256("TransferMachineStationBalance(address newMachineStationAddress,uint256 nonce)");

    bytes32 private constant EXECUTE_TRANSACTION_TYPEHASH = keccak256(
        "ExecuteTransaction(address target,bytes data,uint256 nonce,uint256 refundAmount,address refundRecipient,uint256 deadline)"
    );

    bytes32 private constant EXECUTE_MACHINE_TRANSACTION_TYPEHASH = keccak256(
        "ExecuteMachineTransaction(address machineAddress,address target,bytes data,uint256 nonce,uint256 refundAmount,address refundRecipient,uint256 deadline,bytes machineOwnerSignature)"
    );

    bytes32 private constant EXECUTE_MACHINE_BATCH_TRANSACTIONS_TYPEHASH = keccak256(
        "ExecuteMachineBatchTransactions(address[] machineAddresses,address[] targets,bytes[] data,uint256 nonce,uint256 refundAmount,address refundRecipient,uint256 deadline,uint256[] machineNonces,bytes[] machineOwnerSignatures)"
    );

    bytes32 private constant EXECUTE_MACHINE_TRANSFER_TYPEHASH = keccak256(
        "ExecuteMachineTransferBalance(address machineAddress,address recipientAddress,uint256 nonce,uint256 deadline,bytes machineOwnerSignature)"
    );

    mapping(uint256 => bool) private usedNonces;
    mapping(bytes32 => uint256) public configs;
    mapping(address => mapping(bytes4 => bool)) public isTargetSelectorAllowed;
    mapping(address => bool) public isMachineSmartAccount;
    uint256 public maxRefundPerTransaction;
    uint256 public maxRefundPerBatch;
    uint256 public maxStorageFundingPerTransaction;
    uint256 public maxStorageFundingPerBatch;

    constructor(address admin, address stationManager, uint256 _txRefundAmount) EIP712("MachineStationFactory", "3") {
        if (admin == address(0)) revert Errors.ZeroAddress();
        if (stationManager == address(0)) revert Errors.ZeroAddress();

        // set the refund amount per tx
        configs[TX_FEE_REFUND_AMOUNT_KEY] = _txRefundAmount;
        // enable refund by default. set this to 0 to disable refund
        configs[IS_REFUND_ENABLED_KEY] = 1;
        // enable refund minimum balance check by default.
        // Set this to 0 to disable balance check before applying tx fee refund
        configs[CHECK_REFUND_MIN_BALANCE_KEY] = 0;
        // minimum balance an address should have before storage deposit funding is triggered
        // set to PEAQ's default: 0.01 tokens in 18 decimals
        configs[MIN_BALANCE_KEY] = 10000000000000000;
        // funding amount transferred to an address for storage deposit payment
        // set to PEAQ's default: 0.05 tokens in 18 decimals
        configs[FUNDING_AMOUNT_KEY] = 50000000000000000;
        maxRefundPerTransaction = _txRefundAmount;
        maxRefundPerBatch = _txRefundAmount * Constants.MAX_BATCH_TRANSACTIONS;
        maxStorageFundingPerTransaction = configs[FUNDING_AMOUNT_KEY];
        maxStorageFundingPerBatch = configs[FUNDING_AMOUNT_KEY] * Constants.MAX_BATCH_TRANSACTIONS;

        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(STATION_MANAGER_ROLE, admin);
        _grantRole(STATION_MANAGER_ROLE, stationManager);
        _grantRole(REQUIRED_STORAGE_DEPOSIT_FEE_ROLE, Constants.PEAQ_DID);
        _grantRole(REQUIRED_STORAGE_DEPOSIT_FEE_ROLE, Constants.PEAQ_RBAC);
        _grantRole(REQUIRED_STORAGE_DEPOSIT_FEE_ROLE, Constants.PEAQ_STORAGE);
        _grantRole(EXECUTABLE_TARGET_ROLE, Constants.PEAQ_DID);
        _grantRole(EXECUTABLE_TARGET_ROLE, Constants.PEAQ_RBAC);
        _grantRole(EXECUTABLE_TARGET_ROLE, Constants.PEAQ_STORAGE);
        _setTargetCallPermission(Constants.PEAQ_STORAGE, PEAQ_STORAGE_ADD_ITEM_SELECTOR, true);
        _setTargetCallPermission(Constants.PEAQ_DID, PEAQ_DID_ADD_ATTRIBUTE_SELECTOR, true);
    }

    function updateConfigs(bytes32 key, uint256 value) external onlyRole(STATION_MANAGER_ROLE) {
        if (key == FUNDING_AMOUNT_KEY && value > maxStorageFundingPerTransaction) {
            revert Errors.StorageFundingAmountExceeded(maxStorageFundingPerTransaction, value);
        }
        configs[key] = value;
        emit Events.ConfigsUpdated(key, value);
    }

    function setTargetCallPermission(address target, bytes4 selector, bool allowed)
        external
        onlyRole(DEFAULT_ADMIN_ROLE)
    {
        if (target == address(0)) revert Errors.ZeroAddress();
        _setTargetCallPermission(target, selector, allowed);
    }

    function setRefundLimits(uint256 newMaxRefundPerTransaction, uint256 newMaxRefundPerBatch)
        external
        onlyRole(DEFAULT_ADMIN_ROLE)
    {
        maxRefundPerTransaction = newMaxRefundPerTransaction;
        maxRefundPerBatch = newMaxRefundPerBatch;
        emit Events.RefundLimitsUpdated(newMaxRefundPerTransaction, newMaxRefundPerBatch);
    }

    function setStorageFundingLimits(uint256 newMaxFundingPerTransaction, uint256 newMaxFundingPerBatch)
        external
        onlyRole(DEFAULT_ADMIN_ROLE)
    {
        maxStorageFundingPerTransaction = newMaxFundingPerTransaction;
        maxStorageFundingPerBatch = newMaxFundingPerBatch;
        emit Events.StorageFundingLimitsUpdated(newMaxFundingPerTransaction, newMaxFundingPerBatch);
    }

    /**
     * @dev Deploy a new Machine Smart account contract via the machine station factory contract.
     * @param machineOwner The user (machine owner) on whose behalf the transaction is executed.
     * @param signature The signature from a station manager approving deployment.
     */
    function deployMachineSmartAccount(address machineOwner, uint256 nonce, bytes calldata signature)
        external
        nonReentrant
        onlyRole(STATION_MANAGER_ROLE)
        returns (address)
    {
        if (machineOwner == address(0)) revert Errors.ZeroAddress();
        if (usedNonces[nonce]) revert Errors.NonceAlreadyUsed(nonce);

        bytes32 structHash = keccak256(abi.encode(DEPLOY_MACHINE_TYPEHASH, machineOwner, nonce));

        if (!_verifySignature(structHash, signature)) {
            revert Errors.InvalidOwnerSignature(structHash, nonce);
        }

        usedNonces[nonce] = true;

        // Deploy a new instance of MachineSmartAccount
        MachineSmartAccount newMachineSmartAccount = new MachineSmartAccount(machineOwner, address(this));
        isMachineSmartAccount[address(newMachineSmartAccount)] = true;

        // fund the machine owner with the first tx fee needed to trigger the first tx
        if (configs[IS_REFUND_ENABLED_KEY] != 0) {
            _refundTxFees(machineOwner, _resolveRefundAmount(0));
        }

        emit Events.MachineSmartAccountDeployed(address(newMachineSmartAccount));
        return address(newMachineSmartAccount);
    }

    /**
     * @dev Transfer machine station balance to a new machine station in the event this machine station is deprecated.
     * @param newMachineStationAddress The new machine station address that will replace this current machine station
     * @param signature The signature verifying the owner's tx approval.
     */
    function transferMachineStationBalance(address newMachineStationAddress, uint256 nonce, bytes calldata signature)
        external
        nonReentrant
        onlyRole(DEFAULT_ADMIN_ROLE)
    {
        if (Constants.FUNDING_TOKEN == address(0)) revert Errors.ZeroAddress();
        if (newMachineStationAddress == address(0)) revert Errors.ZeroAddress();
        if (usedNonces[nonce]) revert Errors.NonceAlreadyUsed(nonce);

        bytes32 structHash = keccak256(abi.encode(TRANSFER_BALANCE_TYPEHASH, newMachineStationAddress, nonce));

        if (!_verifySignature(structHash, signature)) {
            revert Errors.InvalidOwnerSignature(structHash, nonce);
        }
        usedNonces[nonce] = true;

        uint256 machineStationBalance = IERC20(Constants.FUNDING_TOKEN).balanceOf(address(this));
        IERC20(Constants.FUNDING_TOKEN).safeTransfer(newMachineStationAddress, machineStationBalance);

        emit Events.MachineStationBalanceTransferred(
            address(this), newMachineStationAddress, machineStationBalance, nonce
        );
    }

    /**
     * @dev Execute a transaction via the machine station factory contract.
     * The Machine Station contract will trigger the final target call
     * @param target The target contract address where the call data will be executed
     * @param data The calldata for the transaction sent to the target contract address
     * @param nonce Protects against replay attacks
     * @param refundAmount Optional custom token refund; zero selects the configured default
     * @param refundRecipient Address that receives the token refund
     * @param deadline Last timestamp at which the authorization is valid
     * @param signature The signature verifying the owner's tx approval.
     */
    function executeTransaction(
        address target,
        bytes calldata data,
        uint256 nonce,
        uint256 refundAmount,
        address refundRecipient,
        uint256 deadline,
        bytes calldata signature
    ) external nonReentrant {
        if (target == address(0)) revert Errors.ZeroAddress();
        if (refundRecipient == address(0)) revert Errors.ZeroAddress();
        if (usedNonces[nonce]) revert Errors.NonceAlreadyUsed(nonce);
        if (block.timestamp > deadline) revert Errors.SignatureExpired(deadline);

        _validateTargetCall(target, data);

        bytes32 structHash = keccak256(
            abi.encode(
                EXECUTE_TRANSACTION_TYPEHASH, target, keccak256(data), nonce, refundAmount, refundRecipient, deadline
            )
        );

        if (!_verifySignature(structHash, signature)) {
            revert Errors.InvalidOwnerSignature(structHash, nonce);
        }

        usedNonces[nonce] = true;
        uint256 txFeeRefundAmount = _resolveRefundAmount(refundAmount);

        (bool success,) = target.call(data);

        if (!success) {
            revert Errors.TargetCallFailed(target, data);
        }
        //  only refund tx fees if enabled
        if (configs[IS_REFUND_ENABLED_KEY] != 0) {
            _refundTxFees(refundRecipient, txFeeRefundAmount);
        }

        emit Events.TransactionExecuted(target, data, nonce, msg.sender);
    }

    /**
     * @dev Execute a machine transaction via the machine station factory contract.
     * @param machineAddress The Machine Smart Account will trigger the final target call
     * @param target The target contract address where the call data will be executed
     * @param data The calldata for the transaction sent to the target contract address
     * @param nonce Protects against replay attacks
     * @param refundAmount Optional custom token refund; zero selects the configured default
     * @param refundRecipient Address that receives the token refund
     * @param deadline Last timestamp at which both authorizations are valid
     * @param signature The signature verifying the owner's tx approval.
     * @param machineOwnerSignature The signature verifying the machineOwner (machine owner) tx approval.
     */
    function executeMachineTransaction(
        address machineAddress,
        address target,
        bytes calldata data,
        uint256 nonce,
        uint256 refundAmount,
        address refundRecipient,
        uint256 deadline,
        bytes calldata signature,
        bytes calldata machineOwnerSignature
    ) external nonReentrant {
        if (machineAddress == address(0)) revert Errors.ZeroAddress(); // Machine address cannot be zero
        if (target == address(0)) revert Errors.ZeroAddress(); // Target address cannot be zero
        if (refundRecipient == address(0)) revert Errors.ZeroAddress();
        _requireMachineSmartAccount(machineAddress);
        if (usedNonces[nonce]) revert Errors.NonceAlreadyUsed(nonce); // Nonce already used
        if (block.timestamp > deadline) revert Errors.SignatureExpired(deadline);

        // Verify the owner's signature
        bytes32 structHash = keccak256(
            abi.encode(
                EXECUTE_MACHINE_TRANSACTION_TYPEHASH,
                machineAddress,
                target,
                keccak256(data),
                nonce,
                refundAmount,
                refundRecipient,
                deadline,
                keccak256(machineOwnerSignature)
            )
        );

        if (!_verifySignature(structHash, signature)) {
            revert Errors.InvalidOwnerSignature(structHash, nonce); // Invalid Machine Station Owner signature
        }

        usedNonces[nonce] = true;
        uint256 txFeeRefundAmount = _resolveRefundAmount(refundAmount);

        uint256 fundingAmount;
        if (hasRole(REQUIRED_STORAGE_DEPOSIT_FEE_ROLE, target)) {
            fundingAmount = _resolveStorageFundingAmount();
        }
        _fundStorageDepositFees(machineAddress, target, configs[MIN_BALANCE_KEY], fundingAmount);

        // Forward the call to the machine account to execute the target tx
        MachineSmartAccount(machineAddress).execute(target, data, nonce, deadline, machineOwnerSignature);

        //  only refund tx fees if enabled
        if (configs[IS_REFUND_ENABLED_KEY] != 0) {
            _refundTxFees(refundRecipient, txFeeRefundAmount);
        }
    }

    /**
     * @dev Execute machine batch transactions via the machine station factory contract.
     * @param machineAddresses The Machine Smart Account will trigger the final target call
     * @param targets The target contract address where the call data will be executed
     * @param data The calldata for the transaction sent to the target contract address
     * @param nonce Protects against replay attacks
     * @param refundAmount Token refund paid per successful item; zero selects the configured default
     * @param refundRecipient Address that receives the aggregate token refund
     * @param deadline Last timestamp at which all authorizations are valid
     * @param machineNonces Machine-account nonce for each item
     * @param signature The signature verifying the owner's tx approval.
     * @param machineOwnerSignatures The signature verifying the machineOwner (machine owner) tx approval.
     */
    function executeMachineBatchTransactions(
        address[] calldata machineAddresses,
        address[] calldata targets,
        bytes[] calldata data,
        uint256 nonce,
        uint256 refundAmount,
        address refundRecipient,
        uint256 deadline,
        uint256[] calldata machineNonces,
        bytes calldata signature,
        bytes[] calldata machineOwnerSignatures
    ) external nonReentrant returns (uint256 totalSuccess) {
        if (machineAddresses.length == 0) revert Errors.EmptyAddressesArray(); // Machine address cannot be empty
        if (targets.length == 0) revert Errors.EmptyAddressesArray(); // Target addresses cannot be empty
        if (refundRecipient == address(0)) revert Errors.ZeroAddress();
        if (usedNonces[nonce]) revert Errors.NonceAlreadyUsed(nonce); // Nonce already used
        if (block.timestamp > deadline) revert Errors.SignatureExpired(deadline);
        if (machineAddresses.length != targets.length || machineAddresses.length != data.length) {
            revert Errors.InvalidMachineAddressTargetsDataLength();
        }
        if (machineAddresses.length != machineNonces.length || machineAddresses.length != machineOwnerSignatures.length)
        {
            revert Errors.InvalidMachineAddressNonceSignatureLength();
        }
        if (targets.length > Constants.MAX_BATCH_TRANSACTIONS) {
            revert Errors.MaxBatchTransactionExceeded(Constants.MAX_BATCH_TRANSACTIONS, targets.length);
        }

        uint256 fundingEligibleCount;
        for (uint256 i; i < machineAddresses.length; ++i) {
            _requireMachineSmartAccount(machineAddresses[i]);
            if (hasRole(REQUIRED_STORAGE_DEPOSIT_FEE_ROLE, targets[i])) ++fundingEligibleCount;
        }

        // Verify the owner's signature
        bytes32 structHash = keccak256(
            abi.encode(
                EXECUTE_MACHINE_BATCH_TRANSACTIONS_TYPEHASH,
                keccak256(abi.encodePacked(machineAddresses)),
                keccak256(abi.encodePacked(targets)),
                _hashData(data),
                nonce,
                refundAmount,
                refundRecipient,
                deadline,
                keccak256(abi.encodePacked(machineNonces)),
                _hashData(machineOwnerSignatures)
            )
        );

        if (!_verifySignature(structHash, signature)) {
            revert Errors.InvalidOwnerSignature(structHash, nonce); // Invalid Machine Station Owner signature
        }

        usedNonces[nonce] = true;
        uint256 txFeeRefundAmount = _resolveRefundAmount(refundAmount);
        uint256 maximumBatchRefund = machineAddresses.length * txFeeRefundAmount;
        if (maximumBatchRefund > maxRefundPerBatch) {
            revert Errors.BatchRefundAmountExceeded(maxRefundPerBatch, maximumBatchRefund);
        }

        uint256 minimumBalance = configs[MIN_BALANCE_KEY];
        uint256 fundingAmount;
        if (fundingEligibleCount != 0) {
            fundingAmount = _resolveStorageFundingAmount();
            uint256 maximumBatchFunding = fundingEligibleCount * fundingAmount;
            if (maximumBatchFunding > maxStorageFundingPerBatch) {
                revert Errors.BatchStorageFundingAmountExceeded(maxStorageFundingPerBatch, maximumBatchFunding);
            }
        }

        for (uint256 i; i < machineAddresses.length; ++i) {
            try this.executeMachineTransactionIsolated(
                machineAddresses[i],
                targets[i],
                data[i],
                machineNonces[i],
                deadline,
                machineOwnerSignatures[i],
                minimumBalance,
                fundingAmount
            ) {
                ++totalSuccess;
            } catch {
                emit Events.BatchMachineTransactionFailed(machineAddresses[i], i);
            }
        }

        if (totalSuccess == 0) revert Errors.AllBatchTransactionsFailed();

        //  Only refund tx fees if enabled
        if (configs[IS_REFUND_ENABLED_KEY] != 0) {
            // Refund amount based on the number of successful target calls
            txFeeRefundAmount = totalSuccess * txFeeRefundAmount;
            _refundTxFees(refundRecipient, txFeeRefundAmount);
        }
    }

    /**
     * @dev Execute a machine transaction via the machine station factory contract.
     * The Machine Smart Account will trigger the final target call
     * @param machineAddress The machine smart account address
     * @param recipientAddress The recipient of the tokens
     * @param nonce Protects against replay attack.
     * @param deadline Last timestamp at which both authorizations are valid
     * @param signature The signature verifying the Machine Station owner's tx approval.
     * @param machineOwnerSignature The signature verifying the machine owner tx approval.
     */
    function executeMachineTransferBalance(
        address machineAddress,
        address recipientAddress,
        uint256 nonce,
        uint256 deadline,
        bytes calldata signature,
        bytes calldata machineOwnerSignature
    ) external nonReentrant onlyRole(STATION_MANAGER_ROLE) {
        if (machineAddress == address(0)) revert Errors.ZeroAddress(); // Machine address cannot be zero
        if (recipientAddress == address(0)) revert Errors.ZeroAddress(); // recipient address cannot be zero
        _requireMachineSmartAccount(machineAddress);
        if (usedNonces[nonce]) revert Errors.NonceAlreadyUsed(nonce); // Nonce already used
        if (block.timestamp > deadline) revert Errors.SignatureExpired(deadline);

        // Verify the owner's signature
        bytes32 structHash = keccak256(
            abi.encode(
                EXECUTE_MACHINE_TRANSFER_TYPEHASH,
                machineAddress,
                recipientAddress,
                nonce,
                deadline,
                keccak256(machineOwnerSignature)
            )
        );

        if (!_verifySignature(structHash, signature)) {
            revert Errors.InvalidOwnerSignature(structHash, nonce); // Invalid Machine Station Owner signature
        }

        usedNonces[nonce] = true;

        // Forward the call to the machine account to execute the transfer tx
        MachineSmartAccount(machineAddress)
            .transferMachineBalance(recipientAddress, nonce, deadline, machineOwnerSignature);
    }

    /**
     * @dev Isolates batch prefunding and machine execution so a failed item rolls both back.
     * This entry point is callable only through an external self-call from the batch executor.
     */
    function executeMachineTransactionIsolated(
        address machineAddress,
        address target,
        bytes calldata data,
        uint256 nonce,
        uint256 deadline,
        bytes calldata machineOwnerSignature,
        uint256 minimumBalance,
        uint256 fundingAmount
    ) external {
        if (msg.sender != address(this)) revert Errors.NotAuthorized(msg.sender);
        _requireMachineSmartAccount(machineAddress);
        _fundStorageDepositFees(machineAddress, target, minimumBalance, fundingAmount);
        MachineSmartAccount(machineAddress).execute(target, data, nonce, deadline, machineOwnerSignature);
    }

    function getDomainSeparator() public view returns (bytes32) {
        return _domainSeparatorV4();
    }

    /**
     * @dev Verify the owner signature.
     * @param structHash The hash of the signed message.
     * @param signature The signature to verify.
     */
    function _verifySignature(bytes32 structHash, bytes memory signature) internal view returns (bool) {
        bytes32 digest = _hashTypedDataV4(structHash);
        address signer = ECDSA.recover(digest, signature);

        return (hasRole(DEFAULT_ADMIN_ROLE, signer) || hasRole(STATION_MANAGER_ROLE, signer));
    }

    /**
     * @dev Hash the bytes[] data
     * @param data The calldata to hash
     */
    function _hashData(bytes[] calldata data) private pure returns (bytes32) {
        bytes32[] memory encoded = new bytes32[](data.length);
        for (uint256 i; i < data.length; ++i) {
            encoded[i] = keccak256(data[i]);
        }
        return keccak256(abi.encodePacked(encoded));
    }

    function _resolveRefundAmount(uint256 requestedRefundAmount) private view returns (uint256 refundAmount) {
        refundAmount = requestedRefundAmount == 0 ? configs[TX_FEE_REFUND_AMOUNT_KEY] : requestedRefundAmount;
        if (refundAmount > maxRefundPerTransaction) {
            revert Errors.RefundAmountExceeded(maxRefundPerTransaction, refundAmount);
        }
    }

    function _resolveStorageFundingAmount() private view returns (uint256 fundingAmount) {
        fundingAmount = configs[FUNDING_AMOUNT_KEY];
        if (fundingAmount > maxStorageFundingPerTransaction) {
            revert Errors.StorageFundingAmountExceeded(maxStorageFundingPerTransaction, fundingAmount);
        }
    }

    function _requireMachineSmartAccount(address machineAddress) private view {
        if (!isMachineSmartAccount[machineAddress]) {
            revert Errors.UnregisteredMachineSmartAccount(machineAddress);
        }
    }

    function _validateTargetCall(address target, bytes calldata data) private view {
        if (!hasRole(EXECUTABLE_TARGET_ROLE, target)) revert Errors.UnauthorizedTarget(target);
        if (data.length < 4) revert Errors.CalldataTooShort(data.length);

        bytes4 selector;
        assembly {
            selector := calldataload(data.offset)
        }
        if (!isTargetSelectorAllowed[target][selector]) revert Errors.UnauthorizedSelector(target, selector);
    }

    function _setTargetCallPermission(address target, bytes4 selector, bool allowed) private {
        isTargetSelectorAllowed[target][selector] = allowed;
        emit Events.TargetCallPermissionUpdated(target, selector, allowed);
    }

    function _fundStorageDepositFees(
        address machineAddress,
        address target,
        uint256 minimumBalance,
        uint256 fundingAmount
    ) private {
        // Transfer tokens with balance validation
        // This transfer is only done if the target address is peaq did, rbac or storage contract call
        if (Constants.FUNDING_TOKEN != address(0) && hasRole(REQUIRED_STORAGE_DEPOSIT_FEE_ROLE, target)) {
            // Fetch machine's balance
            uint256 machineBalance = IERC20(Constants.FUNDING_TOKEN).balanceOf(machineAddress);

            // Check if the machine balance is less than min balance before funding it
            // This is added because each machine account is required to pay a storage deposit fees by the peaq storage, rbac and did contracts
            // while using the on-chain storage
            if (machineBalance <= minimumBalance) {
                // Fund the machine adress balance
                IERC20(Constants.FUNDING_TOKEN).safeTransfer(machineAddress, fundingAmount);
            }
        }
    }

    function _refundTxFees(address sender, uint256 amount) private {
        // Transfer tokens with balance validation
        // This transfer is only done if fundding token is not null and refund amount != 0
        if (Constants.FUNDING_TOKEN != address(0) && amount != 0) {
            uint256 senderBalance;
            // check if sender has enough balance only when the feature is enabled
            if (configs[CHECK_REFUND_MIN_BALANCE_KEY] != 0) {
                // Fetch sender's balance
                senderBalance = IERC20(Constants.FUNDING_TOKEN).balanceOf(sender);
            }
            // Check if the sender balance is less than tx fee amount before refund
            if (senderBalance <= amount) {
                // Refund the sender address
                IERC20(Constants.FUNDING_TOKEN).safeTransfer(sender, amount);
            }
        }
    }

    // Note: "Unable to determine contract standard" error is throw during native token transfer
    // to the contract address when using metamask (other wallet provider not tested though)
    // receive() and fallback() is added to adhere to contract standard
    // A receive function to accept native tokens
    receive() external payable {
        emit Events.OnReceivedCall();
    }

    // A fallback function to handle other unexpected calls
    fallback() external payable {
        emit Events.OnFailbackCall();
    }
}
