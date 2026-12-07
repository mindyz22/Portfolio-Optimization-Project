"""Show raw training scores separately from the neighborhood selection rule."""
import argparse
from pathlib import Path
import numpy as np
import pandas as pd
from matplotlib import pyplot as plt
from matplotlib.lines import Line2D

def plot(directory):
    returns = pd.read_csv(directory / "return_grid.csv")
    months = pd.read_csv(directory / "risk_grid_months.csv")
    agg = months.groupby(["correlation_half","volatility_half"],as_index=False).agg(
        loss=("loss","mean"),vol_error_pp=("vol_error_pp","mean"),months=("signal","size"))
    agg["selected"]=agg.loss.eq(agg.loss.min())
    agg.to_csv(directory/"risk_grid.csv",index=False)
    fig,axes=plt.subplots(1,2,figsize=(11.4,4.8))
    fig.subplots_adjust(left=.07,right=.97,top=.77,bottom=.20,wspace=.30)
    fig.text(.07,.92,"Choosing the return forecast",fontsize=20,weight="semibold",color="#1b3040")
    fig.text(.07,.85,"Simplex LP net Sharpe ratio  ·  300 stocks  ·  $10M fund  ·  2006–2019",color="#4B5861")
    lo,hi=returns.sharpe.min(),returns.sharpe.max()
    for ax,col,title in zip(axes,["sharpe","neighborhood_sharpe"],["Each parameter pair","Average across neighboring pairs"]):
        table = returns.pivot(index="formation",columns="half_life",values=col)
        im=ax.imshow(table.values,origin="lower",aspect="auto",cmap="viridis",vmin=lo,vmax=hi)
        ax.set_title(title,loc="left",fontsize=12)
        ax.set_xticks(np.arange(12),table.columns)
        ax.set_yticks(np.arange(10),table.index)
        ax.set_xlabel("Half-life (months)")
        ax.set_ylabel("Formation window (months)")
        peak = returns.loc[returns.sharpe.idxmax()]
        chosen = returns[returns.selected].iloc[0]
        ax.scatter(peak.half_life - 1, peak.formation / 6 - 1, marker="x", color="white", s=45, lw=2)
        ax.scatter(chosen.half_life - 1, chosen.formation / 6 - 1, marker="s",
                   facecolors="none", edgecolors="white", s=123, lw=1.8)
    fig.colorbar(im,ax=axes.ravel().tolist(),shrink=.91,pad=.02,label="Net Sharpe")
    handles=[Line2D([],[],marker="x",linestyle="",color="#273749",label="Best individual cell"),
             Line2D([],[],marker="s",linestyle="",markerfacecolor="none",color="#273749",label="Selected neighborhood center")]
    fig.legend(handles=handles,loc="lower center",ncol=2,frameon=False)
    for ext in ("pdf","png"):
        fig.savefig(directory/f"return_grid.{ext}",dpi=175)
    plt.close(fig)

    table=agg.pivot(index="correlation_half",columns="volatility_half",values="loss")
    fig,ax=plt.subplots(figsize=(7.2,4.2))
    fig.subplots_adjust(left=.20,right=.96,top=.75,bottom=.19)
    fig.text(.08,.91,"Choosing the risk forecast",size=18,weight="semibold",color="#1b3040")
    fig.text(.08,.83,"Average covariance forecast loss  ·  Lower is better  ·  2006–2019",color="#4b5861")
    ax.imshow(table,aspect="auto",cmap="Blues_r")
    mid=(table.to_numpy().min()+table.to_numpy().max())/2
    for i,row in enumerate(table.to_numpy()):
        for j,x in enumerate(row):
            ax.text(j,i,f"{x:.3f}",ha="center",va="center",color="white" if x<mid else "#17384a")
    ax.set_xticks(range(len(table.columns)),["60-day uniform","1","2","3","6"])
    ax.set_yticks(range(len(table.index)),["5-year uniform","6","12","24"])
    ax.set_xlabel("Volatility half-life (months)")
    ax.set_ylabel("Correlation half-life (months)")
    for ext in ("pdf","png"):
        fig.savefig(directory/f"risk_grid.{ext}",dpi=175)
    plt.close(fig)

if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory",type=Path)
    plot(parser.parse_args().directory)
