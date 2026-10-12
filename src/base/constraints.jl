### Investment Constraints ###

# Minimum and maximum of a cumulative capacity in every investment period
abstract type CumulativeInvestmentLimitConstraint <: ConstraintType end

struct CumulativeCapacityLimit <: CumulativeInvestmentLimitConstraint end

struct SingleUnitInvestmentConstraint <: ConstraintType end

struct RetrofitPotentialConstraint <: ConstraintType end

struct CumulativePowerCapacityLimit <: CumulativeInvestmentLimitConstraint end

struct CumulativeEnergyCapacityLimit <: CumulativeInvestmentLimitConstraint end

struct CumulativeSupplyCapacityLimit <: CumulativeInvestmentLimitConstraint end

struct CumulativeInverterCapacityLimit <: CumulativeInvestmentLimitConstraint end

struct StorageDurationLowerBoundConstraint <: ConstraintType end

struct StorageDurationUpperBoundConstraint <: ConstraintType end

### Operations Constraints ###

abstract type OperationVariableLimitsConstraintType <: ConstraintType end

struct SupplyDemandBalance <: ConstraintType end

struct SingleRegionBalanceConstraint <: ConstraintType end

struct MultiRegionBalanceConstraint <: ConstraintType end

"""
Energy balance at each node and operational time step, used with
[`NodalBalanceModel`](@ref): the [`EnergyBalance`](@ref) expression must equal zero.
"""
struct NodalBalanceConstraint <: ConstraintType end

struct IslandBalanceConstraint <: ConstraintType end

struct NetworkFlowConstraint <: ConstraintType end

struct FlowRateConstraint <: ConstraintType end

struct NewCorridorBuiltConstraint <: ConstraintType end

struct VirtualTransactionLimitConstraint <: ConstraintType end

struct UnitLineBuiltConstraint <: ConstraintType end

struct ActivePowerLimitsConstraint <: OperationVariableLimitsConstraintType end

"""
Limits the energy dispatched by a hydro technology over a representative period to a
fraction of its installed capacity. Added by [`BasicDispatchWithBudget`](@ref).
"""
struct HydroEnergyBudgetConstraint <: OperationVariableLimitsConstraintType end

struct FlowActivePowerLowerBoundConstraint <: OperationVariableLimitsConstraintType end

struct FlowActivePowerUpperBoundConstraint <: OperationVariableLimitsConstraintType end

struct OutputActivePowerVariableLimitsConstraint <: OperationVariableLimitsConstraintType end

struct InputActivePowerVariableLimitsConstraint <: OperationVariableLimitsConstraintType end

struct ActivePowerDischargeVariableLimitsConstraint <: OperationVariableLimitsConstraintType end

struct ActivePowerChargeVariableLimitsConstraint <: OperationVariableLimitsConstraintType end

struct ActivePowerSupplyVariableLimitsConstraint <: OperationVariableLimitsConstraintType end

struct StateOfChargeLimitsConstraint <: OperationVariableLimitsConstraintType end

struct ColocatedInternalBalanceConstraint <: ConstraintType end

struct EnergyBalanceConstraint <: ConstraintType end

struct SingleRegionBalanceFeasibilityConstraint <: ConstraintType end

struct MultiRegionBalanceFeasibilityConstraint <: ConstraintType end

struct CommittedCapacityLimitConstraint <: OperationVariableLimitsConstraintType end

struct MinimumUpTimeConstraint <: OperationVariableLimitsConstraintType end

struct MinimumDownTimeConstraint <: OperationVariableLimitsConstraintType end

struct RampRateConstraint <: OperationVariableLimitsConstraintType end

struct CommittedCapacityTrackingConstraint <: OperationVariableLimitsConstraintType end

struct DemandBacklogConstraint <: ConstraintType end

struct DemandDelayConstraint <: ConstraintType end

struct DemandAdvanceConstraint <: ConstraintType end

struct DemandDeferralLimitConstraint <: ConstraintType end

### Requirement Constraints ###

"""
Requires the weighted generation of the technologies that contribute to an energy share
requirement to be at least a fraction of the weighted demand it applies to. Added by
[`RequirementEnergyShare`](@ref).
"""
struct EnergyShareRequirementConstraint <: ConstraintType end

struct CarbonCapConstraint <: ConstraintType end

struct CapacityReserveMarginConstraint <: ConstraintType end

struct CapacityRequirementConstraint <: ConstraintType end

struct HourlyMatchingConstraint <: ConstraintType end
