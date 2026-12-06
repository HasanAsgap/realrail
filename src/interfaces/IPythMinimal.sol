// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Minimal view of the Pyth price struct (matches PythStructs.Price).
/// @dev Field order must match the real Pyth Core contract ABI:
///      price (int64), conf (uint64), expo (int32), publishTime (uint256).
struct PythPrice {
    int64 price;
    uint64 conf;
    int32 expo;
    uint256 publishTime;
}

/// @notice Minimal Pyth interface: only the three functions RealRail uses.
/// @dev The real Pyth Core contracts implement these exact signatures:
///      - Arbitrum Sepolia: 0x4374e5a8b9C22271E9EB878A2AA31DE97DF15DAF
///      - Robinhood Chain Testnet: 0x8250f4aF4B972684F7b336503E2D6dFeDeB1487a
///      - Arbitrum One: 0xff1a0f4744e8582DF1aE09D5611b887B6a12925C
interface IPythMinimal {
    /// @notice Fee (in native gas token wei) to publish `updateData` on-chain.
    function getUpdateFee(bytes[] calldata updateData) external view returns (uint256 fee);

    /// @notice Publish signed price updates. `msg.value` must cover the fee.
    function updatePriceFeeds(bytes[] calldata updateData) external payable;

    /// @notice Latest stored price for `id`, reverting if older than `age` seconds.
    function getPriceNoOlderThan(bytes32 id, uint256 age) external view returns (PythPrice memory price);
}
