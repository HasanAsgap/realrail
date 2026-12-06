// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice Test-only USDG stand-in (6 decimals, open mint).
/// @dev Used ONLY in tests and local demos. Production deployments MUST use the
///      real Paxos USDG token:
///      - Arbitrum Sepolia: 0xFFC95faa3d63Cde504a05B567C600B78C0b41892
///      - Robinhood Chain Testnet: 0x7E955252E15c84f5768B83c41a71F9eba181802F
///      Test USDG comes from the Paxos faucet: https://faucet.paxos.com
contract DemoUSDG is ERC20 {
    constructor() ERC20("Demo USDG", "dUSDG") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}
