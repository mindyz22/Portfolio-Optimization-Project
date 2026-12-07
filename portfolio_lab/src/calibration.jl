# Fit shared preference parameters once at the reference universe and fund size.
function calibration_cases()
    case(model, risk=0., radius=0.) = (; n=300,fund=10^7,model,multiplier=1.,risk,radius)
    cases = [case(m) for m in ("Equal weight","Minimum variance","Simplex LP")]
    for radius in (0.5, 1., 2.)
        push!(cases,case("Robust LP",0.,radius))
        for risk in (1., 3., 6.)
            push!(cases,case("Nonlinear",risk,radius))
        end
    end
    return cases
end

function select_parameters(path, directory)
    db = DuckDB.DB()
    try
        file = replace(abspath(path),"'"=>"''")
        scores = collect(DBInterface.execute(db,"""
            SELECT model,risk,radius,count(*) AS days,
                   sqrt(252)*avg(net-rf)/stddev_samp(net-rf) AS sharpe
            FROM read_csv_auto('$file')
            GROUP BY model,risk,radius ORDER BY sharpe DESC,risk,radius
        """))
        span = only(collect(DBInterface.execute(db,"""
            SELECT min(date) AS start_day, max(date) AS end_day,
                   count(DISTINCT date) AS days, count(DISTINCT signal) AS months
            FROM read_csv_auto('$file')
        """)))
        year(span.start_day)==2006 && span.end_day==Date(2019,12,31) && span.months==168 &&
            length(scores)==length(calibration_cases()) && all(r -> r.days==span.days && isfinite(r.sharpe),scores) ||
            error("Incomplete calibration period or candidates")
        lp = first(r for r in scores if r.model=="Robust LP")
        nl = first(r for r in scores if r.model=="Nonlinear")
        open(joinpath(directory,"parameters.csv"),"w") do io
            println(io,"model,risk,radius,days,sharpe,selected")
            for r in scores
                selected = r.model=="Robust LP" ? r.radius==lp.radius :
                    r.model!="Nonlinear" || (r.risk==nl.risk && r.radius==nl.radius)
                println(io,join((r.model,r.risk,r.radius,r.days,r.sharpe,selected),","))
            end
        end
        return (;risk=nl.risk,nl_radius=nl.radius,lp_radius=lp.radius)
    finally
        DBInterface.close!(db)
    end
end

function calibrate(db,directory; kwargs...)
    path = joinpath(directory,"calibration.csv")
    simulate(db,calibration_cases(),"calibration",path,"writeoff";
             first_date=Date(2005,12,1),last_date=Date(2019,12,31),kwargs...)
    return select_parameters(path,directory)
end
