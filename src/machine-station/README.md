# Machine Station Factory V3

`MachineStationFactory` deploys machine-owned smart accounts and sponsors approved transactions on peaq. Version 3 hardens the signing boundary, constrains direct factory calls, and makes failure behavior explicit.

## Trust model

- `DEFAULT_ADMIN_ROLE` manages target permissions, refund and storage-funding limits, role membership, and station balance migration. Production deployments should assign this role to a multisig or governance executor.
- `STATION_MANAGER_ROLE` updates operational configuration and signs station authorizations. A manager cannot raise the admin-controlled ceilings or expand the direct-call allowlist.
- A machine owner signs every call executed by its `MachineSmartAccount`.
- Any relayer may submit a valid signed execution. The relayer cannot change the signed refund recipient.

`MachineSmartAccount.execute` and `executeBatch` intentionally support permissionless submission. `MACHINE_STATION_ROLE` remains required for full-balance transfers.

## EIP-712 domains

| Contract | Name | Version |
| --- | --- | --- |
| `MachineStationFactory` | `MachineStationFactory` | `3` |
| `MachineSmartAccount` | `MachineSmartAccount` | `3` |

All execution authorizations include a deadline. Refund-bearing station authorizations also include `refundRecipient`. Machine transaction authorizations bind the exact machine-owner signature bytes, preventing an observer from replacing an inner signature while reusing a valid station signature.

The V3 schema is not compatible with V2 signatures. Clients must regenerate typed-data definitions and ABI bindings before using a V3 deployment.

## Direct factory execution

```solidity
executeTransaction(
    address target,
    bytes calldata data,
    uint256 nonce,
    uint256 refundAmount,
    address refundRecipient,
    uint256 deadline,
    bytes calldata signature
)
```

Direct calls require both:

1. `target` has `EXECUTABLE_TARGET_ROLE`.
2. `isTargetSelectorAllowed(target, bytes4(data))` is true.

The constructor enables the repository's documented peaq Storage `addItem(bytes,bytes)` and DID `addAttribute(address,bytes,bytes,uint32)` calls. An admin can manage additional selectors with `setTargetCallPermission`. Granting a target role alone does not authorize every selector.

## Machine execution

```solidity
executeMachineTransaction(
    address machineAddress,
    address target,
    bytes calldata data,
    uint256 nonce,
    uint256 refundAmount,
    address refundRecipient,
    uint256 deadline,
    bytes calldata stationSignature,
    bytes calldata machineOwnerSignature
)
```

The single-machine path is atomic. An invalid owner signature or failed target call reverts the station nonce, storage funding, target effects, and refund.

Every machine path requires `isMachineSmartAccount(machineAddress)` to be true. The factory sets this registry entry only when it deploys a `MachineSmartAccount`, so an arbitrary fallback contract cannot impersonate a machine account or bypass machine-owner signature verification.

```solidity
executeMachineBatchTransactions(
    address[] calldata machineAddresses,
    address[] calldata targets,
    bytes[] calldata data,
    uint256 nonce,
    uint256 refundAmount,
    address refundRecipient,
    uint256 deadline,
    uint256[] calldata machineNonces,
    bytes calldata stationSignature,
    bytes[] calldata machineOwnerSignatures
) returns (uint256 successCount)
```

The cross-machine batch supports partial success and refunds only successful items. Each item's storage prefunding and machine execution share an isolated external call frame; an item failure rolls both back before `BatchMachineTransactionFailed` is emitted. If every item fails, the whole batch reverts so the outer nonce and every item remain reusable.

`MachineSmartAccount.executeBatch` has different semantics: it is fully atomic and reverts on the first failed child call.

## Refund controls

- A zero signed `refundAmount` selects `TX_FEE_REFUND_AMOUNT_KEY`.
- Every resolved amount must be at most `maxRefundPerTransaction`.
- A batch's maximum possible refund must be at most `maxRefundPerBatch` before execution starts.
- Only `DEFAULT_ADMIN_ROLE` may change the ceilings with `setRefundLimits`.
- Refunds are always sent to the signed `refundRecipient`, never implicitly to `msg.sender`.

The balance-threshold option retains fixed-grant semantics: when eligible, it transfers the configured amount rather than topping the recipient up to a target balance.

## Storage-funding controls

- `FUNDING_AMOUNT_KEY` cannot exceed `maxStorageFundingPerTransaction`.
- The maximum eligible funding for a cross-machine batch cannot exceed `maxStorageFundingPerBatch`.
- Only `DEFAULT_ADMIN_ROLE` may change these ceilings with `setStorageFundingLimits`.
- A station manager may change the operational funding amount only within the admin ceiling.
- The batch checks the conservative maximum before any item executes; failed items then roll back their individual prefunding.

When increasing a network's funding amount, the admin must call `setStorageFundingLimits` before `updateConfigs(FUNDING_AMOUNT_KEY, ...)`. The Agung Foundry and Hardhat deployment scripts apply this order automatically.

## Machine balance transfer

`executeMachineTransferBalance` requires the station manager as caller, a station signature, and a machine-owner signature. The outer signature commits to the inner signature bytes and both expire at the same deadline.

## Build and test

```shell
npm ci
npm run compile

forge build --sizes
forge test -vvv
```

Hardhat and Foundry both compile Solidity 0.8.25 with the optimizer, `viaIR`, 200 optimizer runs, and the London EVM target. The repository pins OpenZeppelin Contracts 5.1.0 because later releases emit Cancun-only `MCOPY` bytecode.

V3 must deploy new machine accounts through its own factory. Machine accounts created by another factory are intentionally absent from the registry and cannot be imported.
