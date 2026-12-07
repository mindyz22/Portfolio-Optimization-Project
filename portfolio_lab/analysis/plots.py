"""Figures and summary statistics from daily, net-of-cost portfolio returns."""
from pathlib import Path
import argparse
import shutil
from grid_plot import plot as plot_grid

import matplotlib
matplotlib.use("Agg")
from growth import growth, calibration_growth
import matplotlib.pyplot as plt
from matplotlib.ticker import PercentFormatter, MaxNLocator
import numpy as np
import pandas as pd

COLORS = {"Equal weight":"#697586", "Simplex LP":"#a15a29", "Robust LP":"#227f78",
          "Nonlinear":"#334c88", "S&P 500":"#302f32"}
plt.rcParams.update({"font.size":10, "axes.spines.top":False, "axes.spines.right":False,
                     "axes.spines.left":False, "axes.edgecolor":"#c6ccd0",
                     "axes.labelcolor":"#36434c", "xtick.color":"#46545e",
                     "ytick.color":"#46545e", "svg.fonttype":"none","pdf.fonttype":42})


def frame(title, subtitle, y):
    fig, ax = plt.subplots(figsize=(8.2,4.5))
    fig.subplots_adjust(left=.12,right=.96,top=.78,bottom=.20)
    fig.text(.12,.94,title,size=19,weight="semibold",color="#162534")
    fig.text(.12,.87,subtitle,size=10,color="#4b5861")
    ax.set_ylabel(y,labelpad=9)
    ax.grid(axis="y",color="#e3e7eb",lw=.8)
    ax.tick_params(axis="both",length=0,pad=5)
    ax.set_axisbelow(True)
    return fig, ax


def save(fig, folder, name):
    for extension in ("png","pdf"):
        fig.savefig(folder/f"{name}.{extension}",dpi=175)
    plt.close(fig)


def summarize(g):
    net = g.net.to_numpy()
    excess = net - g.rf.to_numpy()
    wealth = np.r_[1., np.cumprod(1+net)]
    gross = net + g.spread.to_numpy() + g.impact.to_numpy()
    excess_vol = np.std(excess, ddof=1)
    return dict(
        ending_value=100 * wealth[-1],
        total_return=wealth[-1] - 1,
        annual_return=wealth[-1] ** (252 / len(net)) - 1,
        before_costs=np.expm1(252 * np.log1p(gross).mean()),
        annual_variance=252 * np.var(net, ddof=1),
        annual_volatility=np.std(net, ddof=1) * np.sqrt(252),
        sharpe=excess.mean() * np.sqrt(252) / excess_vol if excess_vol > 0 else np.nan,
        max_drawdown=(wealth / np.maximum.accumulate(wealth) - 1).min(),
        annual_turnover=252 * g.turnover.mean(),
        annual_spread=252 * g.spread.mean(),
        annual_impact=252 * g.impact.mean(),
        outside_weight=g.outside_weight.mean(),
        annual_outside_gross=252 * g.outside_gross.mean(),
        annual_outside_cost=252 * g.outside_cost.mean(),
        held_unresolved=g.unresolved_weight.sum(),
        max_stale_weight=g.stale_weight.max(),
    )


def premium(frame, draws=4000):
    pivot = frame.pivot(index="date",columns="n",values="net").sort_index()
    if pivot[[100,1000]].isna().any().any():
        raise ValueError("Paired universe paths cover different dates")
    logs = np.log1p(pivot[[100,1000]]).to_numpy()
    def gap(values):
        cagr = np.expm1(252*values.mean(axis=-2))
        return 100*(cagr[...,1]-cagr[...,0])
    point = gap(logs)
    # Resample the same contiguous trading days for both portfolios.
    rng = np.random.default_rng(6257)
    block = min(21,len(logs))
    samples = []
    blocks_per_draw = (len(logs) + block - 1) // block
    for offset in range(0, draws, 100):
        batch = min(100, draws - offset)
        starts = rng.integers(len(logs), size=(batch, blocks_per_draw))
        indices = (starts[:, :, None] + np.arange(block)) % len(logs)
        indices = indices.reshape(batch, -1)[:, :len(logs)]
        samples.extend(gap(logs[indices]))
    lower, upper = np.quantile(samples, [0.025, 0.975])
    return point, lower, upper


def plots(source, folder):
    folder.mkdir(exist_ok=True,parents=True)
    flag = source.parent/"complete.txt"
    if not flag.is_file():
        raise ValueError("The run did not finish")
    df = pd.read_csv(source,parse_dates=["signal","date"]).sort_values("date")
    df["model"] = df.model.replace({"Nominal LP":"Simplex LP"})
    keys = ["model","n","fund"]
    if df.duplicated(keys+["date"]).any() or df.net.isna().any() or (df.net<=-1).any():
        raise ValueError("Invalid or duplicate daily portfolio return")
    summary = pd.DataFrame([dict(zip(keys,k),**summarize(g)) for k,g in df.groupby(keys)])
    summary.to_csv(folder/"summary.csv",index=False)
    df.loc[df.unresolved_weight.gt(0),keys+["date","unresolved_weight"]].to_csv(
        folder/"held_delistings.csv",index=False)
    validation = source.parent/"validation.csv"
    if not validation.exists():
        validation = source.parent/"validation.csv.gz"
    if validation.exists():
        history = pd.read_csv(validation)
        rates = (history.groupby(["n","fund","model","multiplier"]).turnover.mean()*252).rename("annual_turnover").reset_index()
        chosen = df.loc[df.model=="Turnover matched",["n","fund","multiplier"]].drop_duplicates()
        control = rates[rates.model=="Turnover matched"].merge(chosen,on=["n","fund","multiplier"])
        base = rates[rates.model=="Nonlinear"][["n","fund","annual_turnover"]].rename(columns={"annual_turnover":"robust_turnover"})
        record = control.merge(base,on=["n","fund"])
        record["difference"] = record.annual_turnover - record.robust_turnover
        record.to_csv(folder/"turnover_calibration.csv",index=False)
    reference = df.drop_duplicates("date").sort_values("date").copy()
    zeros = ["turnover","spread","impact","outside_weight","outside_gross","outside_cost","unresolved_weight","stale_weight"]
    reference[zeros] = 0.
    benchmarks = []
    for name, series in [("S&P 500","sptr"),("U.S. market","market")]:
        if reference[series].notna().all():
            reference["net"] = reference[series]
            benchmarks.append(dict(model=name,**summarize(reference)))
    indices = pd.DataFrame(benchmarks)
    indices.to_csv(folder/"benchmarks.csv",index=False)
    fund_metrics = pd.concat([summary,indices],ignore_index=True)
    fund_metrics.to_csv(folder/"all_model_metrics.csv",index=False)
    reference_metrics = fund_metrics[(fund_metrics.n.eq(300) & fund_metrics.fund.eq(10_000_000)) | fund_metrics.n.isna()]
    reference_metrics.to_csv(folder/"reference_metrics.csv",index=False)
    dates = f"{df.date.min():%b %Y} – {df.date.max():%b %Y}"
    n = 300 if 300 in set(df.n) else df.n.min()
    fund = 10_000_000 if 10_000_000 in set(df.fund) else df.fund.min()
    growth(df,folder,"Portfolio growth","growth",n,fund)
    if (source.parent/"parameters.csv").exists():
        calibration_growth(source.parent,folder)

    final = df[df.model=="Nonlinear"]
    if {100,1000}.issubset(set(final.n)):
        estimates = [(amount,*premium(g)) for amount,g in final.groupby("fund")]
        results = pd.DataFrame(estimates,columns=["fund","gain_pp","lower","upper"])
        results.to_csv(folder/"universe_gain.csv",index=False)
        fig,ax = frame("What do 900 more stocks add?",f"{dates}   ·   Nonlinear model   ·   1,000 minus 100 stocks",
                       "Annualized return difference (pp)")
        ax.axhline(0,color="#8f9ba6",lw=1)
        for j,(_,mid,low,high) in enumerate(estimates):
            ax.vlines(j,low,high,color="#8196ba",lw=2.5)
            ax.scatter(j,mid,color=COLORS["Nonlinear"],s=55,zorder=4)
            ax.annotate(f"{mid:+.1f}",(j,mid),xytext=(10,0),textcoords="offset points",
                        va="center",fontsize=10,color=COLORS["Nonlinear"])
            ax.hlines([low,high],j-.035,j+.035,color="#8196ba",lw=1.6)
        ax.yaxis.set_major_locator(MaxNLocator(nbins=5))
        ax.set_xticks(range(len(estimates)),[f"${d/1e6:g}M" for d,*_ in estimates])
        ax.set_xlim(-.55,len(estimates)-.45)
        fig.text(.12,.047,"Fund size  ·  Bars show paired 95% block-bootstrap intervals.",color="#55616c",size=9)
        save(fig,folder,"universe_gain")

    costs = summary[(summary.model=="Nonlinear") & (summary.n==df.n.max())].sort_values("fund")
    fig,ax = frame("Trading costs",f"{dates}   ·   Nonlinear model   ·   {df.n.max():,} stocks",
                   "Annualized cost (basis points)")
    labels = [f"${v/1e6:g}M" for v in costs.fund]
    ax.bar(labels,costs.annual_spread*10000,.54,label="Bid–ask spread",color="#6489a1")
    ax.bar(labels,costs.annual_impact*10000,.54,bottom=costs.annual_spread*10000,
           label="Market impact",color="#d7a457")
    ax.legend(frameon=False,ncol=2,loc="upper center",bbox_to_anchor=(.5,-.16))
    save(fig,folder,"costs")
    if 1000 in set(final.n):
        q = costs.reset_index(drop=True)
        fig,ax = frame("Holdings outside the top 100",f"{dates}   ·   Nonlinear model   ·   1,000-stock universe",
                       "Average share of portfolio")
        bars = ax.bar(labels,q.outside_weight,.52,color=COLORS["Nonlinear"])
        ax.yaxis.set_major_formatter(PercentFormatter(1,decimals=0))
        ax.set_ylim(0,1)
        ax.bar_label(bars,labels=[f"{w:.1%}" for w in q.outside_weight],padding=4)
        fig.text(.12,.07,"Fund size   ·   Ranked monthly by trailing dollar volume.",color="#55616c",size=9)
        save(fig,folder,"outside_holdings")
        fig,ax = frame("What the extra holdings contributed",
                       f"{dates}   ·   Stocks ranked below 100 in the 1,000-stock nonlinear portfolio",
                       "Annualized contribution (pp)")
        x = np.arange(len(q))
        ax.bar(x-.16,100*q.annual_outside_gross,.32,color=COLORS["Nonlinear"],label="Gross return contribution")
        ax.bar(x+.16,-100*q.annual_outside_cost,.32,color="#b46a44",label="Trading cost")
        ax.axhline(0,color="#89939b",lw=1)
        ax.set_xticks(x,labels)
        ax.legend(frameon=False,ncol=2,loc="upper center",bbox_to_anchor=(.5,-.16))
        save(fig,folder,"outside_contribution")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("daily",type=Path)
    p.add_argument("folder",type=Path)
    args = p.parse_args()
    plots(args.daily,args.folder)
    if (args.daily.parent/"return_grid.csv").exists():
        for name in ("return_grid.csv","risk_grid_months.csv","forecast_settings.csv"):
            if (args.daily.parent/name).resolve() != (args.folder/name).resolve():
                shutil.copyfile(args.daily.parent/name,args.folder/name)
        plot_grid(args.folder)
