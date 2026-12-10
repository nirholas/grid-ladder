# GridLadder

GridLadder is a Uniswap v4 hook that gives a pool a bid and an ask instead of one price: two independent stepped price ladders, read from how much currency0 the hook holds, so sellers fill against the bid, buyers fill against the ask, and the gap between them stays in the reserves as the providers' revenue. The two ladders and the share token are fixed at deployment, one hook serves one pool, and it has no owner. Unaudited.

- **Site:** https://grid-ladder.pages.dev
- **Catalogue:** https://hookforge.pages.dev
- **Contract:** [`src/hooks/GridLadderHook.sol`](src/hooks/GridLadderHook.sol)
- **Licence:** Apache-2.0

## What it does

| | |
| --- | --- |
| Pricing | Two ladders, a bid (what the pool pays for currency0) and an ask (what it charges). Each is `baseX96 - floor(reserve0 / bandSize) * stepX96`, never below `floorX96`, in currency1 per currency0 as a Q96 number. |
| Which side a swap fills | Selling currency0 into the pool fills against the bid, buying currency0 fills against the ask. A swap walks band by band, so one swap can cross at most 256 bands (`MAX_STEPS`), else `SwapTooLarge()`. |
| Callbacks | `beforeInitialize`, `beforeAddLiquidity`, `beforeRemoveLiquidity`, `beforeSwap`, `beforeSwapReturnsDelta` (5 of 14). Mask `0x2a88`. |
| Fee | None as a separate parameter. The spread is the revenue: a swap that crosses it leaves more in the reserves than the mid would. The pool key's `fee` field is never charged. |
| Where the funds sit | In the hook, as ERC-6909 claims on the `PoolManager`. Providers hold an ERC-20 share token and burn it to withdraw pro rata. |
| Pools served | Exactly one. The first pool that initializes with the hook binds it. |
| Admin | None. No owner, pause, upgrade path or setter for the ladders. |

## How it works

An AMM curve has one price at any moment and both sides of the market trade against it, so a pool cannot say what a quoting desk says: I buy at this and sell at that, and the gap is my pay. A fee is not that gap. A fee is symmetric and proportional, so raising it makes the pool equally unwilling to trade both ways, which is not what a desk that is long and wants to get flat is after. A spread can be moved on one side only.

GridLadder holds two ladders and each has its own `baseX96`, `stepX96`, `floorX96` and `bandSize`. The price a ladder quotes is a function of the hook's reserve of currency0 (`reserve0`): `baseX96` while `reserve0` is under one band, then `stepX96` lower for every whole `bandSize` of currency0 the pool holds, until it reaches `floorX96` and stays there. The division by `bandSize` rounds down on purpose, so a ladder is a staircase rather than a slope. Prices are Q96, so a value of `2**96` is 1 raw unit of currency1 per raw unit of currency0 (raw units, so the tokens' decimals are part of the number), and `bandSize` is in raw units of currency0.

When someone sells currency0 to the pool its inventory rises, so both ladders step down: the pool bids less for more of the same thing, and asks less too. When someone buys, inventory falls and both step up. Set the two ladders symmetrically and the pool is a stepped pool with a spread. Set them apart (a keen bid and a wide ask) and it leans to buy rather than sell.

A swap is quoted by walking the ladder it fills against, band by band. Selling prices each unit at the bid for the inventory the pool holds when it takes that unit. Buying prices each unit at the ask for the inventory left once it has been handed over, so selling a unit and buying it straight back uses the same inventory point on both legs and costs the spread. Rounding favours the pool. `quote(zeroForOne, exactInput, amount)` returns what a swap will settle at, `bidAtX96(reserve0)` and `askAtX96(reserve0)` return either ladder at any inventory, and `currentBidX96()`, `currentAskX96()` and `currentSpreadX96()` return where the pool stands now.

The hook replaces the swap in `beforeSwap`: it takes the specified amount, settles the quoted amount and returns a delta, so v4's own swap step has nothing left to price. Liquidity does not use ticks. Providers call `addLiquidity` and `removeLiquidity` on the hook itself (the `PoolManager` path reverts with `LiquidityOnlyViaHook`). The first deposit mints the geometric mean of what it supplied (1000 shares locked in the hook for good), later deposits are trimmed to the reserve ratio (rounded up, so a deposit never pays less than its shares are worth), a deposit into a pool that has sold out of one currency joins the other side in proportion and takes none of the empty one, and shares go to the account that called `addLiquidity`.

The constructor refuses a book that crosses. The ask must be at or above the bid at every inventory, and comparing the two base prices and the two floors is not enough, because an ask can start above the bid, finish above it and fall below it in between if it steps faster. The constructor therefore walks the ask ladder's band edges, where the gap is smallest, and reverts with `CrossedBook()` at the first one that is below the bid. An ask ladder with more than 4096 bands between its base and its floor is refused with `LadderTooFine()`, because it cannot be checked at deployment.

## Prior art

Bancor's Carbon quotes independent, asymmetric bid and ask curves and is the direct ancestor of this idea, off v4 and as per-user strategies rather than a pool. Uniswap v4's own range orders express one side at a time. A single fungible v4 pool that quotes two independent inventory-stepped ladders, so providers share one book with a real spread, is the contribution here.

## Where it does not help

Two ladders are not a conservative curve. There is no single invariant a swap preserves, so the arbitrage-free reasoning that applies to constant-function market makers does not apply, and a spread set too thin is a loss to whoever trades against it: the constructor only guarantees the ask is not below the bid, not that the spread covers anything. The bands are fixed at deployment, so a pool whose inventory leaves the configured range keeps quoting its floor price (when inventory has risen past the ladder) or its base price (when it has fallen to under one band) on that side until its reserves run out. It is a market maker's tool and it wants a market maker's attention.

## Using it

The two ladders and the share token are constructor arguments, fixed for the life of the hook. Deploy one hook per pool, initialize the pool with the hook's address in the key, then seed it through the hook.

```solidity
uint256 Q96 = 1 << 96;

// Bid 0.99 stepping down 0.001 per 1e18 of currency0 held, to a floor of 0.50.
GridLadderHook.Ladder memory bid = GridLadderHook.Ladder({
    baseX96: (Q96 * 99) / 100, stepX96: Q96 / 1_000, floorX96: Q96 / 2, bandSize: 1e18
});
// Ask 1.01 stepping the same, to a floor of 0.55.
GridLadderHook.Ladder memory ask = GridLadderHook.Ladder({
    baseX96: (Q96 * 101) / 100, stepX96: Q96 / 1_000, floorX96: (Q96 * 55) / 100, bandSize: 1e18
});

GridLadderHook hook = new GridLadderHook{salt: salt}(poolManager, bid, ask, "Grid LP", "GRID-LP");

poolManager.initialize(key, startingSqrtPriceX96); // key.hooks = IHooks(address(hook))

// Liquidity goes through the hook, not the PoolManager.
hook.addLiquidity(
    BaseCustomAccounting.AddLiquidityParams({
        amount0Desired: 50e18,
        amount1Desired: 100e18,
        amount0Min: 0,
        amount1Min: 0,
        deadline: block.timestamp + 1,
        tickLower: 0,
        tickUpper: 0,
        userInputSalt: bytes32(0)
    })
);
```

On a live chain the hook address must carry the flag bits, so `script/Deploy.s.sol` mines a CREATE2 salt and reads the ladders from the environment (see Deploy below). Swaps then go through any v4 router; read `hook.quote(zeroForOne, exactInput, amount)` first.

### Parameters

Each of `bid` and `ask` is a `Ladder` with four fields.

| Field | Unit | Limits |
| --- | --- | --- |
| `baseX96` | Price at the top of the ladder, in currency1 per currency0 times `2**96` (raw units). | Non-zero and at least `floorX96`, else `InvalidLadder()`. |
| `stepX96` | How far the price falls per band. `0` makes the ladder flat at its base. | Any. A step that is large against `baseX96 - floorX96` reaches the floor in few bands. |
| `floorX96` | The price the ladder bottoms out at. | Non-zero and at most `baseX96`, else `InvalidLadder()`. |
| `bandSize` | Width of one band, in raw units of currency0. | Non-zero, else `InvalidLadder()`. |

Across the two ladders the ask must be at or above the bid at every inventory (`CrossedBook()`), and the ask may have at most 4096 bands from base to floor (`LadderTooFine()`). `shareName` and `shareSymbol` name the ERC-20 liquidity share token and may be any strings.

Because the price reads the hook's absolute currency0 reserve, the opening reserves decide where on the ladder the pool starts: 50 units of currency0 in a pool with 1-unit bands opens 50 bands down. The `sqrtPriceX96` passed to `initialize` is not read by the pool. A pool with no liquidity cannot be quoted (`NoLiquidity()`).

## What it does not do

- It does not hold the pool's price still when liquidity changes. Both ladders read the hook's currency0 reserve, so a deposit raises it and lowers both quotes, and a withdrawal does the opposite, with nobody trading.
- It does not stop quoting at the end of a ladder. Past the last band the price is the floor.
- It does not preserve an invariant across a swap, so it does not behave like a constant-product pool and is not priced by one.
- It does not guarantee the spread is wide enough. It only refuses an ask that is below the bid.
- It does not let the ladders, step sizes or share token change after deployment, and has no owner to change anything.
- It does not serve more than one pool. A second `initialize` with the same hook reverts (`AlreadyInitialized`), so deploy one hook per pool.
- It does not use ticks or ranges, and it does not charge the pool key's `fee`.
- It does not credit anyone but the caller of `addLiquidity`. Shares are minted to `msg.sender`.

## What it reverts with

| Error | Meaning |
| --- | --- |
| `AlreadyInitialized()` | Hook was already initialized. |
| `AmountTooSmall()` | A deposit was too small to mint any shares, or a withdrawal too small to return anything. |
| `CrossedBook()` | The ask must be at or above the bid at every inventory, or the pool pays people to round-trip it. |
| `ERC20InsufficientAllowance(address,uint256,uint256)` | Indicates a failure with the `spender`’s `allowance`. Used in transfers. |
| `ERC20InsufficientBalance(address,uint256,uint256)` | Indicates an error related to the current `balance` of a `sender`. Used in transfers. |
| `ERC20InvalidApprover(address)` | Indicates a failure with the `approver` of a token to be approved. Used in approvals. |
| `ERC20InvalidReceiver(address)` | Indicates a failure with the token `receiver`. Used in transfers. |
| `ERC20InvalidSender(address)` | Indicates a failure with the token `sender`. Used in transfers. |
| `ERC20InvalidSpender(address)` | Indicates a failure with the `spender` to be approved. Used in approvals. |
| `ExpiredPastDeadline()` | A liquidity modification order was attempted to be executed after the deadline. |
| `InsufficientInitialLiquidity()` | The first deposit must exceed the permanently locked minimum. |
| `InsufficientReserves()` | The pool has run out of the currency being bought. |
| `InvalidLadder()` | A ladder was configured with a zero band, a zero price, or a floor above its base. |
| `InvalidNativePayer(address)` | The native currency was settled on behalf of a `payer` other than the contract paying it. |
| `InvalidNativeValue()` | Native currency was not sent with the correct amount. |
| `LiquidityOnlyViaHook()` | Liquidity was attempted to be added or removed via the `PoolManager` instead of the hook. |
| `NoLiquidity()` | A quote was requested against an empty pool. |
| `PoolNotInitialized()` | Pool was not initialized. |
| `SafeERC20FailedOperation(address)` | An operation with an ERC-20 token failed. |
| `SwapTooLarge()` | The swap would cross more than `MAX_STEPS` bands. |
| `TooMuchSlippage()` | Principal delta of liquidity modification resulted in too much slippage. |

## The callbacks it claims

Uniswap v4 reads a hook's permissions from the low fourteen bits of its own address, which is why deploying one means mining a CREATE2 salt. This hook claims 5 of the fourteen:

- `beforeInitialize`
- `beforeAddLiquidity`
- `beforeRemoveLiquidity`
- `beforeSwap`
- `beforeSwapReturnsDelta`

Mask: `0x2a88`, so every deployment of this hook has an address ending in those bits.

## It says what it is, on-chain

Every hook in this family implements `IHookMetadata`: four view functions that let an indexer, a wallet, a router or an agent identify a hook from its address alone, with no registry in the loop.

```bash
cast call $HOOK "hookName()(string)"    # GridLadder
cast call $HOOK "hookVersion()(string)" # 1.0.0
cast call $HOOK "specURI()(string)"     # the machine-readable manifest
cast call $HOOK "hookTags()(string[])"  # curve, custom-curve, market-making, spread, inventory
```

The manifest this repository ships as [`hook.json`](hook.json) is what `specURI()` points at.

## Build and test

```bash
git clone --recurse-submodules https://github.com/nirholas/grid-ladder
cd grid-ladder
forge build
forge test
```

Foundry (the tests here run on 1.10.1), Solidity 0.8.26, EVM version `cancun` (Uniswap v4 requires transient storage).

## Deploy

```bash
# Dry run: mines the salt and prints the address without sending anything.
forge script script/Deploy.s.sol --rpc-url $RPC_URL

# For real.
forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --verify
```

Needs `PRIVATE_KEY`, the ladder variables `BID_BASE_X96`, `BID_STEP_X96`, `BID_FLOOR_X96`, `BID_BAND_SIZE`, `ASK_BASE_X96`, `ASK_STEP_X96`, `ASK_FLOOR_X96`, `ASK_BAND_SIZE`, and `SHARE_NAME`, `SHARE_SYMBOL` in the environment (copy `.env.example`) and a funded deployer on the target chain. See [`docs/deploying.md`](docs/deploying.md).

## Status

**Unaudited.** It extends OpenZeppelin's `BaseCustomCurve` hook base and is tested against a real `PoolManager` (23 Foundry tests, two of them fuzzed). No third party has reviewed it. Read "where it does not help" above before putting money behind it. Not affiliated with Uniswap Labs.

## FAQ

### What is GridLadder and how is it different from setting a fee?

It is a Uniswap v4 hook that prices a pool from two ladders, a bid and an ask. A fee is symmetric, so raising it makes the pool less willing to trade in both directions. Two ladders can be moved independently, so a pool that wants to sell more than it buys can quote a wider ask than bid, and the gap between them is the providers' revenue.

### How is the bid or ask price computed?

`baseX96 - floor(reserve0 / bandSize) * stepX96`, never below `floorX96`, where `reserve0` is the hook's reserve of currency0. Selling currency0 into the pool fills against the bid, buying it fills against the ask. `bidAtX96(reserve0)` and `askAtX96(reserve0)` return either ladder at any inventory.

### What units are the prices and band sizes in?

Prices are currency1 per currency0 multiplied by `2**96`, in raw token units, so token decimals are part of the number (a pair of 18-decimal tokens priced at 1 is `2**96`). `bandSize` is in raw units of currency0.

### Can the ask be below the bid?

No. The constructor walks the ask ladder's band edges and reverts with `CrossedBook()` if the ask is below the bid at any inventory, including when only the base prices and floors look ordered. An earlier version compared just those two ends and accepted an ask that fell faster than the bid in between. An ask ladder with more than 4096 bands to its floor is refused with `LadderTooFine()`.

### Can the ladders be changed after deployment?

No. There is no owner and no function that writes a ladder. To change a ladder, deploy a new hook.

### What happens when the pool's inventory goes past the ladder?

The ladder keeps quoting. Past its last band the price is `floorX96`, for any size, and with under one band of currency0 left it is `baseX96`. The pool stops only when it runs out of the currency being bought (`InsufficientReserves()`), or when one swap would cross more than 256 bands (`SwapTooLarge()`).

### Does adding liquidity move the price?

Yes. Both ladders read the hook's absolute currency0 reserve, not how far it has moved since opening, so a deposit that raises it lowers both quotes and a withdrawal raises them. The opening deposit also decides where on the ladder the pool starts.

### Can one deployment serve several pools?

No. The hook binds to the first pool that initializes with it and refuses a second one. Deploy one hook per pool, each with its own ladders and share token.

### Is it audited or deployed, and how do I deploy it?

It is unaudited, and nothing in this repository is a deployment: `hook.json` lists no deployed addresses. Set `BID_BASE_X96`, `BID_STEP_X96`, `BID_FLOOR_X96`, `BID_BAND_SIZE`, the four matching `ASK_` variables, `SHARE_NAME` and `SHARE_SYMBOL` (see `.env.example` for a worked set) plus `PRIVATE_KEY` and `RPC_URL`, then run `forge script script/Deploy.s.sol --rpc-url $RPC_URL` for a dry run and add `--broadcast --verify` to send it. `test/DeployScript.t.sol` proves the script's arguments are the ones the hook constructor accepts. An earlier version of the script did not compile at all (it declared the ladders with a type that does not exist in Solidity).

<!-- three.ws:growth -->
## More from the same author

- [All repositories by nirholas](https://github.com/nirholas/nirholas#readme): the full catalog, grouped by topic
- [three.ws](https://three.ws): the platform for 3D AI agents with Solana wallets, a skill marketplace and x402 payments
- Questions or ideas: [open an issue](https://github.com/nirholas/grid-ladder/issues) or [start a discussion](https://github.com/nirholas/grid-ladder/discussions)

<!-- /three.ws:growth -->

<!-- nirholas:watermark -->

---

<p align="center">
  Built by <a href="https://github.com/nirholas"><b>nirholas</b></a> · <a href="https://x.com/nichxbt">@nichxbt</a> · <a href="https://github.com/nirholas">github.com/nirholas</a>
</p>

<!-- /nirholas:watermark -->
