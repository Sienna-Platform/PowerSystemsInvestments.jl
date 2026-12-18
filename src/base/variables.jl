abstract type InvestmentVariableType <: VariableType end
abstract type OperationsVariableType <: VariableType end
abstract type FeasibilityVariableType <: VariableType end

### Investment Variables ###

abstract type BuildInvestmentVariableType <: InvestmentVariableType end

"""
Total installed capacity for a technology
"""
struct BuildCapacity <: BuildInvestmentVariableType end

"""
Total installed capacity for a technology
"""
struct BuildPowerCapacity <: BuildInvestmentVariableType end

"""
Total installed capacity for a technology
"""
struct BuildEnergyCapacity <: BuildInvestmentVariableType end

"""
Charge capacity built for a storage technology with asymmetric investment
"""
struct BuildChargeCapacity <: BuildInvestmentVariableType end

"""
Capacity built in one block of a piecewise capital cost (MW, or MWh for storage energy)
"""
struct CapitalCostBlockVariable <: InvestmentVariableType end

"""
Capacity of the supply technology of a co-located technology
"""
struct BuildSupplyCapacity <: BuildInvestmentVariableType end
"""
TODO
"""
struct BuildInverterCapacity <: BuildInvestmentVariableType end

### Operations Variables ###

"""
Dispatch of a technology at a timepoint
"""
struct ActivePowerVariable <: OperationsVariableType end

"""
Hydro dispatch (MW) credited toward a capacity reserve margin in the target year.
"""
struct HydroReserveCreditVariable <: OperationsVariableType end

"""
Dispatch of a technology at a timepoint
"""
struct ActiveInPowerVariable <: OperationsVariableType end

"""
Dispatch of a technology at a timepoint
"""
struct ActiveOutPowerVariable <: OperationsVariableType end

"""
energy stored in Storage technology at a timepoint
"""
struct StateOfChargeVariable <: OperationsVariableType end

"""
Water released from a hydro reservoir without generating, in MW of turbine output
"""
struct WaterSpillageVariable <: OperationsVariableType end

"""
Output in one segment of a piecewise variable cost (MW)
"""
struct PiecewiseCostSegmentVariable <: OperationsVariableType end

"""
Storage level at the start of each run of consecutive periods with the same representative
period under a linked storage formulation
"""
struct InterPeriodStateOfChargeVariable <: OperationsVariableType end

"""
Highest storage level within a representative period, relative to its start
"""
struct IntraPeriodMaxStateOfChargeVariable <: OperationsVariableType end

"""
Lowest storage level within a representative period, relative to its start
"""
struct IntraPeriodMinStateOfChargeVariable <: OperationsVariableType end

"""
Dispatch of a technology at a timepoint
"""
struct ActivePowerChargeVariable <: OperationsVariableType end

"""
Dispatch of a technology at a timepoint
"""
struct ActivePowerDischargeVariable <: OperationsVariableType end

"""
Dispatch of the supply technology of a co-located technology at a timepoint
"""
struct ActivePowerSupplyVariable <: OperationsVariableType end

"""
Struct to dispatch the creation of bidirectional Active Power Flow Variables
"""
struct FlowActivePowerVariable <: OperationsVariableType end

"""
Flow from the start to the end of a transport technology
"""
struct FlowActivePowerFromToVariable <: OperationsVariableType end

"""
Flow from the end to the start of a transport technology
"""
struct FlowActivePowerToFromVariable <: OperationsVariableType end

"""
Amount of installed capacity that has been committed for dispatch at a timepoint
"""
struct CommittedCapacityVariable <: OperationsVariableType end

"""
Amount of capacity that has been shut down at a timepoint
"""
struct ShutDownCapacityVariable <: OperationsVariableType end

"""
Amount of capacity that has been started up at a timepoint
"""
struct StartUpCapacityVariable <: OperationsVariableType end

"""
Demand left unserved in one tier of a demand's unserved demand cost (MW)
"""
struct UnservedDemandVariable <: OperationsVariableType end

"""
Flexible demand deferred out of a time step: served later, or already served earlier (MW)
"""
struct DemandDeferredVariable <: OperationsVariableType end

"""
Flexible demand served in a time step instead of its original one (MW)
"""
struct DemandRecoveredVariable <: OperationsVariableType end

"""
Flexible demand deferred and not yet served (MWh); negative when demand was served early
"""
struct DemandBacklogVariable <: OperationsVariableType end

"""
Whether a prospective PTDF branch is built by an investment period.
"""
struct BranchBuiltVariable <: InvestmentVariableType end

"""
Source capacity (MW) a retrofit option converts from one eligible unit in an investment period.
"""
struct RetrofitAllocationVariable <: InvestmentVariableType end

"""
Whether the model retires a named existing generator at the start of an investment period.
"""
struct RetireUnitVariable <: InvestmentVariableType end

"""
Whether cumulative replacement builds may be positive at the start of an investment period.
"""
struct ReplacementBuildAllowedVariable <: InvestmentVariableType end

"""
Transaction that cancels the flow of an unbuilt PTDF branch.
"""
struct VirtualTransactionVariable <: OperationsVariableType end

"""
Exact flow on every PTDF branch, computed after the solve.
"""
struct BranchFlow <: AuxVariableType end

"""
Flow on each nodal AC line under the PTDF model, computed after the solve. A corridor's flow
is split among its lines in proportion to their capacity. Lines below the `"min_voltage"`
attribute are not in the PTDF; their flows are in `FlowActivePowerVariable`.
"""
struct LineFlow <: AuxVariableType end

should_write_resulting_value(::Type{RetrofitAllocationVariable}) = false
should_write_resulting_value(::Type{ReplacementBuildAllowedVariable}) = false
should_write_resulting_value(::Type{HydroReserveCreditVariable}) = false
should_write_resulting_value(::Type{IntraPeriodMaxStateOfChargeVariable}) = false
should_write_resulting_value(::Type{IntraPeriodMinStateOfChargeVariable}) = false

"""
Shortfall of a requirement (MWh per year for energy requirements), priced in the objective
when its `RequirementModel` uses slacks
"""
struct RequirementSlackVariable <: OperationsVariableType end
