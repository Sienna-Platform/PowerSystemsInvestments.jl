_is_resource(::PSIP.Technology) = false
_is_resource(::PSIP.ResourceTechnology) = true
_is_demand(::PSIP.Technology) = false
_is_demand(::PSIP.ProjectedDemand) = true
_is_line(::PSIP.Technology) = false
_is_line(::PSIP.TransmissionTechnology) = true
_is_end_use(::PSIP.Technology) = false
_is_end_use(::PSIP.DemandSideTechnology) = true

_contributing(p::PSIP.Portfolio, requirement::PSIP.Requirement, is_kind) = [
    t for t in PSIP.get_contributing_technologies(p, requirement) if
    is_kind(t) && PSIP.get_available(t)
]
_contributing_resources(p::PSIP.Portfolio, requirement::PSIP.Requirement) =
    _contributing(p, requirement, _is_resource)
_contributing_demands(p::PSIP.Portfolio, requirement::PSIP.Requirement) =
    _contributing(p, requirement, _is_demand)
_contributing_lines(p::PSIP.Portfolio, requirement::PSIP.Requirement) =
    _contributing(p, requirement, _is_line)
_contributing_end_uses(p::PSIP.Portfolio, requirement::PSIP.Requirement) =
    _contributing(p, requirement, _is_end_use)

# With `end_use_demand`, end-use technologies count as demand, and with `end_use_capacity` as
# resources (their capacity)
function _check_contributors(
    p::PSIP.Portfolio,
    requirement::PSIP.Requirement,
    names_to_model_map::Dict{String, TechnologyModel};
    demands::Bool,
    end_use_demand::Bool=false,
    end_use_capacity::Bool=false,
    require_resources::Bool=true,
)
    resources = _contributing_resources(p, requirement)
    demand_technologies =
        demands ? _contributing_demands(p, requirement) : PSIP.Technology[]
    end_uses = _contributing_end_uses(p, requirement)
    missing_kinds = String[]
    if require_resources && isempty(resources) && !(end_use_capacity && !isempty(end_uses))
        push!(missing_kinds, "resources")
    end
    if demands && isempty(demand_technologies) && !(end_use_demand && !isempty(end_uses))
        push!(missing_kinds, "demand technologies")
    end
    if !isempty(missing_kinds)
        error(
            "Requirement '$(PSIP.get_name(requirement))' has no available contributing " *
            "$(join(missing_kinds, " or ")).",
        )
    end
    used_end_uses = end_use_demand || end_use_capacity ? end_uses : PSIP.Technology[]
    for technology in [resources; demand_technologies; used_end_uses]
        _contributor_model(names_to_model_map, PSIP.get_name(requirement), technology)
    end
    return
end

function _target_investment_period(
    time_mapping::InvestmentTimeMapping,
    requirement::PSIP.Requirement,
)
    target_year = PSIP.get_target_year(requirement)
    period = findfirst(
        iv -> Dates.year(iv[1]) <= target_year <= Dates.year(iv[2]),
        get_investment_time_stamps(time_mapping),
    )
    if isnothing(period)
        throw(
            IS.ConflictingInputsError(
                "Requirement $(PSIP.get_name(requirement)) has target year $target_year, " *
                "which is not within any investment period of the capital model",
            ),
        )
    end
    return period
end

# Present value at the base year of one unit paid in every year of an investment period
function _period_cost_factor(
    container::OptimizationContainer,
    discount_rate::Float64,
    period::Int,
)
    time_mapping = IOM.get_time_mapping(container)
    return investment_period_present_value_factor(
        discount_rate,
        get_base_year(time_mapping),
        get_investment_time_stamps(time_mapping)[period],
    )
end

# Discounted at the rate of the technology the cost is incurred by
_period_cost_factor(
    container::OptimizationContainer,
    technology::PSIP.Technology,
    period::Int,
) = _period_cost_factor(
    container,
    PSIP.get_discount_rate(PSIP.get_financial_data(technology)),
    period,
)

# TODO: slack penalties belong to no technology, so they are discounted at the mean rate of
# the technologies attached to the requirement. Replace with a rate set for the requirement.
function _slack_discount_rate(p::PSIP.Portfolio, requirement::PSIP.Requirement)
    rates = [
        PSIP.get_discount_rate(PSIP.get_financial_data(t)) for
        t in PSIP.get_contributing_technologies(p, requirement) if
        PSIP.get_available(t) && !_is_demand(t)
    ]
    isempty(rates) && error(
        "Requirement $(PSIP.get_name(requirement)) has no available technologies to take " *
        "the discount rate of its slack penalty from.",
    )
    return sum(rates) / length(rates)
end

function _warn_ignored_contributors(
    technologies::Vector,
    requirement::PSIP.Requirement,
    kind::String,
)
    isempty(technologies) && return
    @warn "$(kind) $(join(PSIP.get_name.(technologies), ", ")) attached to requirement '$(PSIP.get_name(requirement))' do not contribute to it."
    return
end

function _add_slack_container!(
    container::OptimizationContainer,
    requirements::Vector{T},
    requirement_model_vector::Vector{<:RequirementModel},
    axs...;
    meta::String=IOM.CONTAINER_KEY_EMPTY_META,
) where {T <: PSIP.Requirement}
    names = [
        PSIP.get_name(req) for
        (req, model) in zip(requirements, requirement_model_vector) if get_use_slacks(model)
    ]
    isempty(names) && return nothing
    return add_variable_container!(
        container,
        RequirementSlackVariable(),
        T,
        names,
        axs...;
        meta=meta,
    )
end

# Slacks of a requirement at the indexes where it has no constraint, or no slack, are 0
function _fix_unused_slacks!(
    container::OptimizationContainer,
    slacks,
    req_name::String,
    used::Vector{Int},
)
    for ix in setdiff(axes(slacks, 2), used)
        slacks[req_name, ix] = JuMP.@variable(
            get_jump_model(container),
            base_name = "RequirementSlackVariable_{$(req_name), $(ix)}",
        )
        JuMP.fix(slacks[req_name, ix], 0.0)
    end
    return
end

function _add_requirement_slack!(
    expression::JuMP.AffExpr,
    container::OptimizationContainer,
    slacks,
    cost::Float64,
    index...,
)
    slack = JuMP.@variable(
        get_jump_model(container),
        lower_bound = 0.0,
        base_name = "RequirementSlackVariable_{$(join(index, ", "))}",
    )
    slacks[index...] = slack
    JuMP.add_to_expression!(expression, slack)
    add_to_objective_operations_expression!(container, cost * slack)
    return
end

# Constraints have the formulation as meta when their requirement type has several
function _add_requirement_duals!(
    container::OptimizationContainer,
    requirement_map::Dict{Tuple{Type, Type}, Vector{String}},
    requirement_names_to_model_map::Dict{String, RequirementModel},
)
    constraints = get_constraints(container)
    for ((T, B), names) in requirement_map, name in names
        for constraint_type in get_duals(requirement_names_to_model_map[name])
            found = filter(
                k -> haskey(constraints, k),
                [
                    ConstraintKey(constraint_type, T),
                    ConstraintKey(constraint_type, T, string(B)),
                ],
            )
            if isempty(found)
                throw(
                    ArgumentError(
                        "$(nameof(T)) has no $(nameof(constraint_type)) to take the duals of",
                    ),
                )
            end
            container.duals[only(found)] = constraints[only(found)]
        end
    end
    return
end

function _contributor_model(
    names_to_model_map::Dict{String, TechnologyModel},
    req_name::String,
    technology::PSIP.Technology,
)
    name = PSIP.get_name(technology)
    if !haskey(names_to_model_map, name)
        throw(
            IS.ConflictingInputsError(
                "Requirement '$(req_name)' lists contributing technology '$(name)' " *
                "which has no technology model in the template",
            ),
        )
    end
    model = names_to_model_map[name]
    _models_technology(model, technology) || throw(
        IS.ConflictingInputsError(
            "Requirement '$(req_name)' lists contributing technology '$(name)' of type " *
            "$(typeof(technology)), but the technology model named '$(name)' is for " *
            "$(get_technology_type(model))",
        ),
    )
    return model
end

_demand_formulation(
    names_to_model_map::Dict{String, TechnologyModel},
    d::PSIP.ProjectedDemand,
) = get_operations_formulation(names_to_model_map[PSIP.get_name(d)])()

_models_technology(::TechnologyModel{D}, ::D) where {D <: PSIP.Technology} = true
_models_technology(::TechnologyModel, ::PSIP.Technology) = false

function _weighted_energy(
    container::OptimizationContainer,
    variable::VariableType,
    tech_model::TechnologyModel{D},
    name::String,
    op_ix::Int,
) where {D <: PSIP.Technology}
    meta = string(get_operations_formulation(tech_model))
    values = get_variable(container, variable, D, meta)
    slices = get_consecutive_slices(IOM.get_time_mapping(container))[op_ix]
    return get_time_step_weight(container, op_ix) * sum(values[name, t] for t in slices)
end

function _add_eligible_generation!(
    expression::JuMP.AffExpr,
    container::OptimizationContainer,
    technology::PSIP.GenerationTechnology,
    tech_model::TechnologyModel{D},
    op_ix::Int,
) where {D <: PSIP.GenerationTechnology}
    meta = string(get_operations_formulation(tech_model))
    generation = get_expression(container, WeightedEnergyGeneration(), D, meta)
    for name in get_variable_names(technology)
        JuMP.add_to_expression!(expression, generation[name, op_ix])
    end
    return
end

function _add_eligible_generation!(
    expression::JuMP.AffExpr,
    container::OptimizationContainer,
    technology::PSIP.ColocatedSupplyStorageTechnology,
    tech_model::TechnologyModel,
    op_ix::Int,
)
    name = PSIP.get_name(technology)
    efficiency = get_inverter_efficiency(technology)
    JuMP.add_to_expression!(
        expression,
        efficiency,
        _weighted_energy(container, ActivePowerSupplyVariable(), tech_model, name, op_ix),
    )
    return
end

_add_eligible_generation!(
    ::JuMP.AffExpr,
    ::OptimizationContainer,
    ::PSIP.StorageTechnology,
    ::TechnologyModel,
    ::Int,
) = nothing

_add_eligible_generation!(
    ::JuMP.AffExpr,
    ::OptimizationContainer,
    ::PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    ::TechnologyModel{<:PSIP.HydroTechnology{PSY.HydroPumpTurbine}},
    ::Int,
) = nothing

# Losses of contributing storage, added to the demand
_add_storage_losses!(
    ::JuMP.AffExpr,
    ::OptimizationContainer,
    ::PSIP.GenerationTechnology,
    ::TechnologyModel,
    ::Int,
) = nothing

# Energy storage draws from the grid minus the energy it returns
function _add_storage_losses!(
    expression::JuMP.AffExpr,
    container::OptimizationContainer,
    technology::PSIP.StorageTechnology,
    tech_model::TechnologyModel{D},
    op_ix::Int,
) where {D <: PSIP.StorageTechnology}
    meta = string(get_operations_formulation(tech_model))
    generation = get_expression(container, WeightedEnergyGeneration(), D, meta)
    JuMP.add_to_expression!(expression, -1.0, generation[PSIP.get_name(technology), op_ix])
    return
end

function _add_storage_losses!(
    expression::JuMP.AffExpr,
    container::OptimizationContainer,
    technology::PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    tech_model::TechnologyModel{D},
    op_ix::Int,
) where {D <: PSIP.HydroTechnology{PSY.HydroPumpTurbine}}
    meta = string(get_operations_formulation(tech_model))
    generation = get_expression(container, WeightedEnergyGeneration(), D, meta)
    JuMP.add_to_expression!(expression, -1.0, generation[PSIP.get_name(technology), op_ix])
    return
end

# Co-located storage charges and discharges through the inverter
function _add_storage_losses!(
    expression::JuMP.AffExpr,
    container::OptimizationContainer,
    technology::PSIP.ColocatedSupplyStorageTechnology,
    tech_model::TechnologyModel,
    op_ix::Int,
)
    name = PSIP.get_name(technology)
    efficiency = get_inverter_efficiency(technology)
    for (variable, coefficient) in (
        (ActivePowerChargeVariable(), 1.0 / efficiency),
        (ActivePowerDischargeVariable(), -efficiency),
    )
        JuMP.add_to_expression!(
            expression,
            coefficient,
            _weighted_energy(container, variable, tech_model, name, op_ix),
        )
    end
    return
end

function _add_net_injection!(
    expression::JuMP.AffExpr,
    container::OptimizationContainer,
    tech_model::TechnologyModel{D},
    name::String,
    t::Int,
) where {
    D <: Union{
        PSIP.StorageTechnology,
        PSIP.ColocatedSupplyStorageTechnology,
        PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    },
}
    meta = string(get_operations_formulation(tech_model))
    injection = get_variable(container, ActiveOutPowerVariable(), D, meta)
    withdrawal = get_variable(container, ActiveInPowerVariable(), D, meta)
    JuMP.add_to_expression!(expression, injection[name, t])
    JuMP.add_to_expression!(expression, -1.0, withdrawal[name, t])
    return
end

function _add_eligible_generation!(
    expression::JuMP.AffExpr,
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    requirement::PSIP.Requirement,
    names_to_model_map::Dict{String, TechnologyModel},
    op_ix::Int,
)
    req_name = PSIP.get_name(requirement)
    for resource in _contributing_resources(p, requirement)
        tech_model = _contributor_model(names_to_model_map, req_name, resource)
        _add_eligible_generation!(expression, container, resource, tech_model, op_ix)
    end
    return
end

# Weighted demand of a requirement (gross, or net of unserved demand with `served`), plus the
# consumption of its end-use technologies and the losses of its storage
function _add_demand_and_storage_losses!(
    expression::JuMP.AffExpr,
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    requirement::PSIP.Requirement,
    names_to_model_map::Dict{String, TechnologyModel},
    op_ix::Int;
    served::Bool=false,
)
    time_slices = get_consecutive_slices(IOM.get_time_mapping(container))[op_ix]
    weight = get_time_step_weight(container, op_ix)
    demand = get_expression(container, DemandExpression(), PSIP.Portfolio)
    for d in _contributing_demands(p, requirement)
        formulation = _demand_formulation(names_to_model_map, d)
        for t in time_slices
            JuMP.add_to_expression!(expression, weight, demand[PSIP.get_name(d), t])
        end
        _add_demand_shift!(_ -> expression, container, d, formulation, time_slices, weight)
        if served
            _add_unserved_demand!(
                _ -> expression,
                container,
                d,
                formulation,
                time_slices,
                -weight,
            )
        end
    end
    req_name = PSIP.get_name(requirement)
    for d in _contributing_end_uses(p, requirement)
        model = _contributor_model(names_to_model_map, req_name, d)
        _add_end_use_consumption!(
            _ -> expression,
            container,
            d,
            get_operations_formulation(model)(),
            time_slices,
            weight,
        )
    end
    for resource in _contributing_resources(p, requirement)
        tech_model = _contributor_model(names_to_model_map, req_name, resource)
        _add_storage_losses!(expression, container, resource, tech_model, op_ix)
    end
    return
end
