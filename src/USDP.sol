// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import {ERC20} from "common/ERC20.sol";
import {Owned} from "common/auth/Owned.sol";

contract USDP is ERC20, Owned {
    constructor(address _owner) ERC20("USDP", "USDP", 6) Owned(_owner) {}

    function mint(address _to, uint256 _amount) external onlyOwner {
        _mint(_to, _amount);
    }
}