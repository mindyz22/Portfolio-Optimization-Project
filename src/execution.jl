using Dates

struct Claim
    permno::Int
    basis::Float64
    payout::Float64
    outside::Bool
end

mutable struct Book
    shares::Dict{Int,Float64}       # Market value in units of starting NAV
    cash::Float64
    claims::Dict{Date,Vector{Claim}}
end
Book() = Book(Dict(), 1.0, Dict())
nav(b) = b.cash + sum(values(b.shares)) + sum(c.basis for bucket in values(b.claims) for c in bucket; init=0.0)

function mark!(book, rows, day, rf, outside, terminal_policy; record=(day,id,gain)->nothing)
    record(day,0,book.cash * rf)
    book.cash *= 1 + rf
    contribution = stale = unresolved = 0.0
    for maturity in collect(keys(book.claims))
        maturity > day && continue
        for c in pop!(book.claims, maturity)
            book.cash += c.payout
            record(day,c.permno,c.payout-c.basis)
            c.outside && (contribution += c.payout-c.basis)
        end
    end
    for (id, amount) in collect(book.shares)
        row = get(rows, id, nothing)
        if isnothing(row) || (ismissing(row.ret) && !row.terminal)
            stale += amount
            continue
        end
        if row.terminal
            if ismissing(row.ret) || ismissing(row.release)
                unresolved += amount
                terminal_policy == "strict" && error("Unresolved held delisting: PERMNO $id on $day")
                if terminal_policy == "flat"
                    book.cash += amount
                    growth = 0.0
                elseif terminal_policy == "writeoff"
                    growth = -amount
                else
                    error("Unknown delisting policy")
                end
            else
                growth = amount * row.ret
                payout = amount + growth
                if row.release <= day
                    book.cash += payout
                else
                    push!(get!(book.claims,row.release,Claim[]), Claim(id,amount,payout,id in outside))
                    growth = 0.0
                end
            end
            delete!(book.shares, id)
        else
            growth = amount * row.ret
            book.shares[id] += growth
        end
        record(day,id,growth)
        id in outside && (contribution += growth)
    end
    return (; contribution, stale, unresolved)
end

function update_costs!(costs, stocks)
    for stock in stocks
        spread = stock.quotes_60 >= 30 ? stock.half_spread60 : 0.0005
        costs[stock.permno] = (spread=spread, vol=stock.vol60, adv=stock.adv60)
    end
end

function rebalance!(book, target, rows, costs, capital, members, outside)
    wealth = nav(book)
    ids = union(keys(book.shares), keys(target))
    tradable = [i for i in ids if haskey(rows,i) && rows[i].traded]
    old = [get(book.shares,i,0.0) / wealth for i in tradable]
    weights = [get(target,i,0.0) for i in tradable]
    available = book.cash / wealth + sum(old)
    spread = [costs[i].spread for i in tradable]
    impact = [costs[i].vol * sqrt(capital / costs[i].adv) for i in tradable]
    function bill(net)
        traded = abs.(net .* weights .- old)
        return dot(spread,traded) + dot(impact,traded.^1.5)
    end
    lo, hi = 0.0, available
    bill(lo) <= available + 1e-12 || error("Insufficient liquid assets to pay execution costs")
    for _ in 1:48
        mid = (lo + hi) / 2
        mid + bill(mid) > available ? (hi = mid) : (lo = mid)
    end
    new = lo .* weights
    traded = abs.(new .- old)
    linear = spread .* traded
    nonlinear = impact .* traded.^1.5
    for (id, value) in zip(tradable, new)
        if value == 0
            delete!(book.shares, id)
        else
            book.shares[id] = wealth * value
        end
    end
    book.cash = wealth * (available - sum(new) - sum(linear) - sum(nonlinear))
    book.cash >= -1e-10 * wealth || error("Negative cash after execution")
    beyond = in.(tradable, Ref(outside))
    return (; spread=sum(linear), impact=sum(nonlinear), turnover=sum(traded)/2,
            forced=sum(traded[.!in.(tradable,Ref(members))]),
            outside_cost=sum((linear + nonlinear)[beyond]),
            outside_weight=sum(v for (i,v) in book.shares if i in outside; init=0.0)/nav(book))
end
