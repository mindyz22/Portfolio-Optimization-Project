DROP TABLE IF EXISTS batch
-- step
CREATE TABLE calendar AS
WITH dates AS (SELECT date::DATE AS day, expected_rows::BIGINT AS expected_rows FROM k)
SELECT *, row_number() OVER (ORDER BY day) AS session,
       lag(day) OVER (ORDER BY day) AS prev_day, lead(day) OVER (ORDER BY day) AS next_day
FROM dates
-- step
SELECT CASE WHEN NOT EXISTS (SELECT 1 FROM calendar) OR EXISTS
  (SELECT day FROM calendar GROUP BY day HAVING count(*)<>1 OR day IS NULL OR min(expected_rows)<=0 OR count(expected_rows)<>1)
THEN error('Empty or invalid source calendar') ELSE true END
-- step
CREATE TABLE security_history AS
SELECT permno::BIGINT AS permno, permco::BIGINT AS permco, secinfostartdt::DATE AS beg,
       coalesce(secinfoenddt::DATE, DATE '9999-12-31') AS fin, securitybegdt::DATE AS listed,
       ticker, sharetype,securitytype,securitysubtype,usincflg,issuertype,primaryexch,conditionaltype,tradingstatusflg,
       coalesce(sharetype='NS' AND securitytype='EQTY' AND securitysubtype='COM'
         AND usincflg='Y' AND issuertype IN ('ACOR','CORP') AND primaryexch IN ('N','A','Q')
         AND (conditionaltype='RW' OR (conditionaltype IS NULL AND allow_unknown_conditional)) AND tradingstatusflg='A',false) AS eligible_class
FROM h
-- step
SELECT CASE WHEN EXISTS (SELECT 1 FROM (
  SELECT *, max(fin) OVER (PARTITION BY permno ORDER BY beg ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS earlier_end
  FROM security_history) s WHERE permno IS NULL OR beg IS NULL OR beg>fin OR beg<=earlier_end)
THEN error('Invalid/overlapping security history; resolve before as-of joining') ELSE true END
-- step
CREATE TABLE delistings AS
SELECT permno::BIGINT AS permno, delistingdt::DATE AS last_price_date, deldlydt::DATE AS return_date,
       delret::DOUBLE AS source_delret, delretmisstype, delactiontype, delstatustype,
       delreasontype, delpaymenttype, delamtdt::DATE AS amount_date, delnextdt::DATE AS next_price_date,
       nullif(delpermno::BIGINT,0) AS successor_permno
FROM e
-- step
SELECT CASE WHEN EXISTS (SELECT permno,return_date FROM delistings WHERE return_date IS NOT NULL
  GROUP BY ALL HAVING count(*)>1) OR EXISTS(SELECT 1 FROM delistings WHERE permno IS NULL OR last_price_date IS NULL)
THEN error('Ambiguous delisting event identity') ELSE true END
-- step
CREATE TABLE daily AS
WITH typed AS (
  SELECT permno::BIGINT AS permno,dlycaldt::DATE AS day,dlydelflg AS del_flag,
         allow_price_proxy, dlyprcvol::DOUBLE AS source_dollar_volume,dlyprc::DOUBLE AS source_price,dlyprcflg AS price_flag,dlyvol::DOUBLE AS shares,
         dlyret::DOUBLE AS source_return,dlyretmissflg AS miss_flag,dlyretdurflg AS duration,
         dlyprevdt::DATE AS previous_price_date,dlybid::DOUBLE AS bid,dlyask::DOUBLE AS ask
  FROM d),
measures AS (
  SELECT *,
    CASE WHEN source_return>=-1 AND isfinite(source_return) AND coalesce(miss_flag,'NA')='NA'
         THEN source_return END AS holding_return,
    CASE WHEN (price_flag IN ('TR','BA') OR (price_flag IS NULL AND allow_price_proxy)) AND source_price>0 AND isfinite(source_price)
         THEN source_price END AS mark_price,
    CASE WHEN shares>=0 AND isfinite(shares) THEN shares END AS valid_volume
  FROM typed)
SELECT *, CASE WHEN del_flag='N' AND duration IN ('D1','D2','D3','D4','DU')
               AND previous_price_date=(SELECT prev_day FROM calendar WHERE calendar.day=measures.day)
               THEN holding_return END AS estimation_return,
       CASE WHEN del_flag='N' AND (price_flag IN ('TR','BA') OR (price_flag IS NULL AND allow_price_proxy)) AND valid_volume IS NOT NULL
            THEN CASE WHEN isfinite(source_dollar_volume) AND source_dollar_volume>=0
                      THEN source_dollar_volume ELSE mark_price*valid_volume END END AS dollar_volume,
       CASE WHEN del_flag='N' AND bid>0 AND ask>=bid AND isfinite(ask)
            THEN (ask-bid)/(ask+bid) END AS half_spread,
       coalesce(del_flag='N' AND (price_flag='TR' OR (price_flag IS NULL AND allow_price_proxy)) AND (mark_price>0 OR (source_dollar_volume>0 AND isfinite(source_dollar_volume))) AND valid_volume>0,false) AS closing_trade
FROM measures
-- step
DROP TABLE d
-- step
SELECT CASE WHEN EXISTS(SELECT 1 FROM daily WHERE permno IS NULL OR day IS NULL OR del_flag IS NULL OR del_flag NOT IN ('N','Y'))
  OR EXISTS (SELECT permno,day FROM daily GROUP BY ALL HAVING count(*)>1)
THEN error('Missing keys, ambiguous daily records, or unexpected CIZ delisting flag; inspect source rows') ELSE true END
-- step
SELECT CASE WHEN EXISTS (SELECT 1 FROM calendar c FULL JOIN
  (SELECT day,count(*) AS n FROM daily GROUP BY day) x USING(day)
  WHERE c.expected_rows IS DISTINCT FROM x.n)
THEN error('Incomplete daily extract: session row counts disagree with WRDS calendar') ELSE true END
-- step
-- Never sum/multiply daily terminal returns and the audit-table DelRet.
CREATE TABLE terminal_audit AS
SELECT coalesce(e.permno,d.permno) AS permno, e.last_price_date, coalesce(e.return_date,d.day) AS return_date,
       e.source_delret, d.holding_return AS daily_delret, e.delretmisstype,e.delactiontype,e.delstatustype,e.delreasontype,
       e.delpaymenttype,e.amount_date,e.next_price_date,e.successor_permno,
       CASE WHEN e.permno IS NULL THEN 'daily_only'
            WHEN e.return_date IS NULL THEN 'missing_event_date'
            WHEN e.return_date>(SELECT max(day) FROM calendar) OR e.return_date<(SELECT min(day) FROM calendar) THEN 'outside_extract'
            WHEN d.permno IS NULL AND e.delretmisstype='NA' AND e.source_delret>=-1
                 AND isfinite(e.source_delret) AND EXISTS (
                     SELECT 1 FROM daily p WHERE p.permno=e.permno AND p.day=e.last_price_date)
                 AND NOT EXISTS (
                     SELECT 1 FROM daily p WHERE p.permno=e.permno AND p.day>e.last_price_date
                     AND p.day<=e.return_date)
                 THEN 'event_only'
            WHEN d.permno IS NULL THEN 'missing_daily_event'
            WHEN d.holding_return IS NULL THEN 'unresolved_return'
            WHEN e.source_delret IS NOT NULL AND e.source_delret>=-1 AND abs(e.source_delret-d.holding_return)>0.00001 THEN 'return_disagreement'
            ELSE 'matched' END AS status
FROM delistings e FULL JOIN (SELECT * FROM daily WHERE del_flag='Y') d
  ON e.permno=d.permno AND e.return_date=d.day
-- step
-- Audit rows remain separate from the ledger to avoid losing securities without metadata.
CREATE VIEW ledger AS
SELECT coalesce(d.permno,t.permno) AS permno, coalesce(d.day,t.return_date) AS day,
       d.* EXCLUDE(permno,day), t.status AS terminal_status,
       CASE WHEN t.permno IS NOT NULL OR d.del_flag='Y' THEN 'terminal'
            WHEN d.closing_trade THEN 'traded' ELSE 'no_close_trade' END AS observation_type,
       CASE WHEN t.status='event_only' THEN t.source_delret
            WHEN t.status IN ('return_disagreement','missing_daily_event','unresolved_return')
            THEN NULL ELSE d.holding_return END AS valuation_return,
       CASE WHEN t.status IN ('matched','event_only') THEN greatest(t.return_date,t.amount_date,t.next_price_date) END
          AS terminal_information_floor, t.delpaymenttype, t.successor_permno
FROM daily d FULL JOIN (SELECT * FROM terminal_audit
  WHERE return_date BETWEEN (SELECT min(day) FROM calendar) AND (SELECT max(day) FROM calendar)) t
  ON d.permno=t.permno AND d.day=t.return_date
-- step
CREATE TABLE signals AS
SELECT c.day, c.session,c.next_day AS execution_date,
       first_day.day AS window_start, c.session-first_day.session+1 AS expected_5y
FROM calendar c ASOF LEFT JOIN calendar first_day
ON (c.day-INTERVAL '5 years')::DATE <= first_day.day
WHERE month(c.day)<>month(c.next_day)
  AND (c.day-INTERVAL '5 years')::DATE >= (SELECT min(day) FROM calendar)
-- step
CREATE TABLE candidates AS
WITH rolled AS (
  SELECT d.permno,c.day, d.closing_trade,
       count(d.estimation_return) OVER years5 AS valid_5y,
       count(d.estimation_return) OVER days60 AS returns_60,
       count(d.dollar_volume) OVER days60 AS volumes_60,
       avg(d.dollar_volume) OVER days60 AS adv60,
       stddev_samp(d.estimation_return) OVER days60 AS vol60,
       median(d.half_spread) OVER days60 AS half_spread60,
       count(d.half_spread) OVER days60 AS quotes_60
  FROM daily d JOIN calendar c USING(day)
  SEMI JOIN (SELECT DISTINCT permno FROM security_history WHERE eligible_class) names USING(permno)
  WINDOW years5 AS (PARTITION BY d.permno ORDER BY c.day RANGE BETWEEN INTERVAL '5 years' PRECEDING AND CURRENT ROW),
         days60 AS (PARTITION BY d.permno ORDER BY c.session RANGE BETWEEN 59 PRECEDING AND CURRENT ROW)
)
SELECT r.*,h.permco,h.ticker,h.primaryexch,s.expected_5y,s.execution_date,
    CASE WHEN h.permno IS NULL OR NOT h.eligible_class THEN 'classification'
         WHEN h.listed IS NULL OR h.listed>s.window_start THEN 'less_than_five_years'
         WHEN 100*r.valid_5y<95*s.expected_5y THEN 'incomplete_history'
         WHEN r.returns_60<>60 THEN 'missing_recent_return'
         WHEN r.volumes_60<>60 OR r.adv60<=0 THEN 'missing_liquidity'
         WHEN NOT r.closing_trade THEN 'no_close_trade'
         ELSE 'eligible' END AS status
FROM rolled r JOIN signals s USING(day)
LEFT JOIN security_history h ON r.permno=h.permno AND r.day BETWEEN h.beg AND h.fin
-- step
CREATE TABLE universe AS
SELECT * EXCLUDE(status),row_number() OVER (PARTITION BY day ORDER BY adv60 DESC,permno) AS liquidity_rank
FROM candidates WHERE status='eligible'
QUALIFY liquidity_rank<=1000
-- step
CREATE VIEW audit_counts AS
 SELECT 'daily_rows' AS item, count(*) AS n FROM daily
 UNION ALL SELECT 'invalid_numeric_return', count(*) FROM daily WHERE source_return < -1 OR NOT isfinite(source_return)
 UNION ALL SELECT 'missing_holding_return',count(*) FROM daily WHERE holding_return IS NULL
 UNION ALL SELECT 'multi_period_return',count(*) FROM daily WHERE duration LIKE 'P%'
 UNION ALL SELECT 'universe_'||status,count(*) FROM candidates GROUP BY status
 UNION ALL SELECT 'terminal_'||status,count(*) FROM terminal_audit GROUP BY status
 UNION ALL SELECT 'signals_below_1000',count(*) FROM (SELECT s.day FROM signals s LEFT JOIN universe u USING(day) GROUP BY s.day HAVING count(u.permno)<1000)
-- step
CREATE VIEW monthly_coverage AS
SELECT s.day,s.execution_date,s.expected_5y,count(u.permno) AS names,
       count(u.permno) FILTER(WHERE liquidity_rank<=100) AS top100,
       count(u.permno) FILTER(WHERE liquidity_rank<=300) AS top300
FROM signals s LEFT JOIN universe u USING(day)
GROUP BY s.day,s.execution_date,s.expected_5y
