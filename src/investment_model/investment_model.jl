function build_impl!(::DecisionModel{T}) where {T <: AbstractInvestmentProblem}
    error("Build not implemented for $T")
    return
end

function build_if_not_already_built!(
    model::DecisionModel{<:AbstractInvestmentProblem};
    kwargs...,
)
    status = get_status(model)
    if status == ModelBuildStatus.EMPTY
        if !haskey(kwargs, :output_dir)
            error(
                "'output_dir' must be provided as a kwarg if the model build status is $status",
            )
        else
            new_kwargs = Dict(k => v for (k, v) in kwargs if k != :optimizer)
            status = build!(model; new_kwargs...)
        end
    end
    if status != ModelBuildStatus.BUILT
        error("build! of the $(typeof(model)) $(IOM.get_name(model)) failed: $status")
    end
    return
end

# Called by the DecisionModel constructor before the container is built. Investment
# problems read the portfolio's static time series directly, so nothing is transformed.
function IOM.prepare_time_series!(
    ::Type{<:AbstractInvestmentProblem},
    ::PSIP.Portfolio,
    ::Settings,
)
    return IS.SingleTimeSeries
end

# Investment models run in natural units.
function DecisionModel{M}(
    template::InvestmentModelTemplate,
    portfolio::PSIP.Portfolio,
    jump_model::Union{Nothing, JuMP.Model}=nothing;
    name=nothing,
    kwargs...,
) where {M <: AbstractInvestmentProblem}
    return DecisionModel{M}(
        template,
        portfolio,
        Settings(portfolio; kwargs...),
        jump_model;
        name=name,
        global_normalization_constant=1.0,
        system_uuid=PSIP.get_portfolio_uuid(portfolio),
    )
end

get_portfolio(model::DecisionModel{<:AbstractInvestmentProblem}) = get_system(model)

IOM.get_timestamps(model::DecisionModel{<:AbstractInvestmentProblem}) =
    get_timestamps(get_time_mapping(get_optimization_container(model)))

# Called by the DecisionModel constructor. Operational time series are read and checked per
# representative period during the build (`retrieve_ops_time_series`).
IOM.validate_time_series!(::DecisionModel{<:AbstractInvestmentProblem}) = nothing

function IOM.init_model_store_params!(model::DecisionModel{<:AbstractInvestmentProblem})
    base_power = 1.0 # Investment Models should default to Natural Units
    port_uuid = PSIP.get_portfolio_uuid(get_portfolio(model))
    container = get_optimization_container(model)
    time_mapping = IOM.get_time_mapping(container)
    horizon_count = length(get_time_steps(time_mapping))
    resolution = get_resolution(model)
    interval = resolution
    num_executions = get_executions(model)

    store_params = ModelStoreParams(
        num_executions,
        horizon_count,
        interval,
        resolution,
        base_power,
        port_uuid,
        get_metadata(container),
    )
    set_store_params!(get_internal(model), store_params)
    return
end

"""
Allocate the output store of an investment model. Outputs are indexed by the time
mapping's base date. Each output gets one row per entry of the last axis of its container
(operational time steps, investment periods, representative periods, ...), which is the
shape `write_output!` stores it in.
"""
function IOM.initialize_storage!(model::DecisionModel{<:AbstractInvestmentProblem})
    store = get_store(model)
    container = get_optimization_container(model)
    time_mapping = IOM.get_time_mapping(container)
    if isempty(get_time_steps(time_mapping))
        error("The time step count in the optimization container is not defined")
    end
    base_timestamp = Dates.DateTime(get_base_date(time_mapping))
    for type in STORE_CONTAINERS
        # Investment models have no parameters to store.
        type == :parameters && continue
        field_containers = getfield(container, type)
        outputs_container = getfield(store, type)
        for (key, field_container) in field_containers
            !should_write_resulting_value(get_entry_type(key)) && continue
            count = _storage_row_count(field_container)
            column_names = IOM.get_column_names_from_axis_array(key, field_container)
            data = valtype(outputs_container)()
            data[base_timestamp] =
                fill!(DenseAxisArray{Float64}(undef, column_names..., 1:count), NaN)
            outputs_container[key] = data
        end
    end
    return
end

_storage_row_count(array::DenseAxisArray) = length(last(axes(array)))
# Rows are the distinct values of the last index, as in IOM's sparse `write_output!`.
_storage_row_count(array::SparseAxisArray{T, N}) where {T, N} =
    length(Set(k[N] for k in keys(array.data)))
_storage_row_count(array) =
    error("Can't size storage for an output of type $(typeof(array)).")

function build_pre_step!(model::DecisionModel{<:AbstractInvestmentProblem})
    TimerOutputs.@timeit BUILD_PROBLEMS_TIMER "Build pre-step" begin
        # TODO: add template validation
        #validate_template(model)
        if !isempty(model)
            @info "OptimizationProblem status not ModelBuildStatus.EMPTY. Resetting"

            reset!(model)
        end
        # Initial time are set here because the information is specified in the
        # Simulation Sequence object and not at the problem creation.
        @info "Initializing Optimization Container For an investment model"
        container = get_optimization_container(model)
        IOM.init_optimization_container!(
            container,
            get_template(model),
            get_portfolio(model),
        )
        time_mapping = InvestmentTimeMapping(get_template(model))
        check_operational_weights(time_mapping)
        set_time_mapping!(container, time_mapping)
        @info "Initializing ModelStoreParams"
        init_model_store_params!(model)
        set_status!(model, ModelBuildStatus.IN_PROGRESS)
    end
    return
end
"""
Build the Investment Model.

# Arguments

    - `model::DecisionModel{<:AbstractInvestmentProblem}`: investment model object
    - `output_dir::String`: Output directory for results
    - `console_level = Logging.Error`:
    - `file_level = Logging.Info`:
    - `disable_timer_outputs = false` : Enable/Disable timing outputs
"""
function build!(
    model::DecisionModel{<:AbstractInvestmentProblem};
    output_dir::String,
    console_level=Logging.Error,
    file_level=Logging.Info,
    disable_timer_outputs=false,
)
    mkpath(output_dir)
    set_output_dir!(model, output_dir)
    set_console_level!(model, console_level)
    set_file_level!(model, file_level)
    TimerOutputs.reset_timer!(BUILD_PROBLEMS_TIMER)
    disable_timer_outputs && TimerOutputs.disable_timer!(BUILD_PROBLEMS_TIMER)
    file_mode = "w"

    logger = IS.configure_logging(get_internal(model), PROBLEM_LOG_FILENAME, file_mode)
    try
        Logging.with_logger(logger) do
            try
                TimerOutputs.@timeit BUILD_PROBLEMS_TIMER "Model $(IOM.get_name(model))" begin
                    build_impl!(model)
                end
                set_status!(model, ModelBuildStatus.BUILT)
                @info "\n$(BUILD_PROBLEMS_TIMER)\n"
            catch e
                set_status!(model, ModelBuildStatus.FAILED)
                bt = catch_backtrace()
                @error "Investment model build failed" exception = e, bt
            end
        end
    finally
        unregister_recorders!(model)
        close(logger)
    end
    return get_status(model)
end

function reset!(model::DecisionModel{<:AbstractInvestmentProblem})
    was_built_for_recurrent_solves = built_for_recurrent_solves(model)
    if was_built_for_recurrent_solves
        IOM.set_execution_count!(model, 0)
    end
    IOM.set_container!(
        get_internal(model),
        OptimizationContainer(get_portfolio(model), get_settings(model), nothing),
    )
    get_optimization_container(model).built_for_recurrent_solves =
        was_built_for_recurrent_solves
    internal = get_internal(model)
    IOM.set_initial_conditions_model_container!(internal, nothing)
    IOM.empty_time_series_cache!(model)
    empty!(get_store(model))
    set_status!(model, ModelBuildStatus.EMPTY)
    return
end

function solve!(
    model::DecisionModel{<:AbstractInvestmentProblem};
    export_problem_results=false,
    console_level=Logging.Error,
    file_level=Logging.Info,
    disable_timer_outputs=false,
    export_optimization_problem=false,
    kwargs...,
)
    build_if_not_already_built!(
        model;
        console_level=console_level,
        file_level=file_level,
        disable_timer_outputs=disable_timer_outputs,
        kwargs...,
    )
    set_console_level!(model, console_level)
    set_file_level!(model, file_level)
    TimerOutputs.reset_timer!(RUN_OPERATION_MODEL_TIMER)
    disable_timer_outputs && TimerOutputs.disable_timer!(RUN_OPERATION_MODEL_TIMER)
    file_mode = "a"
    register_recorders!(model, file_mode)
    logger = configure_logging(get_internal(model), PROBLEM_LOG_FILENAME, file_mode)
    optimizer = get(kwargs, :optimizer, nothing)
    try
        Logging.with_logger(logger) do
            try
                TimerOutputs.@timeit RUN_OPERATION_MODEL_TIMER "Solve" begin
                    @warn "todo: add pre-solve model check back in"
                    #_pre_solve_model_checks(model, optimizer)
                    # Results of an earlier solve are dropped, so a failed solve leaves none
                    empty!(get_store(model))
                    solve_impl!(model)
                    # After solve_impl!, which can add to the model
                    initialize_storage!(model)
                    container = get_optimization_container(model)
                    time_mapping = IOM.get_time_mapping(container)
                    current_time = get_base_date(time_mapping)

                    timestamp = Dates.DateTime(current_time)
                    IOM.write_outputs!(get_store(model), model, timestamp, timestamp)
                    write_optimizer_stats!(
                        get_store(model),
                        get_optimizer_stats(model),
                        current_time,
                    )
                end

                if export_optimization_problem
                    TimerOutputs.@timeit RUN_OPERATION_MODEL_TIMER "Serialize" begin
                        serialize_problem(model; optimizer=optimizer)
                        serialize_optimization_model(model)
                    end
                end
                TimerOutputs.@timeit RUN_OPERATION_MODEL_TIMER "Results processing" begin
                    results = InvestmentProblemResults(model)
                    serialize_outputs(results, get_output_dir(model))
                    export_problem_results && export_outputs(results)
                end
                @info "\n$(RUN_OPERATION_MODEL_TIMER)\n"
            catch e
                @error "Investment Problem solve failed" exception = (e, catch_backtrace())
                set_run_status!(model, RunStatus.FAILED)
            end
        end
    finally
        unregister_recorders!(model)
        close(logger)
    end

    return get_run_status(model)
end

function solve_impl!(model::DecisionModel{<:AbstractInvestmentProblem})
    container = get_optimization_container(model)
    status = solve_model!(container, get_portfolio(model))
    if status == RunStatus.SUCCESSFULLY_FINALIZED
        calculate_network_values!(
            container,
            get_transport_model(get_template(model)),
            get_portfolio(model),
        )
    end
    set_run_status!(model, status)
    status == RunStatus.SUCCESSFULLY_FINALIZED || _solve_failed(model)
    return
end

function _solve_failed(model::DecisionModel{<:AbstractInvestmentProblem})
    model_name = IOM.get_name(model)
    ts = get_initial_time(model)
    infeasible_opt_path = joinpath(get_output_dir(model), "infeasible_$(model_name).json")
    @error("Serializing Infeasible Problem at $(infeasible_opt_path)")
    serialize_optimization_model(get_optimization_container(model), infeasible_opt_path)
    get_allow_fails(get_settings(model)) ||
        error("Solving model $(model_name) failed at $(ts)")
    @error "Solving model $(model_name) failed at $(ts). Failure Allowed"
    return
end

read_dual(model::DecisionModel{<:AbstractInvestmentProblem}, key::ConstraintKey) =
    _read_results(model, key)
read_aux_variable(model::DecisionModel{<:AbstractInvestmentProblem}, key::AuxVarKey) =
    _read_results(model, key)
read_variable(model::DecisionModel{<:AbstractInvestmentProblem}, key::VariableKey) =
    _read_results(model, key)
read_expression(model::DecisionModel{<:AbstractInvestmentProblem}, key::ExpressionKey) =
    _read_results(model, key)

# The first axis holds the column names: 2-D outputs are (names, time index) and 1-D
# outputs (no time axis) are a vector over names, read back as a single row.
function _read_col_name(axes)
    if length(axes) == 1
        axes[1] isa Vector{String} && return axes[1]
        error("1-D outputs must be indexed by names, not $(typeof(axes[1]))")
    end
    if axes[2] isa UnitRange{Int}
        return axes[1]
    end
    error("Second axes in store is not allowed to be $(typeof(axes[2]))")
end

function _read_results(
    model::DecisionModel{<:AbstractInvestmentProblem},
    key::OptimizationContainerKey,
)
    arr = IOM.read_outputs(get_store(model), key)
    col_names = string.(_read_col_name(axes(arr)))
    n_times = size(arr.data, 2)
    return DataFrames.DataFrame(;
        time_index=repeat(1:n_times, length(col_names)),
        name=repeat(col_names; inner=n_times),
        value=vec(permutedims(arr.data)),
    )
end
