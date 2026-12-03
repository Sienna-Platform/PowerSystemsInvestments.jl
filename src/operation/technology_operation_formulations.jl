### Operations Formulations ###

struct BasicDispatch <: OperationsTechnologyFormulation end
struct BasicDispatchWithBudget <: OperationsTechnologyFormulation end
struct BasicDispatchWithLosses <: OperationsTechnologyFormulation end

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

abstract type OperationsColocatedFormulation <: OperationsTechnologyFormulation end
struct ChronologicalColocatedDispatch <: OperationsColocatedFormulation end
struct CyclicalColocatedDispatch <: OperationsColocatedFormulation end

### Feasibility Formulations ###

struct BasicDispatchFeasibility <: FeasibilityTechnologyFormulation end
