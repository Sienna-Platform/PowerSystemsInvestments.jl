_supported_requirement_formulations(::Type{<:PSIP.CapacityReserveMargin}) =
    (RequirementCapacityReserveMargin,)

get_default_attributes(
    ::Type{<:PSIP.CapacityReserveMargin},
    ::Type{RequirementCapacityReserveMargin},
) = Dict{String, Any}("slack_penalty" => REQUIREMENT_SLACK_PENALTY)

# Regions (or nodes) of a reserve margin's demands; nothing (everything) in a single region
_reserve_area(p::PSIP.Portfolio, requirement::PSIP.Requirement, ::TransportModel) = Set(
    PSY.get_name(region) for d in _contributing_demands(p, requirement) for
    region in PSIP.get_region(d)
)
_reserve_area(
    ::PSIP.Portfolio,
    ::PSIP.Requirement,
    ::TransportModel{SingleRegionBalanceModel},
) = nothing

_names_in_area(technology::PSIP.Technology, ::Nothing) = get_variable_names(technology)
_names_in_area(technology::PSIP.Technology, area::Set{String}) = [
    name for (name, region) in
    zip(get_variable_names(technology), PSY.get_name.(PSIP.get_region(technology))) if
    region in area
]

# TODO: No derating is applied to the contribution of any resource yet.
function _add_reserve_contribution!(
    reserve::Dict{Int, JuMP.AffExpr},
    container::OptimizationContainer,
    ::PSIP.GenerationTechnology,
    names::Vector{String},
    tech_model::TechnologyModel{D},
    ::Vector{Int},
    period::Int,
    target_year::Int,
) where {D <: PSIP.GenerationTechnology}
    meta = string(get_investment_formulation(tech_model))
    for name in names
        capacity = _supply_capacity_in_year(container, D, meta, name, period, target_year)
        for contribution in values(reserve)
            JuMP.add_to_expression!(contribution, capacity)
        end
    end
    return
end

function _add_reserve_contribution!(
    reserve::Dict{Int, JuMP.AffExpr},
    container::OptimizationContainer,
    technology::PSIP.GenerationTechnology,
    names::Vector{String},
    tech_model::TechnologyModel{D, <:Any, <:Union{BasicDispatch, FixedOutput}},
    indexes::Vector{Int},
    period::Int,
    target_year::Int,
) where {
    D <: Union{
        PSIP.SupplyTechnology{<:Union{PSY.RenewableDispatch, PSY.RenewableNonDispatch}},
        PSIP.HydroTechnology{PSY.HydroDispatch},
    },
}
    # TODO: Run-of-river hydro is credited without its availability, as renewables are.
    time_mapping = IOM.get_time_mapping(container)
    meta = string(get_investment_formulation(tech_model))
    capacity = Dict(
        name => _supply_capacity_in_year(container, D, meta, name, period, target_year)
        for name in names
    )
    for op_ix in indexes
        time_series = retrieve_ops_time_series(technology, op_ix, time_mapping)
        capacity_factors = TimeSeries.values(IS.get_data(time_series))
        for (ix, t) in enumerate(get_consecutive_slices(time_mapping)[op_ix]), name in names
            JuMP.add_to_expression!(reserve[t], capacity_factors[ix], capacity[name])
        end
    end
    return
end

function _add_hydro_reserve_credit_containers!(
    container::OptimizationContainer,
    ::Type{D},
) where {D <: PSIP.HydroTechnology}
    has_container_key(container, HydroReserveCreditVariable, D) && return
    add_variable_container!(
        container,
        HydroReserveCreditVariable(),
        D,
        String[],
        Int[],
        Int[];
        sparse=true,
    )
    add_constraints_container!(
        container,
        HydroReserveCreditConstraint(),
        D,
        String[],
        Int[],
        Symbol[],
        Int[];
        sparse=true,
    )
    return
end

# Bound reserve credit separately so a retirement cannot restrict earlier dispatch.
function _add_reserve_contribution!(
    reserve::Dict{Int, JuMP.AffExpr},
    container::OptimizationContainer,
    technology::PSIP.HydroTechnology,
    names::Vector{String},
    tech_model::TechnologyModel{
        D,
        <:InvestmentTechnologyFormulation,
        BasicDispatchWithBudget,
    },
    indexes::Vector{Int},
    period::Int,
    target_year::Int,
) where {D <: PSIP.HydroTechnology}
    time_mapping = IOM.get_time_mapping(container)
    meta = string(get_investment_formulation(tech_model))
    output =
        get_variable(container, ActivePowerVariable(), D, string(BasicDispatchWithBudget))
    jump_model = get_jump_model(container)
    for name in names
        target = _supply_capacity_in_year(container, D, meta, name, period, target_year)
        for op_ix in indexes
            steps = get_consecutive_slices(time_mapping)[op_ix]
            first_year = Dates.year(get_timestamps(time_mapping)[first(steps)])
            # Within an investment period scheduled retirements can only reduce capacity.
            if first_year >= target_year || isequal(
                target,
                _supply_capacity_in_year(container, D, meta, name, period, first_year),
            )
                for t in steps
                    JuMP.add_to_expression!(reserve[t], output[name, t])
                end
                continue
            end
            _add_hydro_reserve_credit_containers!(container, D)
            credit = get_variable(container, HydroReserveCreditVariable(), D)
            limits = get_constraint(container, HydroReserveCreditConstraint(), D)
            # Overlapping reserve requirements share the same credit and energy budget.
            if !haskey(limits, (name, target_year, :budget, op_ix))
                budget = retrieve_ops_time_series(
                    technology,
                    op_ix,
                    time_mapping,
                    "ops_hydro_budget",
                )
                budget_fraction = sum(TimeSeries.values(IS.get_data(budget)))
                available = get_availability(technology) * target
                for t in steps
                    mw =
                        credit[name, target_year, t] = JuMP.@variable(
                            jump_model,
                            lower_bound = 0.0,
                            base_name = "HydroReserveCredit_{$name, $target_year, $t}"
                        )
                    limits[name, target_year, :dispatch, t] =
                        JuMP.@constraint(jump_model, mw <= output[name, t])
                    limits[name, target_year, :capacity, t] =
                        JuMP.@constraint(jump_model, mw <= available)
                end
                limits[name, target_year, :budget, op_ix] = JuMP.@constraint(
                    jump_model,
                    sum(credit[name, target_year, t] for t in steps) <=
                    budget_fraction * target
                )
            end
            for t in steps
                JuMP.add_to_expression!(reserve[t], credit[name, target_year, t])
            end
        end
    end
    return
end

# Reservoir hydro is credited with its dispatch, which the reservoir already limits
function _add_reserve_contribution!(
    reserve::Dict{Int, JuMP.AffExpr},
    container::OptimizationContainer,
    technology::PSIP.HydroTechnology,
    names::Vector{String},
    tech_model::TechnologyModel{
        D,
        <:InvestmentTechnologyFormulation,
        <:Union{ReservoirDispatch, LinkedReservoirDispatch},
    },
    indexes::Vector{Int},
    period::Int,
    target_year::Int,
) where {D <: PSIP.HydroTechnology}
    time_mapping = IOM.get_time_mapping(container)
    meta = string(get_investment_formulation(tech_model))
    output = get_variable(
        container,
        ActivePowerVariable(),
        D,
        string(get_operations_formulation(tech_model)),
    )
    jump_model = get_jump_model(container)
    for name in names
        target = _supply_capacity_in_year(container, D, meta, name, period, target_year)
        available = get_availability(technology) * target
        for op_ix in indexes
            steps = get_consecutive_slices(time_mapping)[op_ix]
            first_year = Dates.year(get_timestamps(time_mapping)[first(steps)])
            if first_year >= target_year || isequal(
                target,
                _supply_capacity_in_year(container, D, meta, name, period, first_year),
            )
                for t in steps
                    JuMP.add_to_expression!(reserve[t], output[name, t])
                end
                continue
            end
            _add_hydro_reserve_credit_containers!(container, D)
            credit = get_variable(container, HydroReserveCreditVariable(), D)
            limits = get_constraint(container, HydroReserveCreditConstraint(), D)
            for t in steps
                if !haskey(limits, (name, target_year, :capacity, t))
                    mw =
                        credit[name, target_year, t] = JuMP.@variable(
                            jump_model,
                            lower_bound = 0.0,
                            base_name = "HydroReserveCredit_{$name, $target_year, $t}"
                        )
                    limits[name, target_year, :dispatch, t] =
                        JuMP.@constraint(jump_model, mw <= output[name, t])
                    limits[name, target_year, :capacity, t] =
                        JuMP.@constraint(jump_model, mw <= available)
                end
                JuMP.add_to_expression!(reserve[t], credit[name, target_year, t])
            end
        end
    end
    return
end

function _add_reserve_contribution!(
    reserve::Dict{Int, JuMP.AffExpr},
    container::OptimizationContainer,
    ::Union{PSIP.StorageTechnology, PSIP.ColocatedSupplyStorageTechnology},
    names::Vector{String},
    tech_model::TechnologyModel,
    ::Vector{Int},
    ::Int,
    ::Int,
)
    for (t, contribution) in reserve, name in names
        _add_net_injection!(contribution, container, tech_model, name, t)
    end
    return
end

function _add_reserve_contribution!(
    reserve::Dict{Int, JuMP.AffExpr},
    container::OptimizationContainer,
    ::PSIP.HydroTechnology{PSY.HydroPumpTurbine},
    names::Vector{String},
    tech_model::TechnologyModel{
        <:PSIP.HydroTechnology{PSY.HydroPumpTurbine},
        <:Any,
        <:Union{CyclicalStorageDispatch, LinkedStorageDispatch},
    },
    ::Vector{Int},
    ::Int,
    ::Int,
)
    for (t, contribution) in reserve, name in names
        _add_net_injection!(contribution, container, tech_model, name, t)
    end
    return
end

# Attached lines crossing the area's boundary, with whether each ends inside it
function _boundary_lines(
    p::PSIP.Portfolio,
    requirement::PSIP.Requirement,
    area::Set{String};
    warn=false,
)
    lines = Tuple{PSIP.TransmissionTechnology, Bool}[]
    for line in _contributing_lines(p, requirement)
        from_inside, to_inside = map(in(area), _arc(line))
        if from_inside == to_inside
            warn &&
                @warn "Line $(PSIP.get_name(line)) is fully $(from_inside ? "inside" : "outside") the area of capacity reserve margin '$(PSIP.get_name(requirement))' (the regions of its demand technologies), so it does not contribute to it."
            continue
        end
        push!(lines, (line, to_inside))
    end
    return lines
end

# Lines have no effect in a single region model
function _boundary_lines(
    p::PSIP.Portfolio,
    requirement::PSIP.Requirement,
    ::Nothing;
    warn=false,
)
    warn && _warn_ignored_contributors(
        _contributing_lines(p, requirement),
        requirement,
        "Lines",
    )
    return Tuple{PSIP.TransmissionTechnology, Bool}[]
end

_line_branches(::PTDFNetworkData, ::PSIP.TransmissionTechnology) = []
function _line_branches(network::PTDFNetworkData, line::PSIP.NodalACTransportTechnology)
    name = PSIP.get_name(line)
    return [
        [c for c in network.merged_corridors if name in _line_names(c)]
        [c for c in network.new_corridors if c.line.name == name]
        [u for u in network.unit_lines if u.line.name == name]
    ]
end

# Lines dispatched outside the PTDF (an AC line in it without branches carries no flow)
_is_link(::PTDFNetworkData, ::PSIP.TransmissionTechnology) = true
_is_link(network::PTDFNetworkData, line::PSIP.NodalACTransportTechnology) =
    PSIP.get_name(line) in network.transport_lines

# Monitors the corridors of the boundary lines so that their flows are in the model
_monitor_boundary_corridors!(::TransportModel, ::Vector) = nothing
function _monitor_boundary_corridors!(
    transport_model::TransportModel{NodalPTDFModel},
    lines::Vector,
)
    network = get_network_data(transport_model)
    line_names = Set(PSIP.get_name(line) for (line, _) in lines)
    for corridor in network.merged_corridors
        isdisjoint(line_names, _line_names(corridor)) ||
            push!(network.monitored, corridor.name)
    end
    return
end

function _add_link_inflow!(
    reserve::Dict{Int, JuMP.AffExpr},
    container::OptimizationContainer,
    line::PSIP.TransmissionTechnology,
    into_area::Bool,
    tech_model::TechnologyModel{D, <:Any, BasicDispatch},
    op_ix::Int,
) where {D <: PSIP.TransmissionTechnology}
    meta = string(get_operations_formulation(tech_model))
    flow = get_variable(container, FlowActivePowerVariable(), D, meta)
    name = PSIP.get_name(line)
    for t in get_consecutive_slices(IOM.get_time_mapping(container))[op_ix]
        JuMP.add_to_expression!(reserve[t], into_area ? 1.0 : -1.0, flow[name, t])
    end
    return
end

# Inflow net of its losses; the terminal in the area bears half the constant losses
function _add_link_inflow!(
    reserve::Dict{Int, JuMP.AffExpr},
    container::OptimizationContainer,
    line::PSIP.TransmissionTechnology,
    into_area::Bool,
    tech_model::TechnologyModel{D, <:Any, BasicDispatchWithLosses},
    op_ix::Int,
) where {D <: ControllableTransportTechnology}
    time_mapping = IOM.get_time_mapping(container)
    period = get_inverse_invest_mapping(time_mapping)[op_ix]
    meta = string(get_operations_formulation(tech_model))
    from_to = get_variable(container, FlowActivePowerFromToVariable(), D, meta)
    to_from = get_variable(container, FlowActivePowerToFromVariable(), D, meta)
    toward, away = into_area ? (from_to, to_from) : (to_from, from_to)
    investment_meta = string(get_investment_formulation(tech_model))
    capacity = get_expression(container, CumulativeCapacity(), D, investment_meta)
    rate, constant = _loss_terms(line)
    name = PSIP.get_name(line)
    for t in get_consecutive_slices(time_mapping)[op_ix]
        JuMP.add_to_expression!(reserve[t], 1.0 - rate, toward[name, t])
        JuMP.add_to_expression!(reserve[t], -1.0, away[name, t])
        JuMP.add_to_expression!(reserve[t], -constant / 2, capacity[name, period])
    end
    return
end

function _add_link_inflows!(
    reserve::Dict{Int, JuMP.AffExpr},
    container::OptimizationContainer,
    lines::Vector,
    names_to_model_map::Dict{String, TechnologyModel},
    req_name::String,
    op_ix::Int,
)
    for (line, into_area) in lines
        tech_model = _contributor_model(names_to_model_map, req_name, line)
        _add_link_inflow!(reserve, container, line, into_area, tech_model, op_ix)
    end
    return
end

_add_boundary_inflows!(
    reserve::Dict{Int, JuMP.AffExpr},
    container::OptimizationContainer,
    lines::Vector,
    names_to_model_map::Dict{String, TechnologyModel},
    req_name::String,
    ::TransportModel,
    ::Union{Nothing, Set{String}},
    op_ix::Int,
) = _add_link_inflows!(reserve, container, lines, names_to_model_map, req_name, op_ix)

# AC lines contribute the flows of their PTDF branches, each branch once
function _add_boundary_inflows!(
    reserve::Dict{Int, JuMP.AffExpr},
    container::OptimizationContainer,
    lines::Vector,
    names_to_model_map::Dict{String, TechnologyModel},
    req_name::String,
    transport_model::TransportModel{NodalPTDFModel},
    area::Set{String},
    op_ix::Int,
)
    network = get_network_data(transport_model)
    branches = unique(
        b -> b.name,
        [b for (line, _) in lines for b in _line_branches(network, line)],
    )
    flow = get_expression(container, PTDFBranchFlow(), PSIP.Portfolio)
    for branch in branches,
        t in get_consecutive_slices(IOM.get_time_mapping(container))[op_ix]

        JuMP.add_to_expression!(
            reserve[t],
            last(branch.arc) in area ? 1.0 : -1.0,
            flow[branch.name, t],
        )
    end
    controlled = [(line, into) for (line, into) in lines if _is_link(network, line)]
    _add_link_inflows!(reserve, container, controlled, names_to_model_map, req_name, op_ix)
    return
end

function construct_requirement!(
    ::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ArgumentConstructStage,
    ::Type{T},
    ::Type{B},
    transport_model::TransportModel{<:AbstractTransportAggregation},
    names_to_model_map::Dict{String, TechnologyModel},
    ::Vector{X},
) where {
    T <: PSIP.CapacityReserveMargin,
    B <: RequirementCapacityReserveMargin,
    X <: RequirementModel,
}
    for name in names
        req = PSIP.get_requirement(T, p, name)
        _check_contributors(
            p,
            req,
            names_to_model_map;
            demands=true,
            require_resources=false,
        )
        _warn_ignored_contributors(
            _contributing_end_uses(p, req),
            req,
            "Demand side technologies",
        )
        area = _reserve_area(p, req, transport_model)
        lines = _boundary_lines(p, req, area; warn=true)
        for (line, _) in lines
            _contributor_model(names_to_model_map, name, line)
        end
        resources = _contributing_resources(p, req)
        if isempty(lines) &&
           all(resource -> isempty(_names_in_area(resource, area)), resources)
            throw(
                IS.ConflictingInputsError(
                    "Capacity reserve margin '$name' has no attached resource in its area " *
                    "(the regions of its demand technologies) and no attached line " *
                    "crossing its boundary",
                ),
            )
        end
        _monitor_boundary_corridors!(transport_model, lines)
        outside = [
            name for resource in resources for name in
            setdiff(get_variable_names(resource), _names_in_area(resource, area))
        ]
        isempty(outside) ||
            @warn "Resources $(join(outside, ", ")) attached to capacity reserve margin '$name' are outside its area (the regions of its demand technologies), so they do not contribute to it."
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
    transport_model::TransportModel{<:AbstractTransportAggregation},
    names_to_model_map::Dict{String, TechnologyModel},
    requirement_model_vector::Vector{X},
) where {
    T <: PSIP.CapacityReserveMargin,
    B <: RequirementCapacityReserveMargin,
    X <: RequirementModel,
}
    requirements = [PSIP.get_requirement(T, p, n) for n in names]
    add_constraints!(
        container,
        CapacityReserveMarginConstraint(),
        p,
        requirements,
        B(),
        names_to_model_map,
        requirement_model_vector,
        transport_model,
    )
    return
end

# In each step of the target period, feasibility periods included:
# contributions + slack >= (1 + fraction) * demand
function add_constraints!(
    container::OptimizationContainer,
    ::CapacityReserveMarginConstraint,
    p::PSIP.Portfolio,
    requirements::Vector{T},
    ::RequirementCapacityReserveMargin,
    names_to_model_map::Dict{String, TechnologyModel},
    requirement_model_vector::Vector{X},
    transport_model::TransportModel{<:AbstractTransportAggregation},
) where {T <: PSIP.CapacityReserveMargin, X <: RequirementModel}
    time_mapping = IOM.get_time_mapping(container)
    time_steps = get_time_steps(time_mapping)
    consecutive_slices = get_consecutive_slices(time_mapping)
    map_to_op = get_investment_map_to_operational_slices(time_mapping)
    map_to_feasibility = get_investment_map_to_feasibility_slices(time_mapping)
    jump_model = get_jump_model(container)
    demand_expression = get_expression(container, DemandExpression(), PSIP.Portfolio)
    con = add_constraints_container!(
        container,
        CapacityReserveMarginConstraint(),
        T,
        PSIP.get_name.(requirements),
        time_steps,
    )
    slacks =
        _add_slack_container!(container, requirements, requirement_model_vector, time_steps)

    for (req, model) in zip(requirements, requirement_model_vector)
        req_name = PSIP.get_name(req)
        period = _target_investment_period(time_mapping, req)
        target_year = PSIP.get_target_year(req)
        op_indexes = map_to_op[period]
        indexes = [op_indexes; map_to_feasibility[period]]
        if isempty(indexes)
            throw(
                IS.ConflictingInputsError(
                    "Capacity reserve margin '$req_name' has target year " *
                    "$target_year, but its investment period has no " *
                    "representative periods",
                ),
            )
        end
        reserve = Dict(
            t => JuMP.AffExpr(0.0) for op_ix in indexes for t in consecutive_slices[op_ix]
        )
        op_steps = [t for op_ix in op_indexes for t in consecutive_slices[op_ix]]
        area = _reserve_area(p, req, transport_model)
        lines = _boundary_lines(p, req, area)
        for op_ix in indexes
            _add_boundary_inflows!(
                reserve,
                container,
                lines,
                names_to_model_map,
                req_name,
                transport_model,
                area,
                op_ix,
            )
        end
        for resource in _contributing_resources(p, req)
            names_in_area = _names_in_area(resource, area)
            isempty(names_in_area) && continue
            tech_model = _contributor_model(names_to_model_map, req_name, resource)
            _add_reserve_contribution!(
                reserve,
                container,
                resource,
                names_in_area,
                tech_model,
                indexes,
                period,
                target_year,
            )
        end
        # Curtailment and net shifted demand (in full, no derating yet) count as capacity;
        # involuntary shedding does not. Unserved demand only exists at operational steps.
        for d in _contributing_demands(p, req)
            formulation = _demand_formulation(names_to_model_map, d)
            _add_unserved_demand!(
                t -> reserve[t],
                container,
                d,
                formulation,
                op_steps,
                1.0;
                credited=true,
            )
            _add_demand_shift!(
                t -> reserve[t],
                container,
                d,
                formulation,
                keys(reserve),
                -1.0,
            )
        end

        if get_use_slacks(model)
            cost_factor =
                get_attributes(model)["slack_penalty"] *
                _period_cost_factor(container, _slack_discount_rate(p, req), period)
            for op_ix in op_indexes, t in consecutive_slices[op_ix]
                cost = cost_factor * get_time_step_weight(container, op_ix)
                _add_requirement_slack!(reserve[t], container, slacks, cost, req_name, t)
            end
            # No constraint outside the target period, and no slack at feasibility steps
            _fix_unused_slacks!(container, slacks, req_name, op_steps)
        end

        margin = 1.0 + PSIP.get_capacity_reserve_fraction(req)
        demand_names = PSIP.get_name.(_contributing_demands(p, req))
        for (t, contribution) in reserve
            demand = sum(
                JuMP.constant(demand_expression[name, t]) for name in demand_names;
                init=0.0,
            )
            con[req_name, t] = JuMP.@constraint(jump_model, contribution >= margin * demand)
        end
    end
    return
end
