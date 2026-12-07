"""Compare realized returns under two recovery assumptions for missing delistings."""
import sys
from pathlib import Path
import numpy as np
import pandas as pd

def compare(base, alternative, destination):
    keys = ["model","n","fund","date"]
    a = pd.read_csv(base,usecols=keys+["net","unresolved_weight"])
    b = pd.read_csv(alternative,usecols=keys+["net"])
    paired = a.merge(b,on=keys,how="outer",validate="1:1",suffixes=("_writeoff","_flat"))
    affected = paired.groupby(keys[:-1]).unresolved_weight.transform("max").gt(0)
    if paired.net_writeoff.isna().any() or paired.loc[affected,"net_flat"].isna().any():
        raise ValueError("Incomplete recovery path for a portfolio with unresolved exposure")
    paired["net_flat"] = paired.net_flat.fillna(paired.net_writeoff)
    def annual(x):
        return np.expm1(np.log1p(x).mean()*252)
    rows = []
    for key, g in paired.groupby(keys[:-1]):
        low, flat = annual(g.net_writeoff), annual(g.net_flat)
        rows.append(dict(zip(keys[:-1],key),writeoff_cagr=low,last_mark_cagr=flat,
                         difference_bp=(flat-low)*10000,
                         event_days=(g.unresolved_weight>0).sum(),max_exposure=g.unresolved_weight.max()))
    pd.DataFrame(rows).to_csv(destination,index=False)

if __name__ == "__main__":
    compare(*map(Path,sys.argv[1:]))
