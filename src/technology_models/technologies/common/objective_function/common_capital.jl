# Whether the first date of each investment period is within the series of `key`, and the time
# each period reads it at: its first date, or the nearest time stamp for periods outside
function _period_read_times(
    container::OptimizationContainer,
    owner::PSIP.Technology,
    key::IS.TimeSeriesKey,
)
    stamps = IS.get_time_series_timestamps(owner, key)
    starts = [
        Dates.DateTime(first(period)) for
        period in get_investment_time_stamps(IOM.get_time_mapping(container))
    ]
    return (
        covered=[first(stamps) <= start <= last(stamps) for start in starts],
        times=clamp.(starts, first(stamps), last(stamps)),
    )
end

# Technology whose capital costs hold the curve priced on a build variable, which owns its series
_capital_cost_owner(technology::PSIP.Technology, ::InvestmentVariableType) = technology

# Capital cost curve of each investment period, read at the first date of the period for a time
# series curve. A technology can't be built in periods outside its series: their builds are fixed
# at 0 and they take the curve of the nearest period covered.
_capital_cost_curves!(
    container::OptimizationContainer,
    ::InvestmentVariableType,
    ::PSIP.Technology,
    curve::IS.ValueCurve,
    ::String,
) = fill(curve, length(get_investment_time_steps(IOM.get_time_mapping(container))))

function _capital_cost_curves!(
    container::OptimizationContainer,
    ::U,
    technology::D,
    curve::IS.TimeSeriesValueCurve,
    tech_model::String,
) where {U <: InvestmentVariableType, D <: PSIP.Technology}
    owner = _capital_cost_owner(technology, U())
    read = _period_read_times(container, owner, IS.get_time_series_key(curve))
    build = get_variable(container, U(), D, tech_model)
    for t in findall(!, read.covered), name in get_variable_names(technology)
        JuMP.fix(build[name, t], 0.0; force=true)
    end
    return [IS.build_static_curve(curve, owner, time) for time in read.times]
end

#! format: off
_dispatch_capital_cost(d::Union{PSIP.SupplyTechnology, PSIP.DemandSideTechnology}) = PSIP.get_capital_cost(PSIP.get_capital_costs(d), u"NU")
_dispatch_capital_cost(d::PSIP.HydroTechnology) = _hydro_discharge_capital_cost(PSIP.get_capital_costs(d))
_dispatch_capital_cost(d::PSIP.StorageTechnology) = PSIP.get_discharge_capital_cost(PSIP.get_capital_costs(d), u"NU")
#! format: on

# Investment periods in which a technology can be built, from the capital cost curve of the
# build that limits its dispatch. Co-located technologies are taken as buildable in all of them.
_buildable_periods(container::OptimizationContainer, technology::PSIP.Technology) =
    _buildable_periods(container, technology, _dispatch_capital_cost(technology))
_buildable_periods(
    container::OptimizationContainer,
    ::PSIP.ColocatedSupplyStorageTechnology,
) = trues(length(get_investment_time_steps(IOM.get_time_mapping(container))))
_buildable_periods(container::OptimizationContainer, ::PSIP.Technology, ::IS.ValueCurve) =
    trues(length(get_investment_time_steps(IOM.get_time_mapping(container))))
_buildable_periods(
    container::OptimizationContainer,
    technology::PSIP.Technology,
    curve::IS.TimeSeriesValueCurve,
) = _period_read_times(container, technology, IS.get_time_series_key(curve)).covered

# A technology can have capacity in investment period `t` if it has existing devices or can be
# built in a period whose builds are still in service in `t`
function _can_have_capacity(
    container::OptimizationContainer,
    technology::PSIP.Technology,
    t::Int,
)
    isempty(PSIP.get_supplemental_attributes(PSIP.ExistingDevices, technology)) ||
        return true
    buildable = _buildable_periods(container, technology)
    time_mapping = IOM.get_time_mapping(container)
    return any(buildable[p] for p in _in_service_periods(time_mapping, technology, t))
end

##################################
####### BuildCapacity Cost #######
##################################

function add_capital_cost!(
    container::OptimizationContainer,
    ::U,
    devices::Vector{T},
    ::V,
    tech_model::String,
) where {
    T <: Union{
        PSIP.GenerationTechnology,
        PSIP.TransmissionTechnology,
        PSIP.DemandSideTechnology,
    },
    U <: BuildCapacity,
    V <: InvestmentTechnologyFormulation,
}
    curves = [
        _capital_cost_curves!(
            container,
            U(),
            d,
            PSIP.get_capital_cost(PSIP.get_capital_costs(d), u"NU"),
            tech_model,
        ) for d in devices
    ]
    _add_capital_cost_block_containers!(container, U(), devices, curves, tech_model)
    for (d, curve) in zip(devices, curves)
        interconnection_cost =
            PSIP.get_interconnection_cost(PSIP.get_capital_costs(d), u"NU")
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

function _add_proportional_term!(
    container::OptimizationContainer,
    ::T,
    ::U,
    name::String,
    linear_term::Float64,
    time_period::Int,
    tech_model::String,
) where {T <: InvestmentVariableType, U <: PSIP.Technology}
    variable = get_variable(container, T(), U, tech_model)
    lin_cost = linear_term * variable[name, time_period]
    add_to_objective_investment_expression!(container, lin_cost)
    return lin_cost
end

#############################
####### Fixed OM Cost #######
#############################

function add_fixed_om_cost!(
    container::OptimizationContainer,
    ::U,
    devices::Vector{T},
    ::V,
    tech_model::String,
) where {
    T <: Union{PSIP.GenerationTechnology, PSIP.DemandSideTechnology},
    U <: CumulativeCapacity,
    V <: InvestmentTechnologyFormulation,
}
    for d in devices
        fixed_cost_data = PSIP.get_operation_costs(d, u"NU")
        _add_cost_to_objective!(container, U(), d, fixed_cost_data, V(), tech_model)
    end
    return
end

# Storage fixed OM is charged on power capacity only.
function add_fixed_om_cost!(
    container::OptimizationContainer,
    ::U,
    devices::Vector{T},
    ::V,
    tech_model::String,
) where {
    T <: Union{PSIP.StorageTechnology, PSIP.HydroTechnology{PSY.HydroPumpTurbine}},
    U <: CumulativePowerCapacity,
    V <: InvestmentTechnologyFormulation,
}
    for d in devices
        fixed_cost_data = PSIP.get_operation_costs(d, u"NU")
        _add_cost_to_objective!(container, U(), d, fixed_cost_data, V(), tech_model)
    end
    return
end

function _add_proportional_term!(
    container::OptimizationContainer,
    ::T,
    ::U,
    name::String,
    linear_term::Float64,
    time_period::Int,
    tech_model::String,
) where {T <: InvestmentExpressionType, U <: PSIP.Technology}
    expr = get_expression(container, T(), U, tech_model)
    lin_cost = linear_term * expr[name, time_period]
    add_to_objective_investment_expression!(container, lin_cost)
    return lin_cost
end

########################################
####### BuildEnergyCapacity Cost #######
########################################

_storage_capital_cost(costs::PSIP.StorageCapitalCost, ::BuildEnergyCapacity) =
    PSIP.get_energy_capital_cost(costs, u"NU")
_storage_capital_cost(costs::PSIP.StorageCapitalCost, ::BuildChargeCapacity) =
    PSIP.get_charge_capital_cost(costs, u"NU")

function add_capital_cost!(
    container::OptimizationContainer,
    ::U,
    devices::Vector{T},
    ::V,
    tech_model::String,
) where {
    T <: PSIP.StorageTechnology,
    U <: Union{BuildEnergyCapacity, BuildChargeCapacity},
    V <: InvestmentTechnologyFormulation,
}
    curves = [
        _capital_cost_curves!(
            container,
            U(),
            d,
            _storage_capital_cost(PSIP.get_capital_costs(d), U()),
            tech_model,
        ) for d in devices
    ]
    _add_capital_cost_block_containers!(container, U(), devices, curves, tech_model)
    for (d, curve) in zip(devices, curves)
        _add_cost_to_objective!(container, U(), d, curve, V(), tech_model)
    end
    return
end

#######################################
####### BuildPowerCapacity Cost #######
#######################################

# Storage power capacity is symmetric and priced with the discharge capital cost
function get_power_capital_cost(
    technology::PSIP.Technology,
    capital_costs::PSIP.StorageCapitalCost,
)
    if PSIP.get_charge_capital_cost(capital_costs, u"NU") != PSY.LinearCurve(0.0)
        error(
            "Technology $(PSIP.get_name(technology)) has a charge capital cost, which is " *
            "not currently supported: storage power capacity is priced with the discharge capital cost.",
        )
    end
    return PSIP.get_discharge_capital_cost(capital_costs, u"NU")
end

_discharge_capital_cost(
    d::PSIP.StorageTechnology,
    costs,
    ::InvestmentTechnologyFormulation,
) = get_power_capital_cost(d, costs)
_discharge_capital_cost(
    ::PSIP.StorageTechnology,
    costs,
    ::Union{ContinuousAsymmetricInvestment, IntegerAsymmetricInvestment},
) = PSIP.get_discharge_capital_cost(costs, u"NU")

function add_capital_cost!(
    container::OptimizationContainer,
    ::U,
    devices::Vector{T},
    ::V,
    tech_model::String,
) where {
    T <: PSIP.StorageTechnology,
    U <: BuildPowerCapacity,
    V <: InvestmentTechnologyFormulation,
}
    curves = [
        _capital_cost_curves!(
            container,
            U(),
            d,
            _discharge_capital_cost(d, PSIP.get_capital_costs(d), V()),
            tech_model,
        ) for d in devices
    ]
    _add_capital_cost_block_containers!(container, U(), devices, curves, tech_model)
    for (d, curve) in zip(devices, curves)
        interconnection_cost =
            PSIP.get_interconnection_cost(PSIP.get_capital_costs(d), u"NU")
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

########################################
############ Colocated Costs ###########
########################################

function add_capital_cost!(
    container::OptimizationContainer,
    ::U,
    devices::Vector{T},
    ::V,
    tech_model::String,
) where {
    T <: PSIP.ColocatedSupplyStorageTechnology,
    U <: BuildInvestmentVariableType,
    V <: InvestmentTechnologyFormulation,
}
    curves = [
        _capital_cost_curves!(
            container,
            U(),
            d,
            first(get_capital_cost_data(d, U())),
            tech_model,
        ) for d in devices
    ]
    _add_capital_cost_block_containers!(container, U(), devices, curves, tech_model)
    for (d, curve) in zip(devices, curves)
        _, interconnection_cost = get_capital_cost_data(d, U())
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

function add_fixed_om_cost!(
    container::OptimizationContainer,
    ::U,
    devices::Vector{T},
    ::V,
    tech_model::String,
) where {
    T <: PSIP.ColocatedSupplyStorageTechnology,
    U <: CumulativeInvestmentExpressionType,
    V <: InvestmentTechnologyFormulation,
}
    for d in devices
        fixed_cost_data = get_operation_cost_data(d, U())
        _add_cost_to_objective!(container, U(), d, fixed_cost_data, V(), tech_model)
    end
    return
end
