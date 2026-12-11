"""
PSI-specific methods on OptimizationContainer.
"""

function OptimizationContainer(
    portfolio::PSIP.Portfolio,
    settings::IOM.Settings,
    jump_model::Union{Nothing, JuMP.Model},
)
    # Delegate to IOM's constructor, passing the Portfolio as the "system" (Option 1: duck-typed
    # via `get_base_power`/`stores_time_series_in_memory` methods defined in PSI). This keeps the
    # container in sync with IOM's struct and keeps IOM free of any portfolio dependency.
    container =
        IOM.OptimizationContainer(portfolio, settings, jump_model, PSY.SingleTimeSeries)
    _register_objective_function!(container.objective_function)
    return container
end

# System-less container (e.g. for objective-function unit tests). Uses IOM's `nothing`-"system"
# accessor defaults (base_power = 1.0).
function OptimizationContainer(
    settings::IOM.Settings,
    jump_model::Union{Nothing, JuMP.Model},
)
    container =
        IOM.OptimizationContainer(nothing, settings, jump_model, PSY.SingleTimeSeries)
    _register_objective_function!(container.objective_function)
    return container
end

function _assign_container!(
    container::Union{Dict, OrderedDict},
    key::OptimizationContainerKey,
    value,
)
    if haskey(container, key)
        @error "$(IOM.encode_key(key)) is already stored" sort!(
            IOM.encode_key.(keys(container)),
        )
        throw(IS.InvalidValue("$key is already stored"))
    end
    container[key] = value
    return
end

####################################### Variable Container #################################
function _add_variable_container!(
    container::OptimizationContainer,
    var_key::VariableKey{T, U},
    sparse::Bool,
    axs...,
) where {T <: VariableType, U <: Union{PSIP.Technology, PSIP.Portfolio, PSIP.Requirement}}
    if sparse
        var_container = sparse_container_spec(JuMP.VariableRef, axs...)
    else
        var_container = container_spec(JuMP.VariableRef, axs...)
    end
    _assign_container!(container.variables, var_key, var_container)
    return var_container
end

function add_variable_container!(
    container::OptimizationContainer,
    ::T,
    ::Type{U},
    axs...;
    sparse=false,
    meta=IOM.CONTAINER_KEY_EMPTY_META,
) where {T <: VariableType, U <: Union{PSIP.Technology, PSIP.Portfolio, PSIP.Requirement}}
    var_key = VariableKey(T, U, meta)
    return _add_variable_container!(container, var_key, sparse, axs...)
end

function add_variable_container!(
    container::OptimizationContainer,
    ::T,
    ::Type{U},
    meta::String,
    axs...;
    sparse=false,
) where {T <: VariableType, U <: Union{PSIP.Technology, PSIP.Portfolio, PSIP.Requirement}}
    var_key = VariableKey(T, U, meta)
    return _add_variable_container!(container, var_key, sparse, axs...)
end

function _get_pwl_variables_container()
    contents = Dict{Tuple{String, Int, Int}, Any}()
    return SparseAxisArray(contents)
end

function add_variable_container!(
    container::OptimizationContainer,
    ::T,
    ::Type{U};
    meta=IOM.CONTAINER_KEY_EMPTY_META,
) where {
    T <: SparseVariableType,
    U <: Union{PSIP.Technology, PSIP.Portfolio, PSIP.Requirement},
}
    var_key = VariableKey(T, U, meta)
    _assign_container!(container.variables, var_key, _get_pwl_variables_container())
    return container.variables[var_key]
end

function get_variable_keys(container::OptimizationContainer)
    return collect(keys(container.variables))
end

function get_variable(
    container::OptimizationContainer,
    ::T,
    ::Type{U},
    meta::String=IOM.CONTAINER_KEY_EMPTY_META,
) where {T <: VariableType, U <: Union{PSIP.Technology, PSIP.Portfolio, PSIP.Requirement}}
    return get_variable(container, VariableKey(T, U, meta))
end

##################################### Constraint Container #################################
function _add_constraints_container!(
    container::OptimizationContainer,
    cons_key::ConstraintKey,
    axs...;
    sparse=false,
)
    if sparse
        cons_container = sparse_container_spec(JuMP.ConstraintRef, axs...)
    else
        cons_container = container_spec(JuMP.ConstraintRef, axs...)
    end
    _assign_container!(container.constraints, cons_key, cons_container)
    return cons_container
end

function add_constraints_container!(
    container::OptimizationContainer,
    ::T,
    ::Type{U},
    axs...;
    sparse=false,
    meta=IOM.CONTAINER_KEY_EMPTY_META,
) where {T <: ConstraintType, U <: Union{PSIP.Technology, PSIP.Portfolio, PSIP.Requirement}}
    cons_key = ConstraintKey(T, U, meta)
    return _add_constraints_container!(container, cons_key, axs...; sparse=sparse)
end

function get_constraint_keys(container::OptimizationContainer)
    return collect(keys(container.constraints))
end

function get_constraint(container::OptimizationContainer, key::ConstraintKey)
    var = get(container.constraints, key, nothing)
    if var === nothing
        name = IOM.encode_key(key)
        keys = IOM.encode_key.(get_constraint_keys(container))
        throw(IS.InvalidValue("constraint $name is not stored. $keys"))
    end

    return var
end

function get_constraint(
    container::OptimizationContainer,
    ::T,
    ::Type{U},
    meta::String=IOM.CONTAINER_KEY_EMPTY_META,
) where {T <: ConstraintType, U <: Union{PSIP.Technology, PSIP.Portfolio, PSIP.Requirement}}
    return get_constraint(container, ConstraintKey(T, U, meta))
end

##################################### Expression Container #################################

function _add_expression_container!(
    container::OptimizationContainer,
    expr_key::ExpressionKey,
    ::Type{T},
    axs...;
    sparse=false,
) where {T <: JuMP.AbstractJuMPScalar}
    if sparse
        expr_container = sparse_container_spec(T, axs...)
    else
        expr_container = container_spec(T, axs...)
    end
    remove_undef!(expr_container)
    _assign_container!(container.expressions, expr_key, expr_container)
    return expr_container
end

function add_expression_container!(
    container::OptimizationContainer,
    ::T,
    ::Type{U},
    axs...;
    sparse=false,
    meta=IOM.CONTAINER_KEY_EMPTY_META,
) where {T <: ExpressionType, U <: Union{PSIP.Technology, PSIP.Portfolio, PSIP.Requirement}}
    expr_key = ExpressionKey(T, U, meta)
    return _add_expression_container!(container, expr_key, GAE, axs...; sparse=sparse)
end

function get_expression_keys(container::OptimizationContainer)
    return collect(keys(container.expressions))
end

function get_expression(container::OptimizationContainer, key::ExpressionKey)
    var = get(container.expressions, key, nothing)
    if var === nothing
        throw(
            IS.InvalidValue(
                "expression $key is not stored. $(collect(keys(container.expressions)))",
            ),
        )
    end

    return var
end

function get_expression(
    container::OptimizationContainer,
    ::T,
    ::Type{U},
    meta=IOM.CONTAINER_KEY_EMPTY_META,
) where {T <: ExpressionType, U <: Union{PSIP.Technology, PSIP.Portfolio, PSIP.Requirement}}
    return get_expression(container, ExpressionKey(T, U, meta))
end

function get_expression(
    container::OptimizationContainer,
    ::T,
    meta=IOM.CONTAINER_KEY_EMPTY_META,
) where {T <: ExpressionType}
    return get_expression(container, ExpressionKey(T, meta))
end

##################################### has_container_key #################################
function has_container_key(
    container::OptimizationContainer,
    ::Type{T},
    ::Type{U},
    meta=IOM.CONTAINER_KEY_EMPTY_META,
) where {T <: ExpressionType, U <: Union{PSIP.Technology, PSIP.Portfolio, PSIP.Requirement}}
    key = ExpressionKey(T, U, meta)
    return haskey(container.expressions, key)
end

function has_container_key(
    container::OptimizationContainer,
    ::Type{T},
    ::Type{U},
    meta=IOM.CONTAINER_KEY_EMPTY_META,
) where {T <: VariableType, U <: Union{PSIP.Technology, PSIP.Portfolio, PSIP.Requirement}}
    key = VariableKey(T, U, meta)
    return haskey(container.variables, key)
end

function has_container_key(
    container::OptimizationContainer,
    ::Type{T},
    ::Type{U},
    meta=IOM.CONTAINER_KEY_EMPTY_META,
) where {
    T <: AuxVariableType,
    U <: Union{PSIP.Technology, PSIP.Portfolio, PSIP.Requirement},
}
    key = AuxVarKey(T, U, meta)
    return haskey(container.aux_variables, key)
end

function has_container_key(
    container::OptimizationContainer,
    ::Type{T},
    ::Type{U},
    meta=IOM.CONTAINER_KEY_EMPTY_META,
) where {T <: ConstraintType, U <: Union{PSIP.Technology, PSIP.Portfolio, PSIP.Requirement}}
    key = ConstraintKey(T, U, meta)
    return haskey(container.constraints, key)
end

##################################### Objective Function Container #################################
function add_to_objective_operations_expression!(
    container::OptimizationContainer,
    cost_expr::T,
) where {T <: Union{Float64, JuMP.AbstractJuMPScalar}}
    _track_objective_operation_terms!(container.objective_function, cost_expr)
    # Map PSI operation_terms -> IOM variant_terms (AffExpr) where possible.
    # Quadratic terms are stored in invariant_terms after promoting it to QuadExpr.
    if cost_expr isa JuMP.GenericQuadExpr
        invariant_terms = container.objective_function.invariant_terms
        if invariant_terms isa JuMP.GenericAffExpr
            quad_terms = JuMP.QuadExpr()
            JuMP.add_to_expression!(quad_terms, invariant_terms)
            container.objective_function.invariant_terms = quad_terms
        end
        JuMP.add_to_expression!(container.objective_function.invariant_terms, cost_expr)
    else
        JuMP.add_to_expression!(container.objective_function.variant_terms, cost_expr)
    end
    return
end

function add_to_objective_investment_expression!(
    container::OptimizationContainer,
    cost_expr::T,
) where {T <: Union{Float64, JuMP.AbstractJuMPScalar}}
    _track_objective_capital_terms!(container.objective_function, cost_expr)
    # Map PSI capital_terms -> IOM invariant_terms
    if cost_expr isa JuMP.GenericQuadExpr
        invariant_terms = container.objective_function.invariant_terms
        if invariant_terms isa JuMP.GenericAffExpr
            quad_terms = JuMP.QuadExpr()
            JuMP.add_to_expression!(quad_terms, invariant_terms)
            container.objective_function.invariant_terms = quad_terms
        end
        JuMP.add_to_expression!(container.objective_function.invariant_terms, cost_expr)
    else
        JuMP.add_to_expression!(container.objective_function.invariant_terms, cost_expr)
    end
    return
end

# Hours of a year that each time step of the representative period stands for
function get_time_step_weight(container::OptimizationContainer, op_ix::Int)
    return get_operational_weights(container)[op_ix] *
           get_time_step_length(IOM.get_time_mapping(container), op_ix)
end

# Weights are per year: the period length is applied when costs are discounted
function check_operational_weights(time_mapping::InvestmentTimeMapping)
    operational_weights = get_operational_weights(time_mapping)
    consecutive_slices = get_consecutive_slices(time_mapping)
    investment_time_stamps = get_investment_time_stamps(time_mapping)
    investment_to_operational_ixs = get_investment_map_to_operational_slices(time_mapping)
    for stage in get_investment_time_steps(time_mapping)
        stage_operational_indexes = investment_to_operational_ixs[stage]
        isempty(stage_operational_indexes) && continue
        represented_hours = 0.0
        for op_ix in stage_operational_indexes
            represented_hours +=
                operational_weights[op_ix] *
                length(consecutive_slices[op_ix]) *
                get_time_step_length(time_mapping, op_ix)
        end
        represented_years = represented_hours / HOURS_PER_YEAR
        if abs(represented_years - 1.0) > OPERATIONAL_WEIGHTS_TOLERANCE
            @warn "The operational weights of investment period $(investment_time_stamps[stage]) " *
                  "represent $(round(represented_years; digits=3)) years of operation. " *
                  "The weighted duration of the representative slices of each investment " *
                  "period should add up to one year."
        end
    end
    return
end

##### Initialize Expressions #####

function _make_container_array(ax...)
    return remove_undef!(DenseAxisArray{GAE}(undef, ax...))
end

function _make_system_expressions!(
    container::OptimizationContainer,
    ::Type{SingleRegionBalanceModel},
)
    time_mapping = IOM.get_time_mapping(container)
    time_steps = IOM.get_time_steps(time_mapping)
    operational_indexes = get_operational_indexes(time_mapping)
    container.expressions = Dict(
        ExpressionKey(EnergyBalance, PSIP.Portfolio) =>
            _make_container_array([SINGLE_REGION], time_steps),
        ExpressionKey(WeightedEnergyDemand, PSIP.Portfolio) =>
            _make_container_array([SINGLE_REGION], operational_indexes),
    )
    return
end

function _make_system_expressions!(
    container::OptimizationContainer,
    ::Type{MultiRegionBalanceModel},
    port::PSIP.Portfolio,
)
    regions = PSY.get_name.(PSIP.get_model_topologies(port, PSIP.get_zone_type(port)))
    time_mapping = IOM.get_time_mapping(container)
    time_steps = IOM.get_time_steps(time_mapping)
    operational_indexes = get_operational_indexes(time_mapping)
    container.expressions = OrderedDict(
        ExpressionKey(EnergyBalance, PSIP.Portfolio) =>
            _make_container_array(regions, time_steps),
        ExpressionKey(WeightedEnergyDemand, PSIP.Portfolio) =>
            _make_container_array(regions, operational_indexes),
    )
    return
end

function _make_system_expressions!(
    container::OptimizationContainer,
    ::Type{<:AbstractNodalTransportAggregation},
    port::PSIP.Portfolio,
)
    nodes = PSY.get_name.(PSIP.get_model_topologies(port, PSY.ACBus))
    time_mapping = IOM.get_time_mapping(container)
    time_steps = IOM.get_time_steps(time_mapping)
    operational_indexes = get_operational_indexes(time_mapping)
    container.expressions = Dict(
        ExpressionKey(EnergyBalance, PSIP.Portfolio) =>
            _make_container_array(nodes, time_steps),
        ExpressionKey(WeightedEnergyDemand, PSIP.Portfolio) =>
            _make_container_array(nodes, operational_indexes),
    )
    return
end

function initialize_system_expressions!(
    container::OptimizationContainer,
    transport_model::TransportModel{T},
    port::PSIP.Portfolio,
) where {T <: SingleRegionBalanceModel}
    _make_system_expressions!(container, T)
    return
end

function initialize_system_expressions!(
    container::OptimizationContainer,
    transport_model::TransportModel{T},
    port::PSIP.Portfolio,
) where {T <: MultiRegionBalanceModel}
    _make_system_expressions!(container, T, port)
    return
end

function initialize_system_expressions!(
    container::OptimizationContainer,
    transport_model::TransportModel{T},
    port::PSIP.Portfolio,
) where {T <: AbstractNodalTransportAggregation}
    _make_system_expressions!(container, T, port)
    return
end

################################### Aux Variables and Duals ############################

function calculate_aux_variables!(container::OptimizationContainer, port::PSIP.Portfolio)
    aux_vars = get_aux_variables(container)
    for key in keys(aux_vars)
        calculate_aux_variable_value!(container, key, port)
    end
    return RunStatus.SUCCESSFULLY_FINALIZED
end

function _calculate_dual_variables_continuous_model!(
    container::OptimizationContainer,
    ::PSIP.Portfolio,
)
    constraints = get_constraints(container)
    for key in collect(keys(get_duals(container)))
        constraint = constraints[key]
        # Entries without a constraint (e.g. outside a requirement's target period) stay NaN
        values = DenseAxisArray(fill(NaN, size(constraint)), axes(constraint)...)
        for i in eachindex(constraint.data)
            if isassigned(constraint.data, i)
                values.data[i] = JuMP.dual(constraint.data[i])
            end
        end
        container.duals[key] = values
    end
    return RunStatus.SUCCESSFULLY_FINALIZED
end

# Duals of the LP with the discrete variables fixed, which stay fixed until the next solve
function _calculate_dual_variables_discrete_model!(
    container::OptimizationContainer,
    port::PSIP.Portfolio,
)
    jump_model = get_jump_model(container)
    variables = JuMP.all_variables(jump_model)
    values = JuMP.value.(variables)
    jump_model.ext[:unfix_discrete_variables] = JuMP.fix_discrete_variables(jump_model)
    JuMP.optimize!(jump_model)
    if JuMP.dual_status(jump_model) == MOI.FEASIBLE_POINT
        return _calculate_dual_variables_continuous_model!(container, port)
    end
    @warn "Duals not computed: the LP with fixed discrete variables returned $(JuMP.termination_status(jump_model))"
    unfix_discrete_variables!(container)
    try
        JuMP.set_start_value.(variables, values)
    catch err
        err isa MOI.UnsupportedAttribute || rethrow()
    end
    JuMP.optimize!(jump_model)
    constraints = get_constraints(container)
    for key in collect(keys(get_duals(container)))
        constraint = constraints[key]
        container.duals[key] =
            DenseAxisArray(fill(NaN, size(constraint)), axes(constraint)...)
    end
    if JuMP.primal_status(jump_model) != MOI.FEASIBLE_POINT
        return RunStatus.FAILED
    end
    return RunStatus.SUCCESSFULLY_FINALIZED
end

function unfix_discrete_variables!(container::OptimizationContainer)
    unfix = pop!(get_jump_model(container).ext, :unfix_discrete_variables, nothing)
    isnothing(unfix) && return
    unfix()
    return
end

function calculate_dual_variables!(
    container::OptimizationContainer,
    port::PSIP.Portfolio,
    is_milp::Bool,
)
    isempty(get_duals(container)) && return RunStatus.SUCCESSFULLY_FINALIZED
    if is_milp
        return _calculate_dual_variables_discrete_model!(container, port)
    end
    return _calculate_dual_variables_continuous_model!(container, port)
end

##### Build Models #######

function build_model!(
    container::OptimizationContainer,
    template::InvestmentModelTemplate,
    port::PSIP.Portfolio;
    monitor_iteratively::Bool=false,
)
    transport_model = get_transport_model(template)
    initialize_system_expressions!(container, transport_model, port)
    initialize_network!(transport_model, template, port, monitor_iteratively)
    initialize_demands!(container, port)

    tech_names = [
        collect(values(template.technology_models))
        collect(values(template.branch_models))
    ]

    # Check for duplicate technologies
    flattened_list = collect(Iterators.flatten(tech_names))
    if !allunique(flattened_list)
        duplicates = unique(filter(n -> count(==(n), flattened_list) > 1, flattened_list))
        throw(
            IS.ConflictingInputsError(
                "Names used by more than one technology or line model: " *
                join(duplicates, ", "),
            ),
        )
    end

    # Technology Maps #
    type_capital_map, type_operation_map, type_feasibility_map =
        get_type_formulation_to_names_map(template.technology_models, port)
    names_to_model_map = names_to_technology_model_map(template.technology_models)
    # Branch Technology Maps #
    br_type_capital_map, br_type_operation_map, br_type_feasibility_map =
        get_type_formulation_to_names_map(template.branch_models, port)
    br_names_to_model_map = names_to_technology_model_map(template.branch_models)
    # Requirement Maps #
    requirement_names_to_model_map =
        names_to_requirement_model_map(get_requirement_models(template))
    requirement_map =
        get_requirement_formulation_to_names_map(get_requirement_models(template), port)
    # Requirements can have technologies and lines attached
    requirement_technology_models = merge(names_to_model_map, br_names_to_model_map)

    # Only build the feasibility model if there are feasibility timesteps
    if is_feasibility_empty(IOM.get_time_mapping(container))
        models = [template.capital_model, template.operation_model]
        tech_maps = [type_capital_map, type_operation_map]
        br_maps = [br_type_capital_map, br_type_operation_map]
    else
        models =
            [template.capital_model, template.operation_model, template.feasibility_model]
        tech_maps = [type_capital_map, type_operation_map, type_feasibility_map]
        br_maps = [br_type_capital_map, br_type_operation_map, br_type_feasibility_map]
    end

    ########################
    #### Argument Stage ####
    ########################

    # Order is required
    # Arguments for Technologies #
    for (ix, type_map) in enumerate(tech_maps)
        for (tuple, name_list) in type_map
            tech_type, tech_formulation = tuple
            tech_model_vector =
                names_to_technology_model_vector(names_to_model_map, name_list)
            construct_technologies!(
                container,
                port,
                name_list,
                ArgumentConstructStage(),
                models[ix],
                tech_type,
                tech_formulation,
                transport_model,
                tech_model_vector,
            )
        end
        # Apply retirements to the surviving original MW before operations use opening capacity.
        if ix == 1
            link_retrofits!(container, port, names_to_model_map)
            retirement_schedule = Dict{Int, Vector{String}}()
            for ((tech_type, tech_formulation), names) in type_capital_map
                _add_supply_retirements!(
                    container,
                    port,
                    tech_type,
                    names,
                    tech_formulation,
                    retirement_schedule,
                )
            end
            _check_retirement_weights(container, retirement_schedule)
        end
    end

    # Requirements (policies spanning multiple technologies/regions) — argument stage
    construct_requirements!(
        container,
        port,
        ArgumentConstructStage(),
        requirement_map,
        requirement_names_to_model_map,
        requirement_technology_models,
        transport_model,
    )

    # Branches Model Arguments #
    for (ix, type_map) in enumerate(br_maps)
        for (tuple, name_list) in type_map
            tech_type, tech_formulation = tuple
            tech_model_vector =
                names_to_technology_model_vector(br_names_to_model_map, name_list)
            construct_technologies!(
                container,
                port,
                name_list,
                ArgumentConstructStage(),
                models[ix],
                tech_type,
                tech_formulation,
                transport_model,
                tech_model_vector,
            )
        end
    end

    # Constructor for transport model, adds EnergyBalanceConstraint
    construct_transport!(container, port, transport_model)

    ########################
    ##### Model Stage ######
    ########################

    # Model for Technologies #
    for (ix, type_map) in enumerate(tech_maps)
        for (tuple, name_list) in type_map
            tech_type, tech_formulation = tuple
            tech_model_vector =
                names_to_technology_model_vector(names_to_model_map, name_list)
            construct_technologies!(
                container,
                port,
                name_list,
                ModelConstructStage(),
                models[ix],
                tech_type,
                tech_formulation,
                transport_model,
                tech_model_vector,
            )
        end
    end

    # Requirements (policies spanning multiple technologies/regions) — model stage
    construct_requirements!(
        container,
        port,
        ModelConstructStage(),
        requirement_map,
        requirement_names_to_model_map,
        requirement_technology_models,
        transport_model,
    )
    _add_requirement_duals!(container, requirement_map, requirement_names_to_model_map)

    # Branches Model Arguments #
    for (ix, type_map) in enumerate(br_maps)
        for (tuple, name_list) in type_map
            tech_type, tech_formulation = tuple
            tech_model_vector =
                names_to_technology_model_vector(br_names_to_model_map, name_list)
            construct_technologies!(
                container,
                port,
                name_list,
                ModelConstructStage(),
                models[ix],
                tech_type,
                tech_formulation,
                transport_model,
                tech_model_vector,
            )
        end
    end
    TimerOutputs.@timeit BUILD_PROBLEMS_TIMER "Objective" begin
        @debug "Building Objective" _group = LOG_GROUP_OPTIMIZATION_CONTAINER
        update_objective_function!(container)
    end
    @debug "Total operation count $(get_jump_model(container).operator_counter)" _group =
        LOG_GROUP_OPTIMIZATION_CONTAINER

    IOM.check_optimization_container(container)
    return
end

"""
Default solve method for OptimizationContainer
"""
function solve_model!(
    container::OptimizationContainer,
    port::PSIP.Portfolio;
    duals::Bool=true,
)
    conflict = container.infeasibility_conflict
    empty!(conflict)

    optimizer_stats = get_optimizer_stats(container)

    jump_model = get_jump_model(container)
    unfix_discrete_variables!(container)

    _,
    optimizer_stats.timed_solve_time,
    optimizer_stats.solve_bytes_alloc,
    optimizer_stats.sec_in_gc = @timed JuMP.optimize!(jump_model)
    model_status = JuMP.primal_status(jump_model)

    if model_status != MOI.FEASIBLE_POINT::MOI.ResultStatusCode
        @error "Optimizer returned $(model_status) (termination_status = $(JuMP.termination_status(jump_model)))"
        if IOM.get_calculate_conflict(get_settings(container))
            compute_conflict!(container)
        end
        return RunStatus.FAILED
    end

    _, optimizer_stats.timed_calculate_aux_variables =
        @timed calculate_aux_variables!(container, port)

    # Needs to be called here to avoid issues when getting duals from MILPs
    write_optimizer_stats!(container)

    duals || return RunStatus.SUCCESSFULLY_FINALIZED
    status, optimizer_stats.timed_calculate_dual_variables =
        @timed calculate_dual_variables!(container, port, is_milp(container))

    return status
end

function compute_conflict!(container::OptimizationContainer)
    jump_model = get_jump_model(container)
    settings = get_settings(container)
    get_optimizer_solve_log_print(settings) && JuMP.unset_silent(jump_model)
    jump_model.is_model_dirty = false
    conflict = container.infeasibility_conflict
    try
        JuMP.compute_conflict!(jump_model)
        conflict_status = MOI.get(jump_model, MOI.ConflictStatus())
        if conflict_status != MOI.CONFLICT_FOUND
            @error "No conflict could be found for the model. Status: $conflict_status"
            return conflict_status
        end

        for (key, field_container) in get_constraints(container)
            conflict_indices = check_conflict_status(jump_model, field_container)
            if isempty(conflict_indices)
                @info "Conflict Index returned empty for $key"
                continue
            else
                conflict[IOM.encode_key(key)] = conflict_indices
            end
        end

        msg = IOBuffer()
        for (k, v) in conflict
            _print_conflict_table(msg, k, v)
        end
        @error "Constraints participating in conflict basis (IIS) \n\n$(String(take!(msg)))"

        return conflict_status
    catch e
        if isa(e, MethodError)
            @info "Can't compute conflict, check that your optimizer supports conflict refining/IIS"
        else
            @error "Can't compute conflict" exception = (e, catch_backtrace())
        end
    finally
        !get_optimizer_solve_log_print(settings) && JuMP.set_silent(jump_model)
    end

    return MOI.NO_CONFLICT_EXISTS
end

"""
Each Tuple corresponds to (con_name, internal_index, moi_index)
"""
function get_all_variable_index(container::OptimizationContainer)
    var_keys = get_all_variable_keys(container)
    return [IOM.encode_key(v) for v in var_keys]
end

# Probably a more efficiency way of doing this
function get_all_variable_keys(container::OptimizationContainer)
    var_index = Vector{VariableKey}()
    for (key, value) in get_variables(container)
        push!(var_index, key)
    end
    return var_index
end

function serialize_metadata!(container::OptimizationContainer, output_dir::String)
    for key in Iterators.flatten((
        keys(container.constraints),
        keys(container.duals),
        keys(container.variables),
        keys(container.aux_variables),
        keys(container.expressions),
    ))
        encoded_key = encode_key_as_string(key)
        if IOM.has_container_key(container.metadata, encoded_key)
            # Constraints and Duals can store the same key.
            IS.@assert_op key == IOM.get_container_key(container.metadata, encoded_key)
        end
        IOM.add_container_key!(container.metadata, encoded_key, key)
    end

    filename = IOM._make_metadata_filename(output_dir)
    # TODO: Fix Serialization Metadata
    #Serialization.serialize(filename, container.metadata)
end
