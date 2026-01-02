// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "@openzeppelin/contracts-upgradeable@5.0.0/token/ERC20/ERC20Upgradeable.sol";
import "@openzeppelin/contracts-upgradeable@5.0.0/access/OwnableUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable@5.0.0/proxy/utils/UUPSUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable@5.0.0/utils/PausableUpgradeable.sol";

contract BulgarianLevCoin is
    ERC20Upgradeable,
    OwnableUpgradeable,
    UUPSUpgradeable,
    PausableUpgradeable
{
    address public vault;

    event VaultUpdated(address indexed oldVault, address indexed newVault);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address _vault) public initializer {
        require(_vault != address(0), "Vault zero");

        __ERC20_init("Bulgarian Lev Coin", "BGNC");
        __Ownable_init(msg.sender);
        __UUPSUpgradeable_init();
        __Pausable_init();

        vault = _vault;
    }

    modifier onlyVault() {
        require(msg.sender == vault, "Not vault");
        _;
    }

    function mint(address to, uint256 amount)
        external
        onlyVault
        whenNotPaused
    {
        require(to != address(0), "Mint zero");
        require(amount > 0, "Amount zero");
        _mint(to, amount);
    }

    function burn(address from, uint256 amount)
        external
        onlyVault
        whenNotPaused
    {
        require(from != address(0), "Burn zero");
        require(amount > 0, "Amount zero");
        _burn(from, amount);
    }

    function setVault(address newVault) external onlyOwner {
        require(newVault != address(0), "Vault zero");
        emit VaultUpdated(vault, newVault);
        vault = newVault;
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    function _update(
        address from,
        address to,
        uint256 value
    ) internal override whenNotPaused {
        super._update(from, to, value);
    }

    function _authorizeUpgrade(address)
        internal
        override
        onlyOwner
    {}

    uint256[50] private __gap;
}
