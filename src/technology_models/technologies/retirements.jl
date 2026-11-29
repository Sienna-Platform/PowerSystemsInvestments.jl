function _planned_retirement_years(
    technology::PSIP.SupplyTechnology,
    attributes=PSIP.get_supplemental_attributes(PSIP.RetirementPotential, technology),
)
    years = Dict{String, Int}()
    for attribute in attributes
        for (unit, year) in PSIP.get_planned_retirement_year(attribute)
            get!(years, unit, year) == year || throw(
                IS.DataFormatError(
                    "Conflicting planned retirement years for $unit of $(PSIP.get_name(technology))",
                ),
            )
        end
    end
    return years
end

function _retirement_generators(portfolio::PSIP.Portfolio, technology::PSIP.SupplyTechnology)
    retirement = PSIP.get_supplemental_attributes(PSIP.RetirementPotential, technology)
    planned_years = _planned_retirement_years(technology, retirement)
    names = Set(keys(planned_years))
    for attribute in retirement
        union!(names, PSIP.get_eligible_generators(attribute))
    end
    capacities = Dict{String, Float64}()
    result = (; planned_years, capacities)
    isempty(names) && return result
    name = PSIP.get_name(technology)
    attributes = PSIP.get_supplemental_attributes(PSIP.ExistingDevices, technology)
    length(attributes) == 1 || throw(
        IS.DataFormatError("Retirements of $name require one ExistingDevices attribute"),
    )
    for unit in PSIP.get_existing_devices(only(attributes))
        unit in names || continue
        haskey(capacities, unit) && throw(
            IS.DataFormatError("ExistingDevices of $name repeats generator $unit"),
        )
        capacities[unit] = _existing_generator_capacity_mw(portfolio, technology, unit)
    end
    for unit in names
        haskey(capacities, unit) || throw(
            IS.DataFormatError("Generator $unit is missing from the ExistingDevices of $name"),
        )
    end
    return result
end

function add_expression!(
    container::SingleOptimizationContainer,
    portfolio::PSIP.Portfolio,
    expression_type::ScheduledRetirementCapacity,
    devices::Vector{D},
    formulation::InvestmentTechnologyFormulation,
) where {D <: PSIP.SupplyTechnology}
    schedules = [(PSIP.get_name(d), _retirement_generators(portfolio, d)) for d in devices]
    filter!(entry -> !isempty(last(entry).planned_years), schedules)
    isempty(schedules) && return
    years = sort!(unique(
        year for (_, units) in schedules for year in values(units.planned_years)
    ))
    retirements = add_expression_container!(
        container,
        expression_type,
        D,
        first.(schedules),
        years;
        meta=string(typeof(formulation)),
    )
    for (name, units) in schedules
        for (unit, year) in units.planned_years
            JuMP.add_to_expression!(retirements[name, year], units.capacities[unit])
        end
    end
    return
end

function _apply_scheduled_retirements!(container::SingleOptimizationContainer)
    periods = get_investment_time_stamps(get_time_mapping(container))
    for (key, retirements) in get_expressions(container)
        get_entry_type(key) == ScheduledRetirementCapacity || continue
        capacity =
            get_expression(container, CumulativeCapacity(), get_component_type(key), key.meta)
        names = intersect(axes(retirements, 1), axes(capacity, 1))
        for name in names, (p, period) in enumerate(periods)
            for year in axes(retirements, 2)
                year > Dates.year(first(period)) && break
                JuMP.add_to_expression!(capacity[name, p], -1.0, retirements[name, year])
            end
        end
    end
    return
end

# Deduct fixed O&M from the retirement year for MW included in the period's opening capacity.
function _deduct_retired_fixed_om!(
    container::SingleOptimizationContainer,
    technology::D,
    annual_cost::Float64,
    meta::String,
) where {D <: PSIP.SupplyTechnology}
    has_container_key(container, ScheduledRetirementCapacity, D, meta) || return
    retirements = get_expression(container, ScheduledRetirementCapacity(), D, meta)
    periods = get_investment_time_stamps(get_time_mapping(container))
    discount_rate = get_discount_rate(container)
    base_year = get_base_year(container)
    for name in get_variable_names(technology)
        name in axes(retirements, 1) || continue
        for (p, period) in enumerate(periods), year in axes(retirements, 2)
            Dates.year(first(period)) < year <= Dates.year(last(period)) || continue
            remaining = (Dates.Date(year), last(period))
            factor =
                investment_period_present_value_factor(discount_rate, base_year, remaining)
            cost = (-annual_cost * factor) * retirements[name, year]
            add_to_objective_investment_expression!(container, cost)
            add_to_expression!(
                container, FixedOperationModelCost, cost, technology, name, p, meta,
            )
        end
    end
    return
end

# Opening capacity already accounts for retirements effective by the start of the period.
function _supply_capacity_in_year(
    container::SingleOptimizationContainer,
    ::Type{D},
    meta::String,
    name::String,
    period::Int,
    year::Int,
) where {D <: PSIP.SupplyTechnology}
    capacity = get_expression(container, CumulativeCapacity(), D, meta)[name, period]
    has_container_key(container, ScheduledRetirementCapacity, D, meta) || return capacity
    retirements = get_expression(container, ScheduledRetirementCapacity(), D, meta)
    name in axes(retirements, 1) || return capacity
    years = axes(retirements, 2)
    periods = get_investment_time_stamps(get_time_mapping(container))
    first_ix = searchsortedlast(years, Dates.year(first(periods[period]))) + 1
    last_ix = searchsortedlast(years, year)
    first_ix > last_ix && return capacity
    remaining = copy(capacity)
    for ix in first_ix:last_ix
        JuMP.add_to_expression!(remaining, -1.0, retirements[name, years[ix]])
    end
    return remaining
end

# Time steps in the same investment period and calendar year share a capacity expression.
function _supply_capacity_by_time_step(
    container::SingleOptimizationContainer,
    ::Type{D},
    meta::String,
    name::String,
) where {D <: PSIP.SupplyTechnology}
    mapping = get_time_mapping(container)
    stamps = get_time_stamps(mapping)
    periods = get_inverse_invest_mapping(mapping)
    by_year = Dict{Tuple{Int, Int}, JuMP.AffExpr}()
    capacity = Vector{JuMP.AffExpr}(undef, length(stamps))
    for (op_ix, steps) in enumerate(get_consecutive_slices(mapping)), t in steps
        period = periods[op_ix]
        year = Dates.year(stamps[t])
        capacity[t] = get!(by_year, (period, year)) do
            _supply_capacity_in_year(container, D, meta, name, period, year)
        end
    end
    return capacity
end
