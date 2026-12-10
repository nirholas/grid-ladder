# Integrating GridLadder

## From Solidity

```solidity
import {GridLadderHook} from "grid-ladder/src/hooks/GridLadderHook.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

PoolKey memory key = PoolKey({
    currency0: currencyA,          // must sort below currency1
    currency1: currencyB,
    fee: 3000,
    tickSpacing: 60,
    hooks: IHooks(address(hook))
});

// The ladders and share token are constructor arguments. Prices are currency1 per currency0 times 2**96
// (raw units); bandSize is in raw units of currency0. Bid 0.99 falling 0.001 per 1e18 held to 0.50,
// ask 1.01 falling the same to 0.55. The ask must stay at or above the bid at every inventory.
uint256 Q96 = 1 << 96;
GridLadderHook.Ladder memory bid = GridLadderHook.Ladder({
    baseX96: (Q96 * 99) / 100, stepX96: Q96 / 1_000, floorX96: Q96 / 2, bandSize: 1e18
});
GridLadderHook.Ladder memory ask = GridLadderHook.Ladder({
    baseX96: (Q96 * 101) / 100, stepX96: Q96 / 1_000, floorX96: (Q96 * 55) / 100, bandSize: 1e18
});
// Deployed to an address carrying the 0x2a88 flag bits (see deploying.md).
GridLadderHook hook = new GridLadderHook{salt: salt}(poolManager, bid, ask, "Grid LP", "GRID-LP");

poolManager.initialize(key, startingSqrtPriceX96); // the pool ignores the price

// Liquidity goes through the hook (the PoolManager path reverts with LiquidityOnlyViaHook).
// Ticks are ignored. Shares are minted to msg.sender.
hook.addLiquidity(params);
```

`fee` in the key is never charged: the spread is the revenue. One hook serves one pool, and a second `initialize` with it is rejected. Quote before you trade with `hook.quote(zeroForOne, exactInput, amount)`.

## From TypeScript

`@hookforge/sdk` is not published to npm. Build it from a clone of [HookForge](https://github.com/nirholas/hookforge) (`npm run build -w @hookforge/registry -w @hookforge/sdk`).

```ts
import {getHook, hookAddress, poolKeyFor, poolId} from "@hookforge/sdk";

const hook = getHook("grid-ladder");
const address = hookAddress("grid-ladder", 8453);              // Base
const key = poolKeyFor({
  hook: address,
  currencyA: USDC,
  currencyB: WETH,
  tickSpacing: 60,
});
console.log(poolId(key));
```

## Identifying the hook from an address

Any caller holding only a hook address can find out what it is, without a registry:

```solidity
IHookMetadata(hookAddress).hookName();   // "GridLadder"
IHookMetadata(hookAddress).specURI();    // points at hook.json
```

The permission bits are in the address itself, so a caller can also decode what the hook participates in with no call at all:

```ts
import {permissionsOf} from "@hookforge/sdk";
permissionsOf(address);
```

## Things that will bite you

- **Deterministic addresses are not deployments.** An address published before a deploy is where the hook *will* be. There is no code at it until the deploy runs.

More at https://grid-ladder.pages.dev.
