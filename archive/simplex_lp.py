"""
Part 1: LP portfolio model solved with Gurobi's simplex method.

Model (MAD risk, a linear stand-in for variance):
    min  (1/T) * sum_t y_t
    s.t. y_t >= +(r_t - mu)' x      for each training scenario t
         y_t >= -(r_t - mu)' x
         mu' x >= beta              (target expected return)
         sum(x) = 1, x >= 0         (fully invested, no short sales)

Setup:  pip install pandas numpy gurobipy matplotlib
Run:    set CSV_DIR below, then run the file in VS Code.
"""
from pathlib import Path

import gurobipy as gp
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
from gurobipy import GRB

# ----------------------------- CONFIG ---------------------------------
CSV_DIR = Path.home() / "Downloads" / "cleaned_csvs"   # output of clean_csvs.py
TRAIN_FRAC = 0.6          # chronological split
PERIODS_PER_YEAR = 12     # monthly data
BETA = None               # target return per period; None -> return of the 1/N portfolio
# ----------------------------------------------------------------------


# ============================ DATA ====================================
def load_monthly_returns(csv_dir: Path) -> pd.DataFrame:
    """Read every CSV (Date, Adj Close), take month-end prices, inner-join, return simple returns."""
    series = {}
    for f in sorted(csv_dir.glob("*.csv")):
        df = pd.read_csv(f, parse_dates=["Date"]).dropna(subset=["Date", "Adj Close"])
        df = df[df["Adj Close"] > 0].sort_values("Date")      # drop zero/negative bad rows
        if df.empty:
            print(f"  skipping {f.name}: no valid rows")
            continue
        s = df.set_index("Date")["Adj Close"]
        series[f.stem] = s.groupby(s.index.to_period("M")).last()   # month-end price

    prices = pd.concat(series, axis=1, join="inner")   # only months where ALL assets have data
    print(f"{prices.shape[1]} assets, {prices.shape[0]} months "
          f"({prices.index[0]} to {prices.index[-1]})")
    return prices.pct_change().dropna()


# ============================ MODEL ===================================
def solve_lp(mu, R, beta, simplex=True, verbose=False):
    """Solve the MAD LP. Returns (weights, model, constraint handles, x variable)."""
    T, n = R.shape
    Rc = R - mu                                   # centered scenarios

    m = gp.Model("simplex_lp")
    m.Params.OutputFlag = 1 if verbose else 0
    if simplex:
        m.Params.Method = 0                       # 0 = primal simplex
        m.Params.Presolve = 0                     # keep the basis easy to interpret

    x = m.addMVar(n, lb=0.0, name="x")
    y = m.addMVar(T, lb=0.0, name="y")
    budget = m.addConstr(x.sum() == 1, name="budget")
    retcon = m.addConstr(mu @ x >= beta, name="return_target")
    m.addConstr(y >= Rc @ x)
    m.addConstr(y >= -(Rc @ x))
    m.setObjective(y.sum() / T, GRB.MINIMIZE)
    m.optimize()

    if m.Status != GRB.OPTIMAL:
        raise RuntimeError(f"LP not optimal (status {m.Status}). Is beta above the best asset return?")
    return x.X, m, (budget, retcon), x


# ============================ ANALYSIS ================================
def sensitivity(model, cons, x, tickers):
    """Simplex outputs: shadow prices, reduced costs, basis status."""
    budget, retcon = cons
    print("\n--- Simplex sensitivity ---")
    print(f"Iterations:                    {int(model.IterCount)}")
    print(f"Optimal MAD (per period):      {model.ObjVal:.5f}")
    print(f"Shadow price, return target:   {retcon.Pi:.5f}  (MAD cost of raising beta by 1 unit)")
    print(f"Shadow price, budget:          {budget.Pi:.5f}")
    status = {0: "basic", -1: "at lower bound (x=0)", -2: "at upper bound"}
    table = pd.DataFrame({"weight": x.X, "reduced_cost": x.RC,
                          "basis": [status.get(v, v) for v in x.VBasis]}, index=tickers)
    print(table.round(4).to_string())


def beta_sweep(mu, R, tickers, n_points=15):
    """Re-solve over a range of targets beta -> risk/return frontier for the LP."""
    betas = np.linspace(mu.mean(), mu.max() * 0.999, n_points)
    rows = []
    for b in betas:
        w, m, _, _ = solve_lp(mu, R, b)
        rows.append({"beta": b, "MAD": m.ObjVal, "n_assets": int((w > 1e-4).sum())})
    return pd.DataFrame(rows)


def evaluate(w, R_test, ppy):
    """Out-of-sample metrics for fixed weights w."""
    r = R_test @ w
    wealth = np.cumprod(1 + r)
    peak = np.maximum.accumulate(wealth)
    ann_ret, ann_vol = r.mean() * ppy, r.std(ddof=1) * np.sqrt(ppy)
    return {"ann_return": ann_ret, "ann_vol": ann_vol, "sharpe": ann_ret / ann_vol,
            "max_drawdown": (wealth / peak - 1).min(), "n_assets": int((w > 1e-4).sum())}, wealth


# ============================== MAIN ==================================
def main():
    returns = load_monthly_returns(CSV_DIR)
    tickers = list(returns.columns)
    R_all = returns.to_numpy()
    k = int(TRAIN_FRAC * len(R_all))
    R_train, R_test = R_all[:k], R_all[k:]           # chronological split, no shuffling
    mu = R_train.mean(axis=0)                         # estimated on TRAIN only
    n = len(tickers)
    beta = BETA if BETA is not None else mu.mean()    # 1/N is feasible at this target
    print(f"train = {len(R_train)} months, test = {len(R_test)} months, beta = {beta:.4f}")

    # --- solve with simplex ---
    w, model, cons, x = solve_lp(mu, R_train, beta, verbose=False)
    sensitivity(model, cons, x, tickers)

    # --- beta sweep (tradeoff between return target and risk) ---
    sweep = beta_sweep(mu, R_train, tickers)
    print("\n--- Beta sweep ---\n", sweep.round(5).to_string(index=False))
    plt.figure(figsize=(6, 4))
    plt.plot(sweep["MAD"], sweep["beta"], marker="o")
    plt.xlabel("In-sample MAD risk"); plt.ylabel("Target return per period (beta)")
    plt.title("LP risk/return tradeoff"); plt.tight_layout()
    plt.savefig("lp_beta_sweep.png", dpi=150)

    # --- out-of-sample comparison vs equal weight ---
    w_eq = np.full(n, 1 / n)
    res, wealth = {}, {}
    for name, wt in {"LP (simplex)": w, "1/N benchmark": w_eq}.items():
        res[name], wealth[name] = evaluate(wt, R_test, PERIODS_PER_YEAR)
    print("\n--- Out-of-sample ---\n", pd.DataFrame(res).T.round(3).to_string())

    plt.figure(figsize=(7, 4))
    for name, wv in wealth.items():
        plt.plot(wv, label=name)
    plt.xlabel("Test period"); plt.ylabel("Wealth (start = 1)"); plt.legend()
    plt.title("Out-of-sample cumulative wealth"); plt.tight_layout()
    plt.savefig("lp_cumulative.png", dpi=150)
    plt.show()


if __name__ == "__main__":
    main()