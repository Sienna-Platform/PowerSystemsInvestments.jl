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
    T <: PSIP.StorageTechnology,
    B <: InvestmentTechnologyFormulation,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    add_variable!(container, BuildEnergyCapacity(), devices, B())
    add_variable!(container, BuildPowerCapacity(), devices, B())

    add_expression!(container, PowerCapacityAdditions(), devices, B())
    add_expression!(container, EnergyCapacityAdditions(), devices, B())

    add_expression!(container, p, CumulativePowerCapacity(), devices, B())
    add_expression!(container, p, CumulativeEnergyCapacity(), devices, B())

    add_expression!(container, CapitalCostExpression(), devices, B())
    add_expression!(container, FixedOperationModelCost(), devices, B())
    return
end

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
    T <: PSIP.StorageTechnology,
    B <: Union{ContinuousAsymmetricInvestment, IntegerAsymmetricInvestment},
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    add_variable!(container, BuildEnergyCapacity(), devices, B())
    add_variable!(container, BuildPowerCapacity(), devices, B())
    add_variable!(container, BuildChargeCapacity(), devices, B())

    add_expression!(container, PowerCapacityAdditions(), devices, B())
    add_expression!(container, EnergyCapacityAdditions(), devices, B())
    add_expression!(container, ChargeCapacityAdditions(), devices, B())

    add_expression!(container, p, CumulativePowerCapacity(), devices, B())
    add_expression!(container, p, CumulativeEnergyCapacity(), devices, B())
    add_expression!(container, p, CumulativeChargeCapacity(), devices, B())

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
    T <: PSIP.StorageTechnology,
    C <: OperationsStorageFormulation,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    add_variable!(container, ActiveInPowerVariable(), devices, C())
    add_variable!(
        container,
        PiecewiseCostSegmentVariable(),
        ActiveInPowerVariable(),
        devices,
        C(),
    )
    add_variable!(container, ActiveOutPowerVariable(), devices, C())
    add_variable!(
        container,
        PiecewiseCostSegmentVariable(),
        ActiveOutPowerVariable(),
        devices,
        C(),
    )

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
    T <: PSIP.StorageTechnology,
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
    T <: PSIP.StorageTechnology,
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

    add_constraints!(container, StorageDurationLowerBoundConstraint(), devices, B())
    add_constraints!(container, StorageDurationUpperBoundConstraint(), devices, B())
    return
end

function construct_technologies!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ModelConstructStage,
    ::CapitalCostModel,
    tech_type::Type{T},
    tech_formulation::Type{B},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.StorageTechnology,
    B <: Union{ContinuousAsymmetricInvestment, IntegerAsymmetricInvestment},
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
        CumulativeChargeCapacityLimit(),
        CumulativeChargeCapacity(),
        devices,
        B(),
    )

    add_constraints!(container, StorageDurationLowerBoundConstraint(), devices, B())
    add_constraints!(container, StorageDurationUpperBoundConstraint(), devices, B())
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
    T <: PSIP.StorageTechnology,
    C <: OperationsStorageFormulation,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    objective_function!(container, devices, C())

    add_constraints!(
        container,
        PiecewiseCostOutputConstraint(),
        ActiveInPowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        PiecewiseCostSegmentLimitConstraint(),
        ActiveInPowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        PiecewiseCostOutputConstraint(),
        ActiveOutPowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        PiecewiseCostSegmentLimitConstraint(),
        ActiveOutPowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        InputActivePowerVariableLimitsConstraint(),
        ActiveInPowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        OutputActivePowerVariableLimitsConstraint(),
        ActiveOutPowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        StateOfChargeLimitsConstraint(),
        StateOfChargeVariable(),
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
        tech_model_vector,
    )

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
    T <: PSIP.StorageTechnology,
    D <: FeasibilityTechnologyFormulation,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    # TODO: Feasibility models
    return
end

function construct_technologies!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ArgumentConstructStage,
    ::OperationCostModel,
    tech_type::Type{T},
    tech_formulation::Type{C},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {T <: PSIP.StorageTechnology, C <: LinkedStorageDispatch, X <: TechnologyModel}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    add_variable!(container, ActiveInPowerVariable(), devices, C())
    add_variable!(
        container,
        PiecewiseCostSegmentVariable(),
        ActiveInPowerVariable(),
        devices,
        C(),
    )
    add_variable!(container, ActiveOutPowerVariable(), devices, C())
    add_variable!(
        container,
        PiecewiseCostSegmentVariable(),
        ActiveOutPowerVariable(),
        devices,
        C(),
    )

    add_variable!(container, StateOfChargeVariable(), devices, C())

    add_variable!(container, InterPeriodStateOfChargeVariable(), devices, C())
    add_variable!(container, IntraPeriodMaxStateOfChargeVariable(), devices, C())
    add_variable!(container, IntraPeriodMinStateOfChargeVariable(), devices, C())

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
    ::ModelConstructStage,
    ::OperationCostModel,
    tech_type::Type{T},
    tech_formulation::Type{C},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {T <: PSIP.StorageTechnology, C <: LinkedStorageDispatch, X <: TechnologyModel}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    objective_function!(container, devices, C())

    add_constraints!(
        container,
        PiecewiseCostOutputConstraint(),
        ActiveInPowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        PiecewiseCostSegmentLimitConstraint(),
        ActiveInPowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        PiecewiseCostOutputConstraint(),
        ActiveOutPowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        PiecewiseCostSegmentLimitConstraint(),
        ActiveOutPowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        InputActivePowerVariableLimitsConstraint(),
        ActiveInPowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        OutputActivePowerVariableLimitsConstraint(),
        ActiveOutPowerVariable(),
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
        tech_model_vector,
    )

    add_constraints!(
        container,
        InterPeriodStateOfChargeConstraint(),
        devices,
        C(),
        tech_model_vector,
    )
    return
end
