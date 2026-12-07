# Portfolio optimization with CRSP

We used Julia and JuMP to test how three ways of choosing stocks perform after trading costs. Each portfolio rebalances monthly, holds only long positions, and can put at most 5% in one stock.

- **Simplex LP** buys the stocks with the highest forecast returns after estimated bid–ask costs.
- **Robust LP** chooses the portfolio with the best worst-case return across 250 resampled return scenarios, after the same bid–ask costs.
- **Nonlinear model** also accounts for portfolio variance, uncertainty in the return forecast, and the market impact of larger trades.

We chose the settings using data through December 2019. A grid search over 120 return forecasts selected 48 months of daily returns with a 9-month half-life. A separate test of 20 risk forecasts selected a 1-month half-life for volatility and 6 months for correlations. All three models paid the same simulated trading costs.

## Results

The table shows the $10 million portfolio drawn from the 300 most liquid eligible stocks, January 2020 through September 2026. Returns and volatility are annualized. Drawdown is the largest peak-to-trough loss.

| Portfolio | Annual return | Volatility | Sharpe | Max drawdown |
|---|---:|---:|---:|---:|
| Simplex LP | 27.13% | 50.13% | 0.670 | −64.51% |
| Robust LP | 23.69% | 42.03% | 0.644 | −52.68% |
| Nonlinear | 8.80% | 18.32% | 0.395 | −32.66% |
| Equal weight | 12.84% | 21.78% | 0.531 | −38.49% |
| Minimum variance | 8.58% | 14.07% | 0.451 | −26.40% |
| S&P 500 total return | 15.39% | 20.21% | 0.667 | −33.79% |

The Simplex LP earned the highest return, but its Sharpe ratio was almost identical to the S&P 500’s and its worst drawdown was nearly twice as large. The robust LP reduced that drawdown by about 12 percentage points. Minimum variance had the smallest drawdown and about half the S&P 500’s realized variance.

The growth chart is in `results/growth.png`. The other fund sizes, stock universes, and model comparisons are listed in `REPLICATION.md`.

## Data and processing

We downloaded CRSP’s U.S. stock data through Wharton Research Data Services (WRDS) using an MIT daily pass. In **CRSP → Quarterly Update → Stock – Version 2 (CIZ)**, we chose **Search the entire database** and exported three CSV files with gzip compression.

| WRDS export | What we used |
|---|---|
| Daily Stock File | January 2000 through September 2026. We used PERMNO, daily total returns, prices, bid and ask quotes, volume, and CRSP’s price and return flags. |
| Names (security information history) | The full history of share type, exchange, and trading status, with the dates each record applied. This lets us identify eligible U.S. common stocks at each rebalance. |
| Delisting Information | Delisting events covering the study period, including the last price date, delisting return, and payment date. |

The cleaning code removes duplicate rows, checks for conflicting records, and joins each stock to its security history by PERMNO and date. At each month-end we require five years of history and rank eligible stocks by average dollar volume over the last 60 trading sessions. We count each delisting return once. If a held stock has an unresolved delisting, the main run writes it off. We also test valuing it at its last recorded price.

To rebuild the data, install Julia 1.10 and Python 3.10 or later. Save the three exports in `~/Downloads` as `daily.csv.gz`, `history.csv.gz`, and `delistings.csv.gz`. From the repository root, run:

```bash
cd portfolio_lab
mkdir -p runs
julia --project=. -e 'using Pkg; Pkg.instantiate()'
python3 data/public_series.py runs/public.csv
julia --project=. data/build.jl "$HOME/Downloads/daily.csv.gz" \
  "$HOME/Downloads/history.csv.gz" "$HOME/Downloads/delistings.csv.gz" \
  - runs/public.csv runs/crsp.duckdb
julia --project=. data/audit.jl runs/crsp.duckdb
```

The Python script downloads the public benchmark series. The Julia build creates a local DuckDB database, and the audit prints date coverage, eligible stock counts, and delisting checks. To run both grid searches and the full backtest on that database:

```bash
julia --threads=4 --project=. backtest.jl runs/crsp.duckdb runs/study \
  full 100,300,1000 1000000,10000000,100000000 writeoff
```

The raw CRSP files and cleaned database stay local. To reproduce the figures from the aggregate results included here, follow the first command block in `REPLICATION.md`.
