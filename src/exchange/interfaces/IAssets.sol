// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

abstract contract IAssets {
    function getCollateral() public view virtual returns (address);

    function getCtf() public view virtual returns (address);
}
