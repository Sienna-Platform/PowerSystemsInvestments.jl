#! format: off
_supported_investment_formulations(::Type{<:PSIP.HydroTechnology}) = (ContinuousInvestment,)
_supported_operation_formulations(::Type{<:PSIP.HydroTechnology}) = ()
_supported_operation_formulations(::Type{<:PSIP.HydroTechnology{PSY.HydroDispatch}}) = (BasicDispatch, BasicDispatchWithBudget, FixedOutput)
_supported_operation_formulations(::Type{<:PSIP.HydroTechnology{PSY.HydroPumpTurbine}}) = (CyclicalStorageDispatch,)

get_expression_multiplier(::EnergyBalance, ::ActiveOutPowerVariable, ::PSIP.HydroTechnology{PSY.HydroPumpTurbine}, ::OperationsTechnologyFormulation) = 1.0
get_expression_multiplier(::EnergyBalance, ::ActiveInPowerVariable, ::PSIP.HydroTechnology{PSY.HydroPumpTurbine}, ::OperationsTechnologyFormulation) = -1.0
get_expression_multiplier(::WeightedEnergyGeneration, ::ActiveOutPowerVariable, ::PSIP.HydroTechnology{PSY.HydroPumpTurbine}, ::OperationsTechnologyFormulation) = 1.0
get_expression_multiplier(::WeightedEnergyGeneration, ::ActiveInPowerVariable, ::PSIP.HydroTechnology{PSY.HydroPumpTurbine}, ::OperationsTechnologyFormulation) = -1.0

get_cumulative_limits(d::PSIP.HydroTechnology{PSY.HydroPumpTurbine}, ::CumulativePowerCapacity) = PSIP.get_capacity_limits(d, u"NU")

get_limit_coefficient(::OutputActivePowerVariableLimitsConstraint, d::PSIP.HydroTechnology{PSY.HydroPumpTurbine}) = get_availability(d)
get_limit_coefficient(::InputActivePowerVariableLimitsConstraint, d::PSIP.HydroTechnology{PSY.HydroPumpTurbine}) = get_availability(d) * PSIP.get_pump_capacity_ratio(d)
#! format: on

check_run_of_river(d::PSIP.HydroTechnology) =
    check_run_of_river(d, PSIP.get_capital_costs(d))
check_run_of_river(::PSIP.HydroTechnology, ::PSIP.CapitalCost) = nothing
check_run_of_river(d::PSIP.HydroTechnology, ::PSIP.StorageCapitalCost) = throw(
    IS.DataFormatError(
        "Technology $(PSIP.get_name(d)) is run-of-river and needs a CapitalCost, not a StorageCapitalCost",
    ),
)

function add_constraints!(
    container::OptimizationContainer,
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
} where {D <: PSIP.HydroTechnology{PSY.HydroDispatch}}
    time_mapping = IOM.get_time_mapping(container)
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
    container::OptimizationContainer,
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
} where {D <: PSIP.HydroTechnology{PSY.HydroDispatch}}
    time_mapping = IOM.get_time_mapping(container)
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
            budget_vals = TimeSeries.values(IS.get_data(budget_ts))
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

function add_expression!(
    container::OptimizationContainer,
    portfolio::PSIP.Portfolio,
    expression_type::T,
    devices::U,
    formulation::V,
) where {
    T <: CumulativePowerCapacity,
    U <: Vector{D},
    V <: ContinuousInvestment,
} where {D <: PSIP.HydroTechnology{PSY.HydroPumpTurbine}}
    IS.@assert_op length(devices) > 0
    time_mapping = IOM.get_time_mapping(container)
    time_steps = get_investment_time_steps(time_mapping)
    tech_model = string(V)

    additions = get_expression(container, PowerCapacityAdditions(), D, tech_model)

    expression = add_expression_container!(
        container,
        expression_type,
        D,
        PSIP.get_name.(devices),
        time_steps,
        meta=tech_model,
    )

    for d in devices
        name = PSIP.get_name(d)
        init_cap = PSIP.get_existing_capacity_mw(portfolio, d)
        check_multi_region_technology(d, init_cap)
        running = JuMP.AffExpr(init_cap)
        for t in time_steps
            JuMP.add_to_expression!(running, additions[name, t])
            expression[name, t] = copy(running)
        end
    end

    return
end

function add_expression!(
    container::OptimizationContainer,
    portfolio::PSIP.Portfolio,
    expression_type::T,
    devices::U,
    formulation::V,
) where {
    T <: CumulativeEnergyCapacity,
    U <: Vector{D},
    V <: ContinuousInvestment,
} where {D <: PSIP.HydroTechnology{PSY.HydroPumpTurbine}}
    IS.@assert_op length(devices) > 0
    time_mapping = IOM.get_time_mapping(container)
    time_steps = get_investment_time_steps(time_mapping)
    tech_model = string(V)

    additions = get_expression(container, EnergyCapacityAdditions(), D, tech_model)

    expression = add_expression_container!(
        container,
        expression_type,
        D,
        PSIP.get_name.(devices),
        time_steps,
        meta=tech_model,
    )

    for d in devices
        name = PSIP.get_name(d)
        # TODO: PSIP has no existing reservoir size, so it is sized to the minimum duration.
        init_cap =
            PSIP.get_existing_capacity_mw(portfolio, d) *
            PSIP.get_reservoir_duration_limits(d, u"hr").min
        running = JuMP.AffExpr(init_cap)
        for t in time_steps
            JuMP.add_to_expression!(running, additions[name, t])
            expression[name, t] = copy(running)
        end
    end

    return
end

function add_constraints!(
    container::OptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: Union{
        OutputActivePowerVariableLimitsConstraint,
        InputActivePowerVariableLimitsConstraint,
    },
    U <: Vector{D},
    V <: Union{ActiveOutPowerVariable, ActiveInPowerVariable},
    S <: CyclicalStorageDispatch,
    X <: TechnologyModel,
} where {D <: PSIP.HydroTechnology{PSY.HydroPumpTurbine}}
    time_mapping = IOM.get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)

    device_names = PSIP.get_name.(devices)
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
    inverse_invest_mapping = get_inverse_invest_mapping(time_mapping)

    for (ix, d) in enumerate(devices)
        name = PSIP.get_name(d)
        tech_model_d = tech_model_vector[ix]
        inv_model = string(get_investment_formulation(tech_model_d))
        installed_cap = get_expression(container, CumulativePowerCapacity(), D, inv_model)
        coefficient = get_limit_coefficient(T(), d)
        for op_ix in operational_indexes
            time_step_inv = inverse_invest_mapping[op_ix]
            for t in consecutive_slices[op_ix]
                con_ub[name, t] = JuMP.@constraint(
                    get_jump_model(container),
                    active_power[name, t] <=
                    coefficient * installed_cap[name, time_step_inv]
                )
            end
        end
    end
    return
end

function add_constraints!(
    container::OptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: StateOfChargeLimitsConstraint,
    U <: Vector{D},
    V <: StateOfChargeVariable,
    S <: CyclicalStorageDispatch,
    X <: TechnologyModel,
} where {D <: PSIP.HydroTechnology{PSY.HydroPumpTurbine}}
    time_mapping = IOM.get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)
    device_names = PSIP.get_name.(devices)
    con_ub = add_constraints_container!(
        container,
        T(),
        D,
        device_names,
        time_steps,
        meta="$(tech_model)_ub",
    )
    con_lb = add_constraints_container!(
        container,
        T(),
        D,
        device_names,
        time_steps,
        meta="$(tech_model)_lb",
    )

    energy_var = get_variable(container, V(), D, tech_model)
    operational_indexes = get_all_indexes(time_mapping)
    consecutive_slices = get_consecutive_slices(time_mapping)
    inverse_invest_mapping = get_inverse_invest_mapping(time_mapping)

    for (ix, d) in enumerate(devices)
        name = PSIP.get_name(d)
        tech_model_d = tech_model_vector[ix]
        inv_model = string(get_investment_formulation(tech_model_d))
        installed_cap = get_expression(container, CumulativeEnergyCapacity(), D, inv_model)
        level_limits = PSIP.get_reservoir_level_limits(d)
        for op_ix in operational_indexes
            time_step_inv = inverse_invest_mapping[op_ix]
            for t in consecutive_slices[op_ix]
                con_ub[name, t] = JuMP.@constraint(
                    get_jump_model(container),
                    energy_var[name, t] <=
                    level_limits.max * installed_cap[name, time_step_inv]
                )
                con_lb[name, t] = JuMP.@constraint(
                    get_jump_model(container),
                    energy_var[name, t] >=
                    level_limits.min * installed_cap[name, time_step_inv]
                )
            end
        end
    end
    return
end

function add_constraints!(
    container::OptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
) where {
    T <: EnergyBalanceConstraint,
    U <: Vector{D},
    V <: StateOfChargeVariable,
    S <: CyclicalStorageDispatch,
} where {D <: PSIP.HydroTechnology{PSY.HydroPumpTurbine}}
    time_mapping = IOM.get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)
    device_names = PSIP.get_name.(devices)
    con_soc = add_constraints_container!(
        container,
        T(),
        D,
        device_names,
        time_steps,
        meta=tech_model,
    )

    pump = get_variable(container, ActiveInPowerVariable(), D, tech_model)
    turbine = get_variable(container, ActiveOutPowerVariable(), D, tech_model)
    reservoir = get_variable(container, V(), D, tech_model)

    operational_indexes = get_all_indexes(time_mapping)
    consecutive_slices = get_consecutive_slices(time_mapping)

    for d in devices
        name = PSIP.get_name(d)
        pump_efficiency = PSIP.get_pump_efficiency(d)
        for op_ix in operational_indexes
            time_step_length = get_time_step_length(time_mapping, op_ix)
            for t in consecutive_slices[op_ix]
                previous_t = get_previous_time_step(time_mapping, op_ix, t)
                con_soc[name, t] = JuMP.@constraint(
                    get_jump_model(container),
                    reservoir[name, t] ==
                    reservoir[name, previous_t] +
                    (pump_efficiency * pump[name, t] - turbine[name, t]) * time_step_length
                )
            end
        end
    end
    return
end

function add_constraints!(
    container::OptimizationContainer,
    ::StorageDurationLowerBoundConstraint,
    devices::U,
    formulation::S,
) where {
    U <: Vector{D},
    S <: InvestmentTechnologyFormulation,
} where {D <: PSIP.HydroTechnology{PSY.HydroPumpTurbine}}
    time_steps = get_investment_time_steps(IOM.get_time_mapping(container))
    tech_model = string(S)
    constraints = add_constraints_container!(
        container,
        StorageDurationLowerBoundConstraint(),
        D,
        PSIP.get_name.(devices),
        time_steps,
        meta=tech_model,
    )
    cumulative_power = get_expression(container, CumulativePowerCapacity(), D, tech_model)
    cumulative_energy = get_expression(container, CumulativeEnergyCapacity(), D, tech_model)

    for d in devices
        name = PSIP.get_name(d)
        minimum_duration = PSIP.get_reservoir_duration_limits(d, u"hr").min
        for t in time_steps
            constraints[name, t] = JuMP.@constraint(
                get_jump_model(container),
                cumulative_energy[name, t] >= minimum_duration * cumulative_power[name, t]
            )
        end
    end
    return
end

function add_constraints!(
    container::OptimizationContainer,
    ::StorageDurationUpperBoundConstraint,
    devices::U,
    formulation::S,
) where {
    U <: Vector{D},
    S <: InvestmentTechnologyFormulation,
} where {D <: PSIP.HydroTechnology{PSY.HydroPumpTurbine}}
    time_steps = get_investment_time_steps(IOM.get_time_mapping(container))
    tech_model = string(S)
    constraints = add_constraints_container!(
        container,
        StorageDurationUpperBoundConstraint(),
        D,
        PSIP.get_name.(devices),
        time_steps,
        meta=tech_model,
    )
    cumulative_power = get_expression(container, CumulativePowerCapacity(), D, tech_model)
    cumulative_energy = get_expression(container, CumulativeEnergyCapacity(), D, tech_model)

    for d in devices
        name = PSIP.get_name(d)
        maximum_duration = PSIP.get_reservoir_duration_limits(d, u"hr").max
        for t in time_steps
            constraints[name, t] = JuMP.@constraint(
                get_jump_model(container),
                cumulative_energy[name, t] <= maximum_duration * cumulative_power[name, t]
            )
        end
    end
    return
end

# A StorageCapitalCost also prices the pump, sized as the pump capacity ratio times the
# turbine, and the reservoir
function get_capital_cost_data(
    d::PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    ::BuildPowerCapacity,
)
    costs = PSIP.get_capital_costs(d)
    return get_hydro_power_capital_cost(d, costs),
    PSIP.get_interconnection_cost(costs, u"NU")
end

function get_capital_cost_data(
    d::PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    ::BuildEnergyCapacity,
)
    return get_hydro_energy_capital_cost(PSIP.get_capital_costs(d)), 0.0
end

get_hydro_power_capital_cost(::PSIP.HydroTechnology, costs::PSIP.CapitalCost) =
    PSIP.get_capital_cost(costs, u"NU")

function get_hydro_power_capital_cost(
    d::PSIP.HydroTechnology,
    costs::PSIP.StorageCapitalCost,
)
    turbine = PSY.get_proportional_term(
        PSY.get_function_data(PSIP.get_discharge_capital_cost(costs, u"NU")),
    )
    pump = PSY.get_proportional_term(
        PSY.get_function_data(PSIP.get_charge_capital_cost(costs, u"NU")),
    )
    return PSY.LinearCurve(turbine + PSIP.get_pump_capacity_ratio(d) * pump)
end

get_hydro_energy_capital_cost(::PSIP.CapitalCost) = PSY.LinearCurve(0.0)
get_hydro_energy_capital_cost(costs::PSIP.StorageCapitalCost) =
    PSIP.get_energy_capital_cost(costs, u"NU")

function add_capital_cost!(
    container::OptimizationContainer,
    ::U,
    devices::Vector{T},
    ::V,
    tech_model::String,
) where {
    T <: PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    U <: Union{BuildPowerCapacity, BuildEnergyCapacity},
    V <: InvestmentTechnologyFormulation,
}
    for d in devices
        value_curve, interconnection_cost = get_capital_cost_data(d, U())
        _add_cost_to_objective!(
            container,
            U(),
            d,
            value_curve,
            V(),
            tech_model;
            interconnection_cost=interconnection_cost,
        )
    end
    return
end

function _add_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.HydroGenerationCost,
    ::U,
    tech_model::String,
) where {T <: ActiveOutPowerVariable, U <: AbstractTechnologyFormulation}
    _add_variable_cost_to_objective!(
        container,
        T(),
        technology,
        om_cost,
        PSY.get_variable_operation_cost(om_cost),
        U(),
        tech_model,
    )
    return
end

function objective_function!(
    container::OptimizationContainer,
    devices::Vector{T},
    formulation::S,
) where {T <: PSIP.HydroTechnology{PSY.HydroPumpTurbine}, S <: CyclicalStorageDispatch}
    add_variable_cost!(container, ActiveOutPowerVariable(), devices, formulation, string(S))
    return
end

function objective_function!(
    container::OptimizationContainer,
    devices::Vector{T},
    formulation::S,
) where {
    T <: PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    S <: InvestmentTechnologyFormulation,
}
    tech_model = string(S)
    add_capital_cost!(container, BuildEnergyCapacity(), devices, formulation, tech_model)
    add_capital_cost!(container, BuildPowerCapacity(), devices, formulation, tech_model)
    add_fixed_om_cost!(
        container,
        CumulativePowerCapacity(),
        devices,
        formulation,
        tech_model,
    )
    return
end
