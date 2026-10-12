"""
Establishes the model for a type of technology, specified by its type and three
formulations.

# Arguments

  - `::Type{D}`: A `PowerSystemsInvestmentsPortfolios.Technology` subtype, e.g.
    `SupplyTechnology{ThermalStandard}`
  - `::Type{A}`: An [`InvestmentTechnologyFormulation`](@ref), e.g.
    [`ContinuousInvestment`](@ref)
  - `::Type{B}`: An [`OperationsTechnologyFormulation`](@ref), e.g. [`BasicDispatch`](@ref)
  - `::Type{C}`: A [`FeasibilityTechnologyFormulation`](@ref), e.g.
    [`BasicDispatchFeasibility`](@ref)
  - `use_slacks::Bool = false`: Reserved for adding slack variables. Not used yet.
  - `duals::Vector{DataType} = Vector{DataType}()`: Reserved for selecting the constraints
    to calculate duals for. Not used yet.
  - `attributes::Dict{String, Any} = Dict{String, Any}()`: Formulation-specific options

# Example

```julia
thermal_model = TechnologyModel(
    SupplyTechnology{ThermalStandard},
    ContinuousInvestment,
    BasicDispatch,
    BasicDispatchFeasibility,
)
```

See also: [`set_technology_model!`](@ref)
"""
mutable struct TechnologyModel{
    D <: IS.InfrastructureSystemsComponent,
    A <: InvestmentTechnologyFormulation,
    B <: OperationsTechnologyFormulation,
    C <: FeasibilityTechnologyFormulation,
}
    use_slacks::Bool
    duals::Vector{DataType}
    attributes::Dict{String, Any}
end

function _set_model!(
    dict::Dict,
    names::Vector{String},
    model::TechnologyModel{D, A, B, C},
) where {
    D <: IS.InfrastructureSystemsComponent,
    A <: InvestmentTechnologyFormulation,
    B <: OperationsTechnologyFormulation,
    C <: FeasibilityTechnologyFormulation,
}
    #key = Symbol(model)
    key = model
    if haskey(dict, key)
        @warn "Overwriting $(D) existing model"
    end
    dict[key] = names
    return
end

get_technology_type(
    ::TechnologyModel{D, A, B, C},
) where {
    D <: IS.InfrastructureSystemsComponent,
    A <: InvestmentTechnologyFormulation,
    B <: OperationsTechnologyFormulation,
    C <: FeasibilityTechnologyFormulation,
} = D

get_investment_formulation(
    ::TechnologyModel{D, A, B, C},
) where {
    D <: IS.InfrastructureSystemsComponent,
    A <: InvestmentTechnologyFormulation,
    B <: OperationsTechnologyFormulation,
    C <: FeasibilityTechnologyFormulation,
} = A

get_operations_formulation(
    ::TechnologyModel{D, A, B, C},
) where {
    D <: IS.InfrastructureSystemsComponent,
    A <: InvestmentTechnologyFormulation,
    B <: OperationsTechnologyFormulation,
    C <: FeasibilityTechnologyFormulation,
} = B

get_feasibility_formulation(
    ::TechnologyModel{D, A, B, C},
) where {
    D <: IS.InfrastructureSystemsComponent,
    A <: InvestmentTechnologyFormulation,
    B <: OperationsTechnologyFormulation,
    C <: FeasibilityTechnologyFormulation,
} = C

_supported_investment_formulations(::Type{<:PSIP.Technology}) = nothing

function _check_investment_formulation(
    ::Type{D},
    ::Type{A},
) where {D <: PSIP.Technology, A <: InvestmentTechnologyFormulation}
    supported_formulations = _supported_investment_formulations(D)
    isnothing(supported_formulations) && return
    any(A <: formulation for formulation in supported_formulations) && return

    supported_names = if isempty(supported_formulations)
        "none"
    else
        join(nameof.(supported_formulations), ", ")
    end

    throw(
        ArgumentError(
            "$(nameof(A)) is currently not supported for $(nameof(D)). " *
            "Supported investment formulations: $supported_names.",
        ),
    )
end
"""
Default (empty) attributes for a technology model. Override per
`(technology_type, investment, operations, feasibility)` formulation tuple where needed.
"""
get_default_attributes(
    ::Type{<:IS.InfrastructureSystemsComponent},
    ::Type{<:InvestmentTechnologyFormulation},
    ::Type{<:OperationsTechnologyFormulation},
    ::Type{<:FeasibilityTechnologyFormulation},
) = Dict{String, Any}()

function TechnologyModel(
    ::Type{D},
    ::Type{A},
    ::Type{B},
    ::Type{C};
    use_slacks=false,
    duals=Vector{DataType}(),
    attributes=Dict{String, Any}(),
) where {
    D <: IS.InfrastructureSystemsComponent,
    A <: InvestmentTechnologyFormulation,
    B <: OperationsTechnologyFormulation,
    C <: FeasibilityTechnologyFormulation,
}
    _check_investment_formulation(D, A)

    attributes_ = get_default_attributes(D, A, B, C)
    for (k, v) in attributes
        attributes_[k] = v
    end

    # TODO: new is only defined for inner constructors, replace for now but we might want to reorganize this file later
    #new{D, B, C}(use_slacks, duals, time_series_names, attributes_, nothing)
    return TechnologyModel{D, A, B, C}(use_slacks, duals, attributes_)
end
