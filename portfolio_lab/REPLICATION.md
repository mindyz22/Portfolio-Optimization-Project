# Replication notes

## Experiment guide

| Experiment | Implementation | Reported output in `results/` |
|---|---|---|
| 120 return EWMA settings and 20 volatility/correlation settings | `src/forecast_grid.jl` runs the search. `analysis/grid_plot.py` draws the heatmaps. | `return_grid.csv`, `risk_grid_months.csv`, `risk_grid.csv`, `forecast_settings.csv` |
| Robust radius and nonlinear risk penalty | `src/calibration.jl` fits the 3 robust and 9 nonlinear candidates before 2020. | `parameters.csv`, `calibration_growth.png` |
| Simplex LP, robust LP, nonlinear, equal weight and capped minimum variance | `src/models.jl`, `src/strategies.jl`, `backtest.jl` | `reference_metrics.csv`, `growth.png` |
| S&P 500 total return and U.S. market total return | `data/public_series.py` sources the series. `analysis/plots.py` evaluates both on the portfolio dates. | `benchmarks.csv` |
| Fund sizes, universe sizes, uncertainty, risk and turnover controls | `backtest.jl` and `analysis/plots.py` | `all_model_metrics.csv`, `universe_gain.csv`, `turnover_calibration.csv`, `costs.png` |
| Concentration and robust-radius sensitivity at a rebalance | `snapshot.jl`, `analysis/holdings.py`, `analysis/robustness.py` | `snapshot.csv`, `radius.csv` |
| Simplex drawdown attribution and missing-delisting sensitivity | `analysis/attribution.jl`, `analysis/recoveries.jl`, `analysis/sensitivity.py` | `simplex_attribution.csv`, `delisting_sensitivity.csv` |

## Calibration and evaluation

The daily CRSP panel starts in January 2000. Five years of stock history are required for eligibility. We score 168 complete months from January 2006 through December 2019 and freeze the settings before evaluating January 2020–September 2026.

1. Test formation windows of 6, 12, …, 60 months and half-lives of 1, 2, …, 12 months, using 21 trading sessions per month. Each of the 120 Simplex LP books starts from cash, pays full trading costs and uses the same top 300 stocks and $10M fund. Measure annualized daily excess-return Sharpe. For each cell average its score and its available one-step neighbors, including diagonals. Select the highest neighborhood mean, with ties going to the shorter formation window then shorter half-life. Record the raw peak, every cell, both seven-year subperiods and the number of neighbors. All models use the same selected window and half-life. A common shift in forecasts has no effect on the fully invested Simplex LP.
2. Validate risk inputs separately. Monthly, split the same 300 stocks into six portfolios of 50 by liquidity rank. Each starts equal-weight at the signal close and holds its positions for the next month with the same mark-to-market and delisting rules. Compare realized daily covariance across the six portfolios with their ex-ante covariance. The loss is tr(P⁻¹S) − log det(P⁻¹S) − 6 for predicted covariance P and realized covariance S. Average equally across months. Test uniform versus 6-, 12- and 24-month correlation half-lives over 1,260 sessions, jointly with trailing 60-session sample volatility versus 1-, 2-, 3- and 6-month volatility half-lives over 504 sessions. Select the lowest average loss. Equal-weight portfolio volatility error is a secondary diagnostic.
3. Holding the selected forecasts fixed, fit robust radii of 0.5, 1 or 2 and nonlinear variance penalties of 1, 3 or 6 by training-period net Sharpe. Ties favor lower penalties. Fit the turnover controls in 2018–2019. Use the frozen selections across all three universes and fund sizes. The uncertainty radius and variance penalty are objective coefficients. The forecast errors and covariance they apply to are estimated anew every month.

Restart each evaluation book at $100 for January 2020–September 2026. The team had examined the evaluation period in earlier project iterations. The portfolio parameters and turnover controls use only pre-2020 observations. Both growth charts start at the same value in their respective periods and use a logarithmic dollar scale. Prices, constituent eligibility, liquidity, forecasts and risk estimates continue to roll monthly during evaluation.

## Inputs and models

* **Returns.** Use the fitted return half-life and window in `forecast_settings.csv`. Renormalize over observed single-session returns for each stock, multiply by 21 and shrink each mean halfway toward the cross-sectional mean of the largest universe. This fixed shrinkage tempers noisy estimates. The 250 joint, 20-session block resamples apply the same EWMA to each draw. Center these forecast errors on the point forecast to estimate uncertainty.
* **Covariance.** Compute stock means, betas, residual and sample covariances using the selected correlation weights. Shrink halfway to a single-market-factor covariance before converting to correlations. Rescale by the separately fitted stock volatilities and then by 21. Missing observations used in the correlation estimate are filled using the market model with a diagonal residual-variance adjustment. The last 60 sessions must be complete.
* **Investable universe.** Filter by point-in-time security type, domicile, listing and trading status. Require five years of listing history, at least 95% usable returns, all 60 recent return and volume observations and a closing trade. Rank by trailing 60-session average dollar volume. Break ties by PERMNO. Use the same security rankings for every portfolio.
* **Trading inputs.** Use 60 sessions for volume, volatility and median quoted half-spread. A stock with fewer than 30 valid quote pairs receives a five-basis-point half-spread. The square-root impact coefficient is fixed at one. Historical execution fills would be needed to calibrate that scale directly. The capital, long-only budget and 5% position cap are design constraints.
* **Portfolio objectives.** The Simplex LP maximizes forecast return after proportional costs. The robust LP replaces its return objective with the worst of the bootstrap scenarios. Both use HiGHS simplex. The nonlinear model subtracts forecast variance, ellipsoidal uncertainty and linear plus nonlinear trading costs. Minimum variance minimizes estimated portfolio variance with the same position constraints. All trades face the same execution charges, including those omitted by an optimizer's objective.
* **Controls.** Remove nonlinear uncertainty, add variance and impact penalties in stages, and compare universes. Match the turnover of a zero-uncertainty control by selecting the closest 2018–2019 turnover on a grid of optimizer cost multipliers (0.1, 0.5, 1, 2, 4, 8, 16). Fit each multiplier within its fund size and universe. Only the optimization penalty changes. Execution charges retain their full scale.

## Reproduce the study

From the `portfolio_lab` directory, install Julia 1.10 and use Python 3.10 or later. The repository includes aggregate daily results, model parameters and figures. To rebuild the performance tables and grid and growth figures from those results:

```bash
python3 -m venv .venv
.venv/bin/python -m pip install -r analysis/requirements.txt
.venv/bin/python test/results.py
.venv/bin/python analysis/plots.py runs/bundled/daily.csv.gz figures
```

### WRDS export fields

These are the columns used by the importer. The original Daily Stock File export also contained header identifiers, which the importer skips.

| Export | Fields |
|---|---|
| Daily Stock File | PERMNO, DlyCalDt, DlyDelFlg, DlyPrc, DlyPrcFlg, DlyPrevDt, DlyRet, DlyRetMissFlg, DlyRetDurFlg, DlyVol, DlyBid, DlyAsk, DlyPrcVol |
| Security information history | PERMNO, PERMCO, SecInfoStartDt, SecInfoEndDt, SecurityBegDt, Ticker, USIncFlg, IssuerType, SecurityType, SecuritySubType, ShareType, PrimaryExch, TradingStatusFlg |
| Delisting Information | PERMNO, DelistingDt, DelDlyDt, DelRet, DelRetMissType, DelActionType, DelStatusType, DelReasonType, DelPaymentType, DelAmtDt, DelNextDt, DelPermno |

To rebuild from the three WRDS exports, allow about 20 GB of working disk space. If your files retain their WRDS names, security history is `plapepn51lxxzgne.csv.gz` and delistings are `y5fkbn0l5y8exs4p.csv.gz`.

```bash
julia --project=. -e 'using Pkg; Pkg.instantiate()'
mkdir -p runs
.venv/bin/python data/public_series.py runs/public.csv
julia --project=. data/build.jl "$HOME/Downloads/rsjs8gmupglxty5s.csv.gz" \
  "$HOME/Downloads/plapepn51lxxzgne.csv.gz" "$HOME/Downloads/y5fkbn0l5y8exs4p.csv.gz" \
  - runs/public.csv runs/crsp.duckdb
julia --project=. data/audit.jl runs/crsp.duckdb
julia --project=. test/checks.jl
julia --project=. test/execution.jl
julia --project=. test/pricing.jl
julia --threads=4 --project=. backtest.jl runs/crsp.duckdb runs/study full 100,300,1000 1000000,10000000,100000000 writeoff
.venv/bin/python analysis/plots.py runs/study/daily.csv figures
```

To run just the two EWMA searches on the cleaned CRSP database and draw their heatmaps:

```bash
julia --threads=4 --project=. backtest.jl runs/crsp.duckdb runs/ewma_grid grid
.venv/bin/python analysis/grid_plot.py runs/ewma_grid
```

The full backtest runs both searches automatically. The standalone grid run is optional.

The backtest writes to a new directory. `parameters.csv` contains every candidate's score and the selected settings. The daily files retain all portfolio returns, cost components and model settings. For snapshot diagnostics and drawdown attribution:

```bash
julia --project=. snapshot.jl runs/crsp.duckdb 2025-01-31 runs/study/parameters.csv > runs/snapshot.csv
.venv/bin/python analysis/holdings.py runs/snapshot.csv figures
julia --project=. snapshot.jl runs/crsp.duckdb 2019-11-29 runs/study/parameters.csv sweep > runs/radius.csv
.venv/bin/python analysis/robustness.py runs/radius.csv figures
julia --project=. analysis/attribution.jl runs/crsp.duckdb runs/study/daily.csv runs/attribution.csv
```

## Execution and accounting

* Positions earn their close-to-close total returns before the next close's rebalance. Weights drift between trades. Cash earns the French daily risk-free rate. For a missing ordinary return we hold the last mark, keep the position on the books and report the stale exposure. A later multi-session return is applied once. Only a positive-volume closing trade can fill an order. An unfilled buy leaves cash. A halted existing holding stays frozen until a later rebalance or terminal event.
* On the execution close, fixed holdings and pending claims are set aside. Tradable targets are fractions of the remaining liquid portfolio after costs. Unfilled allocations stay in cash. The post-cost allocation is solved by bisection. Positions that leave the universe have target zero and pay the same exit costs. Exits retain the most recent available in-universe cost estimate.
* For a trade of absolute NAV fraction q, cost is half-spread times q plus daily volatility times sqrt(fund size / average daily dollar volume) times q^(3/2). The half-spread is the median of trailing quotes with at least 30 pairs, otherwise five basis points. Every strategy pays these modeled costs. Fund size is held fixed for sizing across dates to isolate capacity. Turnover is half the sum of absolute equity trades, including the opening purchases from cash.
* The CRSP daily terminal return is used once. The event file supplies audit and timing information. When the daily event row is absent, the event return is used once if it has a valid flag, the security has its recorded last price date in the daily file, and there is no later observation through the event date. Before the latest recorded return, payment or next-price date, a matched claim stays at its last carrying value and cannot fund purchases. The total payout becomes cash at that date, including the cash-equivalent value of noncash consideration. This approximates liquidation of successor shares. An unresolved held event stops a `strict` run. The explicit `writeoff` sensitivity assigns a full loss and logs the exposure. For the alternative missing-return scenario, use a new output directory and replace the final argument with `flat`. It releases the prior carrying value at the event date. Validation consistently uses the write-off assumption so the holdout comparison keeps the same settings. A missing exit record can still leave a suspended position valued at its last mark.
* Daily output records net performance, spreads, impact, forced sales, turnover, gross P&L and trading costs outside the top 100, stale exposure and unresolved event exposure. Membership for daily attribution is the last executed signal's ranking. Trading fees use the new signal's ranking. The headline interval jointly resamples 21-session blocks of the two realized return paths, with fitted decisions held fixed. It measures time-series sampling uncertainty conditional on those paths.

The WRDS security history export omits ConditionalType. Eligibility enforces the available share, issuer, domicile, listing and trading-status fields. The regular-way condition cannot be verified. Avoid interpreting a five-year history screen as representative of recent IPOs. A public index return excludes portfolio implementation costs. Raw WRDS exports, security-level positions and databases stay local.


To check missing-delisting sensitivity, run the alternative recovery policy for every exposed portfolio, then combine it with the unaffected paths:

```bash
julia --threads=4 --project=. analysis/recoveries.jl runs/crsp.duckdb runs/study/daily.csv runs/flat.csv
.venv/bin/python analysis/sensitivity.py runs/study/daily.csv runs/flat.csv figures/delisting_sensitivity.csv
```
