"""
Abstract supertype for the ways energy balances are aggregated across the portfolio.
"""
abstract type AbstractTransportAggregation end

abstract type AbstractZonalTransportAggregation <: AbstractTransportAggregation end
"""
Transport formulation with a single energy balance for the whole portfolio. Transport
technologies are not represented.
"""
struct SingleRegionBalanceModel <: AbstractZonalTransportAggregation end
"""
Transport formulation with one energy balance for each `Zone` in the portfolio. Zones
exchange energy through `AggregateTransportTechnology` technologies.
"""
struct MultiRegionBalanceModel <: AbstractZonalTransportAggregation end

abstract type AbstractNodalTransportAggregation <: AbstractTransportAggregation end
"""
Transport formulation with one energy balance for each `Node` in the portfolio. Nodes
exchange energy through `NodalACTransportTechnology` technologies.
"""
struct NodalBalanceModel <: AbstractNodalTransportAggregation end

"""
DC power flow between nodes using the PTDF of the AC lines, with one energy balance per
island.

Continuous lines on a corridor (node pair) with existing capacity form one branch whose
limit grows with the capacity built; its susceptance is that of the existing lines. A
continuous line on a new corridor, and each unit of an integer or binary line, is a branch
that only carries flow once built.

Attributes of the `TransportModel`:

  - `"tol"`: PTDF entries at or below this magnitude are left out of the flows (default 0).
  - `"monitored"`: corridors whose flow is limited, by corridor name (its node names joined
    by `_`) or by the name of one of its lines. All are monitored by default.
  - `"flow_variables"`: limit a flow variable set equal to the PTDF flow instead of the PTDF
    expression itself (default `false`).
"""
struct NodalPTDFModel <: AbstractNodalTransportAggregation end

abstract type AbstractNetworkData end

"""
Establishes how energy balances are formulated, specified by an
[`AbstractTransportAggregation`](@ref) type.

# Arguments

  - `::Type{T}`: Transport formulation, e.g. [`SingleRegionBalanceModel`](@ref)
  - `use_slacks::Bool = false`: Reserved for adding slack variables to the energy balance.
    Not used yet.

# Example

```julia
transport = TransportModel(MultiRegionBalanceModel)
```
"""
mutable struct TransportModel{T <: AbstractTransportAggregation}
    use_slacks::Bool
    attributes::Dict{String, Any}
    network_data::Union{Nothing, AbstractNetworkData}
    function TransportModel(
        ::Type{T};
        use_slacks=false,
        attributes=Dict{String, Any}(),
    ) where {T <: AbstractTransportAggregation}
        new{T}(use_slacks, attributes, nothing)
    end
end

get_use_slacks(m::TransportModel) = m.use_slacks
get_network_data(m::TransportModel) = m.network_data
