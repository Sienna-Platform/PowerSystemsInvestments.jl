const CapacityRequirements =
    Union{PSIP.MinimumCapacityRequirements, PSIP.MaximumCapacityRequirements}

_supported_requirement_formulations(::Type{<:PSIP.MinimumCapacityRequirements}) =
    (RequirementMinimumCapacity,)
_supported_requirement_formulations(::Type{<:PSIP.MaximumCapacityRequirements}) =
    (RequirementMaximumCapacity,)

get_default_attributes(
    ::Type{<:CapacityRequirements},
    ::Type{<:Union{RequirementMinimumCapacity, RequirementMaximumCapacity}},
) = Dict{String, Any}("slack_penalty" => CAPACITY_REQUIREMENT_SLACK_PENALTY)

function _add_requirement_capacity!(
    expression::JuMP.AffExpr,
    container::OptimizationContainer,
    technology::PSIP.GenerationTechnology,
    tech_model::TechnologyModel{D},
    period::Int,
    target_year::Int,
) where {D <: PSIP.GenerationTechnology}
    investment_meta = string(get_investment_formulation(tech_model))
    for name in get_variable_names(technology)
        capacity = _supply_capacity_in_year(
            container,
            D,
            investment_meta,
            name,
            period,
            target_year,
        )
        JuMP.add_to_expression!(expression, capacity)
    end
    return
end

function _add_requirement_capacity!(
    expression::JuMP.AffExpr,
    container::OptimizationContainer,
    technology::PSIP.StorageTechnology,
    tech_model::TechnologyModel{D},
    period::Int,
    ::Int,
) where {D <: PSIP.StorageTechnology}
    investment_meta = string(get_investment_formulation(tech_model))
    capacity = get_expression(container, CumulativePowerCapacity(), D, investment_meta)
    JuMP.add_to_expression!(expression, capacity[PSIP.get_name(technology), period])
    return
end

function _add_requirement_capacity!(
    expression::JuMP.AffExpr,
    container::OptimizationContainer,
    technology::PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    tech_model::TechnologyModel{D},
    period::Int,
    ::Int,
) where {D <: PSIP.HydroTechnology{PSY.HydroPumpTurbine}}
    investment_meta = string(get_investment_formulation(tech_model))
    capacity = get_expression(container, CumulativePowerCapacity(), D, investment_meta)
    JuMP.add_to_expression!(expression, capacity[PSIP.get_name(technology), period])
    return
end

function _add_requirement_capacity!(
    expression::JuMP.AffExpr,
    container::OptimizationContainer,
    technology::PSIP.ColocatedSupplyStorageTechnology,
    tech_model::TechnologyModel{D},
    period::Int,
    ::Int,
) where {D <: PSIP.ColocatedSupplyStorageTechnology}
    investment_meta = string(get_investment_formulation(tech_model))
    capacity = get_expression(container, CumulativeSupplyCapacity(), D, investment_meta)
    JuMP.add_to_expression!(expression, capacity[PSIP.get_name(technology), period])
    return
end

function _add_requirement_capacity!(
    expression::JuMP.AffExpr,
    container::OptimizationContainer,
    technology::PSIP.DemandSideTechnology,
    tech_model::TechnologyModel{D},
    period::Int,
    ::Int,
) where {D <: PSIP.DemandSideTechnology}
    investment_meta = string(get_investment_formulation(tech_model))
    capacity = get_expression(container, CumulativeCapacity(), D, investment_meta)
    JuMP.add_to_expression!(expression, capacity[PSIP.get_name(technology), period])
    return
end

_capacity_constraint(
    jump_model::JuMP.Model,
    requirement::PSIP.MinimumCapacityRequirements,
    capacity::JuMP.AffExpr,
    slack::JuMP.AffExpr,
) = JuMP.@constraint(
    jump_model,
    capacity + slack >= PSIP.get_min_capacity_mw(requirement, u"NU")
)
_capacity_constraint(
    jump_model::JuMP.Model,
    requirement::PSIP.MaximumCapacityRequirements,
    capacity::JuMP.AffExpr,
    slack::JuMP.AffExpr,
) = JuMP.@constraint(
    jump_model,
    capacity - slack <= PSIP.get_max_capacity_mw(requirement, u"NU")
)

function construct_requirement!(
    ::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ArgumentConstructStage,
    ::Type{T},
    ::Type{B},
    ::TransportModel{<:AbstractTransportAggregation},
    names_to_model_map::Dict{String, TechnologyModel},
    ::Vector{X},
) where {
    T <: CapacityRequirements,
    B <: Union{RequirementMinimumCapacity, RequirementMaximumCapacity},
    X <: RequirementModel,
}
    for name in names
        req = PSIP.get_requirement(T, p, name)
        _check_contributors(
            p,
            req,
            names_to_model_map;
            demands=false,
            end_use_capacity=true,
        )
        _warn_ignored_contributors(_contributing_lines(p, req), req, "Lines")
        _warn_ignored_contributors(
            _contributing_demands(p, req),
            req,
            "Demand technologies",
        )
    end
    return
end

function construct_requirement!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ModelConstructStage,
    ::Type{T},
    ::Type{B},
    ::TransportModel{<:AbstractTransportAggregation},
    names_to_model_map::Dict{String, TechnologyModel},
    requirement_model_vector::Vector{X},
) where {
    T <: CapacityRequirements,
    B <: Union{RequirementMinimumCapacity, RequirementMaximumCapacity},
    X <: RequirementModel,
}
    requirements = [PSIP.get_requirement(T, p, n) for n in names]
    add_constraints!(
        container,
        CapacityRequirementConstraint(),
        p,
        requirements,
        B(),
        names_to_model_map,
        requirement_model_vector,
    )
    return
end

# Capacity in the target year + slack >= min_capacity_mw, or capacity - slack <= max_capacity_mw
function add_constraints!(
    container::OptimizationContainer,
    ::CapacityRequirementConstraint,
    p::PSIP.Portfolio,
    requirements::Vector{T},
    ::B,
    names_to_model_map::Dict{String, TechnologyModel},
    requirement_model_vector::Vector{X},
) where {
    T <: CapacityRequirements,
    B <: Union{RequirementMinimumCapacity, RequirementMaximumCapacity},
    X <: RequirementModel,
}
    time_mapping = IOM.get_time_mapping(container)
    jump_model = get_jump_model(container)
    slacks = _add_slack_container!(
        container,
        requirements,
        requirement_model_vector,
        get_investment_time_steps(time_mapping),
    )
    con = add_constraints_container!(
        container,
        CapacityRequirementConstraint(),
        T,
        PSIP.get_name.(requirements),
        get_investment_time_steps(time_mapping),
    )
    for (req, model) in zip(requirements, requirement_model_vector)
        req_name = PSIP.get_name(req)
        period = _target_investment_period(time_mapping, req)
        target_year = PSIP.get_target_year(req)
        capacity = JuMP.AffExpr(0.0)
        for resource in [_contributing_resources(p, req); _contributing_end_uses(p, req)]
            tech_model = _contributor_model(names_to_model_map, req_name, resource)
            _add_requirement_capacity!(
                capacity,
                container,
                resource,
                tech_model,
                period,
                target_year,
            )
        end
        slack = JuMP.AffExpr(0.0)
        if get_use_slacks(model)
            cost =
                get_attributes(model)["slack_penalty"] *
                _period_cost_factor(container, _slack_discount_rate(p, req), period)
            _add_requirement_slack!(slack, container, slacks, cost, req_name, period)
            _fix_unused_slacks!(container, slacks, req_name, [period])
        end
        con[req_name, period] = _capacity_constraint(jump_model, req, capacity, slack)
    end
    return
end
