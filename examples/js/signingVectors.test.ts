import assert from "node:assert/strict";
import {
  AbiCoder,
  TypedDataEncoder,
  concat,
  getAddress,
  id,
  keccak256,
  toBeHex,
  zeroPadValue,
} from "ethers";

const abi = AbiCoder.defaultAbiCoder();

function hashEncodedValues(values: readonly string[]): string {
  return keccak256(concat(values));
}

function hashAddresses(values: readonly string[]): string {
  return hashEncodedValues(values.map((value) => zeroPadValue(getAddress(value), 32)));
}

function hashUint256s(values: readonly bigint[]): string {
  return hashEncodedValues(values.map((value) => zeroPadValue(toBeHex(value), 32)));
}

function hashBytes(values: readonly string[]): string {
  return hashEncodedValues(values.map((value) => keccak256(value)));
}

const executeTypes = {
  ExecuteTransaction: [
    { name: "target", type: "address" },
    { name: "data", type: "bytes" },
    { name: "nonce", type: "uint256" },
    { name: "refundAmount", type: "uint256" },
    { name: "refundRecipient", type: "address" },
    { name: "deadline", type: "uint256" },
  ],
};
const executeMessage = {
  target: "0x0000000000000000000000000000000000000801",
  data: "0x12345678aabbccdd",
  nonce: 17n,
  refundAmount: 2_000_000_000_000_000n,
  refundRecipient: "0x1111111111111111111111111111111111111111",
  deadline: 2_000_000_000n,
};
const executeType =
  "ExecuteTransaction(address target,bytes data,uint256 nonce,uint256 refundAmount,address refundRecipient,uint256 deadline)";
const executeManualHash = keccak256(
  abi.encode(
    ["bytes32", "address", "bytes32", "uint256", "uint256", "address", "uint256"],
    [
      id(executeType),
      executeMessage.target,
      keccak256(executeMessage.data),
      executeMessage.nonce,
      executeMessage.refundAmount,
      executeMessage.refundRecipient,
      executeMessage.deadline,
    ],
  ),
);
assert.equal(
  TypedDataEncoder.hashStruct("ExecuteTransaction", executeTypes, executeMessage),
  executeManualHash,
);

const batchTypes = {
  ExecuteMachineBatchTransactions: [
    { name: "machineAddresses", type: "address[]" },
    { name: "targets", type: "address[]" },
    { name: "data", type: "bytes[]" },
    { name: "nonce", type: "uint256" },
    { name: "refundAmount", type: "uint256" },
    { name: "refundRecipient", type: "address" },
    { name: "deadline", type: "uint256" },
    { name: "machineNonces", type: "uint256[]" },
    { name: "machineOwnerSignatures", type: "bytes[]" },
  ],
};
const batchMessage = {
  machineAddresses: [
    "0x2222222222222222222222222222222222222222",
    "0x3333333333333333333333333333333333333333",
  ],
  targets: [
    "0x0000000000000000000000000000000000000800",
    "0x0000000000000000000000000000000000000801",
  ],
  data: ["0x12345678", "0x90abcdef0102"],
  nonce: 21n,
  refundAmount: 3_000_000_000_000_000n,
  refundRecipient: "0x4444444444444444444444444444444444444444",
  deadline: 2_000_000_001n,
  machineNonces: [31n, 32n],
  machineOwnerSignatures: ["0x010203", "0xaabbccdd"],
};
const batchType =
  "ExecuteMachineBatchTransactions(address[] machineAddresses,address[] targets,bytes[] data,uint256 nonce,uint256 refundAmount,address refundRecipient,uint256 deadline,uint256[] machineNonces,bytes[] machineOwnerSignatures)";
const batchManualHash = keccak256(
  abi.encode(
    [
      "bytes32",
      "bytes32",
      "bytes32",
      "bytes32",
      "uint256",
      "uint256",
      "address",
      "uint256",
      "bytes32",
      "bytes32",
    ],
    [
      id(batchType),
      hashAddresses(batchMessage.machineAddresses),
      hashAddresses(batchMessage.targets),
      hashBytes(batchMessage.data),
      batchMessage.nonce,
      batchMessage.refundAmount,
      batchMessage.refundRecipient,
      batchMessage.deadline,
      hashUint256s(batchMessage.machineNonces),
      hashBytes(batchMessage.machineOwnerSignatures),
    ],
  ),
);
assert.equal(
  TypedDataEncoder.hashStruct(
    "ExecuteMachineBatchTransactions",
    batchTypes,
    batchMessage,
  ),
  batchManualHash,
);

console.log("EIP-712 signing vectors passed: direct execution and nested-signature batch.");
