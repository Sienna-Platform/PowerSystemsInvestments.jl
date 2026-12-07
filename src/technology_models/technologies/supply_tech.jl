#! format: off
_supported_investment_formulations(::Type{<:PSIP.SupplyTechnology}) = (ContinuousInvestment, IntegerInvestment, BinaryInvestment, RetrofitInvestment)
_supported_operation_formulations(::Type{<:PSIP.SupplyTechnology}) = (BasicDispatch,)
_supported_operation_formulations(::Type{<:PSIP.SupplyTechnology{PSY.HydroDispatch}}) = (BasicDispatch, BasicDispatchWithBudget)
_supported_operation_formulations(::Type{<:PSIP.SupplyTechnology{PSY.RenewableDispatch}}) = (BasicDispatch, FixedOutput)
_supported_operation_formulations(::Type{<:PSIP.SupplyTechnology{PSY.RenewableNonDispatch}}) = (FixedOutput,)
_supported_operation_formulations(::Type{<:PSIP.SupplyTechnology{PSY.ThermalStandard}}) = (BasicDispatch, ContinuousThermalCommitment)

get_variable_lower_bound(::VariableType, d::PSIP.SupplyTechnology, ::AbstractTechnologyFormulation) = 0.0
get_variable_upper_bound(::VariableType, d::PSIP.SupplyTechnology, ::AbstractTechnologyFormulation) = nothing
# The capacity limits apply to cumulative capacity (CumulativeCapacityLimit), not to the
# capacity built in a period
get_cumulative_limits(d::PSIP.SupplyTechnology, ::CumulativeCapacity) = PSIP.get_capacity_limits(d)

get_variable_multiplier(_, ::Type{<:PSIP.SupplyTechnology}, ::AbstractTechnologyFormulation) = 1.0
get_expression_multiplier(_, ::Type{<:PSIP.SupplyTechnology}, ::AbstractTechnologyFormulation) = 1.0

# Capacity (MW) added by one unit of the build variable
get_variable_multiplier(::BuildCapacity, d::PSIP.SupplyTechnology, ::Union{IntegerInvestment, BinaryInvestment}) = PSIP.get_unit_size(d)

#! format: on

function get_default_time_series_names(::Type{U}) where {U <: PSIP.SupplyTechnology}
    # TODO: We need to discuss about an API for timeseries names for users
    return "ops_variable_cap_factor"
end

function get_default_attributes(
    ::Type{U},
    ::Type{V},
    ::Type{W},
    ::Type{X},
) where {
    U <: PSIP.SupplyTechnology,
    V <: InvestmentTechnologyFormulation,
    W <: OperationsTechnologyFormulation,
    X <: FeasibilityTechnologyFormulation,
}
    return Dict{String, Any}()
end

################### Variables ####################

################## Expressions ###################

function add_expression!(
    container::SingleOptimizationContainer,
    expression_type::T,
    devices::U,
    formulation::V,
) where {
    T <: CapacityAdditions,
    U <: Vector{D},
    V <:
    Union{ContinuousInvestment, IntegerInvestment, BinaryInvestment, RetrofitInvestment},
} where {D <: PSIP.SupplyTechnology}
    IS.@assert_op length(devices) > 0
    time_mapping = get_time_mapping(container)
    time_steps = get_investment_time_steps(time_mapping)
    tech_model = string(V)

    var = get_variable(container, BuildCapacity(), D, tech_model)

    expression = add_expression_container!(
        container,
        expression_type,
        D,
        get_variable_names(devices),
        time_steps,
        meta=tech_model,
    )

    for d in devices
        unit_size = get_unit_size(BuildCapacity(), d, V())
        for name in get_variable_names(d), t in time_steps
            expression[name, t] =
                JuMP.@expression(get_jump_model(container), unit_size * var[name, t])
        end
    end

    return
end

function _existing_generator_capacity_mw(
    portfolio::PSIP.Portfolio,
    source::PSIP.SupplyTechnology{T},
    name::String,
) where {T}
    system = PSIP.get_base_system(portfolio)
    unit = PSY.get_component(T, system, name)
    isnothing(unit) && throw(
        IS.DataFormatError(
            "Generator $name of $(PSIP.get_name(source)) is missing from the base system",
        ),
    )
    return PSY.with_units_base(system, "NATURAL_UNITS") do
        PSY.get_max_active_power(unit)
    end
end

function add_expression!(
    container::SingleOptimizationContainer,
    portfolio::PSIP.Portfolio,
    expression_type::T,
    devices::U,
    formulation::V,
) where {
    T <: CumulativeCapacity,
    U <: Vector{D},
    V <:
    Union{ContinuousInvestment, IntegerInvestment, BinaryInvestment, RetrofitInvestment},
} where {D <: PSIP.SupplyTechnology}
    IS.@assert_op length(devices) > 0
    time_mapping = get_time_mapping(container)
    time_steps = get_investment_time_steps(time_mapping)
    tech_model = string(V)

    additions = get_expression(container, CapacityAdditions(), D, tech_model)

    expression = add_expression_container!(
        container,
        expression_type,
        D,
        get_variable_names(devices),
        time_steps,
        meta=tech_model,
    )

    for d in devices
        init_cap = PSIP.get_existing_capacity_mw(portfolio, d)
        check_multi_region_technology(d, init_cap)
        for name in get_variable_names(d)
            running = JuMP.AffExpr(init_cap)
            for t in time_steps
                JuMP.add_to_expression!(running, additions[name, t])
                expression[name, t] = copy(running)
            end
        end
    end

    return
end

function add_expression!(
    container::SingleOptimizationContainer,
    expression_type::T,
    devices::U,
    formulation::V,
) where {
    T <: FuelCost,
    U <: Vector{D},
    V <: OperationsTechnologyFormulation,
} where {D <: PSIP.SupplyTechnology}
    fuel_devices = filter(has_fuel_curve, devices)
    if isempty(fuel_devices)
        return
    end
    add_expression_container!(
        container,
        expression_type,
        D,
        get_variable_names(fuel_devices),
        get_time_steps(get_time_mapping(container)),
        meta=string(V),
    )
    return
end

function add_expression!(
    container::SingleOptimizationContainer,
    expression_type::T,
    devices::U,
    formulation::S,
) where {
    T <: WeightedEnergyGeneration,
    U <: Vector{D},
    S <: Union{
        BasicDispatch,
        FixedOutput,
        BasicDispatchWithBudget,
        ThermalCommitmentFormulation,
    },
} where {D <: PSIP.SupplyTechnology}
    IS.@assert_op length(devices) > 0
    time_mapping = get_time_mapping(container)
    operational_indexes = get_operational_indexes(time_mapping)
    consecutive_slices = get_consecutive_slices(time_mapping)
    tech_model = string(S)

    W = ActivePowerVariable
    variable = get_variable(container, W(), D, tech_model)
    mult = get_variable_multiplier(W(), D, S())

    expression = add_expression_container!(
        container,
        expression_type,
        D,
        get_variable_names(devices),
        operational_indexes,
        meta=tech_model,
    )

    for d in devices, name in get_variable_names(d)
        for op_ix in operational_indexes
            weight = get_time_step_weight(container, op_ix)
            expression[name, op_ix] = JuMP.@expression(
                get_jump_model(container),
                weight * mult * sum(variable[name, t] for t in consecutive_slices[op_ix])
            )
        end
    end

    return
end

function add_expression!(
    container::SingleOptimizationContainer,
    expression_type::T,
    devices::U,
    formulation::S,
) where {
    T <: FuelConsumptionExpression,
    U <: Vector{D},
    S <: OperationsTechnologyFormulation,
} where {D <: PSIP.SupplyTechnology}
    fuel_devices = filter(has_fuel_curve, devices)
    if isempty(fuel_devices)
        return
    end
    time_mapping = get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    consecutive_slices = get_consecutive_slices(time_mapping)
    tech_model = string(S)

    variable = get_variable(container, ActivePowerVariable(), D, tech_model)
    expression = add_expression_container!(
        container,
        expression_type,
        D,
        get_variable_names(fuel_devices),
        time_steps,
        meta=tech_model,
    )

    for d in fuel_devices
        fuel_curve = _check_natural_units(d, PSY.get_variable(PSIP.get_operation_costs(d)))
        heat_rate = get_heat_rate(fuel_curve)
        for op_ix in get_all_indexes(time_mapping)
            fuel_per_mw = heat_rate * get_time_step_length(time_mapping, op_ix)
            for name in get_variable_names(d), t in consecutive_slices[op_ix]
                JuMP.add_to_expression!(expression[name, t], fuel_per_mw, variable[name, t])
            end
        end
    end

    return
end

# Start-up fuel is consumed once per MW started. No-load fuel is consumed per hour committed.
function add_to_expression!(
    container::SingleOptimizationContainer,
    expression_type::T,
    devices::U,
    formulation::S,
) where {
    T <: FuelConsumptionExpression,
    U <: Vector{D},
    S <: ThermalCommitmentFormulation,
} where {D <: PSIP.SupplyTechnology}
    fuel_devices = filter(has_fuel_curve, devices)
    if isempty(fuel_devices)
        return
    end
    time_mapping = get_time_mapping(container)
    consecutive_slices = get_consecutive_slices(time_mapping)
    tech_model = string(S)

    start_up_cap = get_variable(container, StartUpCapacityVariable(), D, tech_model)
    committed_cap = get_variable(container, CommittedCapacityVariable(), D, tech_model)
    expression = get_expression(container, expression_type, D, tech_model)
    for d in fuel_devices
        fuel_curve = _check_natural_units(d, PSY.get_variable(PSIP.get_operation_costs(d)))
        start_up_fuel = get_commitment_fuel(StartUpCapacityVariable(), fuel_curve)
        no_load_fuel = get_commitment_fuel(CommittedCapacityVariable(), fuel_curve)
        for op_ix in get_all_indexes(time_mapping)
            time_step_length = get_time_step_length(time_mapping, op_ix)
            for name in get_variable_names(d), t in consecutive_slices[op_ix]
                JuMP.add_to_expression!(
                    expression[name, t],
                    start_up_fuel,
                    start_up_cap[name, t],
                )
                JuMP.add_to_expression!(
                    expression[name, t],
                    no_load_fuel * time_step_length,
                    committed_cap[name, t],
                )
            end
        end
    end

    return
end

function add_to_expression!(
    container::SingleOptimizationContainer,
    expression_type::T,
    devices::U,
    formulation::S,
    transport_model::TransportModel{V},
) where {
    S <: Union{
        BasicDispatch,
        FixedOutput,
        BasicDispatchWithBudget,
        ThermalCommitmentFormulation,
    },
    T <: EnergyBalance,
    U <: Vector{D},
    V <: SingleRegionBalanceModel,
} where {D <: PSIP.SupplyTechnology}
    IS.@assert_op length(devices) > 0
    time_mapping = get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)

    W = ActivePowerVariable
    variable = get_variable(container, W(), D, tech_model)
    expression = get_expression(container, T(), PSIP.Portfolio)
    for d in devices, name in get_variable_names(d), t in time_steps
        _add_to_jump_expression!(
            expression[SINGLE_REGION, t],
            variable[name, t],
            get_variable_multiplier(W(), D, S()),
        )
    end

    return
end

function add_to_expression!(
    container::SingleOptimizationContainer,
    expression_type::T,
    devices::U,
    formulation::S,
    transport_model::TransportModel{V},
) where {
    S <: Union{
        BasicDispatch,
        FixedOutput,
        BasicDispatchWithBudget,
        ThermalCommitmentFormulation,
    },
    T <: EnergyBalance,
    U <: Vector{D},
    V <: Union{MultiRegionBalanceModel, AbstractNodalTransportAggregation},
} where {D <: PSIP.SupplyTechnology}
    IS.@assert_op length(devices) > 0
    time_mapping = get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)

    W = ActivePowerVariable
    variable = get_variable(container, W(), D, tech_model)
    expression = get_expression(container, T(), PSIP.Portfolio)
    for d in devices, (name, region) in get_variable_names_and_regions(d), t in time_steps
        _add_to_jump_expression!(
            expression[region, t],
            variable[name, t],
            get_variable_multiplier(W(), D, S()),
        )
    end

    return
end

################### Constraints ##################

function add_constraints!(
    container::SingleOptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: ActivePowerLimitsConstraint,
    U <: Vector{D},
    V <: ActivePowerVariable,
    S <: BasicDispatch,
    X <: TechnologyModel,
} where {
    D <: Union{
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        PSIP.SupplyTechnology{PSY.HydroDispatch},
    },
}
    time_mapping = get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)
    device_names = get_variable_names(devices)
    con_ub = add_constraints_container!(
        container,
        T(),
        D,
        device_names,
        time_steps,
        meta=tech_model,
    )

    active_power = get_variable(container, V(), D, tech_model)
    operational_indexes = get_all_indexes(time_mapping)
    consecutive_slices = get_consecutive_slices(time_mapping)

    for (ix, d) in enumerate(devices)
        tech_model = tech_model_vector[ix]
        inv_model = string(get_investment_formulation(tech_model))
        names = get_variable_names(d)
        capacity = Dict(
            name => _supply_capacity_by_time_step(container, D, inv_model, name) for
            name in names
        )
        availability = get_availability(d)
        for op_ix in operational_indexes
            time_slices = consecutive_slices[op_ix]
            time_series = retrieve_ops_time_series(d, op_ix, time_mapping)
            ts_data = TimeSeries.values(time_series.data)
            for name in names, (ix, t) in enumerate(time_slices)
                con_ub[name, t] = JuMP.@constraint(
                    get_jump_model(container),
                    active_power[name, t] <= availability * ts_data[ix] * capacity[name][t]
                )
            end
        end
    end
    return
end

# Generation equals the available capacity profile #
function add_constraints!(
    container::SingleOptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: ActivePowerLimitsConstraint,
    U <: Vector{D},
    V <: ActivePowerVariable,
    S <: FixedOutput,
    X <: TechnologyModel,
} where {
    D <: Union{
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        PSIP.SupplyTechnology{PSY.RenewableNonDispatch},
    },
}
    time_mapping = get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)
    device_names = get_variable_names(devices)
    con_eq = add_constraints_container!(
        container,
        T(),
        D,
        device_names,
        time_steps,
        meta=tech_model,
    )

    active_power = get_variable(container, V(), D, tech_model)
    operational_indexes = get_all_indexes(time_mapping)
    consecutive_slices = get_consecutive_slices(time_mapping)

    for (ix, d) in enumerate(devices), name in get_variable_names(d)
        tech_model = tech_model_vector[ix]
        inv_model = string(get_investment_formulation(tech_model))
        capacity = _supply_capacity_by_time_step(container, D, inv_model, name)
        availability = get_availability(d)
        for op_ix in operational_indexes
            time_slices = consecutive_slices[op_ix]
            time_series = retrieve_ops_time_series(d, op_ix, time_mapping)
            ts_data = TimeSeries.values(time_series.data)
            for (ix, t) in enumerate(time_slices)
                con_eq[name, t] = JuMP.@constraint(
                    get_jump_model(container),
                    active_power[name, t] == availability * ts_data[ix] * capacity[t]
                )
            end
        end
    end
    return
end

function add_constraints!(
    container::SingleOptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: ActivePowerLimitsConstraint,
    U <: Vector{D},
    V <: ActivePowerVariable,
    S <: BasicDispatch,
    X <: TechnologyModel,
} where {D <: PSIP.SupplyTechnology{PSY.ThermalStandard}}
    time_mapping = get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)
    device_names = get_variable_names(devices)
    con_ub = add_constraints_container!(
        container,
        T(),
        D,
        device_names,
        time_steps,
        meta=tech_model,
    )
    active_power = get_variable(container, V(), D, tech_model)

    for (ix, d) in enumerate(devices), name in get_variable_names(d)
        tech_model = tech_model_vector[ix]
        inv_model = string(get_investment_formulation(tech_model))
        capacity = _supply_capacity_by_time_step(container, D, inv_model, name)
        availability = get_availability(d)
        for t in time_steps
            con_ub[name, t] = JuMP.@constraint(
                get_jump_model(container),
                active_power[name, t] <= availability * capacity[t]
            )
        end
    end
    return
end

# Capacity must still meet the minimum after the last scheduled retirement in the period.
function add_constraints!(
    container::SingleOptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
) where {
    T <: MinimumCumulativeCapacity,
    S <: InvestmentTechnologyFormulation,
    U <: Vector{D},
    V <: CumulativeCapacity,
} where {D <: PSIP.SupplyTechnology}
    limited_devices = filter(d -> PSIP.get_capacity_limits(d).min > 0.0, devices)
    if isempty(limited_devices)
        return
    end
    time_mapping = get_time_mapping(container)
    time_steps = get_investment_time_steps(time_mapping)
    periods = get_investment_time_stamps(time_mapping)
    tech_model = string(S)
    con_lb = add_constraints_container!(
        container,
        T(),
        D,
        PSIP.get_name.(limited_devices),
        time_steps,
        meta=tech_model,
    )
    for d in limited_devices, t in time_steps
        name = PSIP.get_name(d)
        end_year = Dates.year(last(periods[t]))
        con_lb[name, t] = JuMP.@constraint(
            get_jump_model(container),
            sum(
                _supply_capacity_in_year(container, D, tech_model, n, t, end_year) for
                n in get_variable_names(d)
            ) >= PSIP.get_capacity_limits(d).min
        )
    end
    return
end

function get_availability(d::PSIP.SupplyTechnology)
    outage_factors = PSIP.get_outage_factors(d)
    if !all(0.0 <= f <= 1.0 for f in outage_factors)
        throw(
            IS.InvalidValue(
                "Technology $(PSIP.get_name(d)) has outage factors $outage_factors, which " *
                "must be in [0, 1]",
            ),
        )
    end
    return (1.0 - outage_factors.forced) * (1.0 - outage_factors.planned)
end

function get_commitment_time_steps(time_mapping::TimeMapping, op_ix::Int, duration::Float64)
    num_time_steps = ceil(
        Int,
        duration / get_time_step_length(time_mapping, op_ix) - TIME_STEP_COUNT_TOLERANCE,
    )
    return max(num_time_steps, 1)
end

function get_cyclic_window_sum(
    var::DenseAxisArray,
    name::String,
    time_mapping::TimeMapping,
    op_ix::Int,
    t::Int,
    num_time_steps::Int,
)
    time_slices = get_consecutive_slices(time_mapping)[op_ix]
    full_periods, partial = divrem(num_time_steps, length(time_slices))
    window_sum = JuMP.AffExpr(0.0)
    if full_periods > 0
        for s in time_slices
            JuMP.add_to_expression!(window_sum, full_periods, var[name, s])
        end
    end
    for i in 0:(partial - 1)
        s = get_previous_time_step(time_mapping, op_ix, t, i)
        JuMP.add_to_expression!(window_sum, var[name, s])
    end
    return window_sum
end

function add_constraints!(
    container::SingleOptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: ActivePowerLimitsConstraint,
    U <: Vector{D},
    V <: ActivePowerVariable,
    S <: ContinuousThermalCommitment,
    X <: TechnologyModel,
} where {D <: PSIP.SupplyTechnology{PSY.ThermalStandard}}
    time_mapping = get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)
    con_ub = add_constraints_container!(
        container,
        T(),
        D,
        get_variable_names(devices),
        time_steps,
        meta=tech_model,
    )
    con_lb = add_constraints_container!(
        container,
        T(),
        D,
        get_variable_names(devices),
        time_steps,
        meta="$(tech_model)_lb",
    )
    active_power = get_variable(container, V(), D, tech_model)
    committed_cap = get_variable(container, CommittedCapacityVariable(), D, tech_model)

    for d in devices
        min_generation = PSIP.get_min_generation_fraction(d)
        for name in get_variable_names(d), t in time_steps
            con_ub[name, t] = JuMP.@constraint(
                get_jump_model(container),
                active_power[name, t] <= committed_cap[name, t]
            )
            con_lb[name, t] = JuMP.@constraint(
                get_jump_model(container),
                active_power[name, t] >= min_generation * committed_cap[name, t]
            )
        end
    end
    return
end

function add_constraints!(
    container::SingleOptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: MinimumUpTimeConstraint,
    U <: Vector{D},
    V <: CommittedCapacityVariable,
    S <: ContinuousThermalCommitment,
    X <: TechnologyModel,
} where {D <: PSIP.SupplyTechnology{PSY.ThermalStandard}}
    time_mapping = get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)
    con_up = add_constraints_container!(
        container,
        T(),
        D,
        get_variable_names(devices),
        time_steps,
        meta=tech_model,
    )
    committed_cap = get_variable(container, V(), D, tech_model)
    start_up_cap = get_variable(container, StartUpCapacityVariable(), D, tech_model)
    consecutive_slices = get_consecutive_slices(time_mapping)

    for d in devices
        min_up_time = PSIP.get_time_limits(d).up
        for name in get_variable_names(d), op_ix in get_all_indexes(time_mapping)
            num_time_steps = get_commitment_time_steps(time_mapping, op_ix, min_up_time)
            for t in consecutive_slices[op_ix]
                con_up[name, t] = JuMP.@constraint(
                    get_jump_model(container),
                    committed_cap[name, t] >= get_cyclic_window_sum(
                        start_up_cap,
                        name,
                        time_mapping,
                        op_ix,
                        t,
                        num_time_steps,
                    )
                )
            end
        end
    end
    return
end

function add_constraints!(
    container::SingleOptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: MinimumDownTimeConstraint,
    U <: Vector{D},
    V <: CommittedCapacityVariable,
    S <: ContinuousThermalCommitment,
    X <: TechnologyModel,
} where {D <: PSIP.SupplyTechnology{PSY.ThermalStandard}}
    time_mapping = get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)
    con_down = add_constraints_container!(
        container,
        T(),
        D,
        get_variable_names(devices),
        time_steps,
        meta=tech_model,
    )
    committed_cap = get_variable(container, V(), D, tech_model)
    shut_down_cap = get_variable(container, ShutDownCapacityVariable(), D, tech_model)
    consecutive_slices = get_consecutive_slices(time_mapping)
    stamps = get_time_stamps(time_mapping)
    capacity_limits = nothing
    post_retirement = nothing

    for (ix, d) in enumerate(devices), name in get_variable_names(d)
        min_down_time = PSIP.get_time_limits(d).down
        availability = get_availability(d)
        inv_model = string(get_investment_formulation(tech_model_vector[ix]))
        capacity = _supply_capacity_by_time_step(container, D, inv_model, name)
        for op_ix in get_all_indexes(time_mapping)
            num_time_steps = get_commitment_time_steps(time_mapping, op_ix, min_down_time)
            steps = consecutive_slices[op_ix]
            # Capacity can decrease within a representative period. Each cyclic repetition
            # starts with the capacity at the first time step.
            opening, closing = capacity[first(steps)], capacity[last(steps)]
            last_stamp = stamps[last(steps)]
            step_ms = get_time_step_length(time_mapping, op_ix) * MILLISECONDS_IN_HOUR
            period_end = last_stamp + Dates.Millisecond(round(Int, step_ms))
            # A scheduled retirement at the end of the final time step leaves capacity
            # available for the full step.
            closing_year = Dates.year(period_end - Dates.Millisecond(1))
            if closing_year != Dates.year(last_stamp) &&
               op_ix in get_operational_indexes(time_mapping)
                period = get_inverse_invest_mapping(time_mapping)[op_ix]
                closing = _supply_capacity_in_year(
                    container,
                    D,
                    inv_model,
                    name,
                    period,
                    closing_year,
                )
            end
            restored = isequal(opening, closing) ? nothing : opening - closing
            if !isnothing(restored) && op_ix in get_operational_indexes(time_mapping)
                throw(
                    IS.DataFormatError(
                        "The operational representative period from $(stamps[first(steps)]) to $period_end " *
                        "crosses a scheduled retirement of $name. For ContinuousThermalCommitment, " *
                        "use separate representative periods before and after retirement.",
                    ),
                )
            end
            for t in steps
                window_capacity = capacity[t]
                if !isnothing(restored)
                    previous =
                        get_previous_time_step(time_mapping, op_ix, t, num_time_steps)
                    wraps = fld(num_time_steps + last(steps) - t, length(steps))
                    window_capacity = capacity[previous] + wraps * restored
                    # A down-time window spanning a retirement can include MW already retired at t.
                    if !isequal(window_capacity, capacity[t])
                        if isnothing(capacity_limits)
                            capacity_limits = add_constraints_container!(
                                container,
                                T(),
                                D,
                                String[],
                                Int[];
                                sparse=true,
                                meta="$(tech_model)_capacity",
                            )
                        end
                        capacity_limits[name, t] = JuMP.@constraint(
                            get_jump_model(container),
                            committed_cap[name, t] <= availability * capacity[t]
                        )
                    end
                end
                con_down[name, t] = JuMP.@constraint(
                    get_jump_model(container),
                    committed_cap[name, t] <=
                    availability * window_capacity - get_cyclic_window_sum(
                        shut_down_cap,
                        name,
                        time_mapping,
                        op_ix,
                        t,
                        num_time_steps,
                    )
                )
            end
            # Before a wrap, only surviving MW can restart. Commitment tracking and
            # nonnegative starts imply the intermediate bounds up to the end of the slice.
            isnothing(restored) && continue
            for s in (first(steps) + 1):last(steps)
                isequal(capacity[s - 1], capacity[s]) && continue
                for lag in (last(steps) - s):length(steps):(num_time_steps - 1)
                    iszero(lag) && continue
                    if isnothing(post_retirement)
                        post_retirement = add_constraints_container!(
                            container,
                            T(),
                            D,
                            String[],
                            Int[],
                            Int[];
                            sparse=true,
                            meta="$(tech_model)_post_retirement",
                        )
                    end
                    window_capacity = capacity[s] + div(lag, length(steps)) * restored
                    post_retirement[name, lag, last(steps)] = JuMP.@constraint(
                        get_jump_model(container),
                        committed_cap[name, last(steps)] + get_cyclic_window_sum(
                            shut_down_cap,
                            name,
                            time_mapping,
                            op_ix,
                            last(steps),
                            lag,
                        ) <= availability * window_capacity
                    )
                end
            end
        end
    end
    return
end

function add_constraints!(
    container::SingleOptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: RampRateConstraint,
    U <: Vector{D},
    V <: ActivePowerVariable,
    S <: ContinuousThermalCommitment,
    X <: TechnologyModel,
} where {D <: PSIP.SupplyTechnology{PSY.ThermalStandard}}
    time_mapping = get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)
    con_up = add_constraints_container!(
        container,
        T(),
        D,
        get_variable_names(devices),
        time_steps,
        meta="$(tech_model)_up",
    )
    con_down = add_constraints_container!(
        container,
        T(),
        D,
        get_variable_names(devices),
        time_steps,
        meta="$(tech_model)_dn",
    )
    active_power = get_variable(container, V(), D, tech_model)
    committed_cap = get_variable(container, CommittedCapacityVariable(), D, tech_model)
    start_up_cap = get_variable(container, StartUpCapacityVariable(), D, tech_model)
    shut_down_cap = get_variable(container, ShutDownCapacityVariable(), D, tech_model)
    consecutive_slices = get_consecutive_slices(time_mapping)

    for d in devices
        ramp_limits = PSIP.get_ramp_limits(d)
        min_generation = PSIP.get_min_generation_fraction(d)
        for name in get_variable_names(d), op_ix in get_all_indexes(time_mapping)
            time_step_length = get_time_step_length(time_mapping, op_ix)
            ramp_up = min(1.0, ramp_limits.up * time_step_length)
            ramp_down = min(1.0, ramp_limits.down * time_step_length)
            start_up_output = max(min_generation, ramp_up)
            shut_down_output = max(min_generation, ramp_down)
            for t in consecutive_slices[op_ix]
                previous_t = get_previous_time_step(time_mapping, op_ix, t)
                con_up[name, t] = JuMP.@constraint(
                    get_jump_model(container),
                    active_power[name, t] - active_power[name, previous_t] <=
                    ramp_up * (committed_cap[name, t] - start_up_cap[name, t]) +
                    start_up_output * start_up_cap[name, t] -
                    min_generation * shut_down_cap[name, t]
                )
                con_down[name, t] = JuMP.@constraint(
                    get_jump_model(container),
                    active_power[name, previous_t] - active_power[name, t] <=
                    ramp_down * (committed_cap[name, t] - start_up_cap[name, t]) +
                    shut_down_output * shut_down_cap[name, t] -
                    min_generation * start_up_cap[name, t]
                )
            end
        end
    end
    return
end

function add_constraints!(
    container::SingleOptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: CommittedCapacityTrackingConstraint,
    U <: Vector{D},
    V <: CommittedCapacityVariable,
    S <: ContinuousThermalCommitment,
    X <: TechnologyModel,
} where {D <: PSIP.SupplyTechnology{PSY.ThermalStandard}}
    time_mapping = get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)
    con_tracking = add_constraints_container!(
        container,
        T(),
        D,
        get_variable_names(devices),
        time_steps,
        meta=tech_model,
    )
    committed_cap = get_variable(container, V(), D, tech_model)
    start_up_cap = get_variable(container, StartUpCapacityVariable(), D, tech_model)
    shut_down_cap = get_variable(container, ShutDownCapacityVariable(), D, tech_model)
    consecutive_slices = get_consecutive_slices(time_mapping)

    for name in get_variable_names(devices), op_ix in get_all_indexes(time_mapping)
        for t in consecutive_slices[op_ix]
            previous_t = get_previous_time_step(time_mapping, op_ix, t)
            con_tracking[name, t] = JuMP.@constraint(
                get_jump_model(container),
                committed_cap[name, t] ==
                committed_cap[name, previous_t] + start_up_cap[name, t] -
                shut_down_cap[name, t]
            )
        end
    end
    return
end

function add_constraints!(
    container::SingleOptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
) where {
    T <: CumulativeCapacityLimit,
    S <: InvestmentTechnologyFormulation,
    U <: Vector{D},
    V <: CumulativeCapacity,
} where {D <: PSIP.SupplyTechnology}
    time_mapping = get_time_mapping(container)
    time_steps = get_investment_time_steps(time_mapping)
    tech_model = string(S)

    device_names = PSIP.get_name.(devices)
    con = add_constraints_container!(
        container,
        T(),
        D,
        device_names,
        time_steps,
        meta=tech_model,
    )

    installed_cap = get_expression(container, V(), D, tech_model)
    # Capacity converted by retrofits counts toward the limits of its source
    retrofit_capacity = if has_container_key(container, RetrofitCapacity, PSIP.Portfolio)
        get_expression(container, RetrofitCapacity(), PSIP.Portfolio)
    end
    opening_years = Dates.year.(first.(get_investment_time_stamps(time_mapping)))

    for d in devices
        name = PSIP.get_name(d)
        variable_names = get_variable_names(d)
        limits = get_cumulative_limits(d, V())
        retrofitted = !isnothing(retrofit_capacity) && name in axes(retrofit_capacity, 1)
        endogenous_retirement = _endogenous_retirement_capacity_for_limit(
            container,
            d,
            tech_model,
            opening_years,
        )
        for t in time_steps
            capacity =
                sum(installed_cap[variable_name, t] for variable_name in variable_names)
            if retrofitted
                capacity += retrofit_capacity[name, t]
            end
            con[name, t] = JuMP.@constraint(
                get_jump_model(container),
                limits.min <= capacity <= limits.max
            )
            if haskey(endogenous_retirement, t) && isfinite(limits.max)
                _limit_replacement_builds!(
                    container,
                    D,
                    tech_model,
                    name,
                    t,
                    capacity + endogenous_retirement[t],
                    JuMP.constant(installed_cap[name, first(time_steps)]),
                    limits.max,
                )
            end
        end
    end
    return
end

########################### Objective Function Calls#############################################
# These functions are custom implementations of the cost data. In the file objective_functions.jl there are default implementations. Define these only if needed.

function objective_function!(
    container::SingleOptimizationContainer,
    devices::Vector{T},
    formulation::S,
) where {
    T <: PSIP.SupplyTechnology,
    S <: Union{BasicDispatch, FixedOutput, BasicDispatchWithBudget},
}
    tech_model = string(S)
    add_variable_cost!(container, ActivePowerVariable(), devices, formulation, tech_model)
    return
end

function objective_function!(
    container::SingleOptimizationContainer,
    devices::Vector{T},
    formulation::S,
) where {T <: PSIP.SupplyTechnology, S <: ThermalCommitmentFormulation}
    tech_model = string(S)
    for variable_type in (
        ActivePowerVariable(),
        CommittedCapacityVariable(),
        StartUpCapacityVariable(),
        ShutDownCapacityVariable(),
    )
        add_variable_cost!(container, variable_type, devices, formulation, tech_model)
    end
    return
end

function objective_function!(
    container::SingleOptimizationContainer,
    devices::Vector{T},
    formulation::B,
) where {T <: PSIP.SupplyTechnology, B <: InvestmentTechnologyFormulation}
    tech_model = string(B)
    add_capital_cost!(container, BuildCapacity(), devices, formulation, tech_model)
    add_fixed_om_cost!(container, CumulativeCapacity(), devices, formulation, tech_model)
    return
end
function objective_function!(
    container::SingleOptimizationContainer,
    devices::Vector{T},
    formulation::B,
) where {
    T <: PSIP.SupplyTechnology{PSY.RenewableDispatch},
    B <: InvestmentTechnologyFormulation,
}
    tech_model = string(B)
    add_capital_cost!(container, BuildCapacity(), devices, formulation, tech_model)
    add_fixed_om_cost!(container, CumulativeCapacity(), devices, formulation, tech_model)
    return
end

# Price per MWh of available renewable generation that is not dispatched.
get_curtailment_cost(::PSY.OperationalCost, system_base_power) = 0.0
get_curtailment_cost(cost::PSY.RenewableGenerationCost, system_base_power) =
    get_curtailment_cost(PSY.get_curtailment_cost(cost), system_base_power)
function get_curtailment_cost(curve::PSY.CostCurve, system_base_power)
    error(
        "BasicDispatch requires a CostCurve{LinearCurve} for " *
        "RenewableGenerationCost.curtailment_cost. Received $(typeof(curve)).",
    )
end
function get_curtailment_cost(curve::PSY.CostCurve{PSY.LinearCurve}, system_base_power)
    price =
        PSY.get_proportional_term(PSY.get_value_curve(curve)) +
        PSY.get_proportional_term(PSY.get_vom_cost(curve))
    units = PSY.get_power_units(curve)
    if iszero(price) || units == PSY.UnitSystem.NATURAL_UNITS
        return price
    elseif units == PSY.UnitSystem.SYSTEM_BASE
        if !isfinite(system_base_power) || system_base_power <= 0
            throw(
                IS.InvalidValue(
                    "SYSTEM_BASE curtailment costs require a positive finite system base power.",
                ),
            )
        end
        return price / system_base_power
    end
    throw(
        IS.InvalidValue(
            "SupplyTechnology has no device base power for DEVICE_BASE curtailment costs. " *
            "Use NATURAL_UNITS or SYSTEM_BASE.",
        ),
    )
end

function add_curtailment_cost!(
    ::SingleOptimizationContainer,
    ::PSIP.Portfolio,
    ::Vector{<:PSIP.SupplyTechnology},
    ::OperationsTechnologyFormulation,
    ::Vector{<:TechnologyModel},
)
    return
end

function add_curtailment_cost!(
    container::SingleOptimizationContainer,
    portfolio::PSIP.Portfolio,
    devices::Vector{D},
    formulation::BasicDispatch,
    tech_model_vector::Vector{<:TechnologyModel},
) where {D <: PSIP.SupplyTechnology{PSY.RenewableDispatch}}
    system_base_power = PSY.get_base_power(PSIP.get_base_system(portfolio))
    costs = get_curtailment_cost.(PSIP.get_operation_costs.(devices), system_base_power)
    indexes = findall(!iszero, costs)
    if isempty(indexes)
        return
    end
    time_mapping = get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    consecutive_slices = get_consecutive_slices(time_mapping)
    inverse_invest_mapping = get_inverse_invest_mapping(time_mapping)
    tech_model = string(typeof(formulation))
    dispatch = get_variable(container, ActivePowerVariable(), D, tech_model)
    add_expression_container!(
        container,
        CurtailmentCost(),
        D,
        get_variable_names(devices[indexes]),
        time_steps;
        meta=tech_model,
    )
    for i in indexes
        d = devices[i]
        availability = get_availability(d)
        names = get_variable_names(d)
        inv_model = string(get_investment_formulation(tech_model_vector[i]))
        capacity = Dict(
            name => _supply_capacity_by_time_step(container, D, inv_model, name) for
            name in names
        )
        tech_base_year = PSIP.get_technology_base_year(PSIP.get_financial_data(d))
        dollars_to_base_year =
            (
                1.0 + get_inflation_rate(container)
            )^(get_base_year(container) - tech_base_year)
        for op_ix in get_operational_indexes(time_mapping)
            time_series = retrieve_ops_time_series(d, op_ix, time_mapping)
            profile = TimeSeries.values(time_series.data)
            period = inverse_invest_mapping[op_ix]
            cost_factor =
                costs[i] *
                dollars_to_base_year *
                get_time_step_weight(container, op_ix) *
                _period_cost_factor(container, period)
            for (j, t) in enumerate(consecutive_slices[op_ix])
                for name in names
                    cost = JuMP.@expression(
                        get_jump_model(container),
                        cost_factor * (
                            availability * profile[j] * capacity[name][t] -
                            dispatch[name, t]
                        )
                    )
                    add_to_objective_operations_expression!(container, cost)
                    add_to_expression!(
                        container,
                        CurtailmentCost,
                        cost,
                        d,
                        name,
                        t,
                        tech_model,
                    )
                end
            end
        end
    end
    return
end

function add_constraints!(
    container::SingleOptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: ActivePowerLimitsConstraint,
    U <: Vector{D},
    V <: ActivePowerVariable,
    S <: BasicDispatchWithBudget,
    X <: TechnologyModel,
} where {D <: PSIP.SupplyTechnology{PSY.HydroDispatch}}
    time_mapping = get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)
    device_names = get_variable_names(devices)
    con_ub = add_constraints_container!(
        container,
        T(),
        D,
        device_names,
        time_steps,
        meta=tech_model,
    )

    active_power = get_variable(container, V(), D, tech_model)

    for (ix, d) in enumerate(devices), name in get_variable_names(d)
        tech_model_d = tech_model_vector[ix]
        inv_model = string(get_investment_formulation(tech_model_d))
        capacity = _supply_capacity_by_time_step(container, D, inv_model, name)
        availability = get_availability(d)
        for t in time_steps
            con_ub[name, t] = JuMP.@constraint(
                get_jump_model(container),
                active_power[name, t] <= availability * capacity[t]
            )
        end
    end
    return
end

function add_constraints!(
    container::SingleOptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: HydroEnergyBudgetConstraint,
    U <: Vector{D},
    V <: ActivePowerVariable,
    S <: BasicDispatchWithBudget,
    X <: TechnologyModel,
} where {D <: PSIP.SupplyTechnology{PSY.HydroDispatch}}
    time_mapping = get_time_mapping(container)
    tech_model = string(S)
    device_names = get_variable_names(devices)
    operational_indexes = get_all_indexes(time_mapping)

    con_budget = add_constraints_container!(
        container,
        T(),
        D,
        device_names,
        collect(operational_indexes),
        meta=tech_model,
    )

    active_power = get_variable(container, V(), D, tech_model)
    consecutive_slices = get_consecutive_slices(time_mapping)

    for (ix, d) in enumerate(devices)
        tech_model_d = tech_model_vector[ix]
        inv_model = string(get_investment_formulation(tech_model_d))
        names = get_variable_names(d)
        capacity = Dict(
            name => _supply_capacity_by_time_step(container, D, inv_model, name) for
            name in names
        )
        for op_ix in operational_indexes
            time_slices = consecutive_slices[op_ix]
            budget_ts = retrieve_ops_time_series(d, op_ix, time_mapping, "ops_hydro_budget")
            budget_vals = TimeSeries.values(budget_ts.data)
            for name in names
                con_budget[name, op_ix] = JuMP.@constraint(
                    get_jump_model(container),
                    sum(active_power[name, t] for t in time_slices) <= sum(
                        budget_vals[ix] * capacity[name][t] for
                        (ix, t) in enumerate(time_slices)
                    )
                )
            end
        end
    end
    return
end
