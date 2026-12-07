import matplotlib.dates as mdates
import matplotlib.pyplot as plt
import pandas as pd
from matplotlib.ticker import FixedLocator, FuncFormatter, NullLocator

STYLES = {
    "Simplex LP": ("#D54A17", "-"), "Robust LP": ("#00856E", "-"),
    "Nonlinear": ("#8451B3", "-"), "S&P 500": ("#273749", "--"),
    "Equal weight": ("#1479AF", "-."), "Minimum variance": ("#99741B", ":")
}


def growth(data, folder, title, name, n=300, fund=10_000_000):
    sample = data[(data.n == n) & (data.fund == fund)]
    sample = sample[sample.model.isin(STYLES)].sort_values("date")
    daily = sample.pivot(index="date", columns="model", values="net")
    daily["S&P 500"] = sample[sample.model == "Equal weight"].set_index("date").sptr
    if set(daily) != set(STYLES) or daily.empty or daily.isna().any().any():
        raise ValueError("All six daily series must cover identical dates")
    start = pd.DataFrame(100., columns=daily.columns, index=[sample.signal.min()])
    wealth = pd.concat([start, 100*(1+daily).cumprod()])
    wealth.to_csv(folder/(name+".csv"), index_label="date")
    fig, ax = plt.subplots(figsize=(9.8, 5.1))
    fig.subplots_adjust(left=.105,right=.975,top=.80,bottom=.21)
    fig.text(.105,.925,title,size=20,weight="semibold",color="#192A36")
    period = f"{daily.index[0]:%b %Y} – {daily.index[-1]:%b %Y}"
    fig.text(.105,.854,f"{period}   ·   {n:,} stocks   ·   ${fund/1e6:g}M fund",color="#4B5861")
    for model,(color,ls) in STYLES.items():
        ax.plot(wealth.index,wealth[model],label=model,color=color,ls=ls,lw=1.6)
    ax.set_yscale("log")
    low, high = ax.get_ylim()
    ticks = [m*10.**k for k in range(-2,8) for m in (1,1.5,2,3,5,7.5) if low<m*10.**k<high]
    ax.yaxis.set_major_locator(FixedLocator(ticks[::2] if len(ticks)>9 else ticks))
    ax.yaxis.set_major_formatter(FuncFormatter(lambda v,_: f"${v:,.0f}"))
    ax.yaxis.set_minor_locator(NullLocator())
    ax.set_ylabel("Value of $100 (log scale)",labelpad=10)
    ax.set_xlim(wealth.index[0],wealth.index[-1])
    ax.grid(axis="y",color="#e1e7ea",lw=.8)
    ax.set_axisbelow(True)
    loc = mdates.AutoDateLocator(minticks=5,maxticks=9)
    ax.xaxis.set_major_locator(loc)
    ax.xaxis.set_major_formatter(mdates.ConciseDateFormatter(loc))
    ax.tick_params(length=0,pad=5)
    ax.legend(loc="upper center",bbox_to_anchor=(.5,-.15),ncol=6,frameon=False,fontsize=9)
    for ext in ("png","pdf"):
        fig.savefig(folder/f"{name}.{ext}",dpi=175)
    plt.close(fig)


def calibration_growth(directory, folder):
    path = directory/"calibration.csv"
    if not path.exists():
        path = path.with_suffix(".csv.gz")
    data = pd.read_csv(path,parse_dates=["date","signal"])
    params = pd.read_csv(directory/"parameters.csv")
    data = data.merge(params[params.selected][["model","risk","radius"]],
                      validate="many_to_one",on=["model","risk","radius"])
    growth(data,folder,"Growth during calibration","calibration_growth")
