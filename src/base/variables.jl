"""
Abstract supertype for variables indexed by investment period.
"""
abstract type InvestmentVariableType <: VariableType end
"""
Abstract supertype for variables indexed by operational time step.
"""
abstract type OperationsVariableType <: VariableType end
"""
Abstract supertype for variables indexed by feasibility time step.
"""
abstract type FeasibilityVariableType <: VariableType end

### Investment Variables ###

"""
Abstract supertype for variables that represent new capacity built in an investment period.
"""
abstract type BuildInvestmentVariableType <: InvestmentVariableType end

"""
Capacity of a technology built in an investment period, in MW. With
[`IntegerInvestment`](@ref), the number of units built.

Docs abbreviation: ``b``
"""
struct BuildCapacity <: BuildInvestmentVariableType end

"""
Power (discharge) capacity of a storage technology built in an investment period, in MW.

Docs abbreviation: ``b^\\text{pw}``
"""
struct BuildPowerCapacity <: BuildInvestmentVariableType end

"""
Energy capacity of a storage technology built in an investment period, in MWh.

Docs abbreviation: ``b^\\text{en}``
"""
struct BuildEnergyCapacity <: BuildInvestmentVariableType end

"""
Capacity of the supply technology of a co-located technology built in an investment period,
in MW.
"""
struct BuildSupplyCapacity <: BuildInvestmentVariableType end
"""
Inverter capacity of a co-located technology built in an investment period, in MW.

Docs abbreviation: ``b^\\text{inv}``
"""
struct BuildInverterCapacity <: BuildInvestmentVariableType end

### Operations Variables ###

"""
Active power dispatched by a supply technology in an operational time step, in MW.

Docs abbreviation: ``p``
"""
struct ActivePowerVariable <: OperationsVariableType end

"""
Active power drawn from the grid by a storage or co-located technology in an operational
time step, in MW.

Docs abbreviation: ``p^\\text{in}``
"""
struct ActiveInPowerVariable <: OperationsVariableType end

"""
Active power injected into the grid by a storage or co-located technology in an operational
time step, in MW.

Docs abbreviation: ``p^\\text{out}``
"""
struct ActiveOutPowerVariable <: OperationsVariableType end

"""
Energy stored in a storage or co-located technology at the end of an operational time step,
in MWh.

Docs abbreviation: ``e``
"""
struct StateOfChargeVariable <: OperationsVariableType end

"""
Active power charged into the storage of a co-located technology in an operational time
step, in MW.

Docs abbreviation: ``p^\\text{ch}``
"""
struct ActivePowerChargeVariable <: OperationsVariableType end

"""
Active power discharged from the storage of a co-located technology in an operational time
step, in MW.

Docs abbreviation: ``p^\\text{ds}``
"""
struct ActivePowerDischargeVariable <: OperationsVariableType end

"""
Active power produced by the supply technology of a co-located technology in an operational
time step, in MW.
"""
struct ActivePowerSupplyVariable <: OperationsVariableType end

"""
Active power flow through a transport technology in an operational time step, in MW.
Positive from the start region to the end region.

Docs abbreviation: ``f``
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
Transaction that cancels the flow of an unbuilt PTDF branch.
"""
struct VirtualTransactionVariable <: OperationsVariableType end

"""
Exact flow on every PTDF branch, computed after the solve.
"""
struct BranchFlow <: AuxVariableType end

"""
Flow on each nodal AC line under the PTDF model, computed after the solve. A corridor's flow
is split among its lines in proportion to their capacity.
"""
struct LineFlow <: AuxVariableType end

"""
Shortfall of a requirement (MWh per year for energy requirements), priced in the objective
when its `RequirementModel` uses slacks
"""
struct RequirementSlackVariable <: OperationsVariableType end
