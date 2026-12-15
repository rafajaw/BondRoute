// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import { Provider, Forbidden, ProtocolAnnounced, Airdrop } from "@BondRoute/Provider.sol";
import { NativeAmountMismatch } from "@BondRoute/User.sol";
import { Invalid, ExecutionData } from "@BondRoute/Core.sol";
import { IERC20, InsufficientFunding, TokenAmount, BondContext, IBondRoute, IBondRouteProtected } from "@BondRouteProtected/BondRouteProtected.sol";
import { BondStatus } from "@BondRoute/Definitions.sol";
import { MockERC20 } from "@test/mocks/MockERC20.sol";
import { FundingTransfer } from "@test/mocks/MockProtocol.sol";
import { HashLib } from "@BondRoute/HashLib.sol";
import { MAX_MESSAGE_LENGTH } from "@BondRoute/Definitions.sol";

struct TransientExecutionState {
    uint256 context_hash;
    uint256 held_stake;
    uint256 held_msg_value;
}

/**
 * @title FundingCaller
 * @notice Stands in for the protocol being executed: calls `transfer_funding()` in sequence and keeps its context in sync
 *         between calls, as a real integrator does.
 */
contract FundingCaller {

    function transfer_fundings( IBondRoute bond_route, FundingTransfer[] calldata transfers, BondContext memory context )
    external returns ( uint256[] memory updated_indexes, uint256[] memory new_available_amounts )
    {
        updated_indexes        =  new uint256[]( transfers.length );
        new_available_amounts  =  new uint256[]( transfers.length );

        for(  uint256 i = 0  ;  i < transfers.length  ;  i = i + 1  )
        {
            ( uint256 updated_index, uint256 new_available )  =  bond_route.transfer_funding( transfers[ i ].to, transfers[ i ].token, transfers[ i ].amount, context );
            context.fundings[ updated_index ].amount  =  new_available;

            updated_indexes[ i ]        =  updated_index;
            new_available_amounts[ i ]  =  new_available;
        }
    }
}

contract ProviderHarness is Provider {

    constructor() {}

    function exposed_execute_bond_internal( address user, ExecutionData calldata execution_data ) external payable returns ( BondStatus status, bytes memory output )
    {
        return _execute_bond_internal( user, execution_data );
    }

    function exposed_create_bond_internal( bytes32 commitment_hash, TokenAmount memory stake, uint256 amount_received ) external
    {
        _create_bond_internal( commitment_hash, stake, amount_received );
    }

    function exposed_calc_commitment_hash( address user, ExecutionData calldata execution_data ) external view returns ( bytes32 )
    {
        return HashLib.calc_commitment_hash( user, address(this), execution_data );
    }

    // *NOTE*  -  Transient storage lives for a single transaction, and forge runs each top-level test call as its own transaction
    //            (isolate mode). Mirrors the window `Core` opens around the protocol call: seeds the transient state, lets the
    //            protocol call `transfer_funding()`, then reports the state left behind - all within one call.
    function exposed_run_execution_window( address protocol, bytes calldata protocol_call, TransientExecutionState calldata initial_state )
    external returns ( bytes memory protocol_output, TransientExecutionState memory final_state )
    {
        __transient__context_hash    =  initial_state.context_hash;
        __transient__held_stake      =  initial_state.held_stake;
        __transient__held_msg_value  =  initial_state.held_msg_value;

        bool did_call_succeed;
        ( did_call_succeed, protocol_output )  =  protocol.call( protocol_call );
        if(  did_call_succeed == false  )
        {
            assembly ("memory-safe")
            {
                revert( add( protocol_output, 0x20 ), mload( protocol_output ) )
            }
        }

        final_state  =  TransientExecutionState({
            context_hash:    __transient__context_hash,
            held_stake:      __transient__held_stake,
            held_msg_value:  __transient__held_msg_value
        });

        __transient__context_hash    =  0;
        __transient__held_stake      =  0;
        __transient__held_msg_value  =  0;
    }

    function exposed_set_collector( address collector ) external
    {
        _collector  =  collector;
    }
}

contract ProviderTest is Test {

    ProviderHarness public provider_harness;
    FundingCaller public funding_caller;
    MockERC20 public usdc;
    MockERC20 public dai;
    MockERC20 public weth;

    address public constant USER       =  address(0x1111);
    address public constant RECIPIENT  =  address(0x2222);
    address public constant COLLECTOR  =  address(0x3333);

    function setUp() public
    {
        provider_harness  =  new ProviderHarness();
        provider_harness.exposed_set_collector( COLLECTOR );
        funding_caller    =  new FundingCaller();
        usdc              =  new MockERC20( "USDC", "USDC" );
        dai               =  new MockERC20( "DAI", "DAI" );
        weth              =  new MockERC20( "WETH", "WETH" );

        usdc.mint( USER, 10000e6 );
        usdc.mint( address(provider_harness), 10000e6 );
        dai.mint( USER, 10000e18 );
        dai.mint( address(provider_harness), 10000e18 );
        weth.mint( USER, 100e18 );
        weth.mint( address(provider_harness), 100e18 );

        vm.deal( USER, 1000 ether );
        vm.deal( address(provider_harness), 1000 ether );

        vm.prank( USER );
        usdc.approve( address(provider_harness), type(uint256).max );

        vm.prank( USER );
        dai.approve( address(provider_harness), type(uint256).max );

        vm.prank( USER );
        weth.approve( address(provider_harness), type(uint256).max );
    }


    // ━━━━  ANNOUNCE_PROTOCOL TESTS  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    function test_announce_protocol_emits_event() public
    {
        vm.expectEmit( true, false, false, true );
        emit ProtocolAnnounced( address(this), "Test Protocol", "Test Description" );

        provider_harness.announce_protocol( "Test Protocol", "Test Description" );
    }

    function test_announce_protocol_accepts_valid_name() public
    {
        provider_harness.announce_protocol( "Valid Protocol Name", "Description" );
    }

    function test_announce_protocol_accepts_empty_description() public
    {
        provider_harness.announce_protocol( "Protocol", "" );
    }

    function test_announce_protocol_reverts_on_empty_name() public
    {
        vm.expectRevert( abi.encodeWithSelector( Invalid.selector, "name.length", 0 ) );
        provider_harness.announce_protocol( "", "Description" );
    }

    function test_announce_protocol_reverts_on_name_too_long() public
    {
        string memory long_name  =  "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";

        vm.expectRevert( abi.encodeWithSelector( Invalid.selector, "name.length", bytes(long_name).length ) );
        provider_harness.announce_protocol( long_name, "Description" );
    }

    function test_announce_protocol_reverts_on_description_too_long() public
    {
        string memory long_description;
        unchecked
        {
            for(  uint256 i = 0  ;  i <= MAX_MESSAGE_LENGTH  ;  i++  )
            {
                long_description  =  string.concat( long_description, "a" );
            }
        }

        vm.expectRevert( abi.encodeWithSelector( Invalid.selector, "description.length", bytes(long_description).length ) );
        provider_harness.announce_protocol( "Protocol", long_description );
    }


    // ━━━━  AIRDROP TESTS  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    function test_airdrop_native_token_transfers_to_collector_and_emits_event() public
    {
        address protocol  =  address(0x9999);
        uint256 amount    =  1 ether;
        string memory message  =  "Launch signal";

        uint256 collector_balance_before  =  COLLECTOR.balance;

        vm.expectEmit( true, true, true, true );
        emit Airdrop( address(this), protocol, address(0), amount, message );

        provider_harness.airdrop{ value: amount }( protocol, IERC20(address(0)), amount, message );

        assertEq( COLLECTOR.balance, collector_balance_before + amount, "Collector should receive native token" );
    }

    function test_airdrop_erc20_transfers_to_collector_and_emits_event() public
    {
        address protocol  =  address(0x9999);
        uint256 amount    =  1000e6;
        string memory message  =  "ERC20 signal";

        usdc.mint( address(this), amount );
        usdc.approve( address(provider_harness), amount );

        uint256 collector_balance_before  =  usdc.balanceOf( COLLECTOR );

        vm.expectEmit( true, true, true, true );
        emit Airdrop( address(this), protocol, address(usdc), amount, message );

        provider_harness.airdrop( protocol, usdc, amount, message );

        assertEq( usdc.balanceOf( COLLECTOR ), collector_balance_before + amount, "Collector should receive ERC20" );
    }

    function test_airdrop_reverts_on_native_amount_mismatch() public
    {
        address protocol  =  address(0x9999);

        // Case 1: Native token with msg.value != amount.
        vm.expectRevert( abi.encodeWithSelector( NativeAmountMismatch.selector, 0.5 ether, 1 ether ) );
        provider_harness.airdrop{ value: 0.5 ether }( protocol, IERC20(address(0)), 1 ether, "test" );

        // Case 2: ERC20 with msg.value > 0.
        vm.expectRevert( abi.encodeWithSelector( NativeAmountMismatch.selector, 1 ether, 0 ) );
        provider_harness.airdrop{ value: 1 ether }( protocol, usdc, 1000e6, "test" );

        // Case 3: amount=0 with msg.value > 0.
        vm.expectRevert( abi.encodeWithSelector( NativeAmountMismatch.selector, 1 ether, 0 ) );
        provider_harness.airdrop{ value: 1 ether }( protocol, IERC20(address(0)), 0, "test" );
    }

    function test_airdrop_message_only_emits_event_without_transfer() public
    {
        address protocol  =  address(0x9999);
        string memory message  =  "Micro-airdrop announcement";

        uint256 collector_balance_before  =  COLLECTOR.balance;

        vm.expectEmit( true, true, true, true );
        emit Airdrop( address(this), protocol, address(0), 0, message );

        provider_harness.airdrop( protocol, IERC20(address(0)), 0, message );

        assertEq( COLLECTOR.balance, collector_balance_before, "No transfer should occur for amount=0" );
    }

    function test_airdrop_truncates_long_message() public
    {
        address protocol  =  address(0x9999);
        uint256 amount    =  1 ether;

        // Create message longer than MAX_MESSAGE_LENGTH (280 bytes).
        bytes memory long_bytes  =  new bytes(300);
        for(  uint i = 0  ;  i < 300  ;  i++  )  long_bytes[i]  =  "a";
        string memory long_message  =  string(long_bytes);
        assertGt( bytes(long_message).length, MAX_MESSAGE_LENGTH, "Test message should exceed max length" );

        // Build expected truncated message (first 280 bytes).
        bytes memory truncated_bytes  =  new bytes(MAX_MESSAGE_LENGTH);
        for(  uint i = 0  ;  i < MAX_MESSAGE_LENGTH  ;  i++  )  truncated_bytes[i]  =  "a";
        string memory expected_truncated  =  string(truncated_bytes);
        assertEq( bytes(expected_truncated).length, MAX_MESSAGE_LENGTH, "Expected truncated message should be exactly MAX_MESSAGE_LENGTH" );

        vm.expectEmit( true, true, true, true );
        emit Airdrop( address(this), protocol, address(0), amount, expected_truncated );

        provider_harness.airdrop{ value: amount }( protocol, IERC20(address(0)), amount, long_message );
    }


    // ━━━━  TRANSFER_FUNDING HELPERS  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    function _calc_context_hash( BondContext memory context ) internal view returns ( uint256 )
    {
        return HashLib.calc_context_hash( IBondRouteProtected(address(funding_caller)), context );
    }

    function _single_transfer( address to, IERC20 token, uint256 amount ) internal pure returns ( FundingTransfer[] memory transfers )
    {
        transfers  =  new FundingTransfer[](1);
        transfers[ 0 ]  =  FundingTransfer({ to: to, token: token, amount: amount });
    }

    function _encode_transfer_fundings_call( FundingTransfer[] memory transfers, BondContext memory context ) internal view returns ( bytes memory )
    {
        return abi.encodeCall( FundingCaller.transfer_fundings, ( IBondRoute(address(provider_harness)), transfers, context ) );
    }

    function _run_transfers( BondContext memory context, uint256 held_stake, uint256 held_msg_value, FundingTransfer[] memory transfers )
    internal returns ( uint256[] memory updated_indexes, uint256[] memory new_available_amounts, TransientExecutionState memory final_state )
    {
        TransientExecutionState memory initial_state  =  TransientExecutionState({
            context_hash:    _calc_context_hash( context ),
            held_stake:      held_stake,
            held_msg_value:  held_msg_value
        });

        bytes memory protocol_output;
        ( protocol_output, final_state )  =  provider_harness.exposed_run_execution_window( address(funding_caller), _encode_transfer_fundings_call( transfers, context ), initial_state );
        ( updated_indexes, new_available_amounts )  =  abi.decode( protocol_output, (uint256[], uint256[]) );
    }

    function _run_single_transfer( BondContext memory context, uint256 held_stake, uint256 held_msg_value, address to, IERC20 token, uint256 amount )
    internal returns ( uint256 updated_index, uint256 new_available, TransientExecutionState memory final_state )
    {
        ( uint256[] memory updated_indexes, uint256[] memory new_available_amounts, TransientExecutionState memory state )  =  _run_transfers( context, held_stake, held_msg_value, _single_transfer( to, token, amount ) );
        return ( updated_indexes[ 0 ], new_available_amounts[ 0 ], state );
    }

    /// @dev For revert tests: `vm.expectRevert` must directly precede the window call, so build its arguments beforehand.
    function _window_arguments( uint256 context_hash, BondContext memory context, address to, IERC20 token, uint256 amount )
    internal view returns ( bytes memory protocol_call, TransientExecutionState memory initial_state )
    {
        protocol_call  =  _encode_transfer_fundings_call( _single_transfer( to, token, amount ), context );
        initial_state  =  TransientExecutionState({ context_hash: context_hash, held_stake: 0, held_msg_value: 0 });
    }


    // ━━━━  TRANSFER_FUNDING TESTS: BASIC ERC20  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    function test_transfer_funding_pulls_erc20_from_user() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: dai, amount: 0 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        uint256 user_balance_before      =  usdc.balanceOf( USER );
        uint256 recipient_balance_before =  usdc.balanceOf( RECIPIENT );

        ( uint256 updated_index, uint256 new_available, )  =  _run_single_transfer( context, 0, 0, RECIPIENT, usdc, 1000e6 );

        assertEq( updated_index, 0, "Should return index 0" );
        assertEq( new_available, 0, "Should deplete funding" );
        assertEq( usdc.balanceOf( USER ), user_balance_before - 1000e6, "Should pull from user" );
        assertEq( usdc.balanceOf( RECIPIENT ), recipient_balance_before + 1000e6, "Should transfer to recipient" );
    }

    function test_transfer_funding_updates_context_hash() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: dai, amount: 0 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        uint256 initial_hash  =  _calc_context_hash( context );

        ( uint256 updated_index, uint256 new_available, TransientExecutionState memory final_state )  =  _run_single_transfer( context, 0, 0, RECIPIENT, usdc, 1000e6 );

        context.fundings[ updated_index ].amount  =  new_available;
        uint256 expected_new_hash  =  _calc_context_hash( context );

        assertEq( final_state.context_hash, expected_new_hash, "Should update context hash" );
        assertTrue( final_state.context_hash != initial_hash, "Hash should change" );
    }

    function test_transfer_funding_returns_updated_amounts() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: dai, amount: 0 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        ( uint256 updated_index, uint256 new_available, )  =  _run_single_transfer( context, 0, 0, RECIPIENT, usdc, 600e6 );

        assertEq( updated_index, 0, "Should return correct index" );
        assertEq( new_available, 400e6, "Should return remaining amount" );
    }


    // ━━━━  TRANSFER_FUNDING TESTS: SMART STAKE CONSUMPTION  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    function test_transfer_funding_uses_stake_first() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: usdc, amount: 100e6 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        uint256 user_balance_before      =  usdc.balanceOf( USER );
        uint256 recipient_balance_before =  usdc.balanceOf( RECIPIENT );

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 100e6, 0, RECIPIENT, usdc, 1000e6 );

        assertEq( usdc.balanceOf( USER ), user_balance_before - 900e6, "Should pull 900 from user" );
        assertEq( usdc.balanceOf( RECIPIENT ), recipient_balance_before + 1000e6, "Should transfer full 1000 to recipient" );
        assertEq( final_state.held_stake, 0, "Should consume all stake" );
    }

    function test_transfer_funding_erc20_with_matching_stake() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 500e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: usdc, amount: 1000e6 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        uint256 user_balance_before  =  usdc.balanceOf( USER );

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 1000e6, 0, RECIPIENT, usdc, 500e6 );

        assertEq( usdc.balanceOf( USER ), user_balance_before, "Should not pull from user" );
        assertEq( final_state.held_stake, 500e6, "Should leave 500 in stake" );
    }

    function test_transfer_funding_partial_from_stake_partial_from_user() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: usdc, amount: 300e6 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        uint256 user_balance_before  =  usdc.balanceOf( USER );

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 300e6, 0, RECIPIENT, usdc, 1000e6 );

        assertEq( usdc.balanceOf( USER ), user_balance_before - 700e6, "Should pull 700 from user" );
        assertEq( final_state.held_stake, 0, "Should consume all stake" );
    }


    // ━━━━  TRANSFER_FUNDING TESTS: NATIVE TOKEN  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    function test_transfer_funding_uses_msg_value_for_native() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: IERC20(address(0)), amount: 1 ether });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: usdc, amount: 0 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        uint256 recipient_balance_before  =  RECIPIENT.balance;

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 0, 1 ether, RECIPIENT, IERC20(address(0)), 1 ether );

        assertEq( RECIPIENT.balance, recipient_balance_before + 1 ether, "Should transfer native to recipient" );
        assertEq( final_state.held_msg_value, 0, "Should consume all msg.value" );
    }

    function test_transfer_funding_native_with_native_stake() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: IERC20(address(0)), amount: 2 ether });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: IERC20(address(0)), amount: 1 ether }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        uint256 recipient_balance_before  =  RECIPIENT.balance;

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 1 ether, 1 ether, RECIPIENT, IERC20(address(0)), 2 ether );

        assertEq( RECIPIENT.balance, recipient_balance_before + 2 ether, "Should transfer full 2 ETH" );
        assertEq( final_state.held_stake, 0, "Should consume stake first" );
        assertEq( final_state.held_msg_value, 0, "Should consume msg.value" );
    }


    // ━━━━  TRANSFER_FUNDING TESTS: MULTIPLE CALLS  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    function test_transfer_funding_multiple_calls_same_token() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: dai, amount: 0 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        FundingTransfer[] memory transfers  =  new FundingTransfer[](2);
        transfers[ 0 ]  =  FundingTransfer({ to: RECIPIENT, token: usdc, amount: 400e6 });
        transfers[ 1 ]  =  FundingTransfer({ to: RECIPIENT, token: usdc, amount: 300e6 });

        ( , uint256[] memory new_available_amounts, )  =  _run_transfers( context, 0, 0, transfers );

        assertEq( new_available_amounts[ 0 ], 600e6, "Should have 600 remaining after first call" );
        assertEq( new_available_amounts[ 1 ], 300e6, "Should have 300 remaining" );
        assertEq( usdc.balanceOf( RECIPIENT ), 700e6, "Should transfer total 700" );
    }

    function test_transfer_funding_depletes_funding_correctly() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: dai, amount: 0 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        ( , uint256 new_available, )  =  _run_single_transfer( context, 0, 0, RECIPIENT, usdc, 1000e6 );

        assertEq( new_available, 0, "Should fully deplete funding" );
    }


    // ━━━━  TRANSFER_FUNDING TESTS: VALIDATION  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    function test_transfer_funding_reverts_on_context_mismatch() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: dai, amount: 0 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        uint256 calculated_hash  =  _calc_context_hash( context );
        ( bytes memory protocol_call, TransientExecutionState memory initial_state )  =  _window_arguments( 0x1234, context, RECIPIENT, usdc, 1000e6 );

        vm.expectRevert( abi.encodeWithSelector( Forbidden.selector, address(funding_caller), calculated_hash, 0x1234 ) );
        provider_harness.exposed_run_execution_window( address(funding_caller), protocol_call, initial_state );
    }

    function test_transfer_funding_reverts_on_insufficient_funding() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: dai, amount: 0 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        ( bytes memory protocol_call, TransientExecutionState memory initial_state )  =  _window_arguments( _calc_context_hash( context ), context, RECIPIENT, usdc, 1500e6 );

        vm.expectRevert( abi.encodeWithSelector( InsufficientFunding.selector, address(usdc), 1000e6, 1500e6 ) );
        provider_harness.exposed_run_execution_window( address(funding_caller), protocol_call, initial_state );
    }

    function test_transfer_funding_reverts_on_token_not_in_fundings() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: dai, amount: 0 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        ( bytes memory protocol_call, TransientExecutionState memory initial_state )  =  _window_arguments( _calc_context_hash( context ), context, RECIPIENT, weth, 100e18 );

        vm.expectRevert( abi.encodeWithSelector( InsufficientFunding.selector, address(weth), 0, 100e18 ) );
        provider_harness.exposed_run_execution_window( address(funding_caller), protocol_call, initial_state );
    }

    function test_transfer_funding_reverts_on_zero_address() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: usdc, amount: 0 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        ( bytes memory protocol_call, TransientExecutionState memory initial_state )  =  _window_arguments( _calc_context_hash( context ), context, address(0), usdc, 1000e6 );

        vm.expectRevert( abi.encodeWithSelector( Invalid.selector, "to", 0 ) );
        provider_harness.exposed_run_execution_window( address(funding_caller), protocol_call, initial_state );
    }

    function test_transfer_funding_zero_amount_returns_early() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: usdc, amount: 0 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        // Transfer zero amount - should return early with original available amount.
        ( uint256 updated_index, uint256 new_available, )  =  _run_single_transfer( context, 0, 0, RECIPIENT, usdc, 0 );

        assertEq( updated_index, 0, "Should return correct index" );
        assertEq( new_available, 1000e6, "Should return original available amount" );
    }


    // ━━━━  TRANSFER_FUNDING TESTS: HELD STATE UPDATES  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    function test_transfer_funding_updates_held_state() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: usdc, amount: 500e6 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 500e6, 0, RECIPIENT, usdc, 300e6 );

        assertEq( final_state.held_stake, 200e6, "Should update held stake" );
    }


    // ━━━━  CRITICAL: STAKE + NATIVE FUNDING COMBINATIONS  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    function test_transfer_funding_stake_greater_than_funding_erc20() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 500e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: usdc, amount: 1000e6 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        uint256 user_balance_before  =  usdc.balanceOf( USER );

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 1000e6, 0, RECIPIENT, usdc, 500e6 );

        assertEq( usdc.balanceOf( USER ), user_balance_before, "Should not pull from user" );
        assertEq( usdc.balanceOf( RECIPIENT ), 500e6, "Should transfer 500 to recipient" );
        assertEq( final_state.held_stake, 500e6, "Should leave 500 stake for refund" );
    }

    function test_transfer_funding_stake_less_than_funding_erc20() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: usdc, amount: 200e6 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        uint256 user_balance_before  =  usdc.balanceOf( USER );

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 200e6, 0, RECIPIENT, usdc, 1000e6 );

        assertEq( usdc.balanceOf( USER ), user_balance_before - 800e6, "Should pull 800 from user" );
        assertEq( usdc.balanceOf( RECIPIENT ), 1000e6, "Should transfer full 1000 to recipient" );
        assertEq( final_state.held_stake, 0, "Should consume all stake" );
    }

    function test_transfer_funding_consumed_less_than_stake() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: usdc, amount: 1000e6 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 1000e6, 0, RECIPIENT, usdc, 300e6 );

        assertEq( final_state.held_stake, 700e6, "Should leave 700 stake for refund" );
    }

    function test_transfer_funding_consumed_greater_than_stake() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 2000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: usdc, amount: 500e6 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        uint256 user_balance_before  =  usdc.balanceOf( USER );

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 500e6, 0, RECIPIENT, usdc, 1500e6 );

        assertEq( usdc.balanceOf( USER ), user_balance_before - 1000e6, "Should pull 1000 from user" );
        assertEq( final_state.held_stake, 0, "Should consume all stake" );
    }

    function test_transfer_funding_native_msg_value_fully_consumed() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: IERC20(address(0)), amount: 1 ether });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: usdc, amount: 0 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 0, 1 ether, RECIPIENT, IERC20(address(0)), 1 ether );

        assertEq( final_state.held_msg_value, 0, "Should consume all msg.value" );
    }

    function test_transfer_funding_native_msg_value_partially_consumed() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: IERC20(address(0)), amount: 2 ether });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: usdc, amount: 0 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 0, 2 ether, RECIPIENT, IERC20(address(0)), 0.8 ether );

        assertEq( final_state.held_msg_value, 1.2 ether, "Should leave 1.2 ETH for refund" );
    }

    function test_transfer_funding_native_stake_greater_than_funding() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: IERC20(address(0)), amount: 1 ether });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: IERC20(address(0)), amount: 3 ether }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 3 ether, 0, RECIPIENT, IERC20(address(0)), 1 ether );

        assertEq( final_state.held_stake, 2 ether, "Should leave 2 ETH stake for refund" );
        assertEq( RECIPIENT.balance, 1 ether, "Should transfer 1 ETH to recipient" );
    }

    function test_transfer_funding_native_stake_less_than_funding() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: IERC20(address(0)), amount: 3 ether });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: IERC20(address(0)), amount: 1 ether }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 1 ether, 2 ether, RECIPIENT, IERC20(address(0)), 3 ether );

        assertEq( final_state.held_stake, 0, "Should consume all stake" );
        assertEq( final_state.held_msg_value, 0, "Should consume all msg.value" );
        assertEq( RECIPIENT.balance, 3 ether, "Should transfer 3 ETH to recipient" );
    }

    function test_transfer_funding_native_stake_and_msg_value_partial_consumption() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: IERC20(address(0)), amount: 5 ether });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: IERC20(address(0)), amount: 2 ether }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        ( , , TransientExecutionState memory final_state )  =  _run_single_transfer( context, 2 ether, 3 ether, RECIPIENT, IERC20(address(0)), 2.5 ether );

        assertEq( final_state.held_stake, 0, "Should consume all stake" );
        assertEq( final_state.held_msg_value, 2.5 ether, "Should leave 2.5 ETH msg.value for refund" );
        assertEq( RECIPIENT.balance, 2.5 ether, "Should transfer 2.5 ETH to recipient" );
    }


    // ━━━━  REENTRANCY  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

    function test_transfer_funding_reverts_on_reentrancy() public
    {
        TokenAmount[] memory fundings  =  new TokenAmount[](1);
        fundings[ 0 ]  =  TokenAmount({ token: usdc, amount: 1000e6 });

        BondContext memory context  =  BondContext({
            user:                 USER,
            stake:                TokenAmount({ token: dai, amount: 100e6 }),
            fundings:             fundings,
            creation_block:       block.number,
            creation_timestamp:   block.timestamp
        });

        bytes memory reentrancy_call  =  abi.encodeCall(
            provider_harness.transfer_funding,
            ( RECIPIENT, usdc, 100e6, context )
        );
        usdc.set_reentrancy_call( address(provider_harness), reentrancy_call );

        vm.prank( USER );
        usdc.approve( address(provider_harness), 1000e6 );

        ( , uint256 new_available, )  =  _run_single_transfer( context, 0, 0, RECIPIENT, usdc, 300e6 );

        assertEq( new_available, 700e6, "Outer transfer_funding should complete" );
        assertFalse( usdc.did_reentrancy_succeed(), "Reentrancy attack should fail - missing reentrancy guard!" );
    }
}
