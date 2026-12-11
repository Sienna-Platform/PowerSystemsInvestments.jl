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

function _eligible_retirement_generators(attributes)
    eligible = Set{String}()
    for attribute in attributes
        union!(eligible, PSIP.get_eligible_generators(attribute))
    end
    return eligible
end

function _retirement_generators(
    portfolio::PSIP.Portfolio,
    technology::PSIP.SupplyTechnology,
)
    retirement = PSIP.get_supplemental_attributes(PSIP.RetirementPotential, technology)
    planned_years = _planned_retirement_years(technology, retirement)
    eligible = _eligible_retirement_generators(retirement)
    names = union(eligible, keys(planned_years))
    capacities = Dict{String, Float64}()
    result = (; eligible, planned_years, capacities)
    isempty(names) && return result
    name = PSIP.get_name(technology)
    attributes = PSIP.get_supplemental_attributes(PSIP.ExistingDevices, technology)
    length(attributes) == 1 || throw(
        IS.DataFormatError("Retirements of $name require one ExistingDevices attribute"),
    )
    for unit in PSIP.get_existing_devices(only(attributes))
        unit in names || continue
        haskey(capacities, unit) &&
            throw(IS.DataFormatError("ExistingDevices of $name repeats generator $unit"))
        capacities[unit] = _existing_generator_capacity_mw(portfolio, technology, unit)
    end
    for unit in names
        haskey(capacities, unit) || throw(
            IS.DataFormatError(
                "Generator $unit is missing from the ExistingDevices of $name",
            ),
        )
    end
    return result
end

function _scheduled_retirement_capacity!(
    container::OptimizationContainer,
    ::Type{D},
    meta::String,
    fleet,
    conversions,
    opening_years,
) where {D <: PSIP.SupplyTechnology}
    schedules = filter(entry -> !isempty(last(entry).planned_years), fleet)
    isempty(schedules) && return
    years = sort!(
        unique(year for (_, units) in schedules for year in values(units.planned_years)),
    )
    due = add_expression_container!(
        container,
        ScheduledRetirementCapacity(),
        D,
        first.(schedules),
        years;
        meta,
    )
    for (source, units) in schedules, (unit, year) in units.planned_years
        JuMP.add_to_expression!(due[source, year], units.capacities[unit])
        isnothing(conversions) && continue
        key = _generator_result_name(source, unit)
        isassigned(conversions, key, firstindex(opening_years)) || continue
        for (p, opening_year) in enumerate(opening_years)
            opening_year >= year && break
            JuMP.add_to_expression!(due[source, year], -1.0, conversions[key, p])
        end
    end
    return
end

function _add_supply_retirements!(
    ::OptimizationContainer,
    ::PSIP.Portfolio,
    ::Type{<:PSIP.Technology},
    names,
    formulation,
    retirement_schedule,
)
    return
end

function _add_supply_retirements!(
    container::OptimizationContainer,
    portfolio::PSIP.Portfolio,
    ::Type{D},
    names,
    formulation,
    retirement_schedule,
) where {D <: PSIP.SupplyTechnology}
    fleet = map(names) do name
        technology = PSIP.get_technology(D, portfolio, name)
        units = _retirement_generators(portfolio, technology)
        for (unit, year) in units.planned_years
            units.capacities[unit] > 0 &&
                push!(get!(Vector{String}, retirement_schedule, year), unit)
        end
        return (name, units)
    end
    meta = string(formulation)
    mapping = IOM.get_time_mapping(container)
    opening_years = Dates.year.(first.(get_investment_time_stamps(mapping)))
    conversions = if has_container_key(container, GeneratorRetrofitCapacity, PSIP.Portfolio)
        get_expression(container, GeneratorRetrofitCapacity(), PSIP.Portfolio)
    end
    _scheduled_retirement_capacity!(container, D, meta, fleet, conversions, opening_years)
    scheduled = if has_container_key(container, ScheduledRetirementCapacity, D, meta)
        get_expression(container, ScheduledRetirementCapacity(), D, meta)
    end
    _add_endogenous_retirements!(
        container,
        D,
        meta,
        fleet,
        conversions,
        opening_years,
        scheduled,
    )
    isnothing(scheduled) && return
    opening = get_expression(container, CumulativeCapacity(), D, meta)
    scheduled_names = intersect(axes(scheduled, 1), axes(opening, 1))
    for name in scheduled_names, (p, opening_year) in enumerate(opening_years)
        for year in axes(scheduled, 2)
            year > opening_year && break
            JuMP.add_to_expression!(opening[name, p], -1.0, scheduled[name, year])
        end
    end
    return
end

function _retirement_weight_message(schedule, boundaries, target, shares)
    events = map(boundaries[2:(end - 1)]) do year
        units = sort(schedule[year])
        verb = length(units) == 1 ? "is" : "are"
        "$(join(units, ", ", " and ")) $verb scheduled to retire in $year."
    end
    period = "$(first(boundaries))-$(last(boundaries) - 1)"
    counts = diff(boundaries)
    years = map(eachindex(counts)) do i
        start_year, end_year = boundaries[i], boundaries[i + 1] - 1
        start_year == end_year ? string(start_year) : "$start_year-$end_year"
    end
    missing = findall(iszero, shares)
    if !isempty(missing)
        intervals = join(years[missing], ", ", " and ")
        message = "No operational time steps with positive weight represent $intervals"
        if length(years) == 2
            sampled, absent = only(missing) == 2 ? ("before", "after") : ("after", "before")
            return "$(join(events, " ")) $message, so dispatch $sampled retirement represents the entire $period investment period. " *
                   "To represent operation $absent retirement, consider including a representative period in $intervals and redistributing the operational weights."
        end
        return "$(join(events, " ")) $message, so dispatch during those years is unrepresented. " *
               "To represent operation throughout the $period investment period, consider including representative periods in $intervals and redistributing the operational weights."
    end

    number(x) = replace(string(round(x; digits=2)), r"\.0$" => "")
    period_years = sum(counts)
    calendar = map(eachindex(years)) do i
        year_word = counts[i] == 1 ? "year" : "years"
        verb = counts[i] == 1 ? "accounts" : "account"
        if length(years) == 2 && i == 2
            return "The $year_word after retirement ($(years[i])) $verb for the remaining $(counts[i]) $year_word ($(number(100 * target[i]))%)."
        end
        subject = if length(years) == 2
            "The $year_word before retirement ($(years[i])) $verb"
        else
            "The interval $(years[i]) accounts"
        end
        "$subject for $(counts[i]) of the $period_years years in the investment period ($(number(100 * target[i]))%)."
    end
    weighted = map(eachindex(years)) do i
        duration = i == 1 ? " of the weighted duration" : ""
        "$(number(100 * shares[i]))%$duration to $(years[i])"
    end
    weights = join(
        (
            "$(number(HOURS_PER_YEAR / 24 * target[i])) in $(years[i])" for
            i in eachindex(years)
        ),
        ", ",
        " and ",
    )
    return "$(join(events, " ")) $(join(calendar, " ")) " *
           "The chosen operational weights assign $(join(weighted, ", ", " and ")). " *
           "If none of the 24-hour representative days spans a scheduled retirement, consider adjusting the weights to total $weights."
end

function _check_retirement_weights(container::OptimizationContainer, schedule)
    isempty(schedule) && return
    mapping = IOM.get_time_mapping(container)
    slices = get_consecutive_slices(mapping)
    stamps = get_timestamps(mapping)
    for op_ix in get_operational_indexes(mapping)
        steps = view(stamps, slices[op_ix])
        step_ms = get_time_step_length(mapping, op_ix) * MILLISECONDS_IN_HOUR
        period_end = last(steps) + Dates.Millisecond(round(Int, step_ms))
        for (year, units) in schedule
            retirement = Dates.DateTime(year)
            if first(steps) < retirement < period_end && !insorted(retirement, steps)
                throw(
                    IS.DataFormatError(
                        "An operational time step crosses a scheduled retirement of $(join(units, ", ")) at $retirement. " *
                        "Use a time step boundary at the scheduled retirement.",
                    ),
                )
            end
        end
    end
    for (period, dates) in enumerate(get_investment_time_stamps(mapping))
        first_year, last_year = Dates.year.(dates)
        retirements = sort!([y for y in keys(schedule) if first_year < y <= last_year])
        isempty(retirements) && continue
        boundaries = [first_year; retirements; last_year + 1]
        target = diff(boundaries) ./ (last_year - first_year + 1)
        hours = zeros(length(target))
        for op_ix in get_investment_map_to_operational_slices(mapping)[period]
            weight = get_time_step_weight(container, op_ix)
            isfinite(weight) && weight >= 0 || throw(
                IS.DataFormatError(
                    "Operational weights must be finite and nonnegative in investment period $first_year-$last_year.",
                ),
            )
            for t in slices[op_ix]
                group = searchsortedlast(boundaries, Dates.year(stamps[t]))
                hours[group] += weight
            end
        end
        total = sum(hours)
        iszero(total) && continue
        shares = hours ./ total
        outside_tolerance = any(eachindex(shares)) do i
            relative_error = abs(shares[i] - target[i]) / target[i]
            relative_error > OPERATIONAL_WEIGHTS_TOLERANCE &&
                !isapprox(relative_error, OPERATIONAL_WEIGHTS_TOLERANCE)
        end
        if outside_tolerance
            @warn _retirement_weight_message(schedule, boundaries, target, shares)
        end
    end
    return
end

function _add_endogenous_retirements!(
    container::OptimizationContainer,
    ::Type{D},
    meta::String,
    fleet,
    conversions,
    opening_years,
    scheduled,
) where {D <: PSIP.SupplyTechnology}
    eligible = [
        (;
            source,
            unit,
            capacity=units.capacities[unit],
            deadline=get(units.planned_years, unit, nothing),
        ) for (source, units) in fleet for unit in sort!(collect(units.eligible))
    ]
    filter!(eligible) do generator
        return !iszero(generator.capacity) &&
               (isnothing(generator.deadline) || first(opening_years) < generator.deadline)
    end
    isempty(eligible) && return
    periods = get_investment_time_steps(IOM.get_time_mapping(container))
    unit_names =
        [_generator_result_name(generator.source, generator.unit) for generator in eligible]
    retired = add_expression_container!(
        container,
        EndogenousRetirementCapacity(),
        D,
        unit_names,
        periods;
        meta,
    )
    closure = add_variable_container!(
        container,
        RetireUnitVariable(),
        D,
        unit_names,
        periods;
        meta,
    )
    limits = add_constraints_container!(
        container,
        EndogenousRetirementConstraint(),
        D,
        String[],
        Int[],
        Symbol[];
        sparse=true,
        meta,
    )
    opening = get_expression(container, CumulativeCapacity(), D, meta)
    model = get_jump_model(container)
    store_names = get_store_variable_names(get_settings(container))
    for (key, generator) in zip(unit_names, eligible)
        (; source, unit, capacity, deadline) = generator
        isfinite(capacity) && capacity > 0 || throw(
            IS.DataFormatError(
                "Endogenous retirement of $unit requires finite positive capacity",
            ),
        )
        source_limit =
            if !isnothing(conversions) && isassigned(conversions, key, first(periods))
                get_constraint(
                    container,
                    RetrofitPotentialConstraint(),
                    PSIP.Portfolio,
                    "unit",
                )[key]
            end
        closures = JuMP.AffExpr(0.0)
        retired_mw = JuMP.AffExpr(0.0)
        converted_mw = JuMP.AffExpr(0.0)
        for p in periods
            var_name = store_names ? "RetireUnitVariable_{$key, $p}" : ""
            close = closure[key, p] = JuMP.@variable(model, base_name = var_name)
            if !isnothing(deadline) && opening_years[p] >= deadline
                JuMP.fix(close, 0.0)
            else
                JuMP.set_binary(close)
                JuMP.add_to_expression!(closures, close)
                if isnothing(source_limit)
                    JuMP.add_to_expression!(retired[key, p], capacity, close)
                else
                    # A closing unit retires exactly the MW left after this opening's conversions.
                    JuMP.add_to_expression!(converted_mw, conversions[key, p])
                    mw_name = store_names ? "EndogenousRetirementCapacity_{$key, $p}" : ""
                    mw = JuMP.@variable(model, lower_bound = 0.0, base_name = mw_name)
                    # Retirements and all retrofit options draw from the same original MW.
                    JuMP.set_normalized_coefficient(source_limit, mw, 1.0)
                    JuMP.add_to_expression!(retired[key, p], mw)
                    limits[key, p, :closure] =
                        JuMP.@constraint(model, mw <= capacity * close)
                    limits[key, p, :remaining] = JuMP.@constraint(
                        model,
                        converted_mw + retired_mw + mw >= capacity * closures,
                    )
                end
                JuMP.add_to_expression!(retired_mw, retired[key, p])
            end
            JuMP.add_to_expression!(opening[source, p], -1.0, retired_mw)
        end
        if isnothing(source_limit)
            limits[key, last(periods), :stock] = JuMP.@constraint(model, closures <= 1)
        end
        if !isnothing(deadline)
            JuMP.add_to_expression!(scheduled[source, deadline], -1.0, retired_mw)
        end
    end
    return
end

# Endogenously retired MW count toward the source maximum until the planned retirement
# year, if any.
function _endogenous_retirement_capacity_for_limit(
    container::OptimizationContainer,
    technology::D,
    meta::String,
    opening_years,
) where {D <: PSIP.SupplyTechnology}
    by_period = Dict{Int, JuMP.AffExpr}()
    has_container_key(container, EndogenousRetirementCapacity, D, meta) || return by_period
    attributes = PSIP.get_supplemental_attributes(PSIP.RetirementPotential, technology)
    planned = _planned_retirement_years(technology, attributes)
    retired = get_expression(container, EndogenousRetirementCapacity(), D, meta)
    for unit in _eligible_retirement_generators(attributes)
        key = _generator_result_name(PSIP.get_name(technology), unit)
        key in axes(retired, 1) || continue
        deadline = get(planned, unit, nothing)
        cumulative = JuMP.AffExpr(0.0)
        for (p, year) in enumerate(opening_years)
            !isnothing(deadline) && year >= deadline && break
            JuMP.add_to_expression!(cumulative, retired[key, p])
            total = get!(by_period, p) do
                JuMP.AffExpr(0.0)
            end
            JuMP.add_to_expression!(total, cumulative)
        end
    end
    return by_period
end

function _limit_replacement_builds!(
    container::OptimizationContainer,
    ::Type{D},
    meta::String,
    name::String,
    period::Int,
    capacity_without_endogenous_retirement,
    initial_capacity::Float64,
    maximum::Float64,
) where {D <: PSIP.SupplyTechnology}
    limits = get_constraint(container, EndogenousRetirementConstraint(), D, meta)
    model = get_jump_model(container)
    if initial_capacity <= maximum
        limits[name, period, :source_maximum] =
            JuMP.@constraint(model, capacity_without_endogenous_retirement <= maximum)
        return
    end

    additions = get_expression(container, CapacityAdditions(), D, meta)
    builds = sum(additions[name, p] for p in 1:period)
    original = capacity_without_endogenous_retirement - builds
    JuMP.drop_zeros!(original)
    # MW converted before the planned retirement year still count toward the source maximum.
    headroom = maximum - JuMP.constant(original)
    if headroom <= 0 || isempty(JuMP.linear_terms(original))
        limits[name, period, :source_maximum] =
            JuMP.@constraint(model, builds <= max(0.0, headroom))
    else
        # A retrofit can leave the original fleet above the maximum even after a scheduled
        # retirement. Zero builds must remain feasible on either side of that boundary.
        variable_type = ReplacementBuildAllowedVariable()
        variables =
            if has_container_key(container, ReplacementBuildAllowedVariable, D, meta)
                get_variable(container, variable_type, D, meta)
            else
                add_variable_container!(
                    container,
                    variable_type,
                    D,
                    String[],
                    Int[];
                    sparse=true,
                    meta,
                )
            end
        store_names = get_store_variable_names(get_settings(container))
        var_name = store_names ? "ReplacementBuildAllowed_{$name, $period}" : ""
        build_allowed =
            variables[name, period] =
                JuMP.@variable(model, binary = true, base_name = var_name)
        limits[name, period, :replacement_build] =
            JuMP.@constraint(model, builds <= headroom * build_allowed)
        limits[name, period, :source_maximum] = JuMP.@constraint(
            model,
            capacity_without_endogenous_retirement <=
            maximum + (initial_capacity - maximum) * (1 - build_allowed)
        )
    end
    return
end

function _deduct_retired_fixed_om!(
    ::OptimizationContainer,
    ::PSIP.Technology,
    ::Float64,
    ::String,
)
    return
end

# Deduct fixed O&M from the retirement year for MW included in the period's opening capacity.
function _deduct_retired_fixed_om!(
    container::OptimizationContainer,
    technology::D,
    annual_cost::Float64,
    meta::String,
) where {D <: PSIP.SupplyTechnology}
    has_container_key(container, ScheduledRetirementCapacity, D, meta) || return
    retirements = get_expression(container, ScheduledRetirementCapacity(), D, meta)
    time_mapping = IOM.get_time_mapping(container)
    periods = get_investment_time_stamps(time_mapping)
    discount_rate = PSIP.get_discount_rate(PSIP.get_financial_data(technology))
    base_year = get_base_year(time_mapping)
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
                container,
                FixedOperationModelCost,
                cost,
                technology,
                name,
                p,
                meta,
            )
        end
    end
    return
end

# Opening capacity already accounts for retirements effective by the start of the period.
function _supply_capacity_in_year(
    container::OptimizationContainer,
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
    periods = get_investment_time_stamps(IOM.get_time_mapping(container))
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
    container::OptimizationContainer,
    ::Type{D},
    meta::String,
    name::String,
) where {D <: PSIP.SupplyTechnology}
    mapping = IOM.get_time_mapping(container)
    stamps = get_timestamps(mapping)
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
