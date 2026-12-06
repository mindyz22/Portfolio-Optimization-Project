"""
Keep only the Date and Adj Close columns of every CSV in a folder.
Cleaned copies are saved to ~/Downloads/cleaned_csvs (originals are not modified).

How to run in VS Code:
  1. pip install pandas
  2. Set INPUT_DIR below to the folder containing your CSVs.
  3. Click the Run button (or run `python clean_csvs.py` in the terminal).
"""
from pathlib import Path

import pandas as pd

# >>> EDIT THIS: folder with your original CSV files <<<
INPUT_DIR = Path("stocks").expanduser()

OUTPUT_DIR = Path.home() / "Downloads" / "cleaned_csvs"
KEEP = ["Date", "Adj Close"]


def main():
    if not INPUT_DIR.is_dir():
        raise SystemExit(f"Folder not found: {INPUT_DIR}\nEdit INPUT_DIR at the top of this script.")

    OUTPUT_DIR.mkdir(parents=True, exist_ok=True)
    files = sorted(INPUT_DIR.glob("*.csv"))
    if not files:
        raise SystemExit(f"No .csv files found in {INPUT_DIR}")

    done, skipped = 0, []
    for f in files:
        try:
            df = pd.read_csv(f)
            df.columns = df.columns.str.strip()
            missing = [c for c in KEEP if c not in df.columns]
            if missing:
                skipped.append((f.name, f"missing columns {missing}"))
                continue
            df[KEEP].to_csv(OUTPUT_DIR / f.name, index=False)
            done += 1
        except Exception as e:  # keep going if one file is broken
            skipped.append((f.name, str(e)))

    print(f"Cleaned {done}/{len(files)} files -> {OUTPUT_DIR}")
    for name, reason in skipped:
        print(f"  skipped {name}: {reason}")


if __name__ == "__main__":
    main()