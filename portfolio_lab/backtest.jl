include("src/forecasts.jl")
include("src/strategies.jl")
include("src/execution.jl")
using DelimitedFiles

function month_panel(db, signal, finish, ids)
    names = join(ids, ",")
    days = collect(DBInterface.execute(db, """
        SELECT day, market, rf, sptr_return FROM benchmarks
        WHERE day > '$signal' AND day <= '$finish' ORDER BY day
    """))
    observations = Dict(d.day => Dict{Int,NamedTuple}() for d in days)
    for r in DBInterface.execute(db, """
        SELECT permno, day, valuation_return AS ret, coalesce(closing_trade,false) AS traded,
               observation_type='terminal' AS terminal, terminal_information_floor AS release
        FROM ledger WHERE permno IN ($names) AND day > '$signal' AND day <= '$finish'
    """)
        observations[r.day][r.permno] = (;r.ret, r.traded, r.terminal, r.release)
    end
    return days, observations
end

function configurations(mode, sizes, funds, multiples, params)
    cases = NamedTuple[]
    validating = mode == "validate"
    for n in sizes, fund in funds
        models = ["Nonlinear", "Turnover matched"]
        if !validating
            models = ["Equal weight", "Minimum variance", "Simplex LP", "Robust LP",
                      "Nonlinear", "No uncertainty", "Turnover matched"]
            if n == 300 && fund == 10_000_000
                append!(models, ["Variance", "Variance and impact"])
            end
        end
        for model in models
            multipliers = [1.0]
            if model == "Turnover matched"
                multipliers = validating ? [0.1, 0.5, 1.0, 2.0, 4.0, 8.0, 16.0] : [multiples[(n, fund)]]
            end
            risk = model in ("Simplex LP", "Robust LP", "Minimum variance", "Equal weight") ? 0.0 : params.risk
            radius = if model == "Nonlinear"
                params.nl_radius
            elseif model in ("Robust LP", "Variance", "Variance and impact")
                params.lp_radius
            else
                0.0
            end
            for multiplier in multipliers
                push!(cases, (; n, fund, model, multiplier, risk, radius))
            end
        end
    end
    return cases
end

function run_month!(book,c,signal,ids,fit,costs,days,rows,outside,previous_outside,policy,record,minimum_weights; net_only=false)
    excess = Float64[]
    stream = IOBuffer()
    pool = ids[1:c.n]
    start = nav(book)
    old = [get(book.shares,i,0.0)/start for i in pool]
    spread = [costs[i].spread for i in pool]
    impact = [costs[i].vol * sqrt(c.fund / costs[i].adv) for i in pool]
    w = if c.model == "Minimum variance"
        minimum_weights[c.n]
    else
        target_weights(c.model,fit,old,spread,impact; c.multiplier, risk=c.risk, radius=c.radius)
    end
    w = map(x -> x > 1e-8 ? x : 0.0, w)
    w ./= sum(w)
    target = Dict(zip(pool,w))
    current = Set(pool)
    for (j,d) in enumerate(days)
        before = nav(book)
        stats = mark!(book,rows[d.day],d.day,d.rf,previous_outside,policy; record)
        trade = if j == 1
            previous_outside = outside
            rebalance!(book,target,rows[d.day],costs,c.fund,current,outside)
        else
            (; spread=0.,impact=0.,turnover=0.,forced=0.,outside_cost=0.,
               outside_weight=sum(v for (i,v) in book.shares if i in outside; init=0.)/nav(book))
        end
        fee_base = (nav(book) / (1-trade.spread-trade.impact)) / before
        record(d.day,-1,-before*fee_base*(trade.spread+trade.impact))
        if net_only
            push!(excess,nav(book)/before-1-d.rf)
            continue
        end
        line = (signal,d.day,c.n,c.fund,c.model,c.multiplier,nav(book)/before-1,d.rf,
                d.market,coalesce(d.sptr_return,""),fee_base*trade.spread,fee_base*trade.impact,
                trade.turnover,trade.forced,trade.outside_weight,stats.contribution/before,
                fee_base*trade.outside_cost,stats.stale/before,stats.unresolved/before,c.risk,c.radius)
        println(stream,join(line,","))
    end
    return net_only ? excess : String(take!(stream))
end

function load_forecast(db,signal,settings,recent_volatility)
    stocks,market,returns = market_data(db,signal)
    return stocks,forecasts(returns,market;settings,recent_volatility)
end

function simulate(db, cases, mode, output, policy; first_date, last_date, settings=fitted_settings(), recent_volatility=true,
                  fit_loader=load_forecast, panel_loader=month_panel, record=(day,id,gain)->nothing)
    q(sql) = DBInterface.execute(db,sql)
    signals = [r.day for r in q("SELECT day FROM signals ORDER BY day")]
    lastday = first(q("SELECT max(day) FROM calendar"))[1]
    if lastday == lastdayofmonth(lastday)
        push!(signals,lastday)
    end
    periods = [(a,b) for (a,b) in zip(signals,signals[2:end]) if first_date <= a && b <= last_date]
    isempty(periods) && error("No complete month in requested period")
    books = Dict(c => Book() for c in cases)
    rankings = [Set{Int}() for c in cases]
    costs = Dict{Int,NamedTuple}()
    open(output,"w") do io
        println(io,"signal,date,n,fund,model,multiplier,net,rf,market,sptr,spread,impact,turnover,forced,outside_weight,outside_gross,outside_cost,stale_weight,unresolved_weight,risk,radius")
        for (signal,finish) in periods
            if all(c -> c.model == "Equal weight",cases)
                stocks = liquidity_data(db,signal)
                fit = nothing
            else
                stocks,fit = fit_loader(db,signal,settings,recent_volatility)
            end
            maximum(c.n for c in cases) <= length(stocks) || error("Too few eligible names on $signal")
            ids = [s.permno for s in stocks]
            update_costs!(costs, stocks)
            held = union(ids, (keys(b.shares) for b in values(books))...)
            days, rows = panel_loader(db,signal,finish,held)
            outside = setdiff(Set(held),ids[1:100])
            minimum_weights = Dict(n => minimum_variance(fit.covariance[1:n,1:n])
                                   for n in unique(c.n for c in cases if c.model=="Minimum variance"))
            chunks = Vector{String}(undef,length(cases))
            Threads.@threads for ci in eachindex(cases)
                c = cases[ci]
                chunks[ci] = run_month!(books[c],c,signal,ids,fit,costs,days,rows,outside,rankings[ci],policy,record,minimum_weights)
                rankings[ci] = outside
            end
            foreach(chunk -> write(io,chunk),chunks)
            flush(io)
            println(mode," ",finish); flush(stdout)
        end
    end
end

function turnover_multipliers(path)
    data, header = readdlm(path,',',Any; header=true)
    col(s) = findfirst(==(s),vec(header))
    totals = Dict{Tuple{Int,Int,String,Float64}, Float64}()
    for row in eachrow(data)
        key = (Int(row[col("n")]),Int(row[col("fund")]),row[col("model")],row[col("multiplier")])
        totals[key] = get(totals,key,0.0) + row[col("turnover")]
    end
    result = Dict{Tuple{Int,Int},Float64}()
    for (n,d,model,k) in keys(totals)
        model == "Nonlinear" || continue
        grid = sort([v for (N,D,m,v) in keys(totals) if (N,D,m)==(n,d,"Turnover matched")])
        result[(n,d)] = argmin(v -> abs(totals[n,d,"Turnover matched",v]-totals[n,d,model,k]), grid)
    end
    return result
end

include("src/calibration.jl")
include("src/forecast_grid.jl")

function run(database, directory; sizes=[100,300,1000], funds=[10^6,10^7,10^8],
             mode="full", policy="strict")
    mode in ("full", "preview", "grid") || error("Choose full, preview or grid")
    policy in ("strict","writeoff","flat") || error("Choose strict, writeoff or flat")
    isfile(database) || error("Missing cleaned database")
    ispath(directory) && error("Choose a new output directory")
    mkpath(directory)
    BLAS.set_num_threads(1)
    db = DuckDB.DB(database; readonly=true)
    try
        DBInterface.execute(db,"SET threads=$(max(2,Threads.nthreads()))")
        settings = fit_settings(db,directory)
        mode == "grid" && return settings
        params = calibrate(db,directory;settings)
        mult = Dict((n,d)=>1.0 for n in sizes for d in funds)
        if mode == "full"
            path = joinpath(directory,"validation.csv")
            check = first(DBInterface.execute(db,"SELECT min(day) FROM signals"))[1]
            check <= Date(2017,12,31) || error("Insufficient pre-2020 history for validation")
            simulate(db,configurations("validate",sizes,funds,mult,params),"validate",path,"writeoff";
                     first_date=Date(2017,12,1),last_date=Date(2019,12,31),settings)
            mult = turnover_multipliers(path)
        end
        cases = configurations("test",sizes,funds,mult,params)
        mode == "preview" && filter!(c -> c.model != "Turnover matched", cases)
        simulate(db,cases,mode,joinpath(directory,"daily.csv"),policy;
                 first_date=mode=="full" ? Date(2019,12,1) : Date(2026,5,1),
                 last_date=Date(2026,9,30),settings)
        write(joinpath(directory,"complete.txt"),"mode=$mode\nterminal_policy=$policy\n")
    finally
        DBInterface.close!(db)
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    length(ARGS) in 2:6 || error("Usage: backtest.jl DB NEW_DIR [full|preview|grid] [100,300,1000] [1000000,10000000,100000000] [strict|writeoff|flat]")
    run(ARGS[1],ARGS[2]; mode=get(ARGS,3,"full"),sizes=parse.(Int,split(get(ARGS,4,"100,300,1000"),',')),
        funds=parse.(Int,split(get(ARGS,5,"1000000,10000000,100000000"),',')),policy=get(ARGS,6,"strict"))
end
