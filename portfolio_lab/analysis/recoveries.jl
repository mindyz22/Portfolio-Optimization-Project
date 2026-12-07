include("../backtest.jl")

function recovery_paths(database, daily_file, output)
    ispath(output) && error("Choose a new output file")
    BLAS.set_num_threads(1)
    db = DuckDB.DB(database; readonly=true)
    try
        DBInterface.execute(db,"SET threads=$(max(2,Threads.nthreads()))")
        path = replace(abspath(daily_file),"'"=>"''")
        cases = [(;r.n,r.fund,r.model,r.multiplier,r.risk,r.radius) for r in
                 DBInterface.execute(db,"""
                  SELECT DISTINCT n,fund,model,multiplier,risk,radius
                  FROM read_csv_auto('$path') WHERE unresolved_weight>0 ORDER BY n,fund,model
                 """)]
        if isempty(cases)
            write(output,"model,n,fund,date,net\n")
        else
            simulate(db,cases,"recovery",output,"flat";
                     first_date=Date(2019,12,1),last_date=Date(2026,9,30),settings=fitted_settings(dirname(daily_file)))
        end
    finally
        DBInterface.close!(db)
    end
end

if abspath(PROGRAM_FILE)==@__FILE__
    length(ARGS)==3 || error("Usage: recoveries.jl DB daily.csv flat.csv")
    recovery_paths(ARGS...)
end
