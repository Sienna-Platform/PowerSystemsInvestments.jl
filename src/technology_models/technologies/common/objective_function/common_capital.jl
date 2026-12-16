# Capital cost curve of each investment period: a time series curve is read at the first date
# of the period
_capital_cost_curves(
    container::OptimizationContainer,
    ::PSIP.Technology,
    curve::IS.ValueCurve,
) = fill(curve, length(get_investment_time_steps(IOM.get_time_mapping(container))))

function _capital_cost_curves(
    container::OptimizationContainer,
    technology::PSIP.Technology,
    curve::IS.TimeSeriesValueCurve,
)
    return [
        IS.build_static_curve(curve, technology, Dates.DateTime(first(period))) for
        period in get_investment_time_stamps(IOM.get_time_mapping(container))
    ]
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
        _capital_cost_curves(
            container,
            d,
            PSIP.get_capital_cost(PSIP.get_capital_costs(d), u"NU"),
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
        _capital_cost_curves(
            container,
            d,
            _storage_capital_cost(PSIP.get_capital_costs(d), U()),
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
        _capital_cost_curves(
            container,
            d,
            _discharge_capital_cost(d, PSIP.get_capital_costs(d), V()),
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
    # TODO: time series capital costs of co-located technologies are untested
    curves = [
        _capital_cost_curves(container, d, first(get_capital_cost_data(d, U()))) for
        d in devices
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
