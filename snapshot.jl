include("src/models.jl")
include("src/forecasts.jl")
using Printf

function run_models(path, date, parameters; sizes=(100, 300, 1000), capital=1e7, sweep=false)
    BLAS.set_num_threads(1)
    db = DuckDB.DB(path; readonly=true)
    stocks, market, returns = try
        market_data(db, date)
    finally
        DBInterface.close!(db)
    end
    db = DuckDB.DB()
    file = replace(abspath(parameters),"'"=>"''")
    chosen = try
        collect(DBInterface.execute(db,"SELECT * FROM read_csv_auto('$file') WHERE selected"))
    finally
        DBInterface.close!(db)
    end
    lp = only(r for r in chosen if r.model=="Robust LP")
    nl = only(r for r in chosen if r.model=="Nonlinear")
    fit = forecasts(returns, market;settings=fitted_settings(dirname(abspath(parameters))))
    if sweep
        idx = 1:300
        mu, scenarios = fit.mu[idx], fit.scenarios[idx,:]
        old = fill(1/300,300)
        spread = [s.quotes_60 >= 30 ? s.half_spread60 : 0.0005 for s in stocks[idx]]
        println("date,radius,nominal,worst_case,effective_holdings,turnover")
        for radius in (0.,0.25,0.5,0.75,1.,1.5,2.)
            m = robust_lp(mu,scenarios,old,spread;radius)
            w = value.(m[:w])
            cost = dot(spread,abs.(w-old))
            println(join((date,radius,dot(mu,w)-cost,minimum(scenarios'*w)-cost,
                          1/sum(abs2,w),sum(abs,w-old)/2),","))
        end
        return
    end
    println("date,n,model,status,objective,effective_holdings,one_way_turnover")
    for n in sizes
        n <= length(stocks) || error("Only $(length(stocks)) eligible stocks")
        idx = 1:n
        mu, scenarios = fit.mu[idx], fit.scenarios[idx, :]
        previous = fill(1/n, n)
        spread = [s.quotes_60 >= 30 ? s.half_spread60 : 0.0005 for s in stocks[idx]]
        impact = [s.vol60 * sqrt(capital / s.adv60) for s in stocks[idx]]
        models = [
            "Simplex LP" => nominal_lp(mu, previous, spread),
            "robust LP" => robust_lp(mu, scenarios, previous, spread;radius=lp.radius),
            "nonlinear" => mean_variance(mu, fit.covariance[idx, idx], fit.L[idx, :],
                                         previous, spread, impact;risk=nl.risk,radius=nl.radius)
        ]
        for (name, m) in models
            w = value.(m[:w])
            @printf("%s,%d,%s,%s,%.9f,%.3f,%.6f\n", date, n, name, termination_status(m),
                    objective_value(m), 1 / sum(abs2, w), sum(abs, w - previous) / 2)
        end
        flush(stdout)
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    length(ARGS) in 3:4 || error("Usage: snapshot.jl DB YYYY-MM-DD parameters.csv [sweep]")
    length(ARGS) == 4 && ARGS[4] != "sweep" && error("Unknown snapshot option")
    run_models(ARGS[1],Date(ARGS[2]),ARGS[3];sweep=length(ARGS)==4)
end
