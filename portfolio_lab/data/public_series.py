"""Fetch the public daily market factor, risk-free return, and S&P 500 total-return level."""
import csv
import io
import json
import sys
import urllib.request
import zipfile
from datetime import datetime, timezone
from pathlib import Path

def get(url):
    request = urllib.request.Request(url, headers={'User-Agent':'Mozilla/5.0'})
    with urllib.request.urlopen(request, timeout=90) as r:
        return r.read()

def build(path):
    ff = 'https://mba.tuck.dartmouth.edu/pages/faculty/ken.french/ftp/F-F_Research_Data_Factors_daily_CSV.zip'
    with zipfile.ZipFile(io.BytesIO(get(ff))) as archive:
        data = archive.read(archive.namelist()[0]).decode('latin1').splitlines()
    header = next(i for i,s in enumerate(data) if 'Mkt-RF' in s and 'RF' in s)
    fields = [x.strip() for x in data[header].split(',')]
    market = {}
    for row in csv.reader(data[header+1:]):
        if not row or not row[0].strip().isdigit():
            continue
        d = datetime.strptime(row[0].strip(), '%Y%m%d').date()
        if d.year >= 1999:
            ex, rf = [float(row[fields.index(k)]) for k in ('Mkt-RF','RF')]
            if d in market or min(ex,rf) <= -99:
                raise ValueError(f'Invalid French row on {d}')
            market[d] = ((ex+rf)/100, rf/100)
    endpoint = int(datetime.now(timezone.utc).timestamp())
    url = f'https://query1.finance.yahoo.com/v8/finance/chart/%5ESP500TR?period1=915148800&period2={endpoint}&interval=1d'
    series = json.loads(get(url))['chart']['result'][0]
    if series['meta']['symbol'] != '^SP500TR' or series['meta']['currency'] != 'USD':
        raise ValueError('Unexpected index identity')
    levels = {}
    for ts, level in zip(series['timestamp'], series['indicators']['quote'][0]['close'], strict=True):
        d = datetime.fromtimestamp(ts,timezone.utc).date()
        if d in levels or (level is not None and level <= 0):
            raise ValueError(f'Invalid index row on {d}')
        levels[d] = level
    if not market or not levels:
        raise ValueError('Empty benchmark download')
    with path.open('x',newline='') as f:
        writer = csv.writer(f)
        writer.writerow(['date', 'market', 'rf', 'sptr_level'])
        for d in sorted(market.keys() | levels.keys()):
            writer.writerow([d, *market.get(d, (None, None)), levels.get(d)])
    print(f'French through {max(market)}, SPTR through {max(levels)}')

if __name__ == '__main__':
    build(Path(sys.argv[1]))
