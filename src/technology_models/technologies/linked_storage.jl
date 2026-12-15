# Linked storage (Kotzur et al. 2018)

_previous_state(state, name, time_mapping, op_ix, t, ::OperationsTechnologyFormulation) =
    state[name, get_previous_time_step(time_mapping, op_ix, t)]

function _previous_state(
    state,
    name,
    time_mapping,
    op_ix,
    t,
    ::Union{LinkedStorageDispatch, LinkedReservoirDispatch},
)
    t == first(get_consecutive_slices(time_mapping)[op_ix]) && return 0.0
    return state[name, t - 1]
end

_level_limits(d::PSIP.StorageTechnology) = PSIP.get_storage_level_limits(d)
_level_limits(d::PSIP.HydroTechnology) = PSIP.get_reservoir_level_limits(d)

_set_swing_bound!(variable, ::IntraPeriodMaxStateOfChargeVariable) =
    JuMP.set_lower_bound(variable, 0.0)
_set_swing_bound!(variable, ::IntraPeriodMinStateOfChargeVariable) =
    JuMP.set_upper_bound(variable, 0.0)

function add_variable!(
    container::OptimizationContainer,
    variable_type::T,
    devices::U,
    formulation::S,
) where {
    T <: InterPeriodStateOfChargeVariable,
    U <: Vector{D},
    S <: Union{LinkedStorageDispatch, LinkedReservoirDispatch},
} where {D <: PSIP.Technology}
    time_mapping = IOM.get_time_mapping(container)
    periods = get_investment_time_steps(time_mapping)
    for period in periods
        isempty(get_investment_map_to_operational_slices(time_mapping)[period]) && continue
        isempty(get_period_sequence(time_mapping, period)) && throw(
            IS.ConflictingInputsError(
                "$S needs a period sequence for investment period " *
                "$(get_investment_time_stamps(time_mapping)[period]); set " *
                "`period_sequences` in OperationalRepresentativeDays",
            ),
        )
    end
    positions = 1:get_period_sequence_offset(time_mapping, length(periods) + 1)
    variable = add_variable_container!(
        container,
        variable_type,
        D,
        PSIP.get_name.(devices),
        positions,
        meta=string(S),
    )
    for d in devices, n in positions
        name = PSIP.get_name(d)
        variable[name, n] = JuMP.@variable(
            get_jump_model(container),
            base_name = "$(T)_$(D)_{$(name), $(n)}",
            lower_bound = 0.0,
        )
    end
    return
end

function add_variable!(
    container::OptimizationContainer,
    variable_type::T,
    devices::U,
    formulation::S,
) where {
    T <: Union{IntraPeriodMaxStateOfChargeVariable, IntraPeriodMinStateOfChargeVariable},
    U <: Vector{D},
    S <: Union{LinkedStorageDispatch, LinkedReservoirDispatch},
} where {D <: PSIP.Technology}
    indexes = get_all_indexes(IOM.get_time_mapping(container))
    variable = add_variable_container!(
        container,
        variable_type,
        D,
        PSIP.get_name.(devices),
        indexes,
        meta=string(S),
    )
    for d in devices, op_ix in indexes
        name = PSIP.get_name(d)
        variable[name, op_ix] = JuMP.@variable(
            get_jump_model(container),
            base_name = "$(T)_$(D)_{$(name), $(op_ix)}"
        )
        _set_swing_bound!(variable[name, op_ix], variable_type)
    end
    return
end

# Representative periods outside every sequence (feasibility periods) stay cyclic, and their
# level range must fit within the level limits.
function add_constraints!(
    container::OptimizationContainer,
    ::T,
    devices::U,
    formulation::S,
    tech_model_vector::Vector{X},
) where {
    T <: InterPeriodStateOfChargeConstraint,
    U <: Vector{D},
    S <: Union{LinkedStorageDispatch, LinkedReservoirDispatch},
    X <: TechnologyModel,
} where {D <: PSIP.Technology}
    time_mapping = IOM.get_time_mapping(container)
    tech_model = string(S)
    names = PSIP.get_name.(devices)
    jump_model = get_jump_model(container)
    consecutive_slices = get_consecutive_slices(time_mapping)
    inverse_invest_mapping = get_inverse_invest_mapping(time_mapping)
    periods = get_investment_time_steps(time_mapping)

    level = get_variable(container, StateOfChargeVariable(), D, tech_model)
    inter = get_variable(container, InterPeriodStateOfChargeVariable(), D, tech_model)
    level_max =
        get_variable(container, IntraPeriodMaxStateOfChargeVariable(), D, tech_model)
    level_min =
        get_variable(container, IntraPeriodMinStateOfChargeVariable(), D, tech_model)
    positions = axes(inter, 2)
    unlinked = setdiff(
        get_all_indexes(time_mapping),
        reduce(vcat, (get_period_sequence(time_mapping, p) for p in periods); init=Int[]),
    )
    runs = Dict(p => get_period_sequence_runs(time_mapping, p) for p in periods)
    offsets = Dict(p => get_period_sequence_offset(time_mapping, p) for p in periods)
    long_runs = [
        offsets[p] + n for p in periods for
        (n, (_, count)) in enumerate(runs[p]) if count > 1
    ]

    con_max = add_constraints_container!(
        container,
        T(),
        D,
        names,
        get_time_steps(time_mapping),
        meta="$(tech_model)_max",
    )
    con_min = add_constraints_container!(
        container,
        T(),
        D,
        names,
        get_time_steps(time_mapping),
        meta="$(tech_model)_min",
    )
    con_link = add_constraints_container!(
        container,
        T(),
        D,
        names,
        positions,
        meta="$(tech_model)_link",
    )
    con_lb = add_constraints_container!(
        container,
        T(),
        D,
        names,
        positions,
        meta="$(tech_model)_lb",
    )
    con_ub = add_constraints_container!(
        container,
        T(),
        D,
        names,
        positions,
        meta="$(tech_model)_ub",
    )
    con_lb_end = add_constraints_container!(
        container,
        T(),
        D,
        names,
        long_runs,
        meta="$(tech_model)_lb_end",
    )
    con_ub_end = add_constraints_container!(
        container,
        T(),
        D,
        names,
        long_runs,
        meta="$(tech_model)_ub_end",
    )
    con_cycle = add_constraints_container!(
        container,
        T(),
        D,
        names,
        unlinked,
        meta="$(tech_model)_cycle",
    )
    con_range = add_constraints_container!(
        container,
        T(),
        D,
        names,
        unlinked,
        meta="$(tech_model)_range",
    )

    for (d, model) in zip(devices, tech_model_vector)
        name = PSIP.get_name(d)
        inv_model = string(get_investment_formulation(model))
        capacity = get_expression(container, CumulativeEnergyCapacity(), D, inv_model)
        limits = _level_limits(d)
        for op_ix in get_all_indexes(time_mapping), t in consecutive_slices[op_ix]
            con_max[name, t] =
                JuMP.@constraint(jump_model, level_max[name, op_ix] >= level[name, t])
            con_min[name, t] =
                JuMP.@constraint(jump_model, level_min[name, op_ix] <= level[name, t])
        end
        for period in periods, (n, (op_ix, count)) in enumerate(runs[period])
            k = offsets[period] + n
            next = offsets[period] + mod1(n + 1, length(runs[period]))
            change = level[name, last(consecutive_slices[op_ix])]
            con_link[name, k] = JuMP.@constraint(
                jump_model,
                inter[name, next] == inter[name, k] + count * change
            )
            con_lb[name, k] = JuMP.@constraint(
                jump_model,
                inter[name, k] + level_min[name, op_ix] >=
                limits.min * capacity[name, period]
            )
            con_ub[name, k] = JuMP.@constraint(
                jump_model,
                inter[name, k] + level_max[name, op_ix] <=
                limits.max * capacity[name, period]
            )
            count > 1 || continue
            con_lb_end[name, k] = JuMP.@constraint(
                jump_model,
                inter[name, k] + (count - 1) * change + level_min[name, op_ix] >=
                limits.min * capacity[name, period]
            )
            con_ub_end[name, k] = JuMP.@constraint(
                jump_model,
                inter[name, k] + (count - 1) * change + level_max[name, op_ix] <=
                limits.max * capacity[name, period]
            )
        end
        for op_ix in unlinked
            period = inverse_invest_mapping[op_ix]
            con_cycle[name, op_ix] = JuMP.@constraint(
                jump_model,
                level[name, last(consecutive_slices[op_ix])] == 0.0
            )
            con_range[name, op_ix] = JuMP.@constraint(
                jump_model,
                level_max[name, op_ix] - level_min[name, op_ix] <=
                (limits.max - limits.min) * capacity[name, period]
            )
        end
    end
    return
end
