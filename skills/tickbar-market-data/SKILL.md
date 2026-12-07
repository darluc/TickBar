---
name: tickbar-market-data
description: Query live stock quotes, 20-ETF basket snapshots (with active buy/sell trade-size bands), archived basket history sessions, and ETF basket behavioral analysis (intraday pulses, regime windows, share-delta flow cross-validation, and 5-minute habit matrix) from a local TickBar app via loopback MCP. Use when the user mentions TickBar MCP, ETF turnover/large-order flows, basket history, or ad-hoc quotes outside a watchlist.
---

# TickBar market data (local MCP)

## Prerequisites

- TickBar is running on the same Mac.
- **Settings → General → Local MCP** is enabled.
- Use endpoint `http://127.0.0.1:18766/mcp` and the Bearer token from settings (Keychain).

## Tools

### `get_stock_quotes`

- `market`: `a`, `hk`, `us`, or `kr` (not `crypto`).
- `codes`: up to 20 symbol strings; keep leading zeros for HK codes.
- Response includes `partial`, per-symbol `missing`/`stale`, `quoteTime` vs `retrievedAt`, and `session` for US extended hours.
- Do not treat missing symbols as price zero.

### `get_etf_snapshot`

- No arguments.
- **`turnoverStatistics`**: `totalTurnoverYuan` (sum of covered ETF day turnover), `cumulativeTurnoverYuan` (intraday basket cumulative at the latest minute edge), `liveMinuteSlot`, coverage counts — all in CNY yuan.
- **`historicalComparison`**: `referencePreviousYuan` and `referenceAverageYuan` at the same minute slot; `paceVsPrevious` / `paceVsAverage` are ratios (`0.05` = +5%). `averageBaselineDays` is the number of complete sessions used for the mean (up to 20, min 3).
- **`tradeSizeBands`**: `small` / `medium` / `large` with `turnoverYuan`, `shareOfClassified`, optional `activeBuyYuan` / `activeSellYuan` / `netBuyYuan`, `hasDirectionalBreakdown`, and `thresholdDescription`. Missing `tradeSizeBands` or `nil` directional fields must not be treated as zero.
- **`rows`**: per-ETF turnover and share of basket.
- `sessionDay` / `status` for session date and refresh state; do not treat missing bands as zero.

### `get_etf_basket_history_days`

- No arguments.
- Returns `{ enabled, days }` listing locally archived (and iCloud-synced when enabled) trading days in `yyyy-MM-dd`.

### `get_etf_basket_history_session`

- Argument: `sessionDay` (`yyyy-MM-dd` in `Asia/Shanghai`, required).
- Returns the same schema as `get_etf_snapshot` with `isHistoricalSession: true`, minute-reconciled `tradeSizeBands` (plus directional `activeBuyYuan` / `activeSellYuan` / `netBuyYuan` when recorded; pre-`2026.3.0` archives have `hasDirectionalBreakdown: false` and `nil` directional fields), and `rows: []`.

### `get_etf_basket_analysis`

- Optional arguments:
  - `sessionDay`: `yyyy-MM-dd` for `singleDay` analysis (defaults to latest live or archived session).
  - `daysLimit`: `1...30` sessions to include in `multiDay` and `intradayHabit5m` (default `14`).
  - `shareAlignment`: `"nextDay"` (default, T+1 share snapshot delta paired to T turnover to account for T+1 share settlement) or `"sameDay"`.
  - `includeHeatmapCells`: boolean (default `false`; set `true` to include the full per-day 48×5m `heatmapRows` matrix).
- **`singleDay`**: `regimePattern` (`tailRaid`, `openingSupport`, `afternoonIgnition`, `middayBurst`, `balanced`), 5-window `regimeWindows`, consecutive high-intensity `pulseClusters`, plus day-level `largeActiveBuyYuan` / `largeActiveSellYuan` / `largeNetBuyYuan` when directional data is present.
- **`multiDay`**: multi-session rows cross-validated against basket share deltas (`flowRegime`: `netAccumulation`, `intradayChurn`, `netDistribution`, `quietInflow`, `quietOutflow`, `quietWait`, `unpaired`).
- **`intradayHabit5m`**: 48 five-minute buckets across A-share trading hours with `meanLargeYuan`, `meanLargeRatio`, and `meanLargeNetBuyYuan` (computed only from sessions with directional data; never diluted by `nil` legacy archives).

## Rate behavior

TickBar shares the same upstream gates as the UI. Repeated calls within ~15s reuse cached quote rows; the 20-ETF basket auto-refreshes every 30 minutes in the background while A-shares are open, and MCP on-demand refreshes when the ETF panel/analysis window is hidden are throttled by the monitor’s `pollDelay`.
