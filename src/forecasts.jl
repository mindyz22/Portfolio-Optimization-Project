using Dates, DBInterface, DuckDB, LinearAlgebra, Random, Statistics

function liquidity_data(db, day; limit=1000)
    stocks = collect(DBInterface.execute(db, """
        SELECT permno, adv60, vol60, half_spread60, quotes_60
        FROM universe WHERE day = '$day' AND liquidity_rank <= $limit ORDER BY liquidity_rank
        """))
    isempty(stocks) && error("No eligible universe on $day")
    return stocks
end

function market_data(db,date; limit=1000)
    day = string(Date(date))
    first_day = first(DBInterface.execute(db,"""
        SELECT min(day) FROM (SELECT day FROM benchmarks WHERE day<='$day' ORDER BY day DESC LIMIT 1260)
    """))[1]
    window = "BETWEEN DATE '$first_day' AND DATE '$day'"
    stocks = liquidity_data(db,day;limit)
    calendar = collect(DBInterface.execute(db, """
        SELECT day, market FROM benchmarks WHERE day $window ORDER BY day
        """))
    days = Dict(r.day => i for (i, r) in enumerate(calendar))
    assets = Dict(r.permno => i for (i, r) in enumerate(stocks))
    returns = fill(NaN, length(days), length(stocks))
    rows = DBInterface.execute(db, """
        SELECT d.day, d.permno, d.estimation_return AS ret
        FROM daily d JOIN universe u ON u.permno = d.permno AND u.day = '$day' AND u.liquidity_rank <= $limit
        WHERE d.day $window AND d.estimation_return IS NOT NULL
        """)
    for r in rows
        returns[days[r.day], assets[r.permno]] = r.ret
    end
    return stocks, Float64[r.market for r in calendar], returns
end

decay(days, half) = half==0 ? ones(days) : exp2.(-collect(days-1:-1:0) ./ (21*half))

function stock_volatility(returns, half)
    half==0 && return vec(std(returns[end-59:end,:],dims=1))
    r = returns[end-503:end,:]
    w = decay(504,half)
    mask = isfinite.(r)
    x = ifelse.(mask,r,0.)
    total = mask' * w
    mu = (x' * w) ./ total
    dof = total .- (mask' * (w.^2)) ./ total
    minimum(dof)>0 || error("Insufficient volatility observations")
    return sqrt.(vec(sum(ifelse.(mask,(r .- mu').^2,0.) .* w,dims=1)) ./ dof)
end

function stock_covariance(returns, market, half)
    days,n = size(returns)
    weights = decay(days,half)
    w = weights / sum(weights)
    dof = 1 - dot(w,w)
    filled = copy(returns)
    beta, residual, gap = zeros(n),zeros(n),zeros(n)
    for i in 1:n
        ok = isfinite.(returns[:,i])
        x,y = market[ok],returns[ok,i]
        u = w[ok] / sum(w[ok])
        xc,yc = x .- dot(u,x), y .- dot(u,y)
        beta[i] = dot(u,xc .* yc) / dot(u,xc.^2)
        residual[i] = dot(u,(yc .- beta[i].*xc).^2)/(1-dot(u,u))
        filled[.!ok,i] = dot(u,y) .+ beta[i] .* (market[.!ok] .- dot(u,x))
        gap[i] = sum(w[.!ok])
    end
    centered = filled .- (filled' * w)'
    sample = centered' * (centered .* w) / dof
    market_var = dot(w,(market .- dot(w,market)).^2)/dof
    return (sample + Diagonal(gap .* residual) + market_var * beta * beta' + Diagonal(residual))/2
end

function fitted_settings(directory=joinpath(@__DIR__,"..","results"))
    fields=split(strip(read(joinpath(directory,"forecast_settings.csv"),String)),'\n')
    length(fields)==2 || error("Expected one fitted forecast specification")
    names=Tuple(Symbol.(split(fields[1],',')))
    return NamedTuple{names}(Tuple(parse.(Int,split(fields[2],','))))
end

function risk_estimates(returns,market; corr_half=0,vol_half=0)
    long_cov = stock_covariance(returns,market,corr_half)
    recent_vol = stock_volatility(returns,vol_half)
    all(v -> isfinite(v) && v > 0, diag(long_cov)) || error("Invalid correlation estimate")
    all(v -> isfinite(v) && v >= 0, recent_vol) || error("Invalid stock volatility")
    scale = recent_vol ./ sqrt.(diag(long_cov))
    return (; long_cov, covariance=Symmetric(21 .* long_cov .* (scale * scale')))
end

function forecasts(returns, market; draws=250, block=20, seed=6257, recent_volatility=true,
                   settings=fitted_settings())
    days,n=size(returns)
    window = 21*settings.formation
    days >= window && draws >= 2 && 1 <= block <= window || error("Invalid forecast window")
    risk = risk_estimates(returns,market;settings.corr_half,settings.vol_half)
    covariance = recent_volatility ? risk.covariance : Symmetric(21 .* risk.long_cov)
    recent = days-window+1:days
    mask = isfinite.(returns[recent,:])
    values = ifelse.(mask, returns[recent, :], 0.0)
    weights = decay(window,settings.half_life)
    shrink(x) = (x .+ mean(x, dims=1)) ./ 2
    denominator = mask' * weights
    minimum(denominator) > 0 || error("A stock has no observed returns")
    mu = vec(shrink(21 .* (values' * weights) ./ denominator))

    # Resample dates jointly. Apply the forecast weights to positions in each draw.
    rng = MersenneTwister(seed)
    counts = zeros(window, draws)
    for b in 1:draws
        for offset in 1:block:window
            start = rand(rng, 1:window-block+1)
            len = min(block, window-offset+1)
            counts[start:start+len-1, b] .+= @view weights[offset:offset+len-1]
        end
    end
    sample_sizes = mask' * counts
    minimum(sample_sizes) > 0 || error("A bootstrap draw has no data for a stock")
    samples = shrink(21 .* (values' * counts) ./ sample_sizes)
    deviations = samples .- mean(samples, dims=2)
    return (; mu, covariance, scenarios=mu .+ deviations, L=deviations / sqrt(draws-1))
end
