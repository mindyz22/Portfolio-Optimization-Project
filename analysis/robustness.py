"""Compare each robust LP portfolio on the same original forecast scenarios."""
from pathlib import Path
import sys
import pandas as pd
from plots import COLORS, frame, save

def plot(source, folder):
    df = pd.read_csv(source)
    fig,ax = frame("The price of robustness",
                   f"{df.date.iloc[0]}   ·   300 stocks   ·   One-month return forecasts",
                   "Forecast after linear costs (%)")
    ax.plot(df.radius,100*df.nominal,marker="o",color=COLORS["Simplex LP"],label="Nominal forecast")
    ax.plot(df.radius,100*df.worst_case,marker="s",color=COLORS["Robust LP"],label="Worst original scenario")
    ax.set_xlabel("Uncertainty radius")
    ax.set_xticks(df.radius, [f"{r:g}" for r in df.radius])
    ax.axhline(0,color="#8b969e",lw=.9)
    ax.legend(frameon=False,ncol=2,loc="upper right")
    folder.mkdir(exist_ok=True,parents=True)
    save(fig,folder,"robustness")

if __name__ == "__main__":
    plot(Path(sys.argv[1]),Path(sys.argv[2]))
