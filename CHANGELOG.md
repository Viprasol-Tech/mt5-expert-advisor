# Changelog

All notable changes to this project are documented here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed
- **Crossover read used the forming bar.** `ReadBuf` copied shifts 0-2 into a non-series
  array, where index 0 is the *oldest* value, so "previous" was the still-forming bar and the
  pair compared the last closed bar with the live one. It now copies shifts 1 and 2 only, so
  signals really are evaluated on two closed bars.
- **Attach tick traded mid-bar.** The bar clock started at 0, so the first tick after attaching
  looked like a new bar. The first tick now only seeds the clock, and the first evaluation waits
  for the next bar to open.
- **Risk sizing rounded up to the broker's minimum lot.** On a small account or a wide ATR stop
  that risked a multiple of `RiskPercent`. Lots are now rounded down to the step and a lot below
  the minimum skips the trade (logged). The lot is also sized on the stop distance plus the
  spread, since a buy fills at the ask but its stop triggers on the bid.
- **Another trade on the symbol could hide the EA's position.** On hedging accounts
  `PositionSelect(_Symbol)` picks the lowest ticket, so a manual or other-EA trade stopped the
  trailing, the opposite-cross exit and the one-position limit. Positions are now found by ticket,
  matching symbol and magic number, and closed and modified by ticket.
- **A bar was marked done before its reads and orders succeeded.** A bar is now marked done only
  once the indicator data it needs is ready. A close or entry the server rejected *without
  executing it* (requote, reject, price changed/off, invalid price) is retried on the next ticks,
  up to 3 times (a partly filled close retries the rest). A result that may have executed
  (timeout, lost connection) is never resent and is logged, a retried close is dropped once the
  position is gone (it never becomes a reversal), and a retried entry is dropped once a position
  exists, its bar has passed, or the session or spread gate no longer passes.
- **SL/TP ignored the broker's stops and freeze levels.** Entry stops and targets are kept at
  least the stops level from the price, trailing modifies stay outside it, no modify is sent
  inside the freeze level, and a rejected modify (or outside-session close) pauses for 60 seconds
  instead of repeating on every tick.
- **The daily trade cap reset on every restart.** The count is rebuilt from today's deal history
  (distinct entry orders with this symbol and magic number) at start-up, at the day change
  and at every cap check, so a restart, re-attach or late history sync does not allow extra trades.
- **Sell-side break-even could be replaced by a looser trail** when the position had no stop.

### Changed
- `SL_ATR` and `TP_ATR` must be positive, and in fixed-lot mode `FixedLot` must be at least the
  broker's minimum lot (checked in `OnInit`).
- A failed ADX/RSI read now waits for data instead of blocking that bar's entry.

## [0.2.0] - 2025-06-06

### Added
- **ATR trailing stop** (`UseTrailing`, `Trail_ATR`, `Trail_StepPts`) that ratchets the
  stop-loss in the direction of profit, only modifying the order when the improvement
  exceeds a configurable step.
- **Break-even module** (`UseBreakEven`, `BE_TriggerATR`, `BE_OffsetPts`) that locks in a
  small profit once price moves a configurable number of ATRs in your favour.
- **ADX trend filter** (`UseADXFilter`, `ADXPeriod`, `ADXMinLevel`) to require minimum
  trend strength before entering.
- **RSI confirmation filter** (`UseRSIFilter`, `RSIPeriod`, `RSIBuyMax`, `RSISellMin`) to
  avoid buying into overbought / selling into oversold conditions.
- **Spread filter** (`UseSpreadFilter`, `MaxSpreadPts`) to skip entries when the spread is
  abnormally wide.
- **Session / time filter** (`UseSession`, `SessionStartHour`, `SessionEndHour`, per-weekday
  toggles, `CloseOutsideSession`) with support for windows that wrap midnight.
- **Money-management modes** (`MMMode`): fixed lot (`FixedLot`) or risk-percent
  (`RiskPercent`), plus a hard `MaxLotCap`.
- **Max-trades-per-day cap** (`MaxTradesPerDay`) with an automatic server-day reset.
- **On-chart info dashboard** (`ShowDashboard` + colour/size/offset inputs) showing symbol,
  timeframe, MM mode, live ATR/ADX/RSI, spread, trades-today, session state, open position,
  and the EA's last action.
- **Configurable MA method** (`MAMethod`) and **opposite-cross exit toggle**
  (`ExitOnOppositeCross`).
- **Input groups** for a clean, organised settings dialog.
- `CHANGELOG.md` (this file).

### Changed
- Bumped `#property version` to `2.00` and refreshed the EA description.
- Refactored indicator reads into reusable `ReadBuf` / `ReadVal` helpers and centralised
  lot normalisation in `NormalizeVolume`.
- Filling mode now auto-selected via `SetTypeFillingBySymbol`.
- README rewritten to flagship standard (features, install, full inputs reference,
  roadmap, FAQ, contributing).

## [0.1.0] - 2025-01-01

### Added
- Initial release: EMA crossover Expert Advisor with risk-based lot sizing, ATR
  stop-loss / take-profit, once-per-bar logic, opposite-cross exit, and a magic-number
  guard, built on the standard `CTrade` library.

[0.2.0]: https://github.com/Viprasol-Tech/mt5-expert-advisor/releases/tag/v0.2.0
[0.1.0]: https://github.com/Viprasol-Tech/mt5-expert-advisor/releases/tag/v0.1.0
