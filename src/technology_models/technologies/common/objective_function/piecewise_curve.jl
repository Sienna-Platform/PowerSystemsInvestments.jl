# A piecewise variable cost describes one reference unit: each segment is its share of the
# curve's last breakpoint times the technology's capacity (committed under unit commitment).

const PiecewiseValueCurve =
    Union{PSY.PiecewisePointCurve, PSY.PiecewiseIncrementalCurve, PSY.PiecewiseAverageCurve}

_is_piecewise(::PSY.ProductionVariableCostCurve) = false
_is_piecewise(::PSY.ProductionVariableCostCurve{<:PiecewiseValueCurve}) = true

_incremental_curve(curve::PSY.PiecewiseIncrementalCurve) = curve
_incremental_curve(curve::Union{PSY.PiecewisePointCurve, PSY.PiecewiseAverageCurve}) =
    IS.IncrementalCurve(curve)

_segment_name(name::String, k::Int) = "$(name)__segment$(k)"
_segment_meta(formulation, ::Type{V}) where {V} = "$(formulation)_$(nameof(V))"

#! format: off
_variable_cost_curve(d::PSIP.GenerationTechnology, ::Union{ActivePowerVariable, ActiveOutPowerVariable}) = PSY.get_variable_operation_cost(get_supply_operation_costs(d))
_variable_cost_curve(d::PSIP.StorageTechnology, ::ActiveOutPowerVariable) = PSY.get_discharge_variable_cost(PSIP.get_operation_costs(d, u"NU"))
_variable_cost_curve(d::PSIP.StorageTechnology, ::ActiveInPowerVariable) = PSY.get_charge_variable_cost(PSIP.get_operation_costs(d, u"NU"))
_variable_cost_curve(d::PSIP.DemandSideTechnology, ::ActiveInPowerVariable) = PSY.get_variable_operation_cost(PSIP.get_operation_costs(d, u"NU"))

_limit_constraint(::ActiveOutPowerVariable) = OutputActivePowerVariableLimitsConstraint()
_limit_constraint(::ActiveInPowerVariable) = InputActivePowerVariableLimitsConstraint()

# The first breakpoint is the minimum output of committed capacity; without commitment the
# first segment starts at zero.
_segment_offset(_, ::OperationsTechnologyFormulation) = 0.0
_segment_offset(segments, ::ThermalCommitmentFormulation) = segments.offset
_segment_widths(segments, ::OperationsTechnologyFormulation) = [segments.offset + first(segments.widths); segments.widths[2:end]]
_segment_widths(segments, ::ThermalCommitmentFormulation) = segments.widths
#! format: on

function _check_piecewise_curve(d::PSIP.Technology, curve::PSY.ProductionVariableCostCurve)
    data = IS.get_function_data(_incremental_curve(PSY.get_value_curve(curve)))
    x = IS.get_x_coords(data)
    first(x) >= 0.0 && last(x) > 0.0 || throw(
        IS.DataFormatError(
            "The piecewise cost curve of $(PSIP.get_name(d)) needs breakpoints from zero " *
            "or more up to a positive maximum",
        ),
    )
    issorted(IS.get_y_coords(data)) || throw(
        IS.DataFormatError(
            "The piecewise cost curve of $(PSIP.get_name(d)) has decreasing slopes; only " *
            "convex curves are supported",
        ),
    )
    return
end

# Breakpoints as shares of the last one, slopes, and the curve's value at its first
# breakpoint per MW of the last
function _piecewise_segments(curve::PSY.ProductionVariableCostCurve)
    incremental = _incremental_curve(PSY.get_value_curve(curve))
    data = IS.get_function_data(incremental)
    x = IS.get_x_coords(data)
    x_max = last(x)
    return (
        offset=first(x) / x_max,
        widths=diff(x) ./ x_max,
        slopes=IS.get_y_coords(data),
        initial=something(IS.get_initial_input(incremental), 0.0) / x_max,
    )
end

# Variable cost curve of the first investment period, whose breakpoints split the variable into
# segments: a piecewise curve must have the same breakpoints in every period
function _segment_cost_curve(
    container::OptimizationContainer,
    d::PSIP.Technology,
    variable_type::OperationsVariableType,
)
    curves = _operation_cost_curves(
        container,
        d,
        variable_type,
        _variable_cost_curve(d, variable_type),
    )
    _check_period_curves(d, curves)
    return first(curves)
end

_check_period_curves(::PSIP.Technology, ::Vector{<:PSY.ProductionVariableCostCurve}) =
    nothing

function _check_period_curves(
    d::PSIP.Technology,
    curves::Vector{<:PSY.ProductionVariableCostCurve{<:PiecewiseValueCurve}},
)
    foreach(curve -> _check_piecewise_curve(d, curve), curves)
    shares = [(s.offset, s.widths) for s in _piecewise_segments.(curves)]
    offset, widths = first(shares)
    all(x -> x[1] ≈ offset && length(x[2]) == length(widths) && x[2] ≈ widths, shares) ||
        throw(
            IS.DataFormatError(
                "The piecewise cost curve of $(PSIP.get_name(d)) must have the same " *
                "breakpoints in every investment period",
            ),
        )
    return
end

function _capacity_by_time_step(container::OptimizationContainer, expression, name::String)
    time_mapping = IOM.get_time_mapping(container)
    periods = get_inverse_invest_mapping(time_mapping)
    capacity = Vector{JuMP.AffExpr}(undef, length(get_time_steps(time_mapping)))
    for (op_ix, steps) in enumerate(get_consecutive_slices(time_mapping)), t in steps
        capacity[t] = expression[name, periods[op_ix]]
    end
    return capacity
end

function _segment_capacity(
    container::OptimizationContainer,
    ::Type{D},
    d::PSIP.GenerationTechnology,
    ::ActivePowerVariable,
    ::OperationsTechnologyFormulation,
    investment::InvestmentTechnologyFormulation,
    name::String,
) where {D <: PSIP.GenerationTechnology}
    capacity = _supply_capacity_by_time_step(container, D, string(typeof(investment)), name)
    return get_availability(d) .* capacity
end

function _segment_capacity(
    container::OptimizationContainer,
    ::Type{D},
    ::PSIP.SupplyTechnology,
    ::ActivePowerVariable,
    formulation::ThermalCommitmentFormulation,
    ::InvestmentTechnologyFormulation,
    name::String,
) where {D <: PSIP.SupplyTechnology}
    committed =
        get_variable(container, CommittedCapacityVariable(), D, string(typeof(formulation)))
    return [committed[name, t] for t in get_time_steps(IOM.get_time_mapping(container))]
end

function _segment_capacity(
    container::OptimizationContainer,
    ::Type{D},
    ::PSIP.StorageTechnology,
    variable_type::Union{ActiveInPowerVariable, ActiveOutPowerVariable},
    ::OperationsTechnologyFormulation,
    investment::InvestmentTechnologyFormulation,
    name::String,
) where {D <: PSIP.StorageTechnology}
    capacity = get_expression(
        container,
        _power_limit_capacity(_limit_constraint(variable_type), investment),
        D,
        string(typeof(investment)),
    )
    return _capacity_by_time_step(container, capacity, name)
end

function _segment_capacity(
    container::OptimizationContainer,
    ::Type{D},
    d::PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    ::ActiveOutPowerVariable,
    ::OperationsTechnologyFormulation,
    investment::InvestmentTechnologyFormulation,
    name::String,
) where {D <: PSIP.HydroTechnology{PSY.HydroPumpTurbine}}
    capacity =
        get_expression(container, CumulativePowerCapacity(), D, string(typeof(investment)))
    return get_availability(d) .* _capacity_by_time_step(container, capacity, name)
end

function _segment_capacity(
    container::OptimizationContainer,
    ::Type{D},
    ::PSIP.DemandSideTechnology,
    ::ActiveInPowerVariable,
    ::OperationsTechnologyFormulation,
    investment::InvestmentTechnologyFormulation,
    name::String,
) where {D <: PSIP.DemandSideTechnology}
    capacity =
        get_expression(container, CumulativeCapacity(), D, string(typeof(investment)))
    return _capacity_by_time_step(container, capacity, name)
end

function add_variable!(
    container::OptimizationContainer,
    variable_type::T,
    ::V,
    devices::U,
    formulation::S,
) where {
    T <: PiecewiseCostSegmentVariable,
    V <: OperationsVariableType,
    U <: Vector{D},
    S <: OperationsTechnologyFormulation,
} where {D <: PSIP.Technology}
    curves = Dict(d => _segment_cost_curve(container, d, V()) for d in devices)
    piecewise = filter(d -> _is_piecewise(curves[d]), devices)
    isempty(piecewise) && return
    time_steps = get_time_steps(IOM.get_time_mapping(container))
    segment_names = [
        _segment_name(name, k) for d in piecewise for name in get_variable_names(d) for
        k in eachindex(_piecewise_segments(curves[d]).slopes)
    ]
    variable = add_variable_container!(
        container,
        variable_type,
        D,
        segment_names,
        time_steps,
        meta=_segment_meta(S, V),
    )
    for name in segment_names, t in time_steps
        variable[name, t] = JuMP.@variable(
            get_jump_model(container),
            base_name = "$(T)_$(D)_{$(name), $(t)}",
            lower_bound = 0.0,
        )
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
    T <: Union{PiecewiseCostOutputConstraint, PiecewiseCostSegmentLimitConstraint},
    V <: OperationsVariableType,
    U <: Vector{D},
    S <: OperationsTechnologyFormulation,
    X <: TechnologyModel,
} where {D <: PSIP.Technology}
    piecewise = [
        (d, model, _segment_cost_curve(container, d, V())) for
        (d, model) in zip(devices, tech_model_vector)
    ]
    filter!(x -> _is_piecewise(x[3]), piecewise)
    isempty(piecewise) && return
    meta = _segment_meta(S, V)
    segments = get_variable(container, PiecewiseCostSegmentVariable(), D, meta)
    time_steps = get_time_steps(IOM.get_time_mapping(container))
    con = add_constraints_container!(
        container,
        T(),
        D,
        _constrained_names(T(), segments, piecewise),
        time_steps,
        meta=meta,
    )
    variable = get_variable(container, V(), D, string(S))
    for (d, model, cost_curve) in piecewise, name in get_variable_names(d)
        curve = _piecewise_segments(cost_curve)
        capacity = _segment_capacity(
            container,
            D,
            d,
            V(),
            S(),
            get_investment_formulation(model)(),
            name,
        )
        _add_segment_constraints!(
            con,
            T(),
            get_jump_model(container),
            variable,
            segments,
            name,
            curve,
            capacity,
            S(),
        )
    end
    return
end

_constrained_names(::PiecewiseCostOutputConstraint, _, piecewise) =
    [name for (d, _, _) in piecewise for name in get_variable_names(d)]
_constrained_names(::PiecewiseCostSegmentLimitConstraint, segments, _) = axes(segments, 1)

function _add_segment_constraints!(
    con,
    ::PiecewiseCostOutputConstraint,
    jump_model,
    variable,
    segments,
    name,
    curve,
    capacity,
    formulation,
)
    offset = _segment_offset(curve, formulation)
    for t in eachindex(capacity)
        con[name, t] = JuMP.@constraint(
            jump_model,
            variable[name, t] ==
            offset * capacity[t] +
            sum(segments[_segment_name(name, k), t] for k in eachindex(curve.slopes))
        )
    end
    return
end

function _add_segment_constraints!(
    con,
    ::PiecewiseCostSegmentLimitConstraint,
    jump_model,
    variable,
    segments,
    name,
    curve,
    capacity,
    formulation,
)
    widths = _segment_widths(curve, formulation)
    for (k, width) in enumerate(widths), t in eachindex(capacity)
        segment = _segment_name(name, k)
        con[segment, t] =
            JuMP.@constraint(jump_model, segments[segment, t] <= width * capacity[t])
    end
    return
end

# Prices each segment at its slope, discounted and weighted like the linear cost of the
# variable it splits
function _add_segment_cost!(
    container::OptimizationContainer,
    ::T,
    ::S,
    technology::U,
    slopes::Vector{Vector{Float64}},
    tech_model::String,
) where {T <: OperationsVariableType, S <: OperationsExpressionType, U <: PSIP.Technology}
    time_mapping = IOM.get_time_mapping(container)
    periods = get_inverse_invest_mapping(time_mapping)
    segments = get_variable(
        container,
        PiecewiseCostSegmentVariable(),
        U,
        _segment_meta(tech_model, T),
    )
    for op_ix in get_operational_indexes(time_mapping)
        factor = _operations_cost_factor(container, technology, T(), op_ix)
        for t in get_consecutive_slices(time_mapping)[op_ix],
            name in get_variable_names(technology)

            for (k, slope) in enumerate(slopes[periods[op_ix]])
                cost = factor * slope * segments[_segment_name(name, k), t]
                add_to_objective_operations_expression!(container, cost)
                add_to_expression!(container, S, cost, technology, name, t, tech_model)
            end
        end
    end
    return
end

function _add_variable_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    curves::Vector{<:PSY.CostCurve{<:PiecewiseValueCurve}},
    ::U,
    tech_model::String,
) where {T <: OperationsVariableType, U <: AbstractTechnologyFormulation}
    multiplier = objective_function_multiplier(T(), U())
    _add_segment_cost!(
        container,
        T(),
        VariableOMCost(),
        technology,
        [multiplier .* _piecewise_segments(c).slopes for c in curves],
        tech_model,
    )
    _add_vom_cost!(container, T(), technology, om_cost, first(curves), U(), tech_model)
    return
end

function _add_variable_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    curves::Vector{<:PSY.FuelCurve{<:PiecewiseValueCurve}},
    ::U,
    tech_model::String,
) where {T <: OperationsVariableType, U <: AbstractTechnologyFormulation}
    multiplier = objective_function_multiplier(T(), U())
    _add_segment_cost!(
        container,
        T(),
        FuelCost(),
        technology,
        [multiplier * get_fuel_price(c) .* _piecewise_segments(c).slopes for c in curves],
        tech_model,
    )
    _add_vom_cost!(container, T(), technology, om_cost, first(curves), U(), tech_model)
    return
end

function _add_variable_cost_to_objective!(
    ::OptimizationContainer,
    ::OperationsVariableType,
    technology::PSIP.ColocatedSupplyStorageTechnology,
    ::PSY.OperationalCost,
    ::Vector{<:PSY.CostCurve{<:PiecewiseValueCurve}},
    ::AbstractTechnologyFormulation,
    ::String,
)
    return _throw_colocated_piecewise(technology)
end

function _add_variable_cost_to_objective!(
    ::OptimizationContainer,
    ::OperationsVariableType,
    technology::PSIP.ColocatedSupplyStorageTechnology,
    ::PSY.OperationalCost,
    ::Vector{<:PSY.FuelCurve{<:PiecewiseValueCurve}},
    ::AbstractTechnologyFormulation,
    ::String,
)
    return _throw_colocated_piecewise(technology)
end

_throw_colocated_piecewise(technology::PSIP.ColocatedSupplyStorageTechnology) = error(
    "Piecewise variable costs are not supported for co-located technology " *
    "$(PSIP.get_name(technology))",
)

function _add_vom_cost!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    curve::PSY.ProductionVariableCostCurve,
    ::U,
    tech_model::String,
) where {T <: OperationsVariableType, U <: AbstractTechnologyFormulation}
    vom_term = PSY.get_proportional_term(PSY.get_vom_cost(curve))
    iszero(vom_term) && return
    _add_linearcurve_cost!(
        container,
        T(),
        VariableOMCost(),
        technology,
        om_cost,
        objective_function_multiplier(T(), U()) * vom_term,
        tech_model,
    )
    return
end

function _add_fuel_consumption!(
    expression,
    container::OptimizationContainer,
    ::Type{D},
    d::PSIP.SupplyTechnology,
    curves::Vector{<:PSY.FuelCurve{PSY.LinearCurve}},
    tech_model::String,
) where {D <: PSIP.SupplyTechnology}
    time_mapping = IOM.get_time_mapping(container)
    variable = get_variable(container, ActivePowerVariable(), D, tech_model)
    periods = get_inverse_invest_mapping(time_mapping)
    for op_ix in get_all_indexes(time_mapping)
        fuel_per_mw =
            get_heat_rate(curves[periods[op_ix]]) *
            get_time_step_length(time_mapping, op_ix)
        for name in get_variable_names(d), t in get_consecutive_slices(time_mapping)[op_ix]
            JuMP.add_to_expression!(expression[name, t], fuel_per_mw, variable[name, t])
        end
    end
    return
end

function _add_fuel_consumption!(
    expression,
    container::OptimizationContainer,
    ::Type{D},
    d::PSIP.SupplyTechnology,
    curves::Vector{<:PSY.FuelCurve{<:PiecewiseValueCurve}},
    tech_model::String,
) where {D <: PSIP.SupplyTechnology}
    time_mapping = IOM.get_time_mapping(container)
    segments = get_variable(
        container,
        PiecewiseCostSegmentVariable(),
        D,
        _segment_meta(tech_model, ActivePowerVariable),
    )
    periods = get_inverse_invest_mapping(time_mapping)
    for op_ix in get_all_indexes(time_mapping)
        hours = get_time_step_length(time_mapping, op_ix)
        heat_rates = _piecewise_segments(curves[periods[op_ix]]).slopes
        for name in get_variable_names(d),
            t in get_consecutive_slices(time_mapping)[op_ix],
            (k, heat_rate) in enumerate(heat_rates)

            JuMP.add_to_expression!(
                expression[name, t],
                heat_rate * hours,
                segments[_segment_name(name, k), t],
            )
        end
    end
    return
end

_add_fuel_consumption!(
    expression,
    container::OptimizationContainer,
    ::Type{<:PSIP.SupplyTechnology},
    ::PSIP.SupplyTechnology,
    curves::Vector{<:PSY.FuelCurve},
    ::String,
) = throw_unsupported_curve(first(curves))

function _check_capital_cost_curve(technology::PSIP.Technology, curve::PiecewiseValueCurve)
    data = IS.get_function_data(_incremental_curve(curve))
    first(IS.get_x_coords(data)) >= 0.0 || throw(
        IS.DataFormatError(
            "The piecewise capital cost of $(PSIP.get_name(technology)) has a negative " *
            "breakpoint",
        ),
    )
    issorted(IS.get_y_coords(data)) || throw(
        IS.DataFormatError(
            "The piecewise capital cost of $(PSIP.get_name(technology)) has decreasing " *
            "slopes; only convex curves are supported",
        ),
    )
    return
end

_is_piecewise_value_curve(::Vector{<:IS.ValueCurve}) = false
_is_piecewise_value_curve(::Vector{<:PiecewiseValueCurve}) = true

_block_name(name::String, k::Int) = "$(name)__block$(k)"

function _capital_cost_blocks(curve::PiecewiseValueCurve)
    data = IS.get_function_data(_incremental_curve(curve))
    x = IS.get_x_coords(data)
    return (widths=diff([0.0; x[2:end]]), slopes=IS.get_y_coords(data))
end

# Containers for the blocks of the technologies whose capital cost curve is piecewise, from
# the curves of each technology by investment period
function _add_capital_cost_block_containers!(
    container::OptimizationContainer,
    ::U,
    devices::Vector{D},
    curves::Vector{<:Vector},
    tech_model::String;
    meta::String=_segment_meta(tech_model, U),
) where {U <: InvestmentVariableType, D <: PSIP.Technology}
    piecewise = [(d, c) for (d, c) in zip(devices, curves) if _is_piecewise_value_curve(c)]
    isempty(piecewise) && return
    periods = get_investment_time_steps(IOM.get_time_mapping(container))
    block_count(curves) = length(_capital_cost_blocks(first(curves)).slopes)
    add_variable_container!(
        container,
        CapitalCostBlockVariable(),
        D,
        [
            _block_name(name, k) for (d, c) in piecewise for name in get_variable_names(d)
            for k in 1:block_count(c)
        ],
        periods,
        meta=meta,
    )
    add_constraints_container!(
        container,
        CapitalCostBlockBuildConstraint(),
        D,
        [name for (d, _) in piecewise for name in get_variable_names(d)],
        periods,
        meta=meta,
    )
    add_constraints_container!(
        container,
        CapitalCostBlockLimitConstraint(),
        D,
        [
            _block_name(PSIP.get_name(d), k) for (d, c) in piecewise for
            k in 1:block_count(c)
        ],
        meta=meta,
    )
    return
end

# A piecewise capital cost is a supply curve: its breakpoints are cumulative MW built over the
# horizon, from zero, and each block is priced at its slope in USD/MW in the period it is built.
# A capacity sized as `capacity_ratio` times the build is split into blocks of its own `meta`.
function _add_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::D,
    curves::Vector{<:PiecewiseValueCurve},
    ::U,
    tech_model::String;
    interconnection_cost::Float64=0.0,
    capacity_ratio::Float64=1.0,
    meta::String=_segment_meta(tech_model, T),
) where {
    T <: InvestmentVariableType,
    D <: PSIP.Technology,
    U <: AbstractTechnologyFormulation,
}
    for curve in curves
        _check_capital_cost_curve(technology, curve)
    end
    blocks_by_period = _capital_cost_blocks.(curves)
    widths = first(blocks_by_period).widths
    all(b -> length(b.widths) == length(widths) && b.widths ≈ widths, blocks_by_period) ||
        throw(
            IS.DataFormatError(
                "The piecewise capital cost of $(PSIP.get_name(technology)) must have the " *
                "same breakpoints in every investment period",
            ),
        )
    blocks = get_variable(container, CapitalCostBlockVariable(), D, meta)
    con_build = get_constraint(container, CapitalCostBlockBuildConstraint(), D, meta)
    con_limit = get_constraint(container, CapitalCostBlockLimitConstraint(), D, meta)
    build = get_variable(container, T(), D, tech_model)
    jump_model = get_jump_model(container)
    unit_size = get_variable_multiplier(T(), technology, U())
    factors = _capital_cost_factors(container, technology)
    multiplier = objective_function_multiplier(T(), U())
    names = get_variable_names(technology)
    periods = get_investment_time_steps(IOM.get_time_mapping(container))
    for name in names, k in eachindex(widths), t in periods
        slope = blocks_by_period[t].slopes[k]
        block =
            blocks[_block_name(name, k), t] = JuMP.@variable(
                jump_model,
                lower_bound = 0.0,
                base_name = "CapitalCostBlockVariable_$(D)_{$(_block_name(name, k)), $(t)}"
            )
        cost = multiplier * factors[t] * (slope + interconnection_cost) * block
        add_to_objective_investment_expression!(container, cost)
        add_to_expression!(
            container,
            CapitalCostExpression,
            cost,
            technology,
            name,
            t,
            tech_model,
        )
    end
    for name in names, t in periods
        con_build[name, t] = JuMP.@constraint(
            jump_model,
            capacity_ratio * unit_size * build[name, t] ==
            sum(blocks[_block_name(name, k), t] for k in eachindex(widths))
        )
    end
    for (k, width) in enumerate(widths)
        con_limit[_block_name(PSIP.get_name(technology), k)] = JuMP.@constraint(
            jump_model,
            sum(blocks[_block_name(name, k), t] for name in names, t in periods) <= width
        )
    end
    return
end
