include("models.jl")

# Price excluded stocks against the budget dual of the smaller conic problem.
function conic_weights(mu, covariance, L, old, spread, impact; risk, radius, scenarios=nothing)
    n = length(mu)
    active = union(findall(>(0), old), partialsortperm(mu, 1:min(60,n), rev=true))
    while true
        A = active
        loading = L[A,:]
        if length(A) < size(L,2)
            loading = Matrix(qr(loading').R)'
        end
        m = mean_variance(mu[A], covariance[A,A], loading, old[A], spread[A], impact[A]; risk, radius,
                          scenarios=isnothing(scenarios) ? nothing : scenarios[A,:])
        w = zeros(n)
        w[A] = value.(m[:w])
        omitted = setdiff(1:n, A)
        isempty(omitted) && return w
        exposure = L' * w
        if isnothing(scenarios) && radius > 0 && norm(exposure) < 1e-10
            active = collect(1:n)
            continue
        end
        marginal = mu - 2risk * (covariance * w) - spread
        if !isnothing(scenarios)
            marginal .+= radius .* ((scenarios .- mu) * (-dual.(m[:scenario_floor])))
        elseif radius > 0
            marginal .-= radius .* (L * exposure) ./ norm(exposure)
        end
        price = -dual(m[:budget])
        entering = filter(i -> marginal[i] > price + 1e-7, omitted)
        isempty(entering) && return w
        sort!(entering, by=i -> marginal[i], rev=true)
        append!(active, first(entering, min(32,length(entering))))
    end
end

function target_weights(name, f, old, spreads, impact; risk=3.0, radius=1.0, multiplier=1.0)
    n = length(old)
    I = 1:n
    name == "Equal weight" && return fill(1/n,n)
    mu = f.mu[I]
    if name == "Minimum variance"
        return minimum_variance(f.covariance[I,I])
    elseif name in ("Simplex LP","Nominal LP")
        m = nominal_lp(mu,old,spreads)
    elseif name == "Robust LP"
        m = robust_lp(mu, f.scenarios[I,:], old, spreads; radius)
    elseif name in ("Variance", "Variance and impact")
        h = name == "Variance" ? zero(impact) : impact
        return conic_weights(mu,f.covariance[I,I],f.L[I,:],old,spreads,h;
                          scenarios=f.scenarios[I,:],risk,radius)
    else
        name in ("Nonlinear","No uncertainty","Turnover matched") || error("Unknown model: $name")
        return conic_weights(mu,f.covariance[I,I],f.L[I,:],old,multiplier .* spreads,multiplier .* impact;
                             risk,radius=name == "Nonlinear" ? radius : 0.0)
    end
    return value.(m[:w])
end
