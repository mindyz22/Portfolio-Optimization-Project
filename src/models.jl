using JuMP, HiGHS, Clarabel, LinearAlgebra

function portfolio(solver, previous, spread, cap)
    n = length(previous)
    length(spread) == n || throw(DimensionMismatch("one spread per stock"))
    0 < cap <= 1 && n * cap >= 1 || error("Infeasible position cap")
    all(x -> isfinite(x) && x >= 0, spread) || error("Invalid spreads")
    all(x -> isfinite(x) && x >= 0, previous) && sum(previous) <= 1 + 1e-8 ||
        error("Invalid pre-trade weights")

    m = Model(solver)
    set_silent(m)
    if solver == HiGHS.Optimizer
        set_optimizer_attribute(m,"solver","simplex")
        set_optimizer_attribute(m,"threads",1)
    end
    @variable(m, 0 <= w[1:n] <= cap)
    @constraint(m, budget, sum(w) == 1)
    @expression(m, trade[i=1:n], w[i] - previous[i])
    @variable(m, volume[1:n] >= 0)
    @constraint(m, volume .>= trade)
    @constraint(m, volume .>= -trade)
    @expression(m, fees, dot(spread, volume))
    return m
end

function solve_portfolio(m)
    optimize!(m)
    if termination_status(m) in (MOI.ALMOST_OPTIMAL, MOI.SLOW_PROGRESS) && solver_name(m) == "Clarabel"
        info = unsafe_backend(m).solver_info
        max(info.res_primal,info.res_dual,info.gap_abs) <= 1e-6 ||
            error("Conic solution outside tolerance: residuals $(info.res_primal), $(info.res_dual), gap $(info.gap_abs)")
    else
        is_solved_and_feasible(m) || error("Portfolio solve failed: $(termination_status(m))")
    end
    w = value.(m[:w])
    cap = upper_bound(first(m[:w]))
    abs(sum(w) - 1) <= 1e-6 && minimum(w) >= -1e-6 && maximum(w) <= cap + 1e-6 ||
        error("Portfolio weights violate the budget or bounds")
    return m
end

function nominal_lp(mu, previous, spread; cap=0.05)
    m = portfolio(HiGHS.Optimizer, previous, spread, cap)
    @objective(m, Max, dot(mu, m[:w]) - m[:fees])
    return solve_portfolio(m)
end

function worst_return(m, mu, scenarios, radius)
    radius >= 0 || error("Negative uncertainty radius")
    size(scenarios, 1) == length(mu) && size(scenarios, 2) > 0 ||
        throw(DimensionMismatch("scenarios must be stocks by draws"))
    returns = mu .+ radius .* (scenarios .- mu)
    @variable(m, floor_return)
    @constraint(m, scenario_floor[s in axes(returns, 2)], floor_return <= dot(returns[:, s], m[:w]))
    return floor_return
end

function robust_lp(mu, scenarios, previous, spread; radius=1.0, cap=0.05)
    m = portfolio(HiGHS.Optimizer, previous, spread, cap)
    reward = worst_return(m, mu, scenarios, radius)
    @objective(m, Max, reward - m[:fees])
    return solve_portfolio(m)
end

function mean_variance(mu, covariance, L, previous, spread, impact;
                       risk=3.0, radius=1.0, cost_scale=1.0, cap=0.05, scenarios=nothing)
    min(risk, radius, cost_scale) >= 0 || error("Negative penalty")
    all(x -> isfinite(x) && x >= 0, impact) || error("Invalid impact coefficients")
    m = portfolio(Clarabel.Optimizer, previous, spread, cap)
    w = m[:w]
    if isnothing(scenarios) && radius == 0
        reward = dot(mu,w)
    elseif isnothing(scenarios)
        @variable(m, uncertainty >= 0)
        @constraint(m, [uncertainty; L' * w] in SecondOrderCone())
        reward = dot(mu, w) - radius * uncertainty
    else
        reward = worst_return(m, mu, scenarios, radius)
    end
    cost = m[:fees]
    if any(>(0),impact)
        @variable(m, power[1:length(w)] >= 0)
        @variable(m, root[1:length(w)] >= 0)
        volume = 20 .* m[:volume]
        # root² ≤ volume and volume² ≤ power × root give power ≥ volume^(3/2).
        @constraint(m, [i in eachindex(w)], [0.5, volume[i], root[i]] in RotatedSecondOrderCone())
        @constraint(m, [i in eachindex(w)], [power[i]/2, root[i], volume[i]] in RotatedSecondOrderCone())
        cost = cost + dot(impact, power) / 20^1.5
    end
    @objective(m, Max, reward - risk * dot(w, covariance * w) - cost_scale * cost)
    return solve_portfolio(m)
end

function minimum_variance(covariance; cap=0.05)
    n = size(covariance,1)
    active = n <= 300 ? collect(1:n) : collect(partialsortperm(diag(covariance), 1:100))
    while true
        model = variance_problem(covariance[active,active], cap)
        w = zeros(n)
        w[active] = value.(model[:w])
        excluded = setdiff(1:n,active)
        isempty(excluded) && return w
        gradient = 2 .* (covariance * w)
        threshold = dual(model[:budget])
        entering = filter(i -> gradient[i] < threshold - 1e-8, excluded)
        isempty(entering) && return w
        sort!(entering, by=i -> gradient[i])
        append!(active, first(entering, min(40,length(entering))))
    end
end

function variance_problem(covariance, cap)
    n = size(covariance,1)
    m = Model(Clarabel.Optimizer)
    set_silent(m)
    @variable(m, 0 <= w[1:n] <= cap)
    @constraint(m, budget, sum(w) == 1)
    @objective(m, Min, dot(w, covariance * w))
    return solve_portfolio(m)
end
