include("../backtest.jl")

# Gains are in dollars per $100 of initial capital. The columns sum to the change in wealth.
function attribution(database, archive, path; kwargs...)
    ispath(path) && error("Choose a new output file")
    BLAS.set_num_threads(1)
    db = DuckDB.DB(database; readonly=true)
    try
        sqlpath = replace(abspath(archive),"'"=>"''")
        observed = collect(DBInterface.execute(db,"""
            SELECT date,net FROM read_csv_auto('$sqlpath')
            WHERE model IN ('Simplex LP','Nominal LP') AND n=300 AND fund=10000000 ORDER BY date
        """))
        wealth = vcat(100.,100 .* cumprod(1 .+ [r.net for r in observed]))
        low = argmin(wealth ./ accumulate(max, wealth))
        high = argmax(wealth[1:low])
        peak = high==1 ? Date(2019,12,31) : observed[high-1].date
        trough = observed[low-1].date
        categories = ["Stocks", "Cash interest", "Execution costs"]
        gains = zeros(3, 2)
        function record(day,id,gain)
            day > trough && return
            category = id > 0 ? 1 : id == 0 ? 2 : 3
            gains[category, day <= peak ? 1 : 2] += 100 * gain
        end
        config = (;n=300,fund=10^7,model="Simplex LP",multiplier=1.,risk=0.,radius=0.)
        mktempdir() do tmp
            simulate(db,[config],"attribution",joinpath(tmp,"daily.csv"),"writeoff";
                     first_date=Date(2019,12,1),last_date=lastdayofmonth(trough),settings=fitted_settings(dirname(archive)),record,kwargs...)
        end
        total = vec(sum(gains, dims=1))
        isapprox(total,[wealth[high]-100,wealth[low]-wealth[high]];atol=1e-5) ||
            error("Attribution failed to reconcile to the archived portfolio")
        open(path,"w") do io
            println(io,"source,through_peak,peak_to_trough")
            for (i, source) in pairs(categories)
                println(io,join((source,gains[i,1],gains[i,2]),","))
            end
        end
        println("Peak ",peak,", trough ",trough,", P&L ",total)
    finally
        DBInterface.close!(db)
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    length(ARGS)==3 || error("Usage: attribution.jl database daily.csv.gz output.csv")
    attribution(ARGS...)
end
