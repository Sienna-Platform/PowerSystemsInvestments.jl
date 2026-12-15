# Call chain: objective_function! -> add_*_cost! -> _add_cost_to_objective! ->
# _add_linearcurve_cost! (discounting) -> _add_linearcurve_variable_term_to_model!

"""
Adds to the cost function cost terms for sum of variables with common factor to be used for cost expression for optimization_container model.

# Arguments

  - container::OptimizationContainer : the optimization_container model built in PowerSimulations
  - var_key::VariableKey: The variable name
  - technology_name::String: The technology_name of the variable container
  - cost_component::PSY.CostCurve{PSY.LinearCurve} : container for cost to be associated with variable
"""
function _add_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    value_curve::PSY.LinearCurve,
    ::U,
    tech_model::String;
    interconnection_cost::Float64=0.0,
) where {T <: VariableType, U <: AbstractTechnologyFormulation}
    iszero(PSY.get_constant_term(value_curve)) || throw(
        IS.DataFormatError(
            "The capital cost of $(PSIP.get_name(technology)) has a constant term, which " *
            "is not supported",
        ),
    )
    # Overnight capital and interconnection costs are both in \$/MW, scaled by the capacity
    # that one unit of the variable adds.
    proportional_term =
        (PSY.get_proportional_term(value_curve) + interconnection_cost) *
        get_variable_multiplier(T(), technology, U())
    @debug "Cost is assumed to be in natural units: \$/MWh"
    multiplier = objective_function_multiplier(T(), U())
    _add_linearcurve_cost!(
        container,
        T(),
        technology,
        value_curve,
        multiplier * proportional_term,
        tech_model,
    )
    return
end

function _add_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    ::U,
    tech_model::String,
) where {T <: CumulativeInvestmentExpressionType, U <: AbstractTechnologyFormulation}
    proportional_term = PSY.get_fixed(om_cost)
    multiplier = objective_function_multiplier(T(), U())
    _add_linearcurve_cost!(
        container,
        T(),
        technology,
        om_cost,
        multiplier * proportional_term,
        tech_model,
    )
    return
end

function _add_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    ::U,
    tech_model::String,
) where {T <: OperationsVariableType, U <: AbstractTechnologyFormulation}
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

function _add_variable_cost_to_objective!(
    ::OptimizationContainer,
    ::OperationsVariableType,
    ::PSIP.Technology,
    ::PSY.OperationalCost,
    cost_curve::PSY.ProductionVariableCostCurve,
    ::AbstractTechnologyFormulation,
    ::String,
)
    throw_unsupported_curve(cost_curve)
end

function _add_variable_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    cost_curve::PSY.CostCurve{PSY.LinearCurve},
    ::U,
    tech_model::String,
) where {T <: OperationsVariableType, U <: AbstractTechnologyFormulation}
    proportional_term =
        PSY.get_proportional_term(PSY.get_value_curve(cost_curve)) +
        PSY.get_proportional_term(PSY.get_vom_cost(cost_curve))
    multiplier = objective_function_multiplier(T(), U())
    _add_linearcurve_cost!(
        container,
        T(),
        VariableOMCost(),
        technology,
        om_cost,
        multiplier * proportional_term,
        tech_model,
    )
    return
end

function _add_variable_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    fuel_curve::PSY.FuelCurve{PSY.LinearCurve},
    ::U,
    tech_model::String,
) where {T <: OperationsVariableType, U <: AbstractTechnologyFormulation}
    multiplier = objective_function_multiplier(T(), U())
    fuel_term = get_heat_rate(fuel_curve) * get_fuel_price(fuel_curve)
    _add_linearcurve_cost!(
        container,
        T(),
        FuelCost(),
        technology,
        om_cost,
        multiplier * fuel_term,
        tech_model,
    )
    _add_vom_cost!(container, T(), technology, om_cost, fuel_curve, U(), tech_model)
    return
end

function _add_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    ::U,
    tech_model::String,
) where {
    T <: Union{ActiveInPowerVariable, ActivePowerChargeVariable},
    U <: AbstractTechnologyFormulation,
}
    _add_variable_cost_to_objective!(
        container,
        T(),
        technology,
        om_cost,
        PSY.get_charge_variable_cost(om_cost),
        U(),
        tech_model,
    )
    return
end

# A load's variable cost is on what it consumes
function _add_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.LoadCost,
    ::U,
    tech_model::String,
) where {T <: ActiveInPowerVariable, U <: AbstractTechnologyFormulation}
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

function _add_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    ::U,
    tech_model::String,
) where {
    T <: Union{ActiveOutPowerVariable, ActivePowerDischargeVariable},
    U <: AbstractTechnologyFormulation,
}
    _add_variable_cost_to_objective!(
        container,
        T(),
        technology,
        om_cost,
        PSY.get_discharge_variable_cost(om_cost),
        U(),
        tech_model,
    )
    return
end

_add_cost_to_objective!(
    ::OptimizationContainer,
    ::VariableType,
    technology::PSIP.Technology,
    value_curve::IS.ValueCurve,
    ::AbstractTechnologyFormulation,
    ::String;
    interconnection_cost::Float64=0.0,
) = error(
    "Capital cost curves of type $(typeof(value_curve)) are not supported for " *
    "$(PSIP.get_name(technology)); use a LinearCurve, PiecewisePointCurve, " *
    "PiecewiseIncrementalCurve or PiecewiseAverageCurve.",
)

function _add_linearcurve_cost!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    ::IS.ValueCurve,
    proportional_term::Float64,
    tech_model::String,
) where {T <: InvestmentVariableType}
    factors = _capital_cost_factors(container, T(), technology)
    for t in get_investment_time_steps(IOM.get_time_mapping(container))
        _add_linearcurve_variable_term_to_model!(
            container,
            T(),
            CapitalCostExpression(),
            technology,
            proportional_term * factors[t],
            t,
            tech_model,
        )
    end
    return
end

# Present value in the base year of one dollar of overnight cost per unit built in each
# investment period: amortized over its years in service within the horizon, scaled by the
# capex time series and discounted
function _capital_cost_factors(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
) where {T <: InvestmentVariableType}
    time_mapping = IOM.get_time_mapping(container)
    base_year = get_base_year(time_mapping)
    inv_tuples = get_investment_time_stamps(time_mapping)
    # Capital cost multiplier at the first year of each investment period, 1.0 without the
    # capex time series
    capex_name = get_capex_time_series_name(T(), technology)
    capex = Dict{Int, Float64}()
    if IS.has_time_series(technology, IS.SingleTimeSeries, capex_name)
        data = IS.get_data(IS.get_time_series(IS.SingleTimeSeries, technology, capex_name))
        capex = Dict(zip(Dates.year.(TimeSeries.timestamp(data)), TimeSeries.values(data)))
    end
    return map(get_investment_time_steps(time_mapping)) do t
        year = Dates.value(Dates.Year(first(inv_tuples[t])))
        multiplier = if isempty(capex)
            1.0
        else
            get(capex, year) do
                throw(
                    IS.DataFormatError(
                        "Time series $capex_name of technology " *
                        "$(PSIP.get_name(technology)) has no value for the investment " *
                        "period starting in $year",
                    ),
                )
            end
        end
        amortized, discount_factor = amortize_overnight_term_to_base_year_dollars(
            technology,
            1.0,
            base_year,
            _years_in_service(time_mapping, technology, t),
        )
        return amortized * multiplier * discount_factor^(year - base_year)
    end
end

# Annual payments on the cumulative capacity of each period become a lump sum at the start
# of the period, discounted to the base year.
function _add_linearcurve_cost!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    proportional_term::Float64,
    tech_model::String,
) where {T <: CumulativeInvestmentExpressionType}
    time_mapping = IOM.get_time_mapping(container)
    base_year = get_base_year(time_mapping)
    financials = PSIP.get_financial_data(technology)
    discount_rate = PSIP.get_discount_rate(financials)
    inflation_rate = PSIP.get_inflation_rate(financials)
    tech_base_year = PSIP.get_technology_base_year(financials)

    dollars_to_base_year = (1.0 + inflation_rate)^(-(tech_base_year - base_year))
    inv_tuples = get_investment_time_stamps(time_mapping)

    for t in get_investment_time_steps(time_mapping)
        period_factor =
            investment_period_present_value_factor(discount_rate, base_year, inv_tuples[t])
        npv_proportional_term = proportional_term * dollars_to_base_year * period_factor

        _add_linearcurve_variable_term_to_model!(
            container,
            T(),
            FixedOperationModelCost(),
            technology,
            npv_proportional_term,
            t,
            tech_model,
        )
    end
    if !iszero(proportional_term)
        _deduct_retired_fixed_om!(
            container,
            technology,
            proportional_term * dollars_to_base_year,
            tech_model,
        )
    end
    return
end

function _add_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    ::U,
    tech_model::String,
) where {T <: CommittedCapacityVariable, U <: AbstractTechnologyFormulation}
    _add_commitment_curve_cost_to_objective!(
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

function _add_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    ::U,
    tech_model::String,
) where {T <: StartUpCapacityVariable, U <: AbstractTechnologyFormulation}
    start_up_cost = _get_start_up_cost(PSY.get_start_up(om_cost), technology)
    if !iszero(start_up_cost)
        _add_linearcurve_cost!(
            container,
            T(),
            StartUpCost(),
            technology,
            om_cost,
            objective_function_multiplier(T(), U()) * start_up_cost,
            tech_model,
        )
    end
    _add_commitment_curve_cost_to_objective!(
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

function _add_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    ::U,
    tech_model::String,
) where {T <: ShutDownCapacityVariable, U <: AbstractTechnologyFormulation}
    shut_down_cost = PSY.get_shut_down(om_cost)
    if !iszero(shut_down_cost)
        _add_linearcurve_cost!(
            container,
            T(),
            ShutDownCost(),
            technology,
            om_cost,
            objective_function_multiplier(T(), U()) * shut_down_cost,
            tech_model,
        )
    end
    return
end

_get_start_up_cost(start_up_cost::Float64, ::PSIP.Technology) = start_up_cost

function _get_start_up_cost(::PSY.StartUpStages, technology::PSIP.Technology)
    error(
        "Technology $(PSIP.get_name(technology)) defines its start-up cost by stages (hot, " *
        "warm, cold), which is not supported; use a single start-up cost.",
    )
end

function _add_commitment_curve_cost_to_objective!(
    ::OptimizationContainer,
    ::OperationsVariableType,
    ::PSIP.Technology,
    ::PSY.OperationalCost,
    cost_curve::PSY.ProductionVariableCostCurve,
    ::AbstractTechnologyFormulation,
    ::String,
)
    throw_unsupported_curve(cost_curve)
end

function _add_commitment_curve_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    fuel_curve::PSY.FuelCurve{<:Union{PSY.LinearCurve, PiecewiseValueCurve}},
    ::U,
    tech_model::String,
) where {T <: OperationsVariableType, U <: AbstractTechnologyFormulation}
    fuel_term = get_commitment_fuel(T(), fuel_curve) * get_fuel_price(fuel_curve)
    if !iszero(fuel_term)
        _add_linearcurve_cost!(
            container,
            T(),
            FuelCost(),
            technology,
            om_cost,
            objective_function_multiplier(T(), U()) * fuel_term,
            tech_model,
        )
    end
    return
end

function _add_commitment_curve_cost_to_objective!(
    ::OptimizationContainer,
    ::OperationsVariableType,
    ::PSIP.Technology,
    ::PSY.OperationalCost,
    ::PSY.CostCurve{<:Union{PSY.LinearCurve, PiecewiseValueCurve}},
    ::AbstractTechnologyFormulation,
    ::String,
)
    return
end

# The constant term of a linear cost curve, and the value at the first breakpoint of a
# piecewise one, are a cost per hour and MW committed
_no_load(curve::PSY.ProductionVariableCostCurve{PSY.LinearCurve}) =
    PSY.get_constant_term(PSY.get_value_curve(curve))
_no_load(curve::PSY.ProductionVariableCostCurve{<:PiecewiseValueCurve}) =
    _piecewise_segments(curve).initial

function _add_commitment_curve_cost_to_objective!(
    container::OptimizationContainer,
    ::T,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    cost_curve::PSY.CostCurve{<:Union{PSY.LinearCurve, PiecewiseValueCurve}},
    ::U,
    tech_model::String,
) where {T <: CommittedCapacityVariable, U <: AbstractTechnologyFormulation}
    no_load_cost = _no_load(cost_curve)
    if !iszero(no_load_cost)
        _add_linearcurve_cost!(
            container,
            T(),
            VariableOMCost(),
            technology,
            om_cost,
            objective_function_multiplier(T(), U()) * no_load_cost,
            tech_model,
        )
    end
    return
end

# Costs per hour are weighted by the hours of the year a time step stands for. Start-up and
# shut-down costs are per event, so they are weighted by the occurrences of the period.
get_cost_weight(container::OptimizationContainer, ::OperationsVariableType, op_ix::Int) =
    get_time_step_weight(container, op_ix)
get_cost_weight(
    container::OptimizationContainer,
    ::Union{StartUpCapacityVariable, ShutDownCapacityVariable},
    op_ix::Int,
) = get_operational_weights(container)[op_ix]

# Present value in the base year of a cost of one dollar per unit of the variable in each step
# of a representative period
function _operations_cost_factor(
    container::OptimizationContainer,
    technology::PSIP.Technology,
    variable_type::OperationsVariableType,
    op_ix::Int,
)
    financials = PSIP.get_financial_data(technology)
    time_mapping = IOM.get_time_mapping(container)
    base_year = get_base_year(time_mapping)
    inv_tuple =
        get_investment_time_stamps(time_mapping)[get_inverse_invest_mapping(time_mapping)[op_ix]]
    dollars_to_base_year =
        (
            1.0 + PSIP.get_inflation_rate(financials)
        )^(-(PSIP.get_technology_base_year(financials) - base_year))
    period_factor = investment_period_present_value_factor(
        PSIP.get_discount_rate(financials),
        base_year,
        inv_tuple,
    )
    return dollars_to_base_year *
           period_factor *
           get_cost_weight(container, variable_type, op_ix)
end

function _add_linearcurve_cost!(
    container::OptimizationContainer,
    ::T,
    ::S,
    technology::PSIP.Technology,
    om_cost::PSY.OperationalCost,
    proportional_term::Float64,
    tech_model::String,
) where {T <: OperationsVariableType, S <: OperationsExpressionType}
    time_mapping = IOM.get_time_mapping(container)
    consecutive_slices = get_consecutive_slices(time_mapping)
    for op_ix in get_operational_indexes(time_mapping)
        npv_proportional_term =
            proportional_term * _operations_cost_factor(container, technology, T(), op_ix)
        for t in consecutive_slices[op_ix]
            _add_linearcurve_variable_term_to_model!(
                container,
                T(),
                S(),
                technology,
                npv_proportional_term,
                t,
                tech_model,
            )
        end
    end
    return
end

function _add_linearcurve_variable_term_to_model!(
    container::OptimizationContainer,
    ::T,
    ::S,
    technology::PSIP.Technology,
    proportional_term::Float64,
    time_period::Int,
    tech_model::String,
) where {T <: Union{VariableType, ExpressionType}, S <: ExpressionType}
    for name in get_variable_names(technology)
        cost = _add_proportional_term!(
            container,
            T(),
            technology,
            name,
            proportional_term,
            time_period,
            tech_model,
        )
        add_to_expression!(container, S, cost, technology, name, time_period, tech_model)
    end
    return
end
