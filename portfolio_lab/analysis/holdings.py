"""Plot concentration at one rebalance from the model diagnostics CSV."""
import sys
from pathlib import Path
import numpy as np
import pandas as pd
from plots import COLORS, frame, save

def plot(source, folder):
    df = pd.read_csv(source)
    df["model"] = df.model.replace({"nominal LP":"Simplex LP","Nominal LP":"Simplex LP"})
    if df.date.nunique() != 1:
        raise ValueError("Choose a single rebalance")
    day = pd.Timestamp(df.date.iloc[0]).strftime("%B %d, %Y")
    fig,ax = frame("How many stocks drive the portfolio?",f"{day}   ·   $10M fund   ·   5% position cap","Effective number of holdings")
    ax.axhline(20,color="#bec6ce",lw=1,ls="--")
    for j,(key,name) in enumerate([("Simplex LP","Simplex LP"),("robust LP","Robust LP"),("nonlinear","Nonlinear")]):
        g = df[df.model==key].sort_values("n")
        x = np.arange(len(g))+(j-1)*.075
        ax.plot(x,g.effective_holdings,color=COLORS[name],marker=["o","s","D"][j],
                lw=1.5,ms=5,label=name)
    ax.set_xticks(range(len(g)),[f"{v:,}" for v in g.n])
    ax.set_xlim(-.22,len(g)-.78)
    ax.set_ylim(18, max(df.effective_holdings)+2)
    ax.legend(ncol=3,frameon=False,loc="upper left",fontsize=9)
    fig.text(.12,.055,"Eligible stocks   ·   Effective holdings = 1 / sum of squared weights.",size=9,color="#55616c")
    folder.mkdir(parents=True,exist_ok=True)
    save(fig,folder,"holdings")

if __name__ == "__main__":
    plot(Path(sys.argv[1]),Path(sys.argv[2]))
