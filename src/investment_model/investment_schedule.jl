"""
    InvestmentScheduleResults(results::InvestmentProblemResults)

Return the investment decisions of `results` as a `PSIP.InvestmentScheduleResults`, for
`PSIP.set_investment_schedule!` and `PSIP.build_operational_system`. The results need the
portfolio they were solved for attached (see [`set_portfolio!`](@ref)).

Decisions are keyed by the start year of their investment period, except planned
retirements, which are keyed by their planned retirement year. A retrofit option's capacity
is a `PSIP.Retrofit` of its source, not a build.

Throws `ArgumentError` if the results have no portfolio or have co-located technologies,
which the schedule does not support yet.
"""
function PSIP.InvestmentScheduleResults(results::InvestmentProblemResults)
    portfolio = get_portfolio(results)
    isnothing(portfolio) &&
        throw(ArgumentError("The results have no portfolio; attach it with set_portfolio!"))
    years = Dates.year.(first.(get_investment_time_stamps(results)))
    variable_keys = list_variable_keys(results)
    schedule = PSIP.InvestmentScheduleResults()
    for key in variable_keys
        _add_decisions!(schedule, results, portfolio, key, years)
    end
    mapping = get_time_mapping(results)
    modeled_years = sort!(unique(Dates.year.(get_timestamps(mapping))))
    for d in PSIP.get_technologies(PSIP.get_available, PSIP.ProjectedDemand, portfolio)
        base_peak = PSIP.get_peak_demand_mw(portfolio, d)
        peak = Dict(
            year => _projected_peak(d, base_peak, get_base_year(mapping), year) for
            year in modeled_years
        )
        PSIP.add_decision!(
            schedule,
            PSIP.DemandProjection(;
                technology=PSIP.get_name(d),
                region=PSY.get_name(only(PSIP.get_region(d))),
                peak=peak,
            ),
        )
    end
    return schedule
end

_add_decisions!(schedule, results, portfolio, ::VariableKey, years) = nothing

_add_decisions!(
    schedule,
    results,
    portfolio,
    ::VariableKey{<:VariableType, D},
    years,
) where {D <: PSIP.ColocatedSupplyStorageTechnology} = throw(
    ArgumentError(
        "The investment schedule does not support co-located technologies ($D) yet",
    ),
)

function _add_decisions!(
    schedule,
    results,
    portfolio,
    key::VariableKey{BuildCapacity, D},
    years,
) where {D <: Union{PSIP.SupplyTechnology, PSIP.DemandSideTechnology}}
    formulation = _investment_formulation(key)
    builds = _period_values(results, key)
    for d in _result_technologies(portfolio, D, builds)
        _add_build!(schedule, results, portfolio, d, formulation, builds, years)
        _add_retirement!(schedule, results, portfolio, d, key.meta, years)
    end
    return
end

function _add_decisions!(
    schedule,
    results,
    portfolio,
    key::VariableKey{BuildCapacity, D},
    years,
) where {D <: PSIP.TransmissionTechnology}
    formulation = _investment_formulation(key)
    builds = _period_values(results, key)
    for d in _result_technologies(portfolio, D, builds)
        name = PSIP.get_name(d)
        multiplier = get_variable_multiplier(BuildCapacity(), d, formulation)
        capacity = _by_year(multiplier .* builds[name], years)
        isempty(capacity) && continue
        start_region, end_region = PSY.get_name.(_line_ends(d))
        PSIP.add_decision!(
            schedule,
            PSIP.LineBuild(;
                technology=name,
                start_region=start_region,
                end_region=end_region,
                capacity=capacity,
                units=_units_by_year(BuildCapacity(), d, formulation, builds[name], years),
            ),
        )
    end
    return
end

function _add_decisions!(
    schedule,
    results,
    portfolio,
    key::VariableKey{BuildPowerCapacity, D},
    years,
) where {D <: PSIP.StorageTechnology}
    formulation = _investment_formulation(key)
    power = _period_values(results, key)
    energy = _period_values(results, VariableKey(BuildEnergyCapacity, D, key.meta))
    for d in _result_technologies(portfolio, D, power)
        name = PSIP.get_name(d)
        power_multiplier = get_variable_multiplier(BuildPowerCapacity(), d, formulation)
        energy_multiplier = get_variable_multiplier(BuildEnergyCapacity(), d, formulation)
        build = PSIP.StorageBuild(;
            technology=name,
            region=PSY.get_name(only(PSIP.get_region(d))),
            power=_by_year(power_multiplier .* power[name], years),
            energy=_by_year(energy_multiplier .* energy[name], years),
            # A unit is a device of the operational system, sized by its power
            units=_units_by_year(BuildPowerCapacity(), d, formulation, power[name], years),
        )
        isempty(build.power) && isempty(build.energy) && continue
        PSIP.add_decision!(schedule, build)
    end
    return
end

function _add_build!(
    schedule,
    results,
    portfolio,
    d::PSIP.Technology,
    formulation::InvestmentTechnologyFormulation,
    builds,
    years,
)
    multiplier = get_variable_multiplier(BuildCapacity(), d, formulation)
    capacity = Dict{String, Dict{Int, Float64}}()
    units = Dict{String, Dict{Int, Int}}()
    for (name, region) in _build_regions(d)
        by_year = _by_year(multiplier .* builds[name], years)
        isempty(by_year) && continue
        capacity[region] = by_year
        region_units = _units_by_year(BuildCapacity(), d, formulation, builds[name], years)
        isempty(region_units) || (units[region] = region_units)
    end
    isempty(capacity) && return
    PSIP.add_decision!(
        schedule,
        PSIP.CapacityBuild(; technology=PSIP.get_name(d), capacity=capacity, units=units),
    )
    return
end

function _add_build!(
    schedule,
    results,
    portfolio,
    option::PSIP.SupplyTechnology,
    ::RetrofitInvestment,
    builds,
    years,
)
    name = PSIP.get_name(option)
    retrofit = only(PSIP.get_supplemental_attributes(PSIP.RetrofitPotential, option))
    source = only(
        t for t in PSIP.get_associated_technologies(portfolio, retrofit) if
        PSIP.get_name(t) != name
    )
    allocations =
        _period_values(results, VariableKey(RetrofitAllocationVariable, PSIP.Portfolio, ""))
    devices = Dict{Int, Dict{String, Float64}}()
    for unit in PSIP.get_eligible_generators(retrofit)
        allocation = allocations[_generator_result_name(name, unit)]
        for (year, mw) in _by_year(allocation, years)
            get!(Dict{String, Float64}, devices, year)[unit] = mw
        end
    end
    isempty(devices) && return
    converted = Dict(year => sum(values(units)) for (year, units) in devices)
    efficiency = PSIP.get_retrofit_efficiency(retrofit)
    PSIP.add_decision!(
        schedule,
        PSIP.Retrofit(;
            source=PSIP.get_name(source),
            option=name,
            converted=converted,
            retrofitted=Dict(year => efficiency * mw for (year, mw) in converted),
            devices=devices,
        ),
    )
    return
end

_add_retirement!(schedule, results, portfolio, ::PSIP.Technology, meta, years) = nothing

# Whole units retire: at the start of the period the model closes them, or else at their
# planned retirement year, with the MW not converted by retrofits before then.
function _add_retirement!(
    schedule,
    results,
    portfolio,
    d::D,
    meta,
    years,
) where {D <: PSIP.SupplyTechnology}
    units = _retirement_generators(portfolio, d)
    isempty(units.capacities) && return
    name = PSIP.get_name(d)
    closures = _optional_period_values(results, VariableKey(RetireUnitVariable, D, meta))
    retired = _optional_period_values(
        results,
        ExpressionKey(EndogenousRetirementCapacity, D, meta),
    )
    conversions = _optional_period_values(
        results,
        ExpressionKey(GeneratorRetrofitCapacity, PSIP.Portfolio, ""),
    )
    capacity = Dict{Int, Float64}()
    planned = Dict{Int, Float64}()
    devices = Dict{Int, Vector{String}}()
    for unit in sort!(collect(keys(units.capacities)))
        key = _generator_result_name(name, unit)
        closure = haskey(closures, key) ? findfirst(>(0.5), closures[key]) : nothing
        if !isnothing(closure)
            year = years[closure]
            mw = retired[key][closure]
        elseif haskey(units.planned_years, unit)
            year = units.planned_years[unit]
            converted = get(conversions, key, zeros(length(years)))
            mw = units.capacities[unit] - sum(converted[years .< year]; init=0.0)
            mw > SCHEDULE_TOLERANCE && (planned[year] = get(planned, year, 0.0) + mw)
        else
            continue
        end
        mw > SCHEDULE_TOLERANCE || continue
        capacity[year] = get(capacity, year, 0.0) + mw
        push!(get!(Vector{String}, devices, year), unit)
    end
    isempty(devices) && return
    PSIP.add_decision!(
        schedule,
        PSIP.Retirement(;
            technology=name,
            capacity=capacity,
            planned=planned,
            devices=devices,
        ),
    )
    return
end

const _SCHEDULE_FORMULATIONS = (
    ContinuousInvestment,
    IntegerInvestment,
    BinaryInvestment,
    RetrofitInvestment,
    StaticLoadInvestment,
)

_investment_formulation(key::VariableKey) =
    only(F for F in _SCHEDULE_FORMULATIONS if string(F) == key.meta)()

# Values of a result by name, one per investment period
function _period_values(results::InvestmentProblemResults, key)
    table = IOM.read_outputs_with_keys(results, [key])[key]
    periods = Dict(stamp => p for (p, stamp) in enumerate(get_timestamps(results, key)))
    by_name = Dict{String, Vector{Float64}}()
    for row in eachrow(table)
        get!(() -> zeros(length(periods)), by_name, row.name)[periods[row.DateTime]] =
            row.value
    end
    return by_name
end

_optional_period_values(results::InvestmentProblemResults, key::VariableKey) =
    key in list_variable_keys(results) ? _period_values(results, key) :
    Dict{String, Vector{Float64}}()
_optional_period_values(results::InvestmentProblemResults, key::ExpressionKey) =
    key in list_expression_keys(results) ? _period_values(results, key) :
    Dict{String, Vector{Float64}}()

# The technologies of type D whose variables are in `by_name`
_result_technologies(portfolio, ::Type{D}, by_name) where {D} = [
    d for d in PSIP.get_technologies(D, portfolio) if
    all(name -> haskey(by_name, name), get_variable_names(d))
]

_by_year(by_period, years) = Dict(
    years[p] => value for
    (p, value) in enumerate(by_period) if abs(value) > SCHEDULE_TOLERANCE
)

function _units_by_year(variable_type, d, formulation, by_period, years)
    discrete =
        get_variable_integer(variable_type, d, formulation) ||
        get_variable_binary(variable_type, d, formulation)
    discrete || return Dict{Int, Int}()
    return Dict(
        years[p] => round(Int, value) for
        (p, value) in enumerate(by_period) if round(Int, value) != 0
    )
end

_build_regions(d::PSIP.SupplyTechnology) = get_variable_names_and_regions(d)
_build_regions(d::PSIP.Technology) =
    [(PSIP.get_name(d), PSY.get_name(only(PSIP.get_region(d))))]

_line_ends(d::PSIP.AggregateTransportTechnology) =
    (PSIP.get_start_region(d), PSIP.get_end_region(d))
_line_ends(d::PSIP.TransmissionTechnology) = (PSIP.get_start_node(d), PSIP.get_end_node(d))
