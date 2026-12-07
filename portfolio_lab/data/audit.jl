using DuckDB,DBInterface
function audit(path)
    db=DuckDB.DB(path; readonly=true)
    metrics=[
        "Daily coverage"=>"SELECT min(day) AS start,max(day) AS stop,count(*) AS sessions FROM calendar",
        "Import"=>"SELECT sum(raw_rows) AS source_rows,sum(unique_model_rows) AS unique_rows,sum(raw_rows-unique_model_rows) AS repeat_rows FROM import_summary",
        "Eligible universes"=>"SELECT min(day) AS first_signal,max(day) AS last_signal,min(top100) AS smallest_100,min(top300) AS smallest_300,min(names) AS smallest_1000,count(*) AS signals FROM monthly_coverage",
        "Delisting audit"=>"SELECT status,count(*) AS events FROM terminal_audit GROUP BY status ORDER BY status",
        "Benchmark overlap"=>"SELECT count(*) AS sessions,count(market) AS market_days,count(rf) AS rf_days,count(sptr_return) AS index_returns FROM benchmarks",
        "Price flag coverage"=>"SELECT allow_price_proxy AS fallback,count(*) AS rows FROM daily GROUP BY allow_price_proxy ORDER BY fallback",
        "Fund size inputs"=>"SELECT count(*) AS ranked_rows,min(adv60) AS min_adv,min(vol60) AS min_vol,count(*) FILTER(WHERE adv60 IS NULL OR vol60 IS NULL) AS missing_input FROM universe",
        "Security history"=>"SELECT count(*) AS intervals,count(distinct permno) AS securities,count(conditionaltype) AS condition_known FROM security_history"
    ]
    try
        for (title,sql) in metrics
            println(title)
            for r in DBInterface.execute(db,sql)
                println(join([string(k,"=",getproperty(r,k)) for k in propertynames(r)],", "))
            end
        end
    finally
        DBInterface.close!(db)
    end
end
if abspath(PROGRAM_FILE)==@__FILE__
    audit(only(ARGS))
end
