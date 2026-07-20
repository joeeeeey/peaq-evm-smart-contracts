// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

contract MockTarget {
    uint256 public value;
    uint256 public callCount;
    address public lastCaller;

    function setValue(uint256 newValue) external {
        value = newValue;
        ++callCount;
        lastCaller = msg.sender;
    }

    function addItem(bytes calldata, bytes calldata) external {
        ++callCount;
        lastCaller = msg.sender;
    }

    function fail() external pure {
        revert("forced failure");
    }
}

contract MockNoopMachine {
    fallback() external {}
}
