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
    T <: PSIP.HydroTechnology{PSY.HydroDispatch},
    C <: BasicDispatch,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]
    foreach(check_hydro_capital_cost, devices)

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
) where {
    T <: PSIP.HydroTechnology{PSY.HydroDispatch},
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
    T <: PSIP.HydroTechnology{PSY.HydroDispatch},
    C <: BasicDispatchWithBudget,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]
    foreach(check_hydro_capital_cost, devices)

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

    add_expression!(container, VariableOMCost(), devices, C())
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
    T <: PSIP.HydroTechnology{PSY.HydroDispatch},
    C <: BasicDispatchWithBudget,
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
        HydroEnergyBudgetConstraint(),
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
    ::ArgumentConstructStage,
    ::OperationCostModel,
    tech_type::Type{T},
    tech_formulation::Type{C},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.HydroTechnology{PSY.HydroDispatch},
    C <: FixedOutput,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]
    foreach(check_hydro_capital_cost, devices)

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

    add_expression!(container, VariableOMCost(), devices, C())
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
    T <: PSIP.HydroTechnology{PSY.HydroDispatch},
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
    ::ArgumentConstructStage,
    ::CapitalCostModel,
    tech_type::Type{T},
    tech_formulation::Type{B},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    B <: ContinuousInvestment,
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
    T <: PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    B <: ContinuousAsymmetricInvestment,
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
    ::OperationCostModel,
    tech_type::Type{T},
    tech_formulation::Type{C},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    C <: CyclicalStorageDispatch,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    add_variable!(container, ActiveInPowerVariable(), devices, C())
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
    ::ModelConstructStage,
    ::CapitalCostModel,
    tech_type::Type{T},
    tech_formulation::Type{B},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    B <: ContinuousInvestment,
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
    T <: PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    B <: ContinuousAsymmetricInvestment,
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

    add_constraints!(container, StorageDurationLowerBoundConstraint(), devices, B())
    add_constraints!(container, StorageDurationUpperBoundConstraint(), devices, B())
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
) where {
    T <: PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    C <: CyclicalStorageDispatch,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    objective_function!(container, devices, C())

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
    )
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
    T <: PSIP.HydroTechnology{PSY.HydroTurbine},
    B <: ContinuousInvestment,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    add_variable!(container, BuildCapacity(), devices, B())
    add_variable!(container, BuildEnergyCapacity(), devices, B())

    add_expression!(container, CapacityAdditions(), devices, B())
    add_expression!(container, EnergyCapacityAdditions(), devices, B())

    add_expression!(container, p, CumulativeCapacity(), devices, B())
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
    ::OperationCostModel,
    tech_type::Type{T},
    tech_formulation::Type{C},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.HydroTechnology{PSY.HydroTurbine},
    C <: ReservoirDispatch,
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
    add_variable!(container, WaterSpillageVariable(), devices, C())
    add_variable!(container, StateOfChargeVariable(), devices, C())

    add_to_expression!(container, EnergyBalance(), devices, C(), transport_model)

    add_expression!(container, WeightedEnergyGeneration(), devices, C())

    add_expression!(container, VariableOMCost(), devices, C())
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
    T <: PSIP.HydroTechnology{PSY.HydroTurbine},
    B <: ContinuousInvestment,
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
        MinimumCumulativeCapacity(),
        CumulativeCapacity(),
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
    ::OperationCostModel,
    tech_type::Type{T},
    tech_formulation::Type{C},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    tech_model_vector::Vector{X},
) where {
    T <: PSIP.HydroTechnology{PSY.HydroTurbine},
    C <: ReservoirDispatch,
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

    add_constraints!(
        container,
        HydroMinimumOutflowConstraint(),
        ActivePowerVariable(),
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
    T <: PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    C <: LinkedStorageDispatch,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    add_variable!(container, ActiveInPowerVariable(), devices, C())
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
) where {
    T <: PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    C <: LinkedStorageDispatch,
    X <: TechnologyModel,
}
    devices = [PSIP.get_technology(T, p, n) for n in names]

    objective_function!(container, devices, C())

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
    T <: PSIP.HydroTechnology{PSY.HydroTurbine},
    C <: LinkedReservoirDispatch,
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
    add_variable!(container, WaterSpillageVariable(), devices, C())
    add_variable!(container, StateOfChargeVariable(), devices, C())

    add_variable!(container, InterPeriodStateOfChargeVariable(), devices, C())
    add_variable!(container, IntraPeriodMaxStateOfChargeVariable(), devices, C())
    add_variable!(container, IntraPeriodMinStateOfChargeVariable(), devices, C())

    add_to_expression!(container, EnergyBalance(), devices, C(), transport_model)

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
) where {
    T <: PSIP.HydroTechnology{PSY.HydroTurbine},
    C <: LinkedReservoirDispatch,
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

    add_constraints!(
        container,
        HydroMinimumOutflowConstraint(),
        ActivePowerVariable(),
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
    return
end
