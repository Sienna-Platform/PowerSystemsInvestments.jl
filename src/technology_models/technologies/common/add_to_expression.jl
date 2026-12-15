_lifetime(
    d::Union{PSIP.GenerationTechnology, PSIP.StorageTechnology, PSIP.DemandSideTechnology},
) = PSIP.get_lifetime(d, u"NU")
# TODO: co-located technologies have no lifetime yet; their builds never retire, as for lines
_lifetime(::PSIP.Technology) = typemax(Int)

# Investment periods up to `t` whose builds are still in service at the start of period `t`
function _in_service_periods(
    time_mapping::InvestmentTimeMapping,
    technology::PSIP.Technology,
    t::Int,
)
    starts = Dates.year.(first.(get_investment_time_stamps(time_mapping)))
    lifetime = _lifetime(technology)
    return [p for p in 1:t if starts[t] - starts[p] < lifetime]
end

# Years from the start of period `t` to the end of the horizon, at most the lifetime
function _years_in_service(
    time_mapping::InvestmentTimeMapping,
    technology::PSIP.Technology,
    t::Int,
)
    stamps = get_investment_time_stamps(time_mapping)
    horizon = Dates.year(last(last(stamps))) - Dates.year(first(stamps[t])) + 1
    return min(_lifetime(technology), horizon)
end

function add_expression!(
    container::OptimizationContainer,
    expression_type::T,
    devices::U,
    formulation::V,
) where {
    T <: Union{VariableOMCost, StartUpCost, ShutDownCost},
    U <: Vector{D},
    V <: OperationsTechnologyFormulation,
} where {D <: PSIP.Technology}
    IS.@assert_op length(devices) > 0
    add_expression_container!(
        container,
        expression_type,
        D,
        get_variable_names(devices),
        get_time_steps(IOM.get_time_mapping(container)),
        meta=string(V),
    )
    return
end

function add_expression!(
    container::OptimizationContainer,
    expression_type::T,
    devices::U,
    formulation::V,
) where {
    T <: Union{CapitalCostExpression, FixedOperationModelCost},
    U <: Vector{D},
    V <: InvestmentTechnologyFormulation,
} where {D <: PSIP.Technology}
    IS.@assert_op length(devices) > 0
    add_expression_container!(
        container,
        expression_type,
        D,
        get_variable_names(devices),
        get_investment_time_steps(IOM.get_time_mapping(container)),
        meta=string(V),
    )
    return
end

# Only formulations that create the cost expression report to it
function add_to_expression!(
    container::OptimizationContainer,
    ::Type{S},
    cost_expression::JuMP.AbstractJuMPScalar,
    technology::T,
    name::String,
    time_period::Int,
    tech_model::String,
) where {S <: ExpressionType, T <: PSIP.Technology}
    if has_container_key(container, S, T, tech_model)
        device_cost_expression = get_expression(container, S(), T, tech_model)
        JuMP.add_to_expression!(device_cost_expression[name, time_period], cost_expression)
    end
    return
end
