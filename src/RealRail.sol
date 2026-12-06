// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IPythMinimal, PythPrice} from "./interfaces/IPythMinimal.sol";

/// @title RealRail — BRL-denominated settlement on Arbitrum with USDG
/// @notice A Brazilian merchant issues an invoice in BRL (centavos). A buyer pays
///         in Paxos USDG; the contract converts at the live Pyth USD/BRL rate,
///         escrows the funds, and releases them on delivery confirmation — or
///         automatically after the dispute window. A small protocol fee applies.
///
///         Price source: Pyth FX.Index.USD/BRL (24/7 index feed, price = BRL per
///         USD). Feed id:
///         0x0fcfcd5f0639484be5779af095c4eb311a89e6bff7941b11aa62ed718d52d4ff
///
///         Two price paths (both honest, both bounded):
///         1. Fresh pull: the payer attaches a signed Pyth price update (VAA) to
///            `payInvoice`; the contract publishes it on-chain first, then reads
///            the fresh price. This is the recommended path.
///         2. Stored price: if no update is attached, the contract reads the last
///            stored on-chain price, reverting if it is older than `maxPriceAge`.
///
///         Sanity guards on every price read: price > 0, normalised price inside
///         [1, 100] BRL per USD, and confidence <= 2.5% of price. No price is ever
///         trusted blindly.
///
/// @dev Deployments (constructor args):
///      - Arbitrum Sepolia (chain 421614): Pyth Core
///        0x4374e5a8b9C22271E9EB878A2AA31DE97DF15DAF,
///        USDG (Paxos test) 0xFFC95faa3d63Cde504a05B567C600B78C0b41892
///      - Robinhood Chain Testnet (chain 46630): Pyth Core
///        0x8250f4aF4B972684F7b336503E2D6dFeDeB1487a,
///        USDG (Paxos test) 0x7E955252E15c84f5768B83c41a71F9eba181802F
///      Test USDG comes from the Paxos faucet (https://faucet.paxos.com).
///      Amounts are in BRL centavos (R$100.00 == 10000). USDG has 6 decimals.
contract RealRail is ReentrancyGuard, Ownable {
    using SafeERC20 for IERC20;

    // ------------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------------

    enum Status {
        OPEN, // created, awaiting payment
        PAID_ESCROW, // paid, funds held in escrow
        RELEASED, // paid out to the merchant (fee taken)
        REFUNDED, // returned in full to the payer
        DISPUTED // under owner arbitration
    }

    struct Invoice {
        address merchant;
        address payer;
        uint256 amountBRL; // BRL centavos (R$100.00 == 10000)
        uint256 usdgDue; // USDG (6 decimals) locked at payment time, fee included
        Status status;
        uint256 createdAt;
        uint256 paidAt;
        string memo;
    }

    // ------------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------------

    error InvoiceNotFound();
    error WrongStatus(Status expected, Status actual);
    error NotMerchant();
    error NotPayer();
    error NotPayerOrMerchant();
    error ZeroAmount();
    error StalePrice(uint256 age, uint256 maxAge);
    error PriceOutOfRange(int64 price, int32 expo);
    error ConfidenceTooHigh(uint64 conf, int64 price);
    error FeeTooHigh(uint256 feeBps);
    error InsufficientEthFee(uint256 sent, uint256 required);
    error EthRefundFailed();

    // ------------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------------

    event InvoiceCreated(uint256 indexed id, address indexed merchant, uint256 amountBRL, string memo);
    event InvoicePaid(
        uint256 indexed id, address indexed payer, uint256 usdgDue, uint256 fee, int64 price, int32 expo
    );
    event InvoiceReleased(uint256 indexed id, address indexed merchant, uint256 merchantAmount, uint256 fee);
    event InvoiceRefunded(uint256 indexed id, address indexed payer, uint256 amount);
    event DisputeRaised(uint256 indexed id, address indexed by);
    event DisputeResolved(uint256 indexed id, bool paidMerchant);
    event FeeBpsUpdated(uint256 oldFeeBps, uint256 newFeeBps);
    event MaxPriceAgeUpdated(uint256 oldAge, uint256 newAge);
    event DisputeWindowUpdated(uint256 oldWindow, uint256 newWindow);

    // ------------------------------------------------------------------------
    // Immutable config
    // ------------------------------------------------------------------------

    /// @notice Paxos USDG (6 decimals) used for settlement.
    IERC20 public immutable usdg;
    /// @notice Pyth Core contract used for the USD/BRL price.
    IPythMinimal public immutable pyth;
    /// @notice Pyth feed id for FX.Index.USD/BRL (24/7 index, BRL per USD).
    bytes32 public immutable usdbrlFeedId;

    // ------------------------------------------------------------------------
    // Mutable config (owner-only)
    // ------------------------------------------------------------------------

    /// @notice Protocol fee in basis points (30 == 0.30%). Capped at 500 (5%).
    uint256 public feeBps;
    /// @notice Maximum age (seconds) of a stored price accepted without a fresh update.
    uint256 public maxPriceAge;
    /// @notice Seconds after payment before anyone may trigger auto-release.
    uint256 public disputeWindow;
    /// @notice Where protocol fees go (defaults to the owner).
    address public feeRecipient;

    /// @notice Max fee the owner may set: 500 bps (5%).
    uint256 public constant MAX_FEE_BPS = 500;
    /// @notice Confidence must be <= price / 40 (2.5%).
    uint256 public constant MAX_CONF_DIVISOR = 40;

    // ------------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------------

    uint256 public nextInvoiceId;
    mapping(uint256 => Invoice) public invoices;

    // ------------------------------------------------------------------------
    // Constructor
    // ------------------------------------------------------------------------

    constructor(
        address _usdg,
        address _pyth,
        bytes32 _usdbrlFeedId,
        uint256 _feeBps,
        uint256 _maxPriceAge,
        uint256 _disputeWindow
    ) Ownable(msg.sender) {
        if (_feeBps > MAX_FEE_BPS) revert FeeTooHigh(_feeBps);
        usdg = IERC20(_usdg);
        pyth = IPythMinimal(_pyth);
        usdbrlFeedId = _usdbrlFeedId;
        feeBps = _feeBps;
        maxPriceAge = _maxPriceAge;
        disputeWindow = _disputeWindow;
        feeRecipient = msg.sender;
    }

    // ------------------------------------------------------------------------
    // Merchant flow
    // ------------------------------------------------------------------------

    /// @notice Create a BRL-denominated invoice. Caller becomes the merchant.
    /// @param amountBRL Invoice amount in BRL centavos (R$100.00 == 10000).
    /// @param memo Short human-readable note (e.g. "Website build — 50% upfront").
    /// @return id The new invoice id.
    function createInvoice(uint256 amountBRL, string calldata memo) external returns (uint256 id) {
        if (amountBRL == 0) revert ZeroAmount();
        id = nextInvoiceId++;
        invoices[id] = Invoice({
            merchant: msg.sender,
            payer: address(0),
            amountBRL: amountBRL,
            usdgDue: 0,
            status: Status.OPEN,
            createdAt: block.timestamp,
            paidAt: 0,
            memo: memo
        });
        emit InvoiceCreated(id, msg.sender, amountBRL, memo);
    }

    // ------------------------------------------------------------------------
    // Pricing
    // ------------------------------------------------------------------------

    /// @notice Quote the USDG due for a BRL amount using the stored on-chain price.
    /// @dev View-only: uses the last stored Pyth price, reverts if it is stale.
    ///      Use this for display; `payInvoice` locks the exact amount at pay time.
    function quoteUsdg(uint256 amountBRL)
        external
        view
        returns (uint256 usdgDue, uint256 fee, int64 price, int32 expo)
    {
        PythPrice memory p = _readStoredPrice();
        (usdgDue, fee) = _quote(amountBRL, p);
        return (usdgDue, fee, p.price, p.expo);
    }

    function _quote(uint256 amountBRL, PythPrice memory p)
        internal
        view
        returns (uint256 usdgDue, uint256 fee)
    {
        usdgDue = _toUsdg(amountBRL, p.price, p.expo);
        fee = (usdgDue * feeBps) / 10_000;
    }

    function _toUsdg(uint256 amountBRL, int64 price, int32 expo) internal pure returns (uint256) {
        if (expo < 0) {
            uint256 scale = 10 ** uint32(-expo);
            return (amountBRL * 1e4 * scale) / uint256(int256(price));
        } else {
            uint256 scale = 10 ** uint32(expo);
            return (amountBRL * 1e4) / (uint256(int256(price)) * scale);
        }
    }

    /// @notice Read + validate the stored on-chain price (no fresh update).
    function _readStoredPrice() internal view returns (PythPrice memory p) {
        p = pyth.getPriceNoOlderThan(usdbrlFeedId, maxPriceAge);
        _validatePrice(p);
    }

    /// @notice Publish `updateData` (if any) then read a fresh validated price.
    /// @dev Refunds any ETH sent above the Pyth update fee.
    function _readFreshPrice(bytes[] calldata updateData) internal returns (PythPrice memory p) {
        if (updateData.length > 0) {
            uint256 fee = pyth.getUpdateFee(updateData);
            if (msg.value < fee) revert InsufficientEthFee(msg.value, fee);
            pyth.updatePriceFeeds{value: fee}(updateData);
            if (msg.value > fee) {
                (bool ok,) = payable(msg.sender).call{value: msg.value - fee}("");
                if (!ok) revert EthRefundFailed();
            }
        } else {
            if (msg.value != 0) revert InsufficientEthFee(msg.value, 0);
        }
        p = pyth.getPriceNoOlderThan(usdbrlFeedId, maxPriceAge);
        _validatePrice(p);
    }

    /// @notice Guards every price read: positive, plausible BRL/USD range, tight conf.
    /// @dev The feed's value in BRL per USD is price * 10^expo and must sit in
    ///      [1, 100]. Confidence must be <= 2.5% of price (same expo units, so
    ///      the ratio compares directly). Staleness is enforced by
    ///      getPriceNoOlderThan on the real Pyth contract and double-checked here
    ///      so mocks and future feeds behave the same.
    function _validatePrice(PythPrice memory p) internal view {
        if (p.price <= 0) revert PriceOutOfRange(p.price, p.expo);
        if (p.expo < 0) {
            uint256 scale = 10 ** uint32(-p.expo); // price at 1 BRL/USD
            if (uint256(int256(p.price)) < scale || uint256(int256(p.price)) > 100 * scale) {
                revert PriceOutOfRange(p.price, p.expo);
            }
        } else {
            uint256 value = uint256(int256(p.price)) * (10 ** uint32(p.expo));
            if (value < 1 || value > 100) revert PriceOutOfRange(p.price, p.expo);
        }
        // Confidence must be <= 2.5% of price.
        if (uint256(p.conf) * MAX_CONF_DIVISOR > uint256(int256(p.price))) {
            revert ConfidenceTooHigh(p.conf, p.price);
        }
        if (block.timestamp > p.publishTime + maxPriceAge) {
            revert StalePrice(block.timestamp - p.publishTime, maxPriceAge);
        }
    }

    // ------------------------------------------------------------------------
    // Payer flow
    // ------------------------------------------------------------------------

    /// @notice Pay an OPEN invoice in USDG. Caller must approve `usdgDue` first.
    /// @param id Invoice id.
    /// @param priceUpdateData Signed Pyth price update (VAA). Empty = use the
    ///        stored on-chain price (reverts if stale). Send the Pyth update fee
    ///        as `msg.value` when data is provided; excess is refunded.
    function payInvoice(uint256 id, bytes[] calldata priceUpdateData) external payable nonReentrant {
        Invoice storage inv = invoices[id];
        if (inv.merchant == address(0)) revert InvoiceNotFound();
        if (inv.status != Status.OPEN) revert WrongStatus(Status.OPEN, inv.status);

        PythPrice memory p = _readFreshPrice(priceUpdateData);
        (uint256 usdgDue, uint256 fee) = _quote(inv.amountBRL, p);

        usdg.safeTransferFrom(msg.sender, address(this), usdgDue);

        inv.payer = msg.sender;
        inv.usdgDue = usdgDue;
        inv.status = Status.PAID_ESCROW;
        inv.paidAt = block.timestamp;

        emit InvoicePaid(id, msg.sender, usdgDue, fee, p.price, p.expo);
    }

    /// @notice Payer confirms delivery: release escrow to the merchant, fee to recipient.
    function confirmDelivery(uint256 id) external nonReentrant {
        Invoice storage inv = invoices[id];
        if (inv.merchant == address(0)) revert InvoiceNotFound();
        if (inv.status != Status.PAID_ESCROW) revert WrongStatus(Status.PAID_ESCROW, inv.status);
        if (msg.sender != inv.payer) revert NotPayer();
        _release(id, inv);
    }

    /// @notice After the dispute window passes with no confirmation/dispute,
    ///         anyone may trigger the auto-release to the merchant.
    function releaseAfterWindow(uint256 id) external nonReentrant {
        Invoice storage inv = invoices[id];
        if (inv.merchant == address(0)) revert InvoiceNotFound();
        if (inv.status != Status.PAID_ESCROW) revert WrongStatus(Status.PAID_ESCROW, inv.status);
        if (block.timestamp < inv.paidAt + disputeWindow) {
            revert WrongStatus(Status.PAID_ESCROW, inv.status); // too early: still escrowed
        }
        _release(id, inv);
    }

    function _release(uint256 id, Invoice storage inv) internal {
        uint256 fee = (inv.usdgDue * feeBps) / 10_000;
        uint256 merchantAmount = inv.usdgDue - fee;
        inv.status = Status.RELEASED;
        if (fee > 0) usdg.safeTransfer(feeRecipient, fee);
        usdg.safeTransfer(inv.merchant, merchantAmount);
        emit InvoiceReleased(id, inv.merchant, merchantAmount, fee);
    }

    /// @notice Merchant refunds a paid invoice in full to the payer (no fee taken).
    function refundInvoice(uint256 id) external nonReentrant {
        Invoice storage inv = invoices[id];
        if (inv.merchant == address(0)) revert InvoiceNotFound();
        if (inv.status != Status.PAID_ESCROW) revert WrongStatus(Status.PAID_ESCROW, inv.status);
        if (msg.sender != inv.merchant) revert NotMerchant();
        uint256 amount = inv.usdgDue;
        inv.status = Status.REFUNDED;
        usdg.safeTransfer(inv.payer, amount);
        emit InvoiceRefunded(id, inv.payer, amount);
    }

    // ------------------------------------------------------------------------
    // Disputes (owner arbitration — testnet demo scope, documented as such)
    // ------------------------------------------------------------------------

    /// @notice Payer or merchant escalates a paid invoice to owner arbitration.
    function raiseDispute(uint256 id) external {
        Invoice storage inv = invoices[id];
        if (inv.merchant == address(0)) revert InvoiceNotFound();
        if (inv.status != Status.PAID_ESCROW) revert WrongStatus(Status.PAID_ESCROW, inv.status);
        if (msg.sender != inv.payer && msg.sender != inv.merchant) revert NotPayerOrMerchant();
        inv.status = Status.DISPUTED;
        emit DisputeRaised(id, msg.sender);
    }

    /// @notice Owner resolves a dispute: true = pay the merchant (fee applies),
    ///         false = refund the payer in full (no fee).
    function resolveDispute(uint256 id, bool payMerchant) external onlyOwner nonReentrant {
        Invoice storage inv = invoices[id];
        if (inv.merchant == address(0)) revert InvoiceNotFound();
        if (inv.status != Status.DISPUTED) revert WrongStatus(Status.DISPUTED, inv.status);
        if (payMerchant) {
            uint256 fee = (inv.usdgDue * feeBps) / 10_000;
            uint256 merchantAmount = inv.usdgDue - fee;
            inv.status = Status.RELEASED;
            if (fee > 0) usdg.safeTransfer(feeRecipient, fee);
            usdg.safeTransfer(inv.merchant, merchantAmount);
            emit InvoiceReleased(id, inv.merchant, merchantAmount, fee);
        } else {
            uint256 amount = inv.usdgDue;
            inv.status = Status.REFUNDED;
            usdg.safeTransfer(inv.payer, amount);
            emit InvoiceRefunded(id, inv.payer, amount);
        }
        emit DisputeResolved(id, payMerchant);
    }

    // ------------------------------------------------------------------------
    // Owner admin
    // ------------------------------------------------------------------------

    function setFeeBps(uint256 _feeBps) external onlyOwner {
        if (_feeBps > MAX_FEE_BPS) revert FeeTooHigh(_feeBps);
        emit FeeBpsUpdated(feeBps, _feeBps);
        feeBps = _feeBps;
    }

    function setFeeRecipient(address _feeRecipient) external onlyOwner {
        feeRecipient = _feeRecipient;
    }

    function setMaxPriceAge(uint256 _maxPriceAge) external onlyOwner {
        emit MaxPriceAgeUpdated(maxPriceAge, _maxPriceAge);
        maxPriceAge = _maxPriceAge;
    }

    function setDisputeWindow(uint256 _disputeWindow) external onlyOwner {
        emit DisputeWindowUpdated(disputeWindow, _disputeWindow);
        disputeWindow = _disputeWindow;
    }
}
