"""
Convert each cleaned daily CSV (Date, Adj Close) into a monthly CSV.
For every month, keeps the LAST available trading day's Adj Close (the month-end price).
Originals are not modified; monthly copies go to a new folder with the same filenames.

Run in VS Code:  pip install pandas   then edit the two paths below and click Run.
"""
from pathlib import Path

import pandas as pd

# >>> EDIT THESE <<<
INPUT_DIR = Path.home() / "Downloads" / "cleaned_csvs"     # output of clean_csvs.py
OUTPUT_DIR = Path.home() / "Downloads" / "monthly_csvs"


def to_monthly(df: pd.DataFrame) -> pd.DataFrame:
    df = df.dropna(subset=["Date", "Adj Close"])
    df = df[df["Adj Close"] > 0].sort_values("Date")        # drop zero/negative bad prices
    month = df["Date"].dt.to_period("M")
    return (df.groupby(month).last()                         # last trading day of each month
              .reset_index(drop=True)[["Date", "Adj Close"]])


def main():
    if not INPUT_DIR.is_dir():
        raise SystemExit(f"Folder not found: {INPUT_DIR}\nEdit INPUT_DIR at the top of this script.")
    files = sorted(INPUT_DIR.glob("*.csv"))
    if not files:
        raise SystemExit(f"No .csv files found in {INPUT_DIR}")
    OUTPUT_DIR.mkdir(parents=True, exist_ok=True)

    done, skipped = 0, []
    for f in files:
        try:
            df = pd.read_csv(f, parse_dates=["Date"])
            monthly = to_monthly(df)
            if monthly.empty:
                skipped.append((f.name, "no valid rows"))
                continue
            monthly.to_csv(OUTPUT_DIR / f.name, index=False)
            print(f"{f.name}: {len(df)} daily rows -> {len(monthly)} months "
                  f"({monthly['Date'].iloc[0].date()} to {monthly['Date'].iloc[-1].date()})")
            done += 1
        except Exception as e:
            skipped.append((f.name, str(e)))

    print(f"\nConverted {done}/{len(files)} files -> {OUTPUT_DIR}")
    for name, reason in skipped:
        print(f"  skipped {name}: {reason}")


if __name__ == "__main__":
    main()