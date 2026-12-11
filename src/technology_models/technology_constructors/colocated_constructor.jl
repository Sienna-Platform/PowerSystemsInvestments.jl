function construct_technologies!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ArgumentConstructStage,
    ::CapitalCostModel,
    tech_type::Type{T},
    tech_formulation::Type{B},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.ColocatedSupplyStorageTechnology,
    B <: InvestmentTechnologyFormulation,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    add_variable!(container, BuildEnergyCapacity(), devices, B())
    add_variable!(container, BuildPowerCapacity(), devices, B())
    add_variable!(container, BuildSupplyCapacity(), devices, B())
    add_variable!(container, BuildInverterCapacity(), devices, B())

    add_expression!(
        container,
        p,
        CumulativePowerCapacity(),
        BuildPowerCapacity(),
        devices,
        B(),
    )
    add_expression!(
        container,
        p,
        CumulativeEnergyCapacity(),
        BuildEnergyCapacity(),
        devices,
        B(),
    )
    add_expression!(
        container,
        p,
        CumulativeSupplyCapacity(),
        BuildSupplyCapacity(),
        devices,
        B(),
    )
    add_expression!(
        container,
        p,
        CumulativeInverterCapacity(),
        BuildInverterCapacity(),
        devices,
        B(),
    )

    add_expression!(container, CapitalCostExpression(), devices, B())
    add_expression!(container, FixedOperationModelCost(), devices, B())
    return
end

function construct_technologies!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ArgumentConstructStage,
    model::OperationCostModel,
    tech_type::Type{T},
    tech_formulation::Type{C},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.ColocatedSupplyStorageTechnology,
    C <: OperationsColocatedFormulation,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    add_variable!(container, ActiveInPowerVariable(), devices, C())
    add_variable!(container, ActiveOutPowerVariable(), devices, C())
    add_variable!(container, ActivePowerChargeVariable(), devices, C())
    add_variable!(container, ActivePowerDischargeVariable(), devices, C())
    add_variable!(container, ActivePowerSupplyVariable(), devices, C())

    add_variable!(container, StateOfChargeVariable(), devices, C())

    add_to_expression!(
        container,
        EnergyBalance(),
        ActiveInPowerVariable(),
        devices,
        C(),
        transport_model,
    )
    add_to_expression!(
        container,
        EnergyBalance(),
        ActiveOutPowerVariable(),
        devices,
        C(),
        transport_model,
    )

    add_expression!(container, WeightedEnergyGeneration(), devices, C())

    add_expression!(container, VariableOMCost(), devices, C())
    return
end

function construct_technologies!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ArgumentConstructStage,
    model::FeasibilityModel,
    tech_type::Type{T},
    tech_formulation::Type{D},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.ColocatedSupplyStorageTechnology,
    D <: FeasibilityTechnologyFormulation,
    X <: TechnologyModel,
}
    return
end

function construct_technologies!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ModelConstructStage,
    model::CapitalCostModel,
    tech_type::Type{T},
    tech_formulation::Type{B},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.ColocatedSupplyStorageTechnology,
    B <: InvestmentTechnologyFormulation,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    objective_function!(container, devices, B())

    add_constraints!(
        container,
        CumulativePowerCapacityLimit(),
        CumulativePowerCapacity(),
        devices,
        B(),
    )

    add_constraints!(
        container,
        CumulativeEnergyCapacityLimit(),
        CumulativeEnergyCapacity(),
        devices,
        B(),
    )

    add_constraints!(
        container,
        CumulativeSupplyCapacityLimit(),
        CumulativeSupplyCapacity(),
        devices,
        B(),
    )

    add_constraints!(
        container,
        CumulativeInverterCapacityLimit(),
        CumulativeInverterCapacity(),
        devices,
        B(),
    )

    # TODO: Implement Constraints on Ratio Energy vs Power
    return
end

function construct_technologies!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ModelConstructStage,
    model::OperationCostModel,
    tech_type::Type{T},
    tech_formulation::Type{C},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.ColocatedSupplyStorageTechnology,
    C <: OperationsColocatedFormulation,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    objective_function!(container, devices, C())

    add_constraints!(
        container,
        InputActivePowerVariableLimitsConstraint(),
        ActiveInPowerVariable(),
        CumulativeInverterCapacity(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        OutputActivePowerVariableLimitsConstraint(),
        ActiveOutPowerVariable(),
        CumulativeInverterCapacity(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        ActivePowerDischargeVariableLimitsConstraint(),
        ActivePowerDischargeVariable(),
        CumulativePowerCapacity(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        ActivePowerChargeVariableLimitsConstraint(),
        ActivePowerChargeVariable(),
        CumulativePowerCapacity(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        StateOfChargeLimitsConstraint(),
        StateOfChargeVariable(),
        CumulativeEnergyCapacity(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        EnergyBalanceConstraint(),
        StateOfChargeVariable(),
        devices,
        C(),
    )

    add_constraints!(
        container,
        ActivePowerSupplyVariableLimitsConstraint(),
        ActivePowerSupplyVariable(),
        CumulativeSupplyCapacity(),
        devices,
        C(),
        tech_model_vector,
    )
    add_constraints!(container, ColocatedInternalBalanceConstraint(), devices, C())
    return
end

function construct_technologies!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ModelConstructStage,
    model::FeasibilityModel,
    tech_type::Type{T},
    tech_formulation::Type{D},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.ColocatedSupplyStorageTechnology,
    D <: FeasibilityTechnologyFormulation,
    X <: TechnologyModel,
}
    return
end
