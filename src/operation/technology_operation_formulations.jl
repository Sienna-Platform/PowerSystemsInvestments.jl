### Operations Formulations ###

struct BasicDispatch <: OperationsTechnologyFormulation end
struct BasicDispatchWithBudget <: OperationsTechnologyFormulation end
struct BasicDispatchWithLosses <: OperationsTechnologyFormulation end

# Generation follows the available capacity profile without curtailment
struct FixedOutput <: OperationsTechnologyFormulation end
# Hydro turbine fed by a reservoir with inflow and spill, cyclic within each representative period
struct ReservoirDispatch <: OperationsTechnologyFormulation end
# ReservoirDispatch with the reservoir level carried across the year by the period sequence
struct LinkedReservoirDispatch <: OperationsTechnologyFormulation end

# Demand that can go unserved at the price of its unserved demand cost
struct UnservedDemandDispatch <: OperationsTechnologyFormulation end
# Unserved demand, plus shifting of the flexible share of demand within time windows
struct FlexibleDemandDispatch <: OperationsTechnologyFormulation end
# Consumption of an end-use technology, valued by what it produces
struct EndUseDispatch <: OperationsTechnologyFormulation end

abstract type ThermalCommitmentFormulation <: OperationsTechnologyFormulation end
"""
Continuous relaxation of unit commitment for thermal supply technologies, with committed,
started and shut-down capacity, minimum up and down times and ramp limits. Start-up fuel
(MMBtu per MW started) is read from the `startup_fuel_offtake` of the technology's
`FuelCurve`; `start_fuel_mmbtu_per_mw` is not used.
"""
struct ContinuousThermalCommitment <: ThermalCommitmentFormulation end

abstract type OperationsStorageFormulation <: OperationsTechnologyFormulation end
struct ChronologicalStorageDispatch <: OperationsStorageFormulation end
struct CyclicalStorageDispatch <: OperationsStorageFormulation end
# Storage level carried across the year by the period sequence (Kotzur et al. 2018)
struct LinkedStorageDispatch <: OperationsStorageFormulation end

abstract type OperationsColocatedFormulation <: OperationsTechnologyFormulation end
struct ChronologicalColocatedDispatch <: OperationsColocatedFormulation end
struct CyclicalColocatedDispatch <: OperationsColocatedFormulation end

### Feasibility Formulations ###

struct BasicDispatchFeasibility <: FeasibilityTechnologyFormulation end
