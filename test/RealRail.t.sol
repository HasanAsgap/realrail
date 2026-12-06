// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {RealRail} from "../src/RealRail.sol";
import {MockPyth} from "../src/mocks/MockPyth.sol";
import {DemoUSDG} from "../src/mocks/DemoUSDG.sol";

/// @notice RealRail test suite. Price fixture: 5.40 BRL/USD (Pyth FX.Index.USD/BRL,
///         expo -8, so raw price = 540_000_000, conf = 1_000_000 ≈ 0.19%).
///         Reference math: R$100.00 (10000 centavos) -> 100 / 5.4 = 18.518518 USDG
///         -> 18_518_518 units; fee 30 bps -> 55_555; merchant net -> 18_462_963.
contract RealRailTest is Test {
    RealRail rail;
    MockPyth pyth;
    DemoUSDG usdg;

    address merchant = makeAddr("merchant");
    address payer = makeAddr("payer");
    address stranger = makeAddr("stranger");

    bytes32 constant FEED = 0x0fcfcd5f0639484be5779af095c4eb311a89e6bff7941b11aa62ed718d52d4ff;
    int64 constant PRICE = 540_000_000; // 5.40 BRL/USD, expo -8
    uint64 constant CONF = 1_000_000;
    int32 constant EXPO = -8;

    bytes[] emptyUpdate;

    function setUp() public {
        pyth = new MockPyth();
        usdg = new DemoUSDG();
        rail = new RealRail(address(usdg), address(pyth), FEED, 30, 86400, 1 days);
        pyth.setPrice(PRICE, CONF, EXPO, block.timestamp);
        usdg.mint(payer, 1_000_000_000); // 1000 dUSDG
        usdg.mint(merchant, 100_000_000);
        vm.prank(payer);
        usdg.approve(address(rail), type(uint256).max);
    }

    function _createInvoice() internal returns (uint256 id) {
        vm.prank(merchant);
        id = rail.createInvoice(10_000, "Website build - 50% upfront");
    }

    // --- creation -----------------------------------------------------------

    function testCreateInvoice() public {
        vm.prank(merchant);
        uint256 id = rail.createInvoice(25_000, "Logo design");
        (address m, address p, uint256 amt, uint256 due, RealRail.Status s, uint256 c, uint256 paid, string memory memo)
        = rail.invoices(id);
        assertEq(m, merchant);
        assertEq(p, address(0));
        assertEq(amt, 25_000);
        assertEq(due, 0);
        assertEq(uint256(s), uint256(RealRail.Status.OPEN));
        assertEq(c, block.timestamp);
        assertEq(paid, 0);
        assertEq(memo, "Logo design");
    }

    function testCreateZeroAmountReverts() public {
        vm.prank(merchant);
        vm.expectRevert(RealRail.ZeroAmount.selector);
        rail.createInvoice(0, "free?");
    }

    // --- pricing ------------------------------------------------------------

    function testQuoteMath() public view {
        (uint256 due, uint256 fee, int64 price, int32 expo) = rail.quoteUsdg(10_000);
        assertEq(due, 18_518_518);
        assertEq(fee, 55_555);
        assertEq(price, PRICE);
        assertEq(expo, EXPO);
    }

    function testQuoteOtherAmounts() public view {
        // R$1.00 -> 1 / 5.4 = 0.185185 USDG -> 185185 units
        (uint256 due,,,) = rail.quoteUsdg(100);
        assertEq(due, 185_185);
        // R$1000.00 (100_000 centavos) -> 185.185185 USDG -> 185_185_185 units
        (due,,,) = rail.quoteUsdg(100_000);
        assertEq(due, 185_185_185);
    }

    // --- payment ------------------------------------------------------------

    function testPayInvoiceEscrows() public {
        uint256 id = _createInvoice();
        uint256 payerBefore = usdg.balanceOf(payer);
        vm.prank(payer);
        rail.payInvoice(id, emptyUpdate);
        assertEq(usdg.balanceOf(payer), payerBefore - 18_518_518);
        assertEq(usdg.balanceOf(address(rail)), 18_518_518);
        (,, uint256 due, RealRail.Status s,, uint256 paid,) = _readInvoice(id);
        assertEq(due, 18_518_518);
        assertEq(uint256(s), uint256(RealRail.Status.PAID_ESCROW));
        assertEq(paid, block.timestamp);
    }

    function testPayWithUpdateDataPaysFee() public {
        uint256 id = _createInvoice();
        pyth.setFee(0.001 ether);
        vm.deal(payer, 1 ether);
        bytes[] memory update = new bytes[](1);
        update[0] = hex"deadbeef";
        vm.prank(payer);
        rail.payInvoice{value: 0.001 ether}(id, update);
        assertEq(pyth.updateCalls(), 1);
        assertEq(payer.balance, 1 ether - 0.001 ether);
    }

    function testPayWithUpdateDataRefundsExcessEth() public {
        uint256 id = _createInvoice();
        pyth.setFee(0.001 ether);
        vm.deal(payer, 1 ether);
        bytes[] memory update = new bytes[](1);
        update[0] = hex"deadbeef";
        vm.prank(payer);
        rail.payInvoice{value: 0.01 ether}(id, update);
        assertEq(payer.balance, 1 ether - 0.001 ether);
    }

    function testPayRevertsStalePrice() public {
        uint256 id = _createInvoice();
        vm.warp(block.timestamp + 200_000);
        pyth.setPrice(PRICE, CONF, EXPO, block.timestamp - 90000); // older than maxPriceAge
        vm.prank(payer);
        vm.expectRevert(MockPyth.StalePrice.selector);
        rail.payInvoice(id, emptyUpdate);
    }

    function testPayRevertsPriceOutOfRangeLow() public {
        uint256 id = _createInvoice();
        pyth.setPrice(50_000_000, CONF, EXPO, block.timestamp); // 0.50 BRL/USD
        vm.prank(payer);
        vm.expectRevert(
            abi.encodeWithSelector(RealRail.PriceOutOfRange.selector, int64(50_000_000), EXPO)
        );
        rail.payInvoice(id, emptyUpdate);
    }

    function testPayRevertsPriceOutOfRangeHigh() public {
        uint256 id = _createInvoice();
        pyth.setPrice(50_000_000_000, CONF, EXPO, block.timestamp); // 500 BRL/USD
        vm.prank(payer);
        vm.expectRevert(
            abi.encodeWithSelector(RealRail.PriceOutOfRange.selector, int64(50_000_000_000), EXPO)
        );
        rail.payInvoice(id, emptyUpdate);
    }

    function testPayRevertsHighConfidence() public {
        uint256 id = _createInvoice();
        pyth.setPrice(PRICE, 100_000_000, EXPO, block.timestamp); // conf ~18.5% of price
        vm.prank(payer);
        vm.expectRevert(
            abi.encodeWithSelector(RealRail.ConfidenceTooHigh.selector, uint64(100_000_000), PRICE)
        );
        rail.payInvoice(id, emptyUpdate);
    }

    function testPayRevertsWhenNotOpen() public {
        uint256 id = _createInvoice();
        vm.prank(payer);
        rail.payInvoice(id, emptyUpdate);
        vm.prank(payer);
        vm.expectRevert(
            abi.encodeWithSelector(
                RealRail.WrongStatus.selector, RealRail.Status.OPEN, RealRail.Status.PAID_ESCROW
            )
        );
        rail.payInvoice(id, emptyUpdate);
    }

    // --- release / refund ---------------------------------------------------

    function testConfirmDeliveryReleases() public {
        uint256 id = _createInvoice();
        vm.prank(payer);
        rail.payInvoice(id, emptyUpdate);
        uint256 merchantBefore = usdg.balanceOf(merchant);
        uint256 feeBefore = usdg.balanceOf(address(this)); // owner == test contract
        vm.prank(payer);
        rail.confirmDelivery(id);
        assertEq(usdg.balanceOf(merchant), merchantBefore + 18_462_963);
        assertEq(usdg.balanceOf(address(this)), feeBefore + 55_555);
        assertEq(usdg.balanceOf(address(rail)), 0);
        (,,, RealRail.Status s,,,) = _readInvoice(id);
        assertEq(uint256(s), uint256(RealRail.Status.RELEASED));
    }

    function testConfirmDeliveryOnlyPayer() public {
        uint256 id = _createInvoice();
        vm.prank(payer);
        rail.payInvoice(id, emptyUpdate);
        vm.prank(stranger);
        vm.expectRevert(RealRail.NotPayer.selector);
        rail.confirmDelivery(id);
    }

    function testReleaseAfterWindow() public {
        uint256 id = _createInvoice();
        vm.prank(payer);
        rail.payInvoice(id, emptyUpdate);
        vm.warp(block.timestamp + 1 days + 1);
        vm.prank(stranger); // anyone may trigger it
        rail.releaseAfterWindow(id);
        assertEq(usdg.balanceOf(merchant), 100_000_000 + 18_462_963);
    }

    function testReleaseAfterWindowTooEarlyReverts() public {
        uint256 id = _createInvoice();
        vm.prank(payer);
        rail.payInvoice(id, emptyUpdate);
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(
                RealRail.WrongStatus.selector,
                RealRail.Status.PAID_ESCROW,
                RealRail.Status.PAID_ESCROW
            )
        );
        rail.releaseAfterWindow(id);
    }

    function testMerchantRefund() public {
        uint256 id = _createInvoice();
        vm.prank(payer);
        rail.payInvoice(id, emptyUpdate);
        uint256 payerBefore = usdg.balanceOf(payer);
        vm.prank(merchant);
        rail.refundInvoice(id);
        assertEq(usdg.balanceOf(payer), payerBefore + 18_518_518); // full, no fee
        (,,, RealRail.Status s,,,) = _readInvoice(id);
        assertEq(uint256(s), uint256(RealRail.Status.REFUNDED));
    }

    // --- disputes -----------------------------------------------------------

    function testDisputeResolvePayMerchant() public {
        uint256 id = _createInvoice();
        vm.prank(payer);
        rail.payInvoice(id, emptyUpdate);
        vm.prank(payer);
        rail.raiseDispute(id);
        rail.resolveDispute(id, true);
        assertEq(usdg.balanceOf(merchant), 100_000_000 + 18_462_963);
    }

    function testDisputeResolveRefund() public {
        uint256 id = _createInvoice();
        vm.prank(payer);
        rail.payInvoice(id, emptyUpdate);
        vm.prank(merchant);
        rail.raiseDispute(id);
        uint256 payerBefore = usdg.balanceOf(payer);
        rail.resolveDispute(id, false);
        assertEq(usdg.balanceOf(payer), payerBefore + 18_518_518);
    }

    function testDisputeOnlyOwnerResolves() public {
        uint256 id = _createInvoice();
        vm.prank(payer);
        rail.payInvoice(id, emptyUpdate);
        vm.prank(payer);
        rail.raiseDispute(id);
        vm.prank(stranger);
        vm.expectRevert();
        rail.resolveDispute(id, true);
    }

    // --- admin --------------------------------------------------------------

    function testSetFeeBpsCap() public {
        vm.expectRevert(abi.encodeWithSelector(RealRail.FeeTooHigh.selector, uint256(501)));
        rail.setFeeBps(501);
        rail.setFeeBps(500);
        assertEq(rail.feeBps(), 500);
    }

    function testSetFeeBpsOnlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert();
        rail.setFeeBps(100);
    }

    // --- helpers ------------------------------------------------------------

    function _readInvoice(uint256 id)
        internal
        view
        returns (
            address m,
            address p,
            uint256 due,
            RealRail.Status s,
            uint256 created,
            uint256 paid,
            string memory memo
        )
    {
        (m, p,, due, s, created, paid, memo) = rail.invoices(id);
    }
}
