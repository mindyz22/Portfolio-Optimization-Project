function training_periods(db)
    dates = [r.day for r in DBInterface.execute(db,"""
        SELECT day FROM signals WHERE day BETWEEN DATE '2005-12-01' AND DATE '2019-12-31' ORDER BY day
    """)]
    length(dates)==169 && last(dates)==Date(2019,12,31) || error("Incomplete training calendar")
    return zip(dates[1:end-1],dates[2:end])
end

function return_grid(db, directory; raw_loader=market_data, panel_loader=month_panel)
    grid = [(months, half) for months in 6:6:60 for half in 1:12]
    weights = zeros(1260,length(grid))
    for (j, (months, half)) in enumerate(grid)
        days = 21 * months
        weights[end-days+1:end, j] = decay(days, half)
    end
    books = [Book() for _ in grid]
    histories = [Float64[] for _ in grid]
    years = Int[]
    costs = Dict{Int,NamedTuple}()
    case = (;model="Simplex LP",n=300,fund=10^7,multiplier=1.,risk=0.,radius=0.)
    empty_set = Set{Int}()
    for (day,finish) in training_periods(db)
        stocks,_,r = raw_loader(db,day)
        length(stocks)>=300 && size(r,1)==1260 || error("Incomplete grid data on $day")
        good = isfinite.(r)
        denom = good' * weights
        minimum(denom)>0 || error("Empty return forecast")
        means = 21 .* (ifelse.(good,r,0.)' * weights) ./ denom
        means = (means .+ mean(means,dims=1)) ./ 2
        ids = [s.permno for s in stocks[1:300]]
        update_costs!(costs, stocks)
        held = union(ids,(keys(b.shares) for b in books)...)
        days,rows = panel_loader(db,day,finish,held)
        append!(years,[year(d.day) for d in days])
        Threads.@threads for j in eachindex(grid)
            fit = (;mu=means[:,j])
            ex = run_month!(books[j],case,day,ids,fit,costs,days,rows,empty_set,empty_set,
                            "writeoff",(args...)->nothing,nothing;net_only=true)
            append!(histories[j],ex)
        end
        println("return grid ",finish); flush(stdout)
    end
    sharpe(x) = sqrt(252)*mean(x)/std(x)
    scores = sharpe.(histories)
    function neighbors(months, half)
        return findall(grid) do (other_months, other_half)
            abs(other_months - months) <= 6 && abs(other_half - half) <= 1
        end
    end
    nearby = [neighbors(months, half) for (months, half) in grid]
    smooth = [mean(scores[n]) for n in nearby]
    best = argmax(smooth)
    open(joinpath(directory,"return_grid.csv"),"w") do io
        println(io,"formation,half_life,sharpe,neighborhood_sharpe,neighbors,min_neighbor,max_neighbor,early_sharpe,late_sharpe,days,selected")
        for (j,(f,h)) in enumerate(grid)
            local_scores = scores[nearby[j]]
            println(io,join((f,h,scores[j],smooth[j],length(local_scores),minimum(local_scores),maximum(local_scores),
                   sharpe(histories[j][years.<=2012]),sharpe(histories[j][years.>=2013]),length(years),j==best),","))
        end
    end
    return grid[best]
end

function sleeve_returns(ids,days,rows)
    books = [Book() for _ in 1:6]
    for (j,b) in enumerate(books)
        b.cash = 0.
        b.shares = Dict(i=>1/50 for i in ids[(50 * (j - 1) + 1):(50 * j)])
    end
    r = zeros(length(days),6)
    empty_set = Set{Int}()
    for (t,d) in enumerate(days), (j,b) in enumerate(books)
        before = nav(b)
        mark!(b,rows[d.day],d.day,d.rf,empty_set,"writeoff")
        r[t,j] = nav(b)/before-1
    end
    return r
end

function risk_grid(db, directory; raw_loader=market_data, panel_loader=month_panel)
    corr_halves = (0, 6, 12, 24)
    vol_halves = (0, 1, 2, 3, 6)
    losses = zeros(length(vol_halves), length(corr_halves))
    groups = zeros(300,6)
    for j in 1:6
        groups[(50 * (j - 1) + 1):(50 * j),j] .= 1/50
    end
    open(joinpath(directory,"risk_grid_months.csv"),"w") do io
        println(io,"signal,correlation_half,volatility_half,loss,vol_error_pp")
        for (day,finish) in training_periods(db)
            stocks,market,r = raw_loader(db, day; limit=300)
            ids = [s.permno for s in stocks]
            days,rows = panel_loader(db, day, finish, ids)
            realized = cov(sleeve_returns(ids,days,rows))
            vols = Dict(v=>stock_volatility(r,v) for v in vol_halves)
            for (i, c) in pairs(corr_halves)
                covar = stock_covariance(r,market,c)
                sig = sqrt.(diag(covar))
                corr = covar ./ (sig*sig')
                for (j, v) in pairs(vol_halves)
                    exposure = groups .* vols[v]
                    pred = Symmetric(exposure' * corr * exposure)
                    ratio = cholesky(pred) \ realized
                    loss = tr(ratio) + logdet(pred) - logdet(Symmetric(realized)) - 6
                    error = 100*sqrt(252)*abs(sqrt(mean(pred))-sqrt(mean(realized)))
                    losses[j, i] += loss
                    println(io,join((day,c,v,loss,error),","))
                end
            end
            flush(io)
        end
    end
    best = argmin(losses)
    return corr_halves[best[2]], vol_halves[best[1]]
end

function fit_settings(db,directory)
    formation,half_life = return_grid(db,directory)
    corr_half,vol_half = risk_grid(db,directory)
    s = (;formation,half_life,corr_half,vol_half)
    open(joinpath(directory,"forecast_settings.csv"),"w") do io
        println(io,join(keys(s),","))
        println(io,join(values(s),","))
    end
    return s
end
