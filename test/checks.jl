include("../src/models.jl")
include("../src/forecasts.jl")
using Test

@testset "LP and robust LP" begin
    mu = collect(0.001:0.001:0.040)
    n = length(mu)
    previous = fill(1/n, n)
    spread = zeros(n)
    nominal = nominal_lp(mu, previous, spread)
    target = vcat(zeros(20), fill(0.05, 20))
    @test value.(nominal[:w]) ≈ target
    @test objective_value(nominal) ≈ dot(target, mu)

    scenarios = hcat(mu, reverse(mu))
    zero_radius = robust_lp(mu, scenarios, previous, spread; radius=0)
    @test value.(zero_radius[:w]) ≈ target
    robust = robust_lp(mu, scenarios, previous, spread)
    w = value.(robust[:w])
    @test value(robust[:floor_return]) ≈ minimum(scenarios' * w)
    @test objective_value(robust) ≈ mean(mu)

    expensive = nominal_lp(mu, previous, fill(0.1, n))
    @test value.(expensive[:w]) ≈ previous
    drifted = vcat(0.08, fill(0.92/(n-1), n-1))
    rebalance = nominal_lp(mu, drifted, fill(0.1, n))
    @test value(rebalance[:trade][1]) ≈ -0.03
    @test sum(value.(nominal_lp(mu, zeros(n), spread)[:w])) ≈ 1
    @test_throws Exception nominal_lp(mu[1:19], zeros(19), spread[1:19])
    @test_throws Exception robust_lp(mu, scenarios, previous, spread; radius=-1)
end

@testset "Conic objective and controls" begin
    n = 40
    mu = collect(range(0.001, 0.035, length=n))
    covariance = Diagonal(collect(range(0.001, 0.035, length=n)))
    L = hcat(mu, reverse(mu)) / 10
    previous = fill(1/n, n)
    spread, impact = fill(0.0005, n), fill(0.007, n)
    for radius in (0.0, 1.0)
        m = mean_variance(mu, covariance, L, previous, spread, impact; radius)
        w = value.(m[:w])
        change = abs.(w - previous)
        utility = dot(mu, w) - 3*dot(w, covariance*w) - radius*norm(L'*w) -
                  dot(spread, change) - dot(impact, change.^1.5)
        @test objective_value(m) ≈ utility atol=2e-7
    end
    scenarios = hcat(mu, reverse(mu))
    lp = robust_lp(mu, scenarios, previous, spread)
    bridge = mean_variance(mu, covariance, L, previous, spread, zeros(n); risk=0, scenarios)
    @test objective_value(bridge) ≈ objective_value(lp) atol=2e-7
    gmv = mean_variance(zeros(n), covariance, L, previous, zeros(n), zeros(n);
                        radius=0, cap=1.0)
    weights = 1 ./ diag(covariance)
    @test maximum(abs, value.(gmv[:w]) - weights/sum(weights)) < 2e-5
    cheap = mean_variance(mu, covariance, L, previous, spread, impact; cost_scale=1)
    costly = mean_variance(mu, covariance, L, previous, spread, impact; cost_scale=3)
    cost(w) = dot(spread, abs.(w-previous)) + dot(impact, abs.(w-previous).^1.5)
    @test cost(value.(costly[:w])) <= cost(value.(cheap[:w])) + 1e-7
end

@testset "EWMA forecasts and portfolio risk" begin
    rng = MersenneTwister(18)
    r = randn(rng, 550, 25) ./ 100
    market = randn(rng, 550) ./ 100
    r[end-100,1] = NaN
    settings=(;formation=24,half_life=6,corr_half=0,vol_half=0)
    f = forecasts(r,market; draws=40,settings)
    weights = exp2.(-collect(503:-1:0) ./ 126)
    raw = map(eachcol(r[end-503:end,:])) do column
        ok = isfinite.(column)
        21 * dot(column[ok],weights[ok]) / sum(weights[ok])
    end
    @test f.mu ≈ (raw .+ mean(raw))/2
    @test vec(mean(f.scenarios,dims=2)) ≈ f.mu
    @test cov(f.scenarios,dims=2) ≈ f.L * f.L'
    @test isposdef(f.covariance)
    long = forecasts(r,market;draws=40,recent_volatility=false,settings)
    @test long.mu == f.mu && long.scenarios == f.scenarios
    @test long.covariance ≈ 21 .* risk_estimates(r,market).long_cov
    @test diag(f.covariance) ≈ 21 .* vec(var(r[end-59:end,:],dims=1))
    r[1:45,:] .+= 0.1
    @test forecasts(r,market; draws=40,settings).mu == f.mu
    @test_throws ErrorException forecasts(r[1:503,:],market[1:503];settings)
    r[end,1] = NaN
    @test_throws ErrorException forecasts(r,market;settings)
    variances = range(0.004, 0.012, length=40)
    w = minimum_variance(Diagonal(variances))
    @test w ≈ (1 ./ variances) ./ sum(1 ./ variances) atol=3e-5
    n = 340
    b = randn(rng,n,5) ./ 40
    V = b*b' + Diagonal(range(0.001, 0.02, length=n))
    w = minimum_variance(V)
    @test dot(w,V*w) ≈ objective_value(variance_problem(V,0.05)) atol=1e-8
end

@testset "Time-weighted risk" begin
    rng=MersenneTwister(42)
    r=randn(rng,1260,8)*0.02
    m=randn(rng,1260)*0.01
    for half in (1,6)
        w=decay(504,half); w ./= sum(w)
        x=r[end-503:end,1]
        expected=dot(w,(x .- dot(w,x)).^2)/(1-dot(w,w))
        @test stock_volatility(r,half)[1]^2 ≈ expected
    end
    r[end-85,2]=NaN
    s=(;formation=60,half_life=12,corr_half=6,vol_half=2)
    fit=forecasts(r,m;draws=20,settings=s)
    @test diag(fit.covariance) ≈ 21 .* stock_volatility(r,2).^2
    @test isposdef(fit.covariance)
    @test vec(mean(fit.scenarios,dims=2)) ≈ fit.mu
end
