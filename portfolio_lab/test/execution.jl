using LinearAlgebra, Test, Dates
include("../src/execution.jl")

@testset "Execution and terminal proceeds" begin
    b = Book()
    day = Date(2020,1,2)
    row(r; traded=true, terminal=false, release=missing) = (; ret=r,traded,terminal,release)
    rows = Dict(1=>row(0.25),2=>row(0.;traded=false))
    costs = Dict(i=>(spread=.001,vol=.02,adv=1e6) for i in 1:2)
    mark!(b,rows,day,0.,Set(), "strict")
    t = rebalance!(b,Dict(1=>.5,2=>.5),rows,costs,1e6,Set([1,2]),Set([2]))
    @test nav(b) ≈ 1-t.spread-t.impact
    @test b.shares[1] ≈ b.cash
    old = b.shares[1]
    mark!(b,Dict(),day+Day(1),0.,Set(),"strict")
    @test b.shares[1] == old
    maturity = day+Day(5)
    event = Dict(1=>row(-.20;traded=false,terminal=true,release=maturity))
    mark!(b,event,day+Day(2),0.,Set(),"strict")
    @test isempty(b.shares) && only(b.claims[maturity]).basis ≈ old
    total = nav(b)
    mark!(b,event,maturity,0.,Set(),"strict")
    @test isempty(b.claims) && b.cash ≈ total - .2*old
    b.shares[1] = 0.1
    bad = Dict(1=>row(missing;traded=false,terminal=true))
    @test_throws ErrorException mark!(b,bad,day,0.,Set(),"strict")
    loss = mark!(b,bad,day,0.,Set(),"writeoff")
    @test loss.unresolved == .1 && isempty(b.shares)
end
