// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IPythMinimal, PythPrice} from "../interfaces/IPythMinimal.sol";

/// @notice Test-only stand-in for the Pyth Core contract.
/// @dev Implements the same three functions RealRail calls. The price is fully
///      controlled by tests so every guard (stale / range / confidence) can be
///      exercised deterministically. Never used outside tests.
contract MockPyth is IPythMinimal {
    PythPrice public stored;
    uint256 public fee;
    uint256 public updateCalls;

    error StalePrice();

    function setPrice(int64 price, uint64 conf, int32 expo, uint256 publishTime) external {
        stored = PythPrice({price: price, conf: conf, expo: expo, publishTime: publishTime});
    }

    function setFee(uint256 _fee) external {
        fee = _fee;
    }

    function getUpdateFee(bytes[] calldata) external view returns (uint256) {
        return fee;
    }

    function updatePriceFeeds(bytes[] calldata) external payable {
        updateCalls++;
        // Mock keeps the stored price; a real Pyth contract would overwrite it
        // with the signed update. Tests that need a new price call setPrice().
    }

    function getPriceNoOlderThan(bytes32, uint256 age) external view returns (PythPrice memory) {
        if (block.timestamp > stored.publishTime + age) revert StalePrice();
        return stored;
    }
}
