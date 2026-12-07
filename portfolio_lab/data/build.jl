using DuckDB, DBInterface, Dates

quoted(x) = "'" * replace(string(x), "'" => "''") * "'"
csv_table(path) = "read_csv($(quoted(abspath(path))), header=true, all_varchar=true, nullstr=['','.'])"

function stage_daily(db, daily, supplement, staging)
    query(sql) = DBInterface.execute(db,sql)
    query("CREATE TEMP VIEW export_daily AS SELECT * FROM $(csv_table(daily))")
    columns = Set(lowercase(r.column_name) for r in query("DESCRIBE export_daily"))
    hasflag = "dlyprcflg" in columns
    price_flag = hasflag ? "dlyprcflg" : "NULL::VARCHAR"
    dollar_volume = "dlyprcvol" in columns ? "dlyprcvol::DOUBLE" : "NULL::DOUBLE"
    query("""
        COPY (SELECT year(dlycaldt::DATE) AS yr, permno::BIGINT AS permno, dlycaldt::DATE AS dlycaldt,
            dlydelflg, dlyprc::DOUBLE AS dlyprc, dlyprevdt::DATE AS dlyprevdt, dlyret::DOUBLE AS dlyret,
            dlyretmissflg, dlyretdurflg, dlyvol::DOUBLE AS dlyvol, dlybid::DOUBLE AS dlybid,
            dlyask::DOUBLE AS dlyask, $dollar_volume AS dlyprcvol, $price_flag AS dlyprcflg
        FROM export_daily) TO $(quoted(staging)) (FORMAT parquet, COMPRESSION zstd)
    """)
    query("CREATE TEMP VIEW source AS SELECT * FROM read_parquet($(quoted(staging)))")
    query("CREATE TEMP TABLE flags(permno BIGINT, day DATE, flag VARCHAR)")
    if !hasflag
        supplement == "-" && error("Provide DlyPrcFlg or a historical price flag supplement")
        query("""
            INSERT INTO flags SELECT DISTINCT permno::BIGINT,dlycaldt::DATE,dlyprcflg
            FROM $(csv_table(supplement))
        """)
        first(query("SELECT count(*)-count(DISTINCT (permno,day)) FROM flags"))[1] == 0 ||
            error("Conflicting supplemental price flags")
    end
    query("CREATE TABLE import_summary(year INTEGER,raw_rows BIGINT,unique_model_rows BIGINT)")
    years = [r.yr for r in query("SELECT DISTINCT yr FROM source ORDER BY yr")]
    isempty(years) && error("Empty stock export")
    flag = hasflag ? "s.dlyprcflg" : "f.flag"
    for (i,yr) in enumerate(years)
        query("""
            CREATE OR REPLACE TEMP TABLE batch AS
            SELECT DISTINCT s.* EXCLUDE(dlyprcflg,yr), $flag AS dlyprcflg,
                   $(!hasflag) AND f.flag IS NULL AS allow_price_proxy
            FROM source s LEFT JOIN flags f ON f.permno=s.permno AND f.day=s.dlycaldt
            WHERE s.yr=$yr
        """)
        first(query("SELECT count(*)-count(DISTINCT (permno,dlycaldt)) FROM batch"))[1] == 0 ||
            error("Conflicting daily observations in $yr")
        query((i == 1 ? "CREATE TEMP TABLE d AS " : "INSERT INTO d ") * "SELECT * FROM batch")
        query("""INSERT INTO import_summary SELECT $yr,
                 (SELECT count(*) FROM source WHERE source.yr=$yr),(SELECT count(*) FROM batch)""")
        println("Staged ",yr)
    end
    query("DROP VIEW source")
    rm(staging)
    query("CREATE TEMP VIEW k AS SELECT dlycaldt AS date,count(*) AS expected_rows FROM d GROUP BY dlycaldt")
end

function build(daily,history,events,flags,public_series,destination)
    ispath(destination) && error("Choose a fresh database path")
    parent = dirname(abspath(destination))
    mkpath(parent)
    mktempdir(parent) do tmp
        path = joinpath(tmp,"portfolio.duckdb")
        db = DuckDB.DB(path)
        query(sql) = DBInterface.execute(db,sql)
        try
            query("SET threads=$(max(3,Threads.nthreads()))")
            query("SET memory_limit='2GB'")
            query("SET preserve_insertion_order=false")
            stage_daily(db,daily,flags,joinpath(tmp,"daily.parquet"))
            query("CREATE TEMP VIEW history_export AS SELECT * FROM $(csv_table(history))")
            known = any(lowercase(r.column_name) == "conditionaltype" for r in query("DESCRIBE history_export"))
            extra = known ? "false AS allow_unknown_conditional" :
                            "NULL::VARCHAR AS conditionaltype,true AS allow_unknown_conditional"
            query("CREATE TEMP VIEW h AS SELECT *, $extra FROM history_export")
            query("CREATE TEMP VIEW e AS SELECT * FROM $(csv_table(events))")
            query("""CREATE TEMP VIEW benchmark_input AS SELECT date::DATE AS day,market::DOUBLE AS market,
                     rf::DOUBLE AS rf,sptr_level::DOUBLE AS level FROM $(csv_table(public_series))""")
            missing_sessions = first(query("""
                SELECT count(*) FROM benchmark_input WHERE market IS NOT NULL
                AND day BETWEEN (SELECT min(date) FROM k) AND (SELECT max(date) FROM k)
                AND day NOT IN (SELECT date FROM k)
            """))[1]
            missing_sessions == 0 || error("Daily export is missing $missing_sessions market sessions")
            for sql in split(read(joinpath(@__DIR__,"clean.sql"),String),"-- step")
                isempty(strip(sql)) || query(sql)
            end
            query("""
                CREATE TABLE benchmarks AS SELECT c.day,b.market,b.rf,b.level AS sptr_level,
                       b.level/nullif(p.level,0)-1 AS sptr_return
                FROM calendar c LEFT JOIN benchmark_input b ON c.day=b.day
                LEFT JOIN benchmark_input p ON c.prev_day=p.day
            """)
            first(query("SELECT count(*) FROM benchmarks WHERE market IS NULL OR rf IS NULL"))[1] == 0 ||
                error("Missing daily market or risk-free return")
            query("CHECKPOINT")
        finally
            DBInterface.close!(db)
        end
        mv(path,destination)
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    length(ARGS) == 6 || error("Usage: build.jl daily history events flags_or_dash public.csv new.duckdb")
    build(ARGS...)
end
