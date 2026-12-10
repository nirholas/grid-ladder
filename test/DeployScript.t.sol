// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";

import {GridLadderHook} from "src/hooks/GridLadderHook.sol";
import {DeployGridLadder} from "script/Deploy.s.sol";
import {ForgeTest} from "./utils/ForgeTest.sol";

/**
 * @notice Proves `script/Deploy.s.sol` hands the hook the ladders and share token it was given in the environment.
 * The script once declared them as unset state variables of a type Solidity does not have, so it neither compiled
 * nor could have passed real constructor arguments.
 */
contract DeployScriptTest is ForgeTest {
    uint160 internal constant FLAGS = uint160(
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
            | Hooks.BEFORE_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG
    );

    function setUp() public {
        setUpForge();
    }

    function test_readsTheLaddersAndTheShareTokenFromTheEnvironmentAndTheHookAcceptsThem() public {
        vm.setEnv("BID_BASE_X96", "78435880889121693513921069056");
        vm.setEnv("BID_STEP_X96", "79228162514264339242811392");
        vm.setEnv("BID_FLOOR_X96", "39614081257132168796771975168");
        vm.setEnv("BID_BAND_SIZE", "1000000000000000000");
        vm.setEnv("ASK_BASE_X96", "80020444139406981673166831616");
        vm.setEnv("ASK_STEP_X96", "79228162514264339242811392");
        vm.setEnv("ASK_FLOOR_X96", "43575489382845389194886381568");
        vm.setEnv("ASK_BAND_SIZE", "1000000000000000000");
        vm.setEnv("SHARE_NAME", "Ladder LP");
        vm.setEnv("SHARE_SYMBOL", "LADDER-LP");

        DeployGridLadder script = new DeployGridLadder();
        (GridLadderHook.Ladder memory bid, GridLadderHook.Ladder memory ask, string memory name, string memory symbol) =
            script.termsFromEnv();

        assertEq(bid.baseX96, 78435880889121693513921069056);
        assertEq(bid.stepX96, 79228162514264339242811392);
        assertEq(bid.floorX96, 39614081257132168796771975168);
        assertEq(bid.bandSize, 1e18);
        assertEq(ask.baseX96, 80020444139406981673166831616);
        assertEq(ask.floorX96, 43575489382845389194886381568);
        assertEq(name, "Ladder LP");
        assertEq(symbol, "LADDER-LP");

        // The constructor takes exactly what the script read, so a deploy cannot revert on a zero ladder.
        GridLadderHook hook = GridLadderHook(
            deployHookTo(
                "src/hooks/GridLadderHook.sol:GridLadderHook",
                FLAGS,
                abi.encode(address(manager), bid, ask, name, symbol)
            )
        );
        (uint256 bidBase,,,) = hook.bid();
        (uint256 askBase,,,) = hook.ask();
        assertEq(bidBase, bid.baseX96);
        assertEq(askBase, ask.baseX96);
        assertEq(hook.name(), "Ladder LP");
        assertEq(hook.symbol(), "LADDER-LP");
    }
}
