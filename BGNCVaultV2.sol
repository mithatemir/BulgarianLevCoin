// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/token/ERC20/utils/SafeERC20Upgradeable.sol";
import "@openzeppelin/contracts-upgradeable/token/ERC20/IERC20Upgradeable.sol";
import "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";

interface IBGNC {
    function mint(address to, uint256 amount) external;
    function burn(address from, uint256 amount) external;
}

contract BGNCVaultV2 is
    OwnableUpgradeable,
    UUPSUpgradeable,
    ReentrancyGuardUpgradeable,
    PausableUpgradeable
{
    using SafeERC20Upgradeable for IERC20Upgradeable;

    /* ========== STATE VARIABLES ========== */

    IBGNC public bgncToken;
    address public treasury;

    // Supported Anchors Configuration
    // Maps token address -> true/false
    mapping(address => bool) public isAllowedAnchor;
    // Maps token address -> decimals (e.g., EURC=6, EURS=2)
    mapping(address => uint8) public anchorDecimals;
    // List for frontend enumeration
    address[] public allowedAnchorList;

    // Exchange Rate: 1 EUR = 1.95583 BGNC
    uint256 public constant RATIO_MUL = 195583;
    uint256 public constant RATIO_DIV = 100000;

    // Fee Configuration (Basis Points: 10 = 0.1%)
    uint256 public feeBps;

    /* ========== EVENTS ========== */

    event Exchanged(address indexed user, address indexed tokenIn, uint256 amountIn, uint256 bgncOut);
    event Redeemed(address indexed user, address indexed tokenOut, uint256 bgncIn, uint256 amountOut);
    event AnchorAdded(address indexed token, uint8 decimals);
    event AnchorRemoved(address indexed token);
    event TreasuryUpdated(address indexed oldTreasury, address indexed newTreasury);
    event FeeUpdated(uint256 oldFeeBps, uint256 newFeeBps);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /* ========== INITIALIZER ========== */

    function initialize(
        address _bgnc,
        address _initialEuro, // e.g. EURC
        address _treasury
    ) public initializer {
        require(_bgnc != address(0), "Invalid BGNC");
        require(_treasury != address(0), "Invalid Treasury");

        __Ownable_init(msg.sender);
        __UUPSUpgradeable_init();
        __ReentrancyGuard_init();
        __Pausable_init();

        bgncToken = IBGNC(_bgnc);
        treasury = _treasury;
        feeBps = 10; // Default 0.1%

        // Add the initial anchor (EURC)
        // Note: We assume 6 decimals for initial setup, but can be changed via admin
        if (_initialEuro != address(0)) {
            _addAnchor(_initialEuro, 6); 
        }
    }

    /* ========== USER FUNCTIONS ========== */

    /**
     * @dev Exchange any supported Euro Stablecoin for BGNC.
     * @param _token The address of the stablecoin (EURC, EURS, etc.)
     * @param _amount The amount in the token's native decimals (e.g., 6 or 2)
     */
    function exchange(address _token, uint256 _amount)
        external
        nonReentrant
        whenNotPaused
    {
        require(isAllowedAnchor[_token], "Token not supported");
        require(_amount > 0, "Amount zero");

        // 1. Calculate Fee
        uint256 fee = (_amount * feeBps) / 10_000;
        uint256 netEuro = _amount - fee;

        // 2. Normalize to 18 decimals
        // Logic: amount * 10^(18 - tokenDecimals)
        uint8 decimals = anchorDecimals[_token];
        uint256 scaleFactor = 10**(18 - decimals);
        uint256 normalizedEuro = netEuro * scaleFactor;

        // 3. Apply Peg Rate (1.95583)
        uint256 bgncToMint = (normalizedEuro * RATIO_MUL) / RATIO_DIV;

        // 4. Transfer Tokens
        IERC20Upgradeable(_token).safeTransferFrom(msg.sender, address(this), _amount);
        
        if (fee > 0) {
            IERC20Upgradeable(_token).safeTransfer(treasury, fee);
        }

        // 5. Mint BGNC
        bgncToken.mint(msg.sender, bgncToMint);

        emit Exchanged(msg.sender, _token, _amount, bgncToMint);
    }

    /**
     * @dev Redeem BGNC for a specific Euro Stablecoin.
     * @param _tokenOut The token the user wants to receive (e.g., EURS)
     * @param _bgncAmount The amount of BGNC to burn (18 decimals)
     */
    function redeem(address _tokenOut, uint256 _bgncAmount)
        external
        nonReentrant
        whenNotPaused
    {
        require(isAllowedAnchor[_tokenOut], "Token not supported");
        require(_bgncAmount > 0, "Amount zero");

        // 1. Calculate Euro Value in 18 Decimals (Reverse Peg)
        // Math: (BGNC * 100000) / 195583
        // Order of operations: Multiply first to prevent precision loss
        uint256 euroValue18 = (_bgncAmount * RATIO_DIV) / RATIO_MUL;

        // 2. Scale down to Target Decimals
        uint8 decimals = anchorDecimals[_tokenOut];
        uint256 scaleFactor = 10**(18 - decimals);
        uint256 rawEuroOut = euroValue18 / scaleFactor;

        require(rawEuroOut > 0, "Amount too small for this token");

        // 3. Calculate Fee
        uint256 fee = (rawEuroOut * feeBps) / 10_000;
        uint256 netEuroOut = rawEuroOut - fee;

        // 4. Check Liquidity
        uint256 vaultBalance = IERC20Upgradeable(_tokenOut).balanceOf(address(this));
        require(vaultBalance >= netEuroOut + fee, "Insufficient liquidity for this token");

        // 5. Execute
        bgncToken.burn(msg.sender, _bgncAmount);

        if (fee > 0) {
            IERC20Upgradeable(_tokenOut).safeTransfer(treasury, fee);
        }

        IERC20Upgradeable(_tokenOut).safeTransfer(msg.sender, netEuroOut);

        emit Redeemed(msg.sender, _tokenOut, _bgncAmount, netEuroOut);
    }

    /* ========== ADMIN FUNCTIONS ========== */

    /**
     * @dev Add support for a new Stablecoin (e.g., EURS, AEUR)
     */
    function addAnchor(address _token, uint8 _decimals) external onlyOwner {
        _addAnchor(_token, _decimals);
    }

    function _addAnchor(address _token, uint8 _decimals) internal {
        require(_token != address(0), "Invalid address");
        require(_decimals <= 18, "Decimals too high");
        require(!isAllowedAnchor[_token], "Already supported");

        isAllowedAnchor[_token] = true;
        anchorDecimals[_token] = _decimals;
        allowedAnchorList.push(_token);

        emit AnchorAdded(_token, _decimals);
    }

    /**
     * @dev Remove support (does not delete funds, just stops swaps)
     */
    function removeAnchor(address _token) external onlyOwner {
        require(isAllowedAnchor[_token], "Not supported");
        
        isAllowedAnchor[_token] = false;
        
        // Remove from list (swap and pop method for gas efficiency)
        for (uint256 i = 0; i < allowedAnchorList.length; i++) {
            if (allowedAnchorList[i] == _token) {
                allowedAnchorList[i] = allowedAnchorList[allowedAnchorList.length - 1];
                allowedAnchorList.pop();
                break;
            }
        }

        emit AnchorRemoved(_token);
    }

    function setFee(uint256 newFeeBps) external onlyOwner {
        require(newFeeBps <= 500, "Max fee 5%");
        emit FeeUpdated(feeBps, newFeeBps);
        feeBps = newFeeBps;
    }

    function updateTreasury(address newTreasury) external onlyOwner {
        require(newTreasury != address(0), "Invalid treasury");
        emit TreasuryUpdated(treasury, newTreasury);
        treasury = newTreasury;
    }

    // Emergency Controls
    function pause() external onlyOwner { _pause(); }
    function unpause() external onlyOwner { _unpause(); }

    // UUPS Authorization
    function _authorizeUpgrade(address) internal override onlyOwner {}

    /* ========== VIEW FUNCTIONS ========== */

    function getAllowedAnchors() external view returns (address[] memory) {
        return allowedAnchorList;
    }

    /* ========== STORAGE GAP ========== */
    uint256[50] private __gap;
}