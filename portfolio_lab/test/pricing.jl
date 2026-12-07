using Random, Test
include("../src/strategies.jl")

@testset "Restricted and full conic solutions" begin
    rng = MersenneTwister(6257)
    n = 96
    mu = randn(rng,n) / 100
    L = randn(rng,n,22) / 100
    covariance = Matrix(I,n,n)*.02 + L*L'
    old = zeros(n)
    old[1:20] .= .05
    spread, impact = fill(.0005,n), fill(.004,n)
    for scenarios in (nothing, mu .+ 4L)
        w = conic_weights(mu,covariance,L,old,spread,impact; risk=3.,radius=1.,scenarios)
        m = mean_variance(mu,covariance,L,old,spread,impact; scenarios)
        reward = isnothing(scenarios) ? dot(mu,w)-norm(L'*w) : minimum(scenarios'*w)
        u = reward-3dot(w,covariance*w)-dot(spread,abs.(w-old))-dot(impact,abs.(w-old).^1.5)
        @test u ≈ objective_value(m) atol=3e-7
    end
end
