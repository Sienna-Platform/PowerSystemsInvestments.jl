_supported_requirement_formulations(::Type{<:PSIP.EnergyShareRequirements}) =
    (RequirementEnergyShare,)

get_default_attributes(
    ::Type{<:PSIP.EnergyShareRequirements},
    ::Type{RequirementEnergyShare},
) = Dict{String, Any}("slack_penalty" => REQUIREMENT_SLACK_PENALTY)

function construct_requirement!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ArgumentConstructStage,
    ::Type{T},
    ::Type{B},
    ::TransportModel{<:AbstractTransportAggregation},
    names_to_model_map::Dict{String, TechnologyModel},
    requirement_model_vector::Vector{X},
) where {
    T <: PSIP.EnergyShareRequirements,
    B <: RequirementEnergyShare,
    X <: RequirementModel,
}
    requirements = [PSIP.get_requirement(T, p, n) for n in names]
    for req in requirements
        _check_contributors(p, req, names_to_model_map; demands=true, end_use_demand=true)
    end
    add_expression!(
        container,
        WeightedEnergyShareGeneration(),
        p,
        requirements,
        B(),
        names_to_model_map,
    )
    add_expression!(
        container,
        WeightedEnergyShareDemand(),
        p,
        requirements,
        B(),
        names_to_model_map,
    )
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
    T <: PSIP.EnergyShareRequirements,
    B <: RequirementEnergyShare,
    X <: RequirementModel,
}
    requirements = [PSIP.get_requirement(T, p, n) for n in names]
    add_constraints!(
        container,
        EnergyShareRequirementConstraint(),
        p,
        requirements,
        B(),
        requirement_model_vector,
    )
    return
end

function add_expression!(
    container::OptimizationContainer,
    ::WeightedEnergyShareGeneration,
    p::PSIP.Portfolio,
    requirements::Vector{T},
    ::RequirementEnergyShare,
    names_to_model_map::Dict{String, TechnologyModel},
) where {T <: PSIP.EnergyShareRequirements}
    operational_indexes = get_operational_indexes(IOM.get_time_mapping(container))
    expression = add_expression_container!(
        container,
        WeightedEnergyShareGeneration(),
        T,
        PSIP.get_name.(requirements),
        operational_indexes,
    )
    for req in requirements
        req_name = PSIP.get_name(req)
        for op_ix in operational_indexes
            share_expr = JuMP.AffExpr(0.0)
            _add_eligible_generation!(
                share_expr,
                container,
                p,
                req,
                names_to_model_map,
                op_ix,
            )
            expression[req_name, op_ix] = share_expr
        end
    end
    return
end

function add_expression!(
    container::OptimizationContainer,
    ::WeightedEnergyShareDemand,
    p::PSIP.Portfolio,
    requirements::Vector{T},
    ::RequirementEnergyShare,
    names_to_model_map::Dict{String, TechnologyModel},
) where {T <: PSIP.EnergyShareRequirements}
    operational_indexes = get_operational_indexes(IOM.get_time_mapping(container))
    expression = add_expression_container!(
        container,
        WeightedEnergyShareDemand(),
        T,
        PSIP.get_name.(requirements),
        operational_indexes,
    )
    for req in requirements
        req_name = PSIP.get_name(req)
        for op_ix in operational_indexes
            demand_expr = JuMP.AffExpr(0.0)
            _add_demand_and_storage_losses!(
                demand_expr,
                container,
                p,
                req,
                names_to_model_map,
                op_ix,
            )
            expression[req_name, op_ix] = demand_expr
        end
    end
    return
end

# Over the target period: generation + slack >= generation_fraction_requirement * demand
function add_constraints!(
    container::OptimizationContainer,
    ::EnergyShareRequirementConstraint,
    p::PSIP.Portfolio,
    requirements::Vector{T},
    ::RequirementEnergyShare,
    requirement_model_vector::Vector{X},
) where {T <: PSIP.EnergyShareRequirements, X <: RequirementModel}
    time_mapping = IOM.get_time_mapping(container)
    jump_model = get_jump_model(container)
    share_gen = get_expression(container, WeightedEnergyShareGeneration(), T)
    share_demand = get_expression(container, WeightedEnergyShareDemand(), T)
    map_to_op = get_investment_map_to_operational_slices(time_mapping)
    slacks = _add_slack_container!(
        container,
        requirements,
        requirement_model_vector,
        get_investment_time_steps(time_mapping),
    )
    con = add_constraints_container!(
        container,
        EnergyShareRequirementConstraint(),
        T,
        PSIP.get_name.(requirements),
        get_investment_time_steps(time_mapping),
    )
    for (req, model) in zip(requirements, requirement_model_vector)
        req_name = PSIP.get_name(req)
        period = _target_investment_period(time_mapping, req)
        op_indexes = map_to_op[period]
        lhs = JuMP.AffExpr(0.0)
        if get_use_slacks(model)
            cost =
                get_attributes(model)["slack_penalty"] *
                _period_cost_factor(container, _slack_discount_rate(p, req), period)
            _add_requirement_slack!(lhs, container, slacks, cost, req_name, period)
            _fix_unused_slacks!(container, slacks, req_name, [period])
        end
        for op_ix in op_indexes
            JuMP.add_to_expression!(lhs, share_gen[req_name, op_ix])
        end
        rhs =
            PSIP.get_generation_fraction_requirement(req) *
            sum(share_demand[req_name, op_ix] for op_ix in op_indexes)
        con[req_name, period] = JuMP.@constraint(jump_model, lhs >= rhs)
    end
    return
end
