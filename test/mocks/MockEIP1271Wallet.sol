// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import { SignatureValidator } from "@BondRoute/utils/SignatureValidator.sol";

// *NOTE*  -  Test-only. Validates the bare hash against `owner` on purpose (no ERC-7739 address binding), so the same
//            signature is valid for this wallet and for `owner`. Real smart accounts used with `execute_bond_as()`
//            MUST implement ERC-7739 replay-safe signatures.
contract MockEIP1271Wallet {

    address public owner;

    bytes4 constant internal MAGICVALUE  =  0x1626ba7e;

    constructor( address owner_ )
    {
        owner  =  owner_;
    }

    function isValidSignature( bytes32 hash, bytes calldata signature ) external view returns ( bytes4 magicValue )
    {
        bool is_valid  =  SignatureValidator.is_valid_signature( owner, hash, signature, false );

        if(  is_valid  )
        {
            return MAGICVALUE;
        }

        return bytes4(0);
    }

    receive() external payable {}
}
