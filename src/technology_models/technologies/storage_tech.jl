#! format: off

_supported_investment_formulations(::Type{<:PSIP.StorageTechnology}) = (ContinuousInvestment, IntegerInvestment, ContinuousAsymmetricInvestment, IntegerAsymmetricInvestment)

get_variable_lower_bound(::VariableType, d::PSIP.StorageTechnology, ::AbstractTechnologyFormulation) = 0.0
get_variable_upper_bound(::VariableType, d::PSIP.StorageTechnology, ::AbstractTechnologyFormulation) = nothing
# The level of a linked formulation is relative to the start of its representative period
get_variable_lower_bound(::StateOfChargeVariable, d::PSIP.StorageTechnology, ::LinkedStorageDispatch) = nothing

get_variable_multiplier(::ActiveInPowerVariable, ::Type{<:PSIP.StorageTechnology}) = 1.0
get_variable_multiplier(::ActiveOutPowerVariable, ::Type{<:PSIP.StorageTechnology}) = 1.0
# Capacity added by one unit of the build variables
get_variable_multiplier(::BuildPowerCapacity, d::PSIP.StorageTechnology, ::Union{IntegerInvestment, IntegerAsymmetricInvestment}) = PSIP.get_unit_size_discharge(d, u"NU")
get_variable_multiplier(::BuildEnergyCapacity, d::PSIP.StorageTechnology, ::Union{IntegerInvestment, IntegerAsymmetricInvestment}) = PSIP.get_unit_size_energy(d, u"NU")
get_variable_multiplier(::BuildChargeCapacity, d::PSIP.StorageTechnology, ::IntegerAsymmetricInvestment) = something(PSIP.get_unit_size_charge(d, u"NU"), 0.0)

get_expression_multiplier(::EnergyBalance, ::ActiveOutPowerVariable, ::PSIP.StorageTechnology, ::OperationsTechnologyFormulation) = 1.0
get_expression_multiplier(::EnergyBalance, ::ActiveInPowerVariable, ::PSIP.StorageTechnology, ::OperationsTechnologyFormulation) = -1.0
get_expression_multiplier(::WeightedEnergyGeneration, ::ActiveOutPowerVariable, ::PSIP.StorageTechnology, ::OperationsTechnologyFormulation) = 1.0
get_expression_multiplier(::WeightedEnergyGeneration, ::ActiveInPowerVariable, ::PSIP.StorageTechnology, ::OperationsTechnologyFormulation) = -1.0

get_cumulative_limits(d::PSIP.StorageTechnology, ::CumulativePowerCapacity) = PSIP.get_capacity_limits_discharge(d, u"NU")
get_cumulative_limits(d::PSIP.StorageTechnology, ::CumulativeEnergyCapacity) = PSIP.get_capacity_limits_energy(d, u"NU")
get_cumulative_limits(d::PSIP.StorageTechnology, ::CumulativeChargeCapacity) = PSIP.get_capacity_limits_charge(d, u"NU")

_build_variable(::PowerCapacityAdditions) = BuildPowerCapacity()
_build_variable(::ChargeCapacityAdditions) = BuildChargeCapacity()
_capacity_additions(::CumulativePowerCapacity) = PowerCapacityAdditions()
_capacity_additions(::CumulativeChargeCapacity) = ChargeCapacityAdditions()
_existing_capacity(p::PSIP.Portfolio, d::PSIP.StorageTechnology, ::CumulativePowerCapacity) = PSIP.get_existing_capacity_mw(p, d)
_existing_capacity(p::PSIP.Portfolio, d::Union{PSIP.StorageTechnology, PSIP.HydroTechnology{PSY.HydroPumpTurbine}}, ::CumulativeChargeCapacity) = PSIP.get_existing_charge_capacity_mw(p, d)

# Capacity that limits charging and discharging
_power_limit_capacity(::Union{OutputActivePowerVariableLimitsConstraint, InputActivePowerVariableLimitsConstraint}, ::InvestmentTechnologyFormulation) = CumulativePowerCapacity()
_power_limit_capacity(::InputActivePowerVariableLimitsConstraint, ::Union{ContinuousAsymmetricInvestment, IntegerAsymmetricInvestment}) = CumulativeChargeCapacity()

#! format: on

function get_default_attributes(
    ::Type{U},
    ::Type{V},
    ::Type{W},
    ::Type{X},
) where {
    U <: PSIP.StorageTechnology,
    V <: InvestmentTechnologyFormulation,
    W <: OperationsTechnologyFormulation,
    X <: FeasibilityTechnologyFormulation,
}
    return Dict{String, Any}()
end

################## Expressions ###################

function add_expression!(
    container::OptimizationContainer,
    expression_type::T,
    devices::U,
    formulation::V,
) where {
    T <: Union{PowerCapacityAdditions, ChargeCapacityAdditions},
    U <: Vector{D},
    V <: InvestmentTechnologyFormulation,
} where {D <: Union{PSIP.StorageTechnology, PSIP.HydroTechnology{PSY.HydroPumpTurbine}}}
    IS.@assert_op length(devices) > 0
    time_mapping = IOM.get_time_mapping(container)
    time_steps = get_investment_time_steps(time_mapping)
    tech_model = string(V)

    var = get_variable(container, _build_variable(T()), D, tech_model)

    expression = add_expression_container!(
        container,
        expression_type,
        D,
        get_variable_names(devices),
        time_steps,
        meta=tech_model,
    )

    for d in devices
        unit_size = get_unit_size(_build_variable(T()), d, V())
        for name in get_variable_names(d), t in time_steps
            expression[name, t] =
                JuMP.@expression(get_jump_model(container), unit_size * var[name, t])
        end
    end

    return
end

function add_expression!(
    container::OptimizationContainer,
    expression_type::T,
    devices::U,
    formulation::V,
) where {
    T <: EnergyCapacityAdditions,
    U <: Vector{D},
    V <: InvestmentTechnologyFormulation,
} where {
    D <: Union{
        PSIP.StorageTechnology,
        PSIP.HydroTechnology{<:Union{PSY.HydroPumpTurbine, PSY.HydroTurbine}},
    },
}
    IS.@assert_op length(devices) > 0
    time_mapping = IOM.get_time_mapping(container)
    time_steps = get_investment_time_steps(time_mapping)
    tech_model = string(V)

    var = get_variable(container, BuildEnergyCapacity(), D, tech_model)

    expression = add_expression_container!(
        container,
        expression_type,
        D,
        get_variable_names(devices),
        time_steps,
        meta=tech_model,
    )

    for d in devices
        unit_size = get_unit_size(BuildEnergyCapacity(), d, V())
        for name in get_variable_names(d), t in time_steps
            expression[name, t] =
                JuMP.@expression(get_jump_model(container), unit_size * var[name, t])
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
    T <: Union{CumulativePowerCapacity, CumulativeChargeCapacity},
    U <: Vector{D},
    V <: InvestmentTechnologyFormulation,
} where {D <: Union{PSIP.StorageTechnology, PSIP.HydroTechnology{PSY.HydroPumpTurbine}}}
    IS.@assert_op length(devices) > 0
    time_mapping = IOM.get_time_mapping(container)
    time_steps = get_investment_time_steps(time_mapping)
    tech_model = string(V)

    additions = get_expression(container, _capacity_additions(T()), D, tech_model)

    expression = add_expression_container!(
        container,
        expression_type,
        D,
        [PSIP.get_name(d) for d in devices],
        time_steps,
        meta=tech_model,
    )

    for d in devices
        name = PSIP.get_name(d)
        init_cap = _existing_capacity(portfolio, d, T())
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
    V <: InvestmentTechnologyFormulation,
} where {D <: PSIP.StorageTechnology}
    IS.@assert_op length(devices) > 0
    time_mapping = IOM.get_time_mapping(container)
    time_steps = get_investment_time_steps(time_mapping)
    tech_model = string(V)

    additions = get_expression(container, EnergyCapacityAdditions(), D, tech_model)

    expression = add_expression_container!(
        container,
        expression_type,
        D,
        [PSIP.get_name(d) for d in devices],
        time_steps,
        meta=tech_model,
    )

    for d in devices
        name = PSIP.get_name(d)
        init_cap = PSIP.get_existing_capacity_mwh(portfolio, d)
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

# Weighted (representative-day) net-discharge energy (out - in) per operational index,
# created for every storage and co-located technology whether or not a requirement uses it
function add_expression!(
    container::OptimizationContainer,
    expression_type::T,
    devices::U,
    formulation::S,
) where {
    T <: WeightedEnergyGeneration,
    U <: Vector{D},
    S <: Union{OperationsStorageFormulation, OperationsColocatedFormulation},
} where {
    D <: Union{
        PSIP.StorageTechnology,
        PSIP.ColocatedSupplyStorageTechnology,
        PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    },
}
    IS.@assert_op length(devices) > 0
    time_mapping = IOM.get_time_mapping(container)
    operational_indexes = get_operational_indexes(time_mapping)
    consecutive_slices = get_consecutive_slices(time_mapping)
    tech_model = string(S)

    out_var = get_variable(container, ActiveOutPowerVariable(), D, tech_model)
    in_var = get_variable(container, ActiveInPowerVariable(), D, tech_model)

    expression = add_expression_container!(
        container,
        expression_type,
        D,
        [PSIP.get_name(d) for d in devices],
        operational_indexes,
        meta=tech_model,
    )

    for d in devices
        name = PSIP.get_name(d)
        out_mult = get_expression_multiplier(T(), ActiveOutPowerVariable(), d, S())
        in_mult = get_expression_multiplier(T(), ActiveInPowerVariable(), d, S())
        for op_ix in operational_indexes
            weight = get_time_step_weight(container, op_ix)
            expression[name, op_ix] = JuMP.@expression(
                get_jump_model(container),
                weight * sum(
                    out_mult * out_var[name, t] + in_mult * in_var[name, t] for
                    t in consecutive_slices[op_ix]
                )
            )
        end
    end

    return
end

function add_to_expression!(
    container::OptimizationContainer,
    expression_type::T,
    var::V,
    devices::U,
    formulation::S,
    transport_model::TransportModel{W},
) where {
    S <: Union{OperationsStorageFormulation, OperationsColocatedFormulation},
    T <: EnergyBalance,
    U <: Vector{D},
    V <: Union{ActiveOutPowerVariable, ActiveInPowerVariable},
    W <: SingleRegionBalanceModel,
} where {
    D <: Union{
        PSIP.StorageTechnology,
        PSIP.ColocatedSupplyStorageTechnology,
        PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    },
}
    IS.@assert_op length(devices) > 0
    time_mapping = IOM.get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)

    variable = get_variable(container, V(), D, tech_model)
    expression = get_expression(container, T(), PSIP.Portfolio)

    for d in devices, t in time_steps
        name = PSIP.get_name(d)
        add_proportional_to_jump_expression!(
            expression[SINGLE_REGION, t],
            variable[name, t],
            get_expression_multiplier(T(), V(), d, S()),
        )
    end

    return
end

function add_to_expression!(
    container::OptimizationContainer,
    expression_type::T,
    var::V,
    devices::U,
    formulation::S,
    transport_model::TransportModel{W},
) where {
    S <: Union{OperationsStorageFormulation, OperationsColocatedFormulation},
    T <: EnergyBalance,
    U <: Vector{D},
    V <: Union{ActiveOutPowerVariable, ActiveInPowerVariable},
    W <: AbstractNodalTransportAggregation,
} where {
    D <: Union{
        PSIP.StorageTechnology,
        PSIP.ColocatedSupplyStorageTechnology,
        PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    },
}
    IS.@assert_op length(devices) > 0
    time_mapping = IOM.get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)

    variable = get_variable(container, V(), D, tech_model)
    expression = get_expression(container, T(), PSIP.Portfolio)

    for d in devices, t in time_steps
        name = PSIP.get_name(d)
        region = PSY.get_name(only(PSIP.get_region(d)))
        add_proportional_to_jump_expression!(
            expression[region, t],
            variable[name, t],
            get_expression_multiplier(T(), V(), d, S()),
        )
    end

    return
end

function add_to_expression!(
    container::OptimizationContainer,
    expression_type::T,
    var::V,
    devices::U,
    formulation::S,
    transport_model::TransportModel{W},
) where {
    S <: Union{OperationsStorageFormulation, OperationsColocatedFormulation},
    T <: EnergyBalance,
    U <: Vector{D},
    V <: Union{ActiveOutPowerVariable, ActiveInPowerVariable},
    W <: MultiRegionBalanceModel,
} where {
    D <: Union{
        PSIP.StorageTechnology,
        PSIP.ColocatedSupplyStorageTechnology,
        PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    },
}
    IS.@assert_op length(devices) > 0
    time_mapping = IOM.get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    tech_model = string(S)

    variable = get_variable(container, V(), D, tech_model)
    expression = get_expression(container, T(), PSIP.Portfolio)

    for d in devices, t in time_steps
        name = PSIP.get_name(d)
        region = PSY.get_name(only(PSIP.get_region(d)))
        add_proportional_to_jump_expression!(
            expression[region, t],
            variable[name, t],
            get_expression_multiplier(T(), V(), d, S()),
        )
    end

    return
end

################### Constraints ##################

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
    S <: OperationsStorageFormulation,
    X <: TechnologyModel,
} where {D <: PSIP.StorageTechnology}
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
        investment = get_investment_formulation(tech_model_d)
        installed_cap = get_expression(
            container,
            _power_limit_capacity(T(), investment()),
            D,
            string(investment),
        )
        for op_ix in operational_indexes
            time_slices = consecutive_slices[op_ix]
            time_step_inv = inverse_invest_mapping[op_ix]
            for t in time_slices
                con_ub[name, t] = JuMP.@constraint(
                    get_jump_model(container),
                    active_power[name, t] <= installed_cap[name, time_step_inv]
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
    S <: OperationsStorageFormulation,
    X <: TechnologyModel,
} where {D <: PSIP.StorageTechnology}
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
        level_limits = PSIP.get_storage_level_limits(d)
        for op_ix in operational_indexes
            time_slices = consecutive_slices[op_ix]
            time_step_inv = inverse_invest_mapping[op_ix]
            for t in time_slices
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
    tech_model_vector::Vector{X},
) where {
    T <: EnergyBalanceConstraint,
    U <: Vector{D},
    V <: StateOfChargeVariable,
    S <: ChronologicalStorageDispatch,
    X <: TechnologyModel,
} where {D <: PSIP.StorageTechnology}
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

    charge = get_variable(container, ActiveInPowerVariable(), D, tech_model)
    discharge = get_variable(container, ActiveOutPowerVariable(), D, tech_model)
    storage_state = get_variable(container, V(), D, tech_model)

    investment_to_operational_ixs = get_investment_map_to_operational_slices(time_mapping)
    consecutive_slices = get_consecutive_slices(time_mapping)

    for (d, model) in zip(devices, tech_model_vector)
        name = PSIP.get_name(d)
        efficiency_in = PSIP.get_efficiency(d).in
        efficiency_out = PSIP.get_efficiency(d).out
        inv_model = string(get_investment_formulation(model))
        capacity = get_expression(container, CumulativeEnergyCapacity(), D, inv_model)
        # Each investment period starts at the minimum level.
        for stage in get_investment_time_steps(time_mapping)
            init_storage = PSIP.get_storage_level_limits(d).min * capacity[name, stage]
            stage_operational_indexes = investment_to_operational_ixs[stage]
            first_operational_index = first(stage_operational_indexes)
            for op_ix in stage_operational_indexes
                time_slices = consecutive_slices[op_ix]
                time_step_length = get_time_step_length(time_mapping, op_ix)
                for (ix, t) in enumerate(time_slices)
                    if first_operational_index == op_ix && ix == 1
                        con_soc[name, t] = JuMP.@constraint(
                            get_jump_model(container),
                            storage_state[name, t] ==
                            init_storage +
                            (
                                efficiency_in * charge[name, t] -
                                discharge[name, t] / efficiency_out
                            ) * time_step_length
                        )
                        # In Chronological Days, for each period/stage the state of charge is passed directly to the next representative day
                    else
                        con_soc[name, t] = JuMP.@constraint(
                            get_jump_model(container),
                            storage_state[name, t] ==
                            storage_state[name, t - 1] +
                            (
                                efficiency_in * charge[name, t] -
                                discharge[name, t] / efficiency_out
                            ) * time_step_length
                        )
                    end
                end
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
    ::Vector{<:TechnologyModel},
) where {
    T <: EnergyBalanceConstraint,
    U <: Vector{D},
    V <: StateOfChargeVariable,
    S <: Union{CyclicalStorageDispatch, LinkedStorageDispatch},
} where {D <: PSIP.StorageTechnology}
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

    charge = get_variable(container, ActiveInPowerVariable(), D, tech_model)
    discharge = get_variable(container, ActiveOutPowerVariable(), D, tech_model)
    storage_state = get_variable(container, V(), D, tech_model)

    operational_indexes = get_all_indexes(time_mapping)
    consecutive_slices = get_consecutive_slices(time_mapping)

    for d in devices
        name = PSIP.get_name(d)
        efficiency_in = PSIP.get_efficiency(d).in
        efficiency_out = PSIP.get_efficiency(d).out
        for op_ix in operational_indexes
            time_slices = consecutive_slices[op_ix]
            time_step_length = get_time_step_length(time_mapping, op_ix)
            for t in time_slices
                con_soc[name, t] = JuMP.@constraint(
                    get_jump_model(container),
                    storage_state[name, t] ==
                    _previous_state(storage_state, name, time_mapping, op_ix, t, S()) +
                    (
                        efficiency_in * charge[name, t] -
                        discharge[name, t] / efficiency_out
                    ) * time_step_length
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
} where {D <: PSIP.StorageTechnology}
    time_steps = get_investment_time_steps(IOM.get_time_mapping(container))
    tech_model = string(S)
    device_names = PSIP.get_name.(devices)
    constraints = add_constraints_container!(
        container,
        StorageDurationLowerBoundConstraint(),
        D,
        device_names,
        time_steps,
        meta=tech_model,
    )
    cumulative_power = get_expression(container, CumulativePowerCapacity(), D, tech_model)
    cumulative_energy = get_expression(container, CumulativeEnergyCapacity(), D, tech_model)

    for d in devices
        name = PSIP.get_name(d)
        minimum_duration = PSIP.get_duration_limits(d, u"hr").min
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
} where {D <: PSIP.StorageTechnology}
    time_steps = get_investment_time_steps(IOM.get_time_mapping(container))
    tech_model = string(S)
    device_names = PSIP.get_name.(devices)
    constraints = add_constraints_container!(
        container,
        StorageDurationUpperBoundConstraint(),
        D,
        device_names,
        time_steps,
        meta=tech_model,
    )
    cumulative_power = get_expression(container, CumulativePowerCapacity(), D, tech_model)
    cumulative_energy = get_expression(container, CumulativeEnergyCapacity(), D, tech_model)

    for d in devices
        name = PSIP.get_name(d)
        maximum_duration = PSIP.get_duration_limits(d, u"hr").max
        for t in time_steps
            constraints[name, t] = JuMP.@constraint(
                get_jump_model(container),
                cumulative_energy[name, t] <= maximum_duration * cumulative_power[name, t]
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
) where {
    T <: Union{
        CumulativePowerCapacityLimit,
        CumulativeEnergyCapacityLimit,
        CumulativeChargeCapacityLimit,
    },
    U <: Vector{D},
    V <: Union{CumulativePowerCapacity, CumulativeEnergyCapacity, CumulativeChargeCapacity},
    S <: InvestmentTechnologyFormulation,
} where {D <: Union{PSIP.StorageTechnology, PSIP.HydroTechnology{PSY.HydroPumpTurbine}}}
    time_mapping = IOM.get_time_mapping(container)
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

    for d in devices
        name = PSIP.get_name(d)
        limits = get_cumulative_limits(d, V())
        for t in time_steps
            con[name, t] = JuMP.@constraint(
                get_jump_model(container),
                limits.min <= installed_cap[name, t] <= limits.max
            )
        end
    end
    return
end

########################### Objective Function Calls#############################################

function objective_function!(
    container::OptimizationContainer,
    devices::Vector{T},
    formulation::S,
) where {T <: PSIP.StorageTechnology, S <: OperationsStorageFormulation}
    tech_model = string(S)
    add_variable_cost!(
        container,
        ActiveOutPowerVariable(),
        devices,
        formulation,
        tech_model,
    )
    add_variable_cost!(container, ActiveInPowerVariable(), devices, formulation, tech_model)
    return
end

function objective_function!(
    container::OptimizationContainer,
    devices::Vector{T},
    formulation::S,
) where {T <: PSIP.StorageTechnology, S <: InvestmentTechnologyFormulation}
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

function objective_function!(
    container::OptimizationContainer,
    devices::Vector{T},
    formulation::S,
) where {
    T <: PSIP.StorageTechnology,
    S <: Union{ContinuousAsymmetricInvestment, IntegerAsymmetricInvestment},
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
