#! format: off
_supported_investment_formulations(::Type{<:PSIP.HydroTechnology}) = (ContinuousInvestment,)
_supported_investment_formulations(::Type{<:PSIP.HydroTechnology{PSY.HydroPumpTurbine}}) = (ContinuousInvestment, ContinuousAsymmetricInvestment)
_supported_operation_formulations(::Type{<:PSIP.HydroTechnology}) = ()
_supported_operation_formulations(::Type{<:PSIP.HydroTechnology{PSY.HydroDispatch}}) = (BasicDispatch, BasicDispatchWithBudget, FixedOutput)
_supported_operation_formulations(::Type{<:PSIP.HydroTechnology{PSY.HydroPumpTurbine}}) = (CyclicalStorageDispatch, LinkedStorageDispatch)
_supported_operation_formulations(::Type{<:PSIP.HydroTechnology{PSY.HydroTurbine}}) = (ReservoirDispatch, LinkedReservoirDispatch)

# The level of a linked formulation is relative to the start of its representative period
get_variable_lower_bound(::StateOfChargeVariable, ::PSIP.HydroTechnology, ::Union{LinkedStorageDispatch, LinkedReservoirDispatch}) = nothing

_turbine_capacity(::Type{<:PSIP.HydroTechnology{PSY.HydroPumpTurbine}}) = CumulativePowerCapacity()
_turbine_capacity(::Type{<:PSIP.HydroTechnology{PSY.HydroTurbine}}) = CumulativeCapacity()

get_expression_multiplier(::EnergyBalance, ::ActiveOutPowerVariable, ::PSIP.HydroTechnology{PSY.HydroPumpTurbine}, ::OperationsTechnologyFormulation) = 1.0
get_expression_multiplier(::EnergyBalance, ::ActiveInPowerVariable, ::PSIP.HydroTechnology{PSY.HydroPumpTurbine}, ::OperationsTechnologyFormulation) = -1.0
get_expression_multiplier(::WeightedEnergyGeneration, ::ActiveOutPowerVariable, ::PSIP.HydroTechnology{PSY.HydroPumpTurbine}, ::OperationsTechnologyFormulation) = 1.0
get_expression_multiplier(::WeightedEnergyGeneration, ::ActiveInPowerVariable, ::PSIP.HydroTechnology{PSY.HydroPumpTurbine}, ::OperationsTechnologyFormulation) = -1.0

get_cumulative_limits(d::PSIP.HydroTechnology{PSY.HydroPumpTurbine}, ::CumulativePowerCapacity) = PSIP.get_capacity_limits(d, u"NU")

get_limit_coefficient(::OutputActivePowerVariableLimitsConstraint, d::PSIP.HydroTechnology{PSY.HydroPumpTurbine}, ::InvestmentTechnologyFormulation) = get_availability(d)
get_limit_coefficient(::InputActivePowerVariableLimitsConstraint, d::PSIP.HydroTechnology{PSY.HydroPumpTurbine}, ::InvestmentTechnologyFormulation) = get_availability(d) * PSIP.get_pump_capacity_ratio(d)
get_limit_coefficient(::InputActivePowerVariableLimitsConstraint, d::PSIP.HydroTechnology{PSY.HydroPumpTurbine}, ::ContinuousAsymmetricInvestment) = get_availability(d)
#! format: on

check_hydro_capital_cost(d::PSIP.HydroTechnology) =
    check_hydro_capital_cost(d, PSIP.get_capital_costs(d))
check_hydro_capital_cost(::PSIP.HydroTechnology, ::PSIP.CapitalCost) = nothing

function check_hydro_capital_cost(d::PSIP.HydroTechnology, ::PSIP.StorageCapitalCost)
    throw(
        IS.DataFormatError(
            "Technology $(PSIP.get_name(d)) needs a CapitalCost, not a StorageCapitalCost",
        ),
    )
end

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
    S <: Union{BasicDispatchWithBudget, ReservoirDispatch, LinkedReservoirDispatch},
    X <: TechnologyModel,
} where {D <: PSIP.HydroTechnology{<:Union{PSY.HydroDispatch, PSY.HydroTurbine}}}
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

    for (d, model) in zip(devices, tech_model_vector)
        name = PSIP.get_name(d)
        inv_model = string(get_investment_formulation(model))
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
    device_names = PSIP.get_name.(devices)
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

    for (d, model) in zip(devices, tech_model_vector)
        name = PSIP.get_name(d)
        inv_model = string(get_investment_formulation(model))
        capacity = _supply_capacity_by_time_step(container, D, inv_model, name)
        for op_ix in operational_indexes
            time_slices = consecutive_slices[op_ix]
            budget_ts = retrieve_ops_time_series(d, op_ix, time_mapping, "ops_hydro_budget")
            budget_vals = TimeSeries.values(IS.get_data(budget_ts))
            con_budget[name, op_ix] = JuMP.@constraint(
                get_jump_model(container),
                sum(active_power[name, t] for t in time_slices) <= sum(
                    budget_vals[ix] * capacity[t] for (ix, t) in enumerate(time_slices)
                )
            )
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
    V <: Union{ContinuousInvestment, ContinuousAsymmetricInvestment},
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
        for t in time_steps
            expression[name, t] = JuMP.@expression(
                get_jump_model(container),
                init_cap + sum(
                    additions[name, p] for p in _in_service_periods(time_mapping, d, t)
                )
            )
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
    V <: Union{ContinuousInvestment, ContinuousAsymmetricInvestment},
} where {D <: PSIP.HydroTechnology{<:Union{PSY.HydroPumpTurbine, PSY.HydroTurbine}}}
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
        for t in time_steps
            expression[name, t] = JuMP.@expression(
                get_jump_model(container),
                init_cap + sum(
                    additions[name, p] for p in _in_service_periods(time_mapping, d, t)
                )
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
    T <: Union{
        OutputActivePowerVariableLimitsConstraint,
        InputActivePowerVariableLimitsConstraint,
    },
    U <: Vector{D},
    V <: Union{ActiveOutPowerVariable, ActiveInPowerVariable},
    S <: Union{CyclicalStorageDispatch, LinkedStorageDispatch},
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
        investment = get_investment_formulation(tech_model_vector[ix])
        installed_cap = get_expression(
            container,
            _power_limit_capacity(T(), investment()),
            D,
            string(investment),
        )
        coefficient = get_limit_coefficient(T(), d, investment())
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
    S <: Union{CyclicalStorageDispatch, ReservoirDispatch},
    X <: TechnologyModel,
} where {D <: PSIP.HydroTechnology{<:Union{PSY.HydroPumpTurbine, PSY.HydroTurbine}}}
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
    S <: Union{CyclicalStorageDispatch, LinkedStorageDispatch},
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
                con_soc[name, t] = JuMP.@constraint(
                    get_jump_model(container),
                    reservoir[name, t] ==
                    _previous_state(reservoir, name, time_mapping, op_ix, t, S()) +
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
} where {D <: PSIP.HydroTechnology{<:Union{PSY.HydroPumpTurbine, PSY.HydroTurbine}}}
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
    cumulative_power = get_expression(container, _turbine_capacity(D), D, tech_model)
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
} where {D <: PSIP.HydroTechnology{<:Union{PSY.HydroPumpTurbine, PSY.HydroTurbine}}}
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
    cumulative_power = get_expression(container, _turbine_capacity(D), D, tech_model)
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

function get_capital_cost_data(
    d::PSIP.HydroTechnology,
    ::Union{BuildCapacity, BuildPowerCapacity},
    ::InvestmentTechnologyFormulation,
)
    costs = PSIP.get_capital_costs(d)
    return get_power_capital_cost(d, costs), PSIP.get_interconnection_cost(costs, u"NU")
end

function get_capital_cost_data(
    d::PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    ::BuildPowerCapacity,
    ::InvestmentTechnologyFormulation,
)
    costs = PSIP.get_capital_costs(d)
    return _hydro_discharge_capital_cost(costs), PSIP.get_interconnection_cost(costs, u"NU")
end

function get_capital_cost_data(
    d::PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    ::BuildChargeCapacity,
    ::ContinuousAsymmetricInvestment,
)
    return _hydro_charge_capital_cost(PSIP.get_capital_costs(d)), 0.0
end

function get_capital_cost_data(
    d::PSIP.HydroTechnology,
    ::BuildEnergyCapacity,
    ::InvestmentTechnologyFormulation,
)
    return get_hydro_energy_capital_cost(PSIP.get_capital_costs(d)), 0.0
end

get_power_capital_cost(::PSIP.HydroTechnology, costs::PSIP.CapitalCost) =
    PSIP.get_capital_cost(costs, u"NU")

get_hydro_energy_capital_cost(::PSIP.CapitalCost) = PSY.LinearCurve(0.0)
get_hydro_energy_capital_cost(costs::PSIP.StorageCapitalCost) =
    PSIP.get_energy_capital_cost(costs, u"NU")

_hydro_discharge_capital_cost(costs::PSIP.CapitalCost) = PSIP.get_capital_cost(costs, u"NU")
_hydro_discharge_capital_cost(costs::PSIP.StorageCapitalCost) =
    PSIP.get_discharge_capital_cost(costs, u"NU")
_hydro_charge_capital_cost(::PSIP.CapitalCost) = PSY.LinearCurve(0.0)
_hydro_charge_capital_cost(costs::PSIP.StorageCapitalCost) =
    PSIP.get_charge_capital_cost(costs, u"NU")

function add_capital_cost!(
    container::OptimizationContainer,
    ::U,
    devices::Vector{T},
    ::V,
    tech_model::String,
) where {
    T <: PSIP.HydroTechnology{<:Union{PSY.HydroPumpTurbine, PSY.HydroTurbine}},
    U <: Union{BuildPowerCapacity, BuildEnergyCapacity, BuildChargeCapacity},
    V <: InvestmentTechnologyFormulation,
}
    curves = [
        _capital_cost_curves!(
            container,
            U(),
            d,
            first(get_capital_cost_data(d, U(), V())),
            tech_model,
        ) for d in devices
    ]
    _add_capital_cost_block_containers!(container, U(), devices, curves, tech_model)
    for (d, curve) in zip(devices, curves)
        _, interconnection_cost = get_capital_cost_data(d, U(), V())
        _add_cost_to_objective!(
            container,
            U(),
            d,
            curve,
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
        _operation_cost_curves(
            container,
            technology,
            T(),
            PSY.get_variable_operation_cost(om_cost),
        ),
        U(),
        tech_model,
    )
    return
end

function objective_function!(
    container::OptimizationContainer,
    devices::Vector{T},
    formulation::S,
) where {
    T <: PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    S <: Union{CyclicalStorageDispatch, LinkedStorageDispatch},
}
    add_variable_cost!(container, ActiveOutPowerVariable(), devices, formulation, string(S))
    return
end

# Under symmetric investment the pump is the pump capacity ratio times the turbine, so its
# capital cost (USD per MW of pump) is charged on the turbine build
function add_pump_capital_cost!(
    container::OptimizationContainer,
    devices::Vector{T},
    ::V,
    tech_model::String,
) where {
    T <: PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    V <: InvestmentTechnologyFormulation,
}
    curves = [
        _capital_cost_curves!(
            container,
            BuildPowerCapacity(),
            d,
            _hydro_charge_capital_cost(PSIP.get_capital_costs(d)),
            tech_model,
        ) for d in devices
    ]
    meta = _segment_meta(tech_model, BuildChargeCapacity)
    _add_capital_cost_block_containers!(
        container,
        BuildPowerCapacity(),
        devices,
        curves,
        tech_model;
        meta=meta,
    )
    for (d, curve) in zip(devices, curves)
        _add_pump_capital_cost!(container, d, curve, V(), tech_model, meta)
    end
    return
end

_add_pump_capital_cost!(
    container::OptimizationContainer,
    d::PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    curves::Vector{<:PSY.LinearCurve},
    formulation::InvestmentTechnologyFormulation,
    tech_model::String,
    ::String,
) = _add_cost_to_objective!(
    container,
    BuildPowerCapacity(),
    d,
    curves,
    formulation,
    tech_model;
    capacity_ratio=PSIP.get_pump_capacity_ratio(d),
)

_add_pump_capital_cost!(
    container::OptimizationContainer,
    d::PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    curves::Vector{<:IS.ValueCurve},
    formulation::InvestmentTechnologyFormulation,
    tech_model::String,
    meta::String,
) = _add_cost_to_objective!(
    container,
    BuildPowerCapacity(),
    d,
    curves,
    formulation,
    tech_model;
    capacity_ratio=PSIP.get_pump_capacity_ratio(d),
    meta=meta,
)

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
    add_pump_capital_cost!(container, devices, formulation, tech_model)
    add_fixed_om_cost!(
        container,
        CumulativePowerCapacity(),
        devices,
        formulation,
        tech_model,
    )
    return
end

function objective_function!(
    container::OptimizationContainer,
    devices::Vector{T},
    formulation::S,
) where {
    T <: PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    S <: ContinuousAsymmetricInvestment,
}
    tech_model = string(S)
    add_capital_cost!(container, BuildEnergyCapacity(), devices, formulation, tech_model)
    add_capital_cost!(container, BuildPowerCapacity(), devices, formulation, tech_model)
    add_capital_cost!(container, BuildChargeCapacity(), devices, formulation, tech_model)
    add_fixed_om_cost!(
        container,
        CumulativePowerCapacity(),
        devices,
        formulation,
        tech_model,
    )
    return
end

# Inflow ("ops_hydro_inflow") is turbine output per hour per MW of turbine capacity
function add_constraints!(
    container::OptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: EnergyBalanceConstraint,
    U <: Vector{D},
    V <: StateOfChargeVariable,
    S <: Union{ReservoirDispatch, LinkedReservoirDispatch},
    X <: TechnologyModel,
} where {D <: PSIP.HydroTechnology{PSY.HydroTurbine}}
    time_mapping = IOM.get_time_mapping(container)
    tech_model = string(S)
    con = add_constraints_container!(
        container,
        T(),
        D,
        PSIP.get_name.(devices),
        get_time_steps(time_mapping),
        meta=tech_model,
    )
    turbine = get_variable(container, ActivePowerVariable(), D, tech_model)
    spill = get_variable(container, WaterSpillageVariable(), D, tech_model)
    reservoir = get_variable(container, V(), D, tech_model)
    consecutive_slices = get_consecutive_slices(time_mapping)
    jump_model = get_jump_model(container)

    for (d, model) in zip(devices, tech_model_vector)
        name = PSIP.get_name(d)
        inv_model = string(get_investment_formulation(model))
        capacity = _supply_capacity_by_time_step(container, D, inv_model, name)
        for op_ix in get_all_indexes(time_mapping)
            hours = get_time_step_length(time_mapping, op_ix)
            inflow_ts = retrieve_ops_time_series(d, op_ix, time_mapping, "ops_hydro_inflow")
            inflow = TimeSeries.values(IS.get_data(inflow_ts))
            for (ix, t) in enumerate(consecutive_slices[op_ix])
                con[name, t] = JuMP.@constraint(
                    jump_model,
                    reservoir[name, t] ==
                    _previous_state(reservoir, name, time_mapping, op_ix, t, S()) +
                    hours * (inflow[ix] * capacity[t] - turbine[name, t] - spill[name, t])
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
    T <: HydroMinimumOutflowConstraint,
    U <: Vector{D},
    V <: ActivePowerVariable,
    S <: Union{ReservoirDispatch, LinkedReservoirDispatch},
    X <: TechnologyModel,
} where {D <: PSIP.HydroTechnology{PSY.HydroTurbine}}
    limited = [
        (d, model) for (d, model) in zip(devices, tech_model_vector) if
        PSIP.get_min_outflow_fraction(d) > 0.0
    ]
    isempty(limited) && return
    time_steps = get_time_steps(IOM.get_time_mapping(container))
    tech_model = string(S)
    con = add_constraints_container!(
        container,
        T(),
        D,
        [PSIP.get_name(d) for (d, _) in limited],
        time_steps,
        meta=tech_model,
    )
    turbine = get_variable(container, V(), D, tech_model)
    spill = get_variable(container, WaterSpillageVariable(), D, tech_model)

    for (d, model) in limited
        name = PSIP.get_name(d)
        inv_model = string(get_investment_formulation(model))
        capacity = _supply_capacity_by_time_step(container, D, inv_model, name)
        min_outflow = PSIP.get_min_outflow_fraction(d)
        for t in time_steps
            con[name, t] = JuMP.@constraint(
                get_jump_model(container),
                turbine[name, t] + spill[name, t] >= min_outflow * capacity[t]
            )
        end
    end
    return
end

# Ramp limits are fractions of capacity per hour
function add_constraints!(
    container::OptimizationContainer,
    ::T,
    ::V,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: RampRateConstraint,
    U <: Vector{D},
    V <: ActivePowerVariable,
    S <: Union{ReservoirDispatch, LinkedReservoirDispatch},
    X <: TechnologyModel,
} where {D <: PSIP.HydroTechnology{PSY.HydroTurbine}}
    time_mapping = IOM.get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)
    names = PSIP.get_name.(devices)
    con_up = add_constraints_container!(
        container,
        T(),
        D,
        names,
        time_steps,
        meta="$(tech_model)_up",
    )
    con_dn = add_constraints_container!(
        container,
        T(),
        D,
        names,
        time_steps,
        meta="$(tech_model)_dn",
    )
    turbine = get_variable(container, V(), D, tech_model)
    consecutive_slices = get_consecutive_slices(time_mapping)
    jump_model = get_jump_model(container)

    for (d, model) in zip(devices, tech_model_vector)
        name = PSIP.get_name(d)
        inv_model = string(get_investment_formulation(model))
        capacity = _supply_capacity_by_time_step(container, D, inv_model, name)
        ramp_limits = PSIP.get_ramp_limits(d, u"hr^-1")
        for op_ix in get_all_indexes(time_mapping)
            hours = get_time_step_length(time_mapping, op_ix)
            ramp_up = min(1.0, ramp_limits.up * hours)
            ramp_down = min(1.0, ramp_limits.down * hours)
            for t in consecutive_slices[op_ix]
                change =
                    turbine[name, t] -
                    turbine[name, get_previous_time_step(time_mapping, op_ix, t)]
                con_up[name, t] =
                    JuMP.@constraint(jump_model, change <= ramp_up * capacity[t])
                con_dn[name, t] =
                    JuMP.@constraint(jump_model, -change <= ramp_down * capacity[t])
            end
        end
    end
    return
end

function add_capital_cost!(
    container::OptimizationContainer,
    ::U,
    devices::Vector{T},
    ::V,
    tech_model::String,
) where {
    T <: PSIP.HydroTechnology{PSY.HydroTurbine},
    U <: BuildCapacity,
    V <: InvestmentTechnologyFormulation,
}
    curves = [
        _capital_cost_curves!(
            container,
            U(),
            d,
            first(get_capital_cost_data(d, U(), V())),
            tech_model,
        ) for d in devices
    ]
    _add_capital_cost_block_containers!(container, U(), devices, curves, tech_model)
    for (d, curve) in zip(devices, curves)
        _, interconnection_cost = get_capital_cost_data(d, U(), V())
        _add_cost_to_objective!(
            container,
            U(),
            d,
            curve,
            V(),
            tech_model;
            interconnection_cost=interconnection_cost,
        )
    end
    return
end

function objective_function!(
    container::OptimizationContainer,
    devices::Vector{T},
    formulation::S,
) where {T <: PSIP.HydroTechnology{PSY.HydroTurbine}, S <: InvestmentTechnologyFormulation}
    tech_model = string(S)
    add_capital_cost!(container, BuildCapacity(), devices, formulation, tech_model)
    add_capital_cost!(container, BuildEnergyCapacity(), devices, formulation, tech_model)
    add_fixed_om_cost!(container, CumulativeCapacity(), devices, formulation, tech_model)
    return
end

# Spillage cost (USD/MWh) is kept in the VariableOMCost expression
function objective_function!(
    container::OptimizationContainer,
    devices::Vector{T},
    formulation::S,
) where {
    T <: PSIP.HydroTechnology{PSY.HydroTurbine},
    S <: Union{ReservoirDispatch, LinkedReservoirDispatch},
}
    tech_model = string(S)
    add_variable_cost!(container, ActivePowerVariable(), devices, formulation, tech_model)
    for d in devices
        reservoir_costs = PSIP.get_reservoir_costs(d, u"NU")
        spillage_cost = PSY.get_spillage_cost(reservoir_costs)
        iszero(spillage_cost) && continue
        _add_linearcurve_cost!(
            container,
            WaterSpillageVariable(),
            VariableOMCost(),
            d,
            reservoir_costs,
            spillage_cost,
            tech_model,
        )
    end
    return
end
