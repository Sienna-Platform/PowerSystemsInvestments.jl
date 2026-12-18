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
    T <: PSIP.GenerationTechnology,
    B <:
    Union{ContinuousInvestment, IntegerInvestment, BinaryInvestment, RetrofitInvestment},
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    add_variable!(container, BuildCapacity(), devices, B())

    add_expression!(container, CapacityAdditions(), devices, B())

    add_expression!(container, p, CumulativeCapacity(), devices, B())

    add_expression!(container, CapitalCostExpression(), devices, B())
    add_expression!(container, FixedOperationModelCost(), devices, B())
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
) where {T <: PSIP.SupplyTechnology, C <: BasicDispatch, X <: TechnologyModel}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    add_variable!(container, ActivePowerVariable(), devices, C())
    add_variable!(
        container,
        PiecewiseCostSegmentVariable(),
        ActivePowerVariable(),
        devices,
        C(),
    )

    add_to_expression!(container, EnergyBalance(), devices, C(), transport_model)

    add_expression!(container, WeightedEnergyGeneration(), devices, C())

    add_expression!(container, FuelConsumptionExpression(), devices, C())

    add_expression!(container, VariableOMCost(), devices, C())
    add_expression!(container, FuelCost(), devices, C())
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
) where {
    T <: Union{
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        PSIP.SupplyTechnology{PSY.RenewableNonDispatch},
    },
    C <: FixedOutput,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    add_variable!(container, ActivePowerVariable(), devices, C())
    add_variable!(
        container,
        PiecewiseCostSegmentVariable(),
        ActivePowerVariable(),
        devices,
        C(),
    )

    add_to_expression!(container, EnergyBalance(), devices, C(), transport_model)

    add_expression!(container, WeightedEnergyGeneration(), devices, C())

    add_expression!(container, FuelConsumptionExpression(), devices, C())

    add_expression!(container, VariableOMCost(), devices, C())
    add_expression!(container, FuelCost(), devices, C())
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
) where {
    T <: PSIP.SupplyTechnology{PSY.ThermalStandard},
    C <: ContinuousThermalCommitment,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    add_variable!(container, ActivePowerVariable(), devices, C())
    add_variable!(
        container,
        PiecewiseCostSegmentVariable(),
        ActivePowerVariable(),
        devices,
        C(),
    )

    add_variable!(container, CommittedCapacityVariable(), devices, C())
    add_variable!(container, StartUpCapacityVariable(), devices, C())
    add_variable!(container, ShutDownCapacityVariable(), devices, C())

    add_to_expression!(container, EnergyBalance(), devices, C(), transport_model)

    add_expression!(container, WeightedEnergyGeneration(), devices, C())

    add_expression!(container, FuelConsumptionExpression(), devices, C())
    add_to_expression!(container, FuelConsumptionExpression(), devices, C())

    add_expression!(container, VariableOMCost(), devices, C())
    add_expression!(container, FuelCost(), devices, C())
    add_expression!(container, StartUpCost(), devices, C())
    add_expression!(container, ShutDownCost(), devices, C())
    return
end

function construct_technologies!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ArgumentConstructStage,
    ::FeasibilityModel,
    tech_type::Type{T},
    tech_formulation::Type{D},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.GenerationTechnology,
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
    T <: PSIP.GenerationTechnology,
    B <: InvestmentTechnologyFormulation,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    objective_function!(container, devices, B())

    add_constraints!(
        container,
        CumulativeCapacityLimit(),
        CumulativeCapacity(),
        devices,
        B(),
    )
    add_constraints!(
        container,
        SingleUnitInvestmentConstraint(),
        BuildCapacity(),
        devices,
        B(),
    )
    add_constraints!(
        container,
        MinimumCumulativeCapacity(),
        CumulativeCapacity(),
        devices,
        B(),
    )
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
) where {T <: PSIP.SupplyTechnology, C <: BasicDispatch, X <: TechnologyModel}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    objective_function!(container, devices, C())

    add_constraints!(
        container,
        PiecewiseCostOutputConstraint(),
        ActivePowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        PiecewiseCostSegmentLimitConstraint(),
        ActivePowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        ActivePowerLimitsConstraint(),
        ActivePowerVariable(),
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
    model::OperationCostModel,
    tech_type::Type{T},
    tech_formulation::Type{C},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.SupplyTechnology{PSY.RenewableDispatch},
    C <: BasicDispatch,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]
    objective_function!(container, devices, C())

    add_constraints!(
        container,
        PiecewiseCostOutputConstraint(),
        ActivePowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        PiecewiseCostSegmentLimitConstraint(),
        ActivePowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )
    add_constraints!(
        container,
        ActivePowerLimitsConstraint(),
        ActivePowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )
    add_curtailment_cost!(container, p, devices, C(), tech_model_vector)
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
    T <: Union{
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        PSIP.SupplyTechnology{PSY.RenewableNonDispatch},
    },
    C <: FixedOutput,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    objective_function!(container, devices, C())

    add_constraints!(
        container,
        PiecewiseCostOutputConstraint(),
        ActivePowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        PiecewiseCostSegmentLimitConstraint(),
        ActivePowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        ActivePowerLimitsConstraint(),
        ActivePowerVariable(),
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
    model::OperationCostModel,
    tech_type::Type{T},
    tech_formulation::Type{C},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.SupplyTechnology{PSY.ThermalStandard},
    C <: ContinuousThermalCommitment,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    objective_function!(container, devices, C())

    add_constraints!(
        container,
        PiecewiseCostOutputConstraint(),
        ActivePowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        PiecewiseCostSegmentLimitConstraint(),
        ActivePowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        ActivePowerLimitsConstraint(),
        ActivePowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        MinimumUpTimeConstraint(),
        CommittedCapacityVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        MinimumDownTimeConstraint(),
        CommittedCapacityVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        RampRateConstraint(),
        ActivePowerVariable(),
        devices,
        C(),
        tech_model_vector,
    )

    add_constraints!(
        container,
        CommittedCapacityTrackingConstraint(),
        CommittedCapacityVariable(),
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
    T <: PSIP.GenerationTechnology,
    D <: FeasibilityTechnologyFormulation,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    # TODO: Feasibility models

    return
end
