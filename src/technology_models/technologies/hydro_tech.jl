#! format: off
_supported_investment_formulations(::Type{<:PSIP.HydroTechnology}) = (ContinuousInvestment,)
_supported_operation_formulations(::Type{<:PSIP.HydroTechnology}) = ()
_supported_operation_formulations(::Type{<:PSIP.HydroTechnology{PSY.HydroDispatch}}) = (BasicDispatch, BasicDispatchWithBudget, FixedOutput)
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
