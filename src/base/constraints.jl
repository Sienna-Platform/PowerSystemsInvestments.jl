### Investment Constraints ###

abstract type CumulativeInvestmentLimitConstraint <: ConstraintType end

struct CumulativeCapacityLimit <: CumulativeInvestmentLimitConstraint end

struct SingleUnitInvestmentConstraint <: ConstraintType end
struct MinimumCumulativeCapacity <: ConstraintType end

struct RetrofitPotentialConstraint <: ConstraintType end
struct EndogenousRetirementConstraint <: ConstraintType end

struct CumulativePowerCapacityLimit <: CumulativeInvestmentLimitConstraint end

struct CumulativeEnergyCapacityLimit <: CumulativeInvestmentLimitConstraint end

struct CumulativeChargeCapacityLimit <: CumulativeInvestmentLimitConstraint end

struct CumulativeSupplyCapacityLimit <: CumulativeInvestmentLimitConstraint end

struct CumulativeInverterCapacityLimit <: CumulativeInvestmentLimitConstraint end

struct StorageDurationLowerBoundConstraint <: ConstraintType end

struct CapitalCostBlockBuildConstraint <: ConstraintType end

struct CapitalCostBlockLimitConstraint <: ConstraintType end

struct StorageDurationUpperBoundConstraint <: ConstraintType end

### Operations Constraints ###

abstract type OperationVariableLimitsConstraintType <: ConstraintType end

struct SupplyDemandBalance <: ConstraintType end

struct SingleRegionBalanceConstraint <: ConstraintType end

struct MultiRegionBalanceConstraint <: ConstraintType end

struct NodalBalanceConstraint <: ConstraintType end

struct IslandBalanceConstraint <: ConstraintType end

struct NetworkFlowConstraint <: ConstraintType end

struct FlowRateConstraint <: ConstraintType end

struct NewCorridorBuiltConstraint <: ConstraintType end

struct VirtualTransactionLimitConstraint <: ConstraintType end

struct UnitLineBuiltConstraint <: ConstraintType end

struct ActivePowerLimitsConstraint <: OperationVariableLimitsConstraintType end

struct HydroEnergyBudgetConstraint <: OperationVariableLimitsConstraintType end

struct HydroMinimumOutflowConstraint <: OperationVariableLimitsConstraintType end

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

struct InterPeriodStateOfChargeConstraint <: ConstraintType end

struct MinimumUpTimeConstraint <: OperationVariableLimitsConstraintType end

struct MinimumDownTimeConstraint <: OperationVariableLimitsConstraintType end

struct RampRateConstraint <: OperationVariableLimitsConstraintType end

struct PiecewiseCostOutputConstraint <: ConstraintType end
struct PiecewiseCostSegmentLimitConstraint <: OperationVariableLimitsConstraintType end

struct CommittedCapacityTrackingConstraint <: OperationVariableLimitsConstraintType end

struct DemandBacklogConstraint <: ConstraintType end

struct DemandDelayConstraint <: ConstraintType end

struct DemandAdvanceConstraint <: ConstraintType end

struct DemandDeferralLimitConstraint <: ConstraintType end

### Requirement Constraints ###

struct EnergyShareRequirementConstraint <: ConstraintType end

struct CarbonCapConstraint <: ConstraintType end

struct CapacityReserveMarginConstraint <: ConstraintType end

struct HydroReserveCreditConstraint <: ConstraintType end

struct CapacityRequirementConstraint <: ConstraintType end

struct HourlyMatchingConstraint <: ConstraintType end
