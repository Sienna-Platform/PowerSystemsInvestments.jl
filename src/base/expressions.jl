abstract type InvestmentExpressionType <: ExpressionType end
abstract type OperationsExpressionType <: ExpressionType end

abstract type CumulativeInvestmentExpressionType <: InvestmentExpressionType end

struct SupplyTotal <: OperationsExpressionType end
struct DemandTotal <: OperationsExpressionType end
struct EnergyBalance <: OperationsExpressionType end
struct DemandExpression <: OperationsExpressionType end
struct PTDFBranchFlow <: OperationsExpressionType end

# Always created, so they can be read from the results and reused by requirement models
# (see `requirement_models/energy_share_requirement.jl`)
struct WeightedEnergyGeneration <: OperationsExpressionType end
struct WeightedEnergyDemand <: OperationsExpressionType end
struct WeightedEnergyShareGeneration <: OperationsExpressionType end
struct WeightedEnergyShareDemand <: OperationsExpressionType end
struct WeightedCarbonEmissions <: OperationsExpressionType end

struct CapacityAdditions <: InvestmentExpressionType end
struct PowerCapacityAdditions <: InvestmentExpressionType end
struct EnergyCapacityAdditions <: InvestmentExpressionType end
struct ChargeCapacityAdditions <: InvestmentExpressionType end

# For supply, MW in service at the start of the period after builds, retrofits and retirements.
struct CumulativeCapacity <: CumulativeInvestmentExpressionType end

struct CumulativePowerCapacity <: CumulativeInvestmentExpressionType end
struct CumulativeEnergyCapacity <: CumulativeInvestmentExpressionType end
struct CumulativeChargeCapacity <: CumulativeInvestmentExpressionType end
struct CumulativeSupplyCapacity <: CumulativeInvestmentExpressionType end
struct CumulativeInverterCapacity <: CumulativeInvestmentExpressionType end

struct CapitalCostExpression <: InvestmentExpressionType end
struct FixedOperationModelCost <: InvestmentExpressionType end

struct TotalCapitalCost <: ExpressionType end
# Source capacity converted by retrofits up to each investment period (MW of source)
struct RetrofitCapacity <: ExpressionType end
# Source MW converted from each generator across all retrofit options in each investment period
struct GeneratorRetrofitCapacity <: ExpressionType end
# Remaining source MW scheduled to retire in each planned retirement year
struct ScheduledRetirementCapacity <: ExpressionType end
# Original generator MW the model chooses to retire in each investment period
struct EndogenousRetirementCapacity <: InvestmentExpressionType end

struct VariableOMCost <: OperationsExpressionType end
struct CurtailmentCost <: OperationsExpressionType end
# Value of the product of an end-use technology, a negative operating cost
struct ProductRevenue <: OperationsExpressionType end

struct FuelConsumptionExpression <: OperationsExpressionType end

struct FuelCost <: OperationsExpressionType end

struct StartUpCost <: OperationsExpressionType end

struct ShutDownCost <: OperationsExpressionType end

should_write_resulting_value(::Type{CapacityAdditions}) = true
should_write_resulting_value(::Type{EndogenousRetirementCapacity}) = true
should_write_resulting_value(::Type{PowerCapacityAdditions}) = true
should_write_resulting_value(::Type{EnergyCapacityAdditions}) = true
should_write_resulting_value(::Type{ChargeCapacityAdditions}) = true

should_write_resulting_value(::Type{CumulativeCapacity}) = true
should_write_resulting_value(::Type{CumulativePowerCapacity}) = true
should_write_resulting_value(::Type{CumulativeEnergyCapacity}) = true
should_write_resulting_value(::Type{CumulativeChargeCapacity}) = true
should_write_resulting_value(::Type{CumulativeSupplyCapacity}) = true
should_write_resulting_value(::Type{CumulativeInverterCapacity}) = true

should_write_resulting_value(::Type{WeightedEnergyGeneration}) = true
should_write_resulting_value(::Type{WeightedEnergyDemand}) = true
should_write_resulting_value(::Type{WeightedEnergyShareGeneration}) = true
should_write_resulting_value(::Type{WeightedEnergyShareDemand}) = true
should_write_resulting_value(::Type{WeightedCarbonEmissions}) = true

should_write_resulting_value(::Type{CapitalCostExpression}) = true
should_write_resulting_value(::Type{FixedOperationModelCost}) = true
should_write_resulting_value(::Type{VariableOMCost}) = true
should_write_resulting_value(::Type{FuelConsumptionExpression}) = true
should_write_resulting_value(::Type{FuelCost}) = true
should_write_resulting_value(::Type{CurtailmentCost}) = true
should_write_resulting_value(::Type{StartUpCost}) = true
should_write_resulting_value(::Type{ShutDownCost}) = true
