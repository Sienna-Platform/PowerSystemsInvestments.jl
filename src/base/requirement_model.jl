"""
Establishes the model for a particular requirement (policy) specified by type and
formulation. Mirrors `ServiceModel` in PowerSimulations.jl and `TechnologyModel`
in this package.

# Arguments

  - `::Type{D}`: A `PSIP.Requirement` subtype (e.g. `PSIP.EnergyShareRequirements`)
  - `::Type{B}`: A `RequirementFormulation` subtype (e.g. `RequirementEnergyShare`)
  - `use_slacks`: adds a `RequirementSlackVariable` to each requirement's constraint, priced
    in the objective at the `"slack_penalty"` attribute per unit of shortfall (default
    `REQUIREMENT_SLACK_PENALTY`, or `CAPACITY_REQUIREMENT_SLACK_PENALTY` per MW-year for
    capacity requirements)
  - `duals`: constraint types whose duals are stored with the results, e.g.
    `[EnergyShareRequirementConstraint]`

# Example

```julia
requirement = RequirementModel(PSIP.EnergyShareRequirements, RequirementEnergyShare)
```
"""
mutable struct RequirementModel{
    D <: IS.InfrastructureSystemsComponent,
    B <: RequirementFormulation,
}
    use_slacks::Bool
    duals::Vector{DataType}
    attributes::Dict{String, Any}
end

get_requirement_type(
    ::RequirementModel{D, B},
) where {D <: IS.InfrastructureSystemsComponent, B <: RequirementFormulation} = D

get_requirement_formulation(
    ::RequirementModel{D, B},
) where {D <: IS.InfrastructureSystemsComponent, B <: RequirementFormulation} = B

get_use_slacks(m::RequirementModel) = m.use_slacks
get_duals(m::RequirementModel) = m.duals
get_attributes(m::RequirementModel) = m.attributes

"""
Default (empty) attributes for a requirement model. Override per
`(requirement_type, formulation)` pair where needed.
"""
get_default_attributes(
    ::Type{<:IS.InfrastructureSystemsComponent},
    ::Type{<:RequirementFormulation},
) = Dict{String, Any}()

_supported_requirement_formulations(::Type{<:PSIP.Requirement}) = ()
_supports_slacks(::Type{<:RequirementFormulation}) = true

function _check_requirement_formulation(
    ::Type{D},
    ::Type{B},
) where {D <: PSIP.Requirement, B <: RequirementFormulation}
    supported_formulations = _supported_requirement_formulations(D)
    any(B <: formulation for formulation in supported_formulations) && return
    supported_names = if isempty(supported_formulations)
        "none"
    else
        join(nameof.(supported_formulations), ", ")
    end
    throw(
        ArgumentError(
            "$(nameof(B)) is not a formulation of $(nameof(D)). " *
            "Supported requirement formulations: $supported_names.",
        ),
    )
end

function RequirementModel(
    ::Type{D},
    ::Type{B};
    use_slacks=false,
    duals=Vector{DataType}(),
    attributes=Dict{String, Any}(),
) where {D <: PSIP.Requirement, B <: RequirementFormulation}
    _check_requirement_formulation(D, B)
    if use_slacks && !_supports_slacks(B)
        throw(ArgumentError("$(nameof(B)) has no constraint to add slacks to."))
    end
    attributes_ = get_default_attributes(D, B)
    for (k, v) in attributes
        attributes_[k] = v
    end
    return RequirementModel{D, B}(use_slacks, duals, attributes_)
end

function _set_model!(
    dict::Dict,
    names::Vector{String},
    model::RequirementModel{D, B},
) where {D <: IS.InfrastructureSystemsComponent, B <: RequirementFormulation}
    key = model
    if haskey(dict, key)
        @warn "Overwriting $(D) existing requirement model"
    end
    dict[key] = names
    return
end
