// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {RealRail} from "../src/RealRail.sol";

/// @notice Deploy RealRail. Env vars:
///         PYTH_ADDRESS   Pyth Core contract for the target chain
///         USDG_ADDRESS   Paxos USDG token for the target chain
///         FEE_BPS        (optional, default 30)
///         MAX_PRICE_AGE  (optional, default 86400)
///         DISPUTE_WINDOW (optional, default 86400 = 1 day)
///
///         Arbitrum Sepolia (421614):
///           PYTH_ADDRESS=0x4374e5a8b9C22271E9EB878A2AA31DE97DF15DAF
///           USDG_ADDRESS=0xFFC95faa3d63Cde504a05B567C600B78C0b41892
///         Robinhood Chain Testnet (46630):
///           PYTH_ADDRESS=0x8250f4aF4B972684F7b336503E2D6dFeDeB1487a
///           USDG_ADDRESS=0x7E955252E15c84f5768B83c41a71F9eba181802F
///
///         Usage:
///           forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --verify
contract Deploy is Script {
    bytes32 constant USD_BRL_FEED = 0x0fcfcd5f0639484be5779af095c4eb311a89e6bff7941b11aa62ed718d52d4ff;

    function run() external {
        address pyth = vm.envAddress("PYTH_ADDRESS");
        address usdg = vm.envAddress("USDG_ADDRESS");
        uint256 feeBps = vm.envOr("FEE_BPS", uint256(30));
        uint256 maxPriceAge = vm.envOr("MAX_PRICE_AGE", uint256(86_400));
        uint256 disputeWindow = vm.envOr("DISPUTE_WINDOW", uint256(86_400));

        vm.startBroadcast();
        RealRail rail = new RealRail(usdg, pyth, USD_BRL_FEED, feeBps, maxPriceAge, disputeWindow);
        vm.stopBroadcast();

        console.log("RealRail deployed at:", address(rail));
        console.log("  usdg:           ", usdg);
        console.log("  pyth:           ", pyth);
        console.log("  feed:           ", vm.toString(USD_BRL_FEED));
        console.log("  feeBps:         ", feeBps);
        console.log("  maxPriceAge:    ", maxPriceAge);
        console.log("  disputeWindow:  ", disputeWindow);
        console.log("  owner:          ", rail.owner());
    }
}
