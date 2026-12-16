function throw_unsupported_curve(curve::PSY.ProductionVariableCostCurve)
    error(
        "Variable cost curves of type $(typeof(curve)) are not supported; use a " *
        "CostCurve or FuelCurve of a LinearCurve, PiecewisePointCurve, " *
        "PiecewiseIncrementalCurve or PiecewiseAverageCurve.",
    )
end

_is_fuel_curve(::PSY.ProductionVariableCostCurve) = false
_is_fuel_curve(::PSY.FuelCurve) = true

# Operating costs of a supply technology with any fuel curve in MMBtu, the fuel of heat rates
# and carbon intensities (tCO2/MMBtu)
get_supply_operation_costs(d::PSIP.SupplyTechnology) =
    PSIP.get_operation_costs(d, PSIP.MMBtu)

get_supply_operation_costs(d::PSIP.HydroTechnology) = PSIP.get_operation_costs(d, u"NU")

has_fuel_curve(d::PSIP.SupplyTechnology) =
    _is_fuel_curve(PSY.get_variable_operation_cost(get_supply_operation_costs(d)))

# Fuel consumed per MWh generated
get_heat_rate(fuel_curve::PSY.FuelCurve{PSY.LinearCurve}) =
    PSY.get_proportional_term(PSY.get_value_curve(fuel_curve))

get_heat_rate(fuel_curve::PSY.FuelCurve) = throw_unsupported_curve(fuel_curve)

get_fuel_price(fuel_curve::PSY.FuelCurve) = PSY.get_fuel_cost(fuel_curve)

# Technology whose operating costs hold the cost curve of a variable, which owns its series
_operation_cost_owner(technology::PSIP.Technology, ::OperationsVariableType) = technology

# Times each investment period reads an operating cost series at. A period outside the series is
# an error unless the technology can have no capacity in it.
function _operation_cost_read_times(
    container::OptimizationContainer,
    technology::PSIP.Technology,
    owner::PSIP.Technology,
    key::IS.TimeSeriesKey,
)
    read = _period_read_times(container, owner, key)
    periods = get_investment_time_stamps(IOM.get_time_mapping(container))
    for t in findall(!, read.covered)
        _can_have_capacity(container, technology, t) && throw(
            IS.DataFormatError(
                "An operating cost time series of $(PSIP.get_name(technology)) has no value " *
                "for the investment period starting in $(Dates.year(first(periods[t]))), " *
                "in which it can have capacity",
            ),
        )
    end
    return read.times
end

_period_value_curves(
    container::OptimizationContainer,
    ::PSIP.Technology,
    ::PSIP.Technology,
    curve::IS.ValueCurve,
) = fill(curve, length(get_investment_time_steps(IOM.get_time_mapping(container))))

function _period_value_curves(
    container::OptimizationContainer,
    technology::PSIP.Technology,
    owner::PSIP.Technology,
    curve::IS.TimeSeriesValueCurve,
)
    key = IS.get_time_series_key(curve)
    return [
        IS.build_static_curve(curve, owner, time) for
        time in _operation_cost_read_times(container, technology, owner, key)
    ]
end

_period_fuel_prices(
    container::OptimizationContainer,
    ::PSIP.Technology,
    ::PSIP.Technology,
    price::Float64,
    ::Nothing,
) = fill(price, length(get_investment_time_steps(IOM.get_time_mapping(container))))

function _period_fuel_prices(
    container::OptimizationContainer,
    technology::PSIP.Technology,
    owner::PSIP.Technology,
    ::Nothing,
    key::IS.TimeSeriesKey,
)
    return [
        only(IS.get_time_series_values(owner, key; start_time=time, len=1)) for
        time in _operation_cost_read_times(container, technology, owner, key)
    ]
end

# Variable cost curve of each investment period: time series value curves and fuel prices are
# read at the first date of the period
function _operation_cost_curves(
    container::OptimizationContainer,
    technology::PSIP.Technology,
    variable_type::OperationsVariableType,
    curve::PSY.CostCurve,
)
    owner = _operation_cost_owner(technology, variable_type)
    value_curves =
        _period_value_curves(container, technology, owner, PSY.get_value_curve(curve))
    return [
        PSY.CostCurve(value_curve, PSY.get_power_units(curve), PSY.get_vom_cost(curve)) for
        value_curve in value_curves
    ]
end

function _operation_cost_curves(
    container::OptimizationContainer,
    technology::PSIP.Technology,
    variable_type::OperationsVariableType,
    curve::PSY.FuelCurve,
)
    owner = _operation_cost_owner(technology, variable_type)
    value_curves =
        _period_value_curves(container, technology, owner, PSY.get_value_curve(curve))
    prices = _period_fuel_prices(
        container,
        technology,
        owner,
        PSY.get_fuel_cost(curve),
        PSY.get_fuel_cost_time_series(curve),
    )
    return [
        PSY.FuelCurve(
            value_curve,
            PSY.get_power_units(curve),
            PSY.get_fuel_units(curve),
            price,
            PSY.get_startup_fuel_offtake(curve),
            PSY.get_vom_cost(curve),
        ) for (value_curve, price) in zip(value_curves, prices)
    ]
end

# Fuel per MW started (start-up fuel offtake) and per MW committed per hour (no-load term)
get_commitment_fuel(::StartUpCapacityVariable, fuel_curve::PSY.FuelCurve) =
    PSY.get_proportional_term(PSY.get_startup_fuel_offtake(fuel_curve))
get_commitment_fuel(::CommittedCapacityVariable, fuel_curve::PSY.FuelCurve) =
    _no_load(fuel_curve)
