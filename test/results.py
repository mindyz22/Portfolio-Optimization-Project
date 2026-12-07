"""Check the reported experiments against the bundled grid scores and daily returns."""
from pathlib import Path

import numpy as np
import pandas as pd

project = Path(__file__).resolve().parents[1]
results = project / "results"
runs = project / "runs" / "bundled"


def check_grids():
    settings = pd.read_csv(results / "forecast_settings.csv").iloc[0]
    grid = pd.read_csv(results / "return_grid.csv")
    expected = {(window, half) for window in range(6, 61, 6) for half in range(1, 13)}
    assert len(grid) == len(expected) and set(zip(grid.formation, grid.half_life)) == expected
    for cell in grid.itertuples():
        nearby = grid[(abs(grid.formation - cell.formation) <= 6) & (abs(grid.half_life - cell.half_life) <= 1)]
        assert len(nearby) == cell.neighbors and np.isclose(nearby.sharpe.mean(), cell.neighborhood_sharpe)
    best = grid.loc[grid.neighborhood_sharpe.idxmax()]
    assert grid.selected.sum() == 1 and best.selected
    assert (best.formation, best.half_life) == (settings.formation, settings.half_life)

    monthly = pd.read_csv(results / "risk_grid_months.csv")
    pairs = ["correlation_half", "volatility_half"]
    assert not monthly.duplicated(["signal", *pairs]).any()
    scores = monthly.groupby(pairs).loss
    assert len(scores) == 20 and scores.size().eq(168).all()
    assert scores.mean().idxmin() == (settings.corr_half, settings.vol_half)


def check_portfolios():
    daily = pd.read_csv(runs / "daily.csv.gz")
    keys = ["model", "n", "fund"]
    assert not daily.duplicated([*keys, "date"]).any()
    paths = daily.groupby(keys)
    assert len(paths) == 65 and paths.size().eq(1695).all()
    summary = pd.read_csv(results / "all_model_metrics.csv")
    reference = summary.dropna(subset=["fund"]).set_index(keys)
    growth = paths.net.apply(lambda r: 100 * (1 + r).prod())
    np.testing.assert_allclose(reference.loc[growth.index, "ending_value"], growth)
    benchmarks = daily.drop_duplicates("date").set_index("date")
    wealth = pd.read_csv(results / "growth.csv", index_col="date")
    assert set(wealth) == {"Simplex LP", "Robust LP", "Nonlinear", "Equal weight", "Minimum variance", "S&P 500"}
    attribution = pd.read_csv(results / "simplex_attribution.csv").set_index("source")
    assert set(attribution.index) == {"Stocks", "Cash interest", "Execution costs"}
    simplex = wealth["Simplex LP"]
    trough = (simplex / simplex.cummax()).idxmin()
    peak_value = simplex.loc[:trough].max()
    np.testing.assert_allclose(attribution.sum(), [peak_value - 100, simplex[trough] - peak_value])
    for name, column in [("S&P 500", "sptr"), ("U.S. market", "market")]:
        index = 100 * (1 + benchmarks[column].sort_index()).cumprod()
        reported = summary.loc[summary.model == name, "ending_value"].item()
        assert np.isclose(index.iloc[-1], reported)
        if name in wealth:
            np.testing.assert_allclose(wealth.loc[index.index, name], index)


if __name__ == "__main__":
    check_grids()
    check_portfolios()
    print("Verified both forecast grids, 65 portfolio paths and both external benchmarks.")
