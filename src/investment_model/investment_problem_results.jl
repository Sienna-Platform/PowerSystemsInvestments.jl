function OptimizationProblemOutputs(model::DecisionModel{<:AbstractInvestmentProblem})
    status = get_run_status(model)
    status != RunStatus.SUCCESSFULLY_FINALIZED &&
        error("problem was not solved successfully: $status")

    model_store = get_store(model)

    if isempty(model_store)
        error("Model Solved as part of a Simulation.")
    end

    timestamps = get_timestamps(model)
    optimizer_stats = IOM.to_dataframe(get_optimizer_stats(model))
    aux_variable_values =
        Dict(x => read_aux_variable(model, x) for x in list_aux_variable_keys(model))
    variable_values = Dict(x => read_variable(model, x) for x in list_variable_keys(model))
    dual_values = Dict(x => read_dual(model, x) for x in list_dual_keys(model))
    parameter_values = Dict{ParameterKey, DataFrames.DataFrame}()
    expression_values =
        Dict(x => read_expression(model, x) for x in list_expression_keys(model))

    portfolio = get_portfolio(model)
    return OptimizationProblemOutputs(
        get_global_normalization_constant(model),
        timestamps,
        portfolio,
        IOM.get_system_uuid(get_store_params(model)),
        aux_variable_values,
        variable_values,
        dual_values,
        parameter_values,
        expression_values,
        optimizer_stats,
        get_metadata(IOM.get_optimization_container(model)),
        IS.strip_module_name(typeof(model)),
        mkpath(joinpath(get_output_dir(model), "results")),
        get_output_dir(model),
    )
end

"""
Return the portfolio attached to the outputs or `nothing` when no source is attached.
"""
get_portfolio(results::OptimizationProblemOutputs) = IS.get_source_data(results)

"""
Attach a portfolio with the same UUID as the source used to solve the model.

Throws `ArgumentError` if the portfolio's UUID does not match the outputs' source.
"""
function set_portfolio!(results::OptimizationProblemOutputs, portfolio::PSIP.Portfolio)
    uuid = PSIP.get_portfolio_uuid(portfolio)
    source_uuid = IOM.get_source_data_uuid(results)
    uuid == source_uuid || throw(
        ArgumentError(
            "Portfolio $(PSIP.get_name(portfolio)) has UUID $uuid, but the outputs were produced from $source_uuid",
        ),
    )
    IOM.set_source_data!(results, portfolio)
    return
end

"""
Results from an investment model with its investment intervals and operational time
mapping.

Construct from a solved investment `DecisionModel` or load from a directory saved by
`solve!` or `serialize_outputs`. Loaded results have no attached portfolio. Use
`set_portfolio!` to attach it.

Use `get_investment_time_stamps` for investment intervals and `get_timestamps` for
operational timestamps. `OptimizationProblemOutputs(results)` returns the underlying
optimization outputs.
"""
struct InvestmentProblemResults <: IS.Outputs
    results::OptimizationProblemOutputs
    time_mapping::InvestmentTimeMapping
end

function InvestmentProblemResults(model::DecisionModel{<:AbstractInvestmentProblem})
    results = OptimizationProblemOutputs(model)
    results.timestamps = copy(get_timestamps(results))
    time_mapping = deepcopy(IOM.get_time_mapping(get_optimization_container(model)))
    return InvestmentProblemResults(results, time_mapping)
end

const _INVESTMENT_RESULTS_METADATA_FILENAME = "investment_results_metadata.bin"

function InvestmentProblemResults(directory::AbstractString)
    filename = joinpath(directory, _INVESTMENT_RESULTS_METADATA_FILENAME)
    if !isfile(filename)
        throw(
            ArgumentError(
                "No investment time mapping exists in $directory. " *
                "Use OptimizationProblemOutputs for outputs saved without a time mapping.",
            ),
        )
    end
    metadata = Serialization.deserialize(filename)
    if metadata.results_hash !=
       IS.compute_sha256(joinpath(directory, IOM._PROBLEM_OUTPUTS_FILENAME))
        throw(
            ArgumentError("The investment time mapping does not match the saved outputs."),
        )
    end
    results = OptimizationProblemOutputs(directory)
    if get_timestamps(results) != get_timestamps(metadata.time_mapping)
        throw(
            ArgumentError(
                "The investment time mapping does not match the output timestamps.",
            ),
        )
    end
    return InvestmentProblemResults(results, metadata.time_mapping)
end

OptimizationProblemOutputs(results::InvestmentProblemResults) = results.results
get_time_mapping(results::InvestmentProblemResults) = results.time_mapping

"""
Return a copy of the ordered investment intervals used to solve the model.
"""
get_investment_time_stamps(results::InvestmentProblemResults) =
    copy(get_investment_time_stamps(get_time_mapping(results)))

get_portfolio(results::InvestmentProblemResults) = get_portfolio(results.results)
set_portfolio!(results::InvestmentProblemResults, portfolio::PSIP.Portfolio) =
    set_portfolio!(results.results, portfolio)
IS.get_source_data(results::InvestmentProblemResults) = get_portfolio(results)
IOM.get_source_data_uuid(results::InvestmentProblemResults) =
    IOM.get_source_data_uuid(results.results)
IS.get_timestamp(results::InvestmentProblemResults) = get_timestamps(results)
IS.get_outputs_base_power(results::InvestmentProblemResults) =
    get_global_normalization_constant(results)
IS.get_total_cost(results::InvestmentProblemResults) = get_objective_value(results)
get_timestamps(results::InvestmentProblemResults) = get_timestamps(results.results)

"""
Return timestamps for a result key. Investment entries use period starts and
weighted-energy expressions use operational slice starts. Other operational entries use
the model's operational timestamps.
"""
get_timestamps(results::InvestmentProblemResults, key::Union{VariableKey, ExpressionKey}) =
    _entry_timestamps(results, get_entry_type(key), key)

_entry_timestamps(
    ::InvestmentProblemResults,
    entry_type::Type,
    ::OptimizationContainerKey,
) = throw(ArgumentError("No result time axis is defined for $entry_type."))
_entry_timestamps(
    results::InvestmentProblemResults,
    ::Type{<:Union{InvestmentVariableType, InvestmentExpressionType}},
    ::OptimizationContainerKey,
) = Dates.DateTime.(first.(get_investment_time_stamps(results)))
_entry_timestamps(
    results::InvestmentProblemResults,
    ::Type{<:Union{OperationsVariableType, OperationsExpressionType}},
    ::OptimizationContainerKey,
) = get_timestamps(results)
_entry_timestamps(
    results::InvestmentProblemResults,
    ::Type{RequirementSlackVariable},
    key::OptimizationContainerKey,
) = _requirement_timestamps(results, IOM.get_component_type(key))

# One entry per run of a sequence, at the start of its first period: periods follow each
# other one representative period apart from the first date of their investment period
function _entry_timestamps(
    results::InvestmentProblemResults,
    ::Type{InterPeriodStateOfChargeVariable},
    ::OptimizationContainerKey,
)
    mapping = get_time_mapping(results)
    slices = get_consecutive_slices(mapping)
    timestamps = Dates.DateTime[]
    for period in get_investment_time_steps(mapping)
        runs = get_period_sequence_runs(mapping, period)
        isempty(runs) && continue
        op_ix = first(first(runs))
        hours = length(slices[op_ix]) * get_time_step_length(mapping, op_ix)
        step = Dates.Millisecond(round(Int, hours * MILLISECONDS_IN_HOUR))
        start = Dates.DateTime(first(get_investment_time_stamps(mapping)[period]))
        append!(timestamps, start .+ cumsum([0; last.(runs)[1:(end - 1)]]) .* step)
    end
    return timestamps
end

function _entry_timestamps(
    results::InvestmentProblemResults,
    ::Type{
        <:Union{
            WeightedEnergyGeneration,
            WeightedEnergyDemand,
            WeightedEnergyShareGeneration,
            WeightedEnergyShareDemand,
            WeightedCarbonEmissions,
        },
    },
    ::OptimizationContainerKey,
)
    mapping = get_time_mapping(results)
    slices = get_consecutive_slices(mapping)[get_operational_indexes(mapping)]
    return get_timestamps(results)[first.(slices)]
end

# Duals are only stored for requirement constraints, which share the axis of their slacks
get_timestamps(results::InvestmentProblemResults, key::ConstraintKey) =
    _requirement_timestamps(results, IOM.get_component_type(key))

_requirement_timestamps(results::InvestmentProblemResults, ::Type{<:PSIP.Requirement}) =
    get_timestamps(results)
_requirement_timestamps(results::InvestmentProblemResults, ::Type{PSIP.HourlyMatching}) =
    get_timestamps(results)[get_operational_time_steps(get_time_mapping(results))]
_requirement_timestamps(
    results::InvestmentProblemResults,
    ::Type{
        <:Union{
            PSIP.EnergyShareRequirements,
            PSIP.CarbonCaps,
            PSIP.MinimumCapacityRequirements,
            PSIP.MaximumCapacityRequirements,
        },
    },
) = Dates.DateTime.(first.(get_investment_time_stamps(results)))

get_global_normalization_constant(results::InvestmentProblemResults) =
    get_global_normalization_constant(results.results)
get_objective_value(results::InvestmentProblemResults, execution=1) =
    get_objective_value(results.results, execution)
get_optimizer_stats(results::InvestmentProblemResults) =
    get_optimizer_stats(results.results)
read_optimizer_stats(results::InvestmentProblemResults) =
    read_optimizer_stats(results.results)
get_output_dir(results::InvestmentProblemResults) = get_output_dir(results.results)
IOM.get_outputs_dir(results::InvestmentProblemResults) =
    IOM.get_outputs_dir(results.results)

get_variable_values(results::InvestmentProblemResults) =
    get_variable_values(results.results)
list_variable_keys(results::InvestmentProblemResults) = list_variable_keys(results.results)
list_variable_names(results::InvestmentProblemResults) =
    list_variable_names(results.results)
get_expression_values(results::InvestmentProblemResults) =
    get_expression_values(results.results)
list_expression_keys(results::InvestmentProblemResults) =
    list_expression_keys(results.results)
list_expression_names(results::InvestmentProblemResults) =
    list_expression_names(results.results)
get_aux_variable_values(results::InvestmentProblemResults) =
    get_aux_variable_values(results.results)
list_aux_variable_keys(results::InvestmentProblemResults) =
    list_aux_variable_keys(results.results)
list_aux_variable_names(results::InvestmentProblemResults) =
    list_aux_variable_names(results.results)
get_parameter_values(results::InvestmentProblemResults) =
    get_parameter_values(results.results)
list_parameter_keys(results::InvestmentProblemResults) =
    list_parameter_keys(results.results)
list_parameter_names(results::InvestmentProblemResults) =
    list_parameter_names(results.results)
get_dual_values(results::InvestmentProblemResults) = get_dual_values(results.results)
list_dual_keys(results::InvestmentProblemResults) = list_dual_keys(results.results)
list_dual_names(results::InvestmentProblemResults) = list_dual_names(results.results)

function read_variable(results::InvestmentProblemResults, args...; kwargs...)
    key = IOM._deserialize_key(VariableKey, results.results, args...)
    return read_variable(results, key; kwargs...)
end

read_variable(results::InvestmentProblemResults, key::VariableKey; kwargs...) =
    IOM.read_outputs_with_keys(results, [key]; kwargs...)[key]

IOM.read_variables(results::InvestmentProblemResults; kwargs...) =
    IOM.read_variables(results, list_variable_keys(results); kwargs...)
IOM.read_variables(results::InvestmentProblemResults, entries; kwargs...) =
    IOM.read_variables(results, [VariableKey(x...) for x in entries]; kwargs...)

function IOM.read_variables(
    results::InvestmentProblemResults,
    entries::Vector{<:AbstractString};
    kwargs...,
)
    return IOM.read_variables(
        results,
        [IOM._deserialize_key(VariableKey, results.results, name) for name in entries];
        kwargs...,
    )
end

function IOM.read_variables(
    results::InvestmentProblemResults,
    entries::Vector{<:OptimizationContainerKey};
    kwargs...,
)
    tables = IOM.read_outputs_with_keys(results, entries; kwargs...)
    return Dict(encode_key_as_string(key) => table for (key, table) in tables)
end

function read_expression(results::InvestmentProblemResults, args...; kwargs...)
    key = IOM._deserialize_key(ExpressionKey, results.results, args...)
    return read_expression(results, key; kwargs...)
end

read_expression(results::InvestmentProblemResults, key::ExpressionKey; kwargs...) =
    IOM.read_outputs_with_keys(results, [key]; kwargs...)[key]

IOM.read_expressions(results::InvestmentProblemResults; kwargs...) =
    IOM.read_expressions(results, list_expression_keys(results); kwargs...)
IOM.read_expressions(results::InvestmentProblemResults, entries; kwargs...) =
    IOM.read_expressions(results, [ExpressionKey(x...) for x in entries]; kwargs...)

function IOM.read_expressions(
    results::InvestmentProblemResults,
    entries::Vector{<:AbstractString};
    kwargs...,
)
    return IOM.read_expressions(
        results,
        [IOM._deserialize_key(ExpressionKey, results.results, name) for name in entries];
        kwargs...,
    )
end

function IOM.read_expressions(
    results::InvestmentProblemResults,
    entries::Vector{<:OptimizationContainerKey};
    kwargs...,
)
    tables = IOM.read_outputs_with_keys(results, entries; kwargs...)
    return Dict(encode_key_as_string(key) => table for (key, table) in tables)
end

read_aux_variable(results::InvestmentProblemResults, args...; kwargs...) =
    read_aux_variable(results.results, args...; kwargs...)
IOM.read_aux_variables(results::InvestmentProblemResults, entries; kwargs...) =
    IOM.read_aux_variables(results.results, entries; kwargs...)
IOM.read_parameter(results::InvestmentProblemResults, args...; kwargs...) =
    IOM.read_parameter(results.results, args...; kwargs...)
IOM.read_parameters(results::InvestmentProblemResults, entries; kwargs...) =
    IOM.read_parameters(results.results, entries; kwargs...)

function read_dual(results::InvestmentProblemResults, args...; kwargs...)
    key = IOM._deserialize_key(ConstraintKey, results.results, args...)
    return read_dual(results, key; kwargs...)
end

read_dual(results::InvestmentProblemResults, key::ConstraintKey; kwargs...) =
    IOM.read_outputs_with_keys(results, [key]; kwargs...)[key]

IOM.read_duals(results::InvestmentProblemResults; kwargs...) =
    IOM.read_duals(results, list_dual_keys(results); kwargs...)
IOM.read_duals(results::InvestmentProblemResults, entries; kwargs...) =
    IOM.read_duals(results, [ConstraintKey(x...) for x in entries]; kwargs...)

function IOM.read_duals(
    results::InvestmentProblemResults,
    entries::Vector{<:AbstractString};
    kwargs...,
)
    return IOM.read_duals(
        results,
        [IOM._deserialize_key(ConstraintKey, results.results, name) for name in entries];
        kwargs...,
    )
end

function IOM.read_duals(
    results::InvestmentProblemResults,
    entries::Vector{<:ConstraintKey};
    kwargs...,
)
    tables = IOM.read_outputs_with_keys(results, entries; kwargs...)
    return Dict(encode_key_as_string(key) => table for (key, table) in tables)
end

IOM.get_output_values(results::InvestmentProblemResults, key::OptimizationContainerKey) =
    IOM.get_output_values(results.results, key)

function IOM._process_timestamps(
    results::InvestmentProblemResults,
    key::Union{VariableKey, ExpressionKey, ConstraintKey},
    start_time::Union{Nothing, Dates.DateTime},
    len::Union{Nothing, Int},
)
    timestamps = get_timestamps(results, key)
    start = isnothing(start_time) ? 1 : findfirst(==(start_time), timestamps)
    isnothing(start) && throw(ArgumentError("start_time is not in the result timestamps."))
    count = isnothing(len) ? length(timestamps) - start + 1 : len
    count > 0 || throw(ArgumentError("len must be positive."))
    stop = start + count - 1
    stop <= length(timestamps) || throw(
        ArgumentError("The requested window exceeds the available result timestamps."),
    )
    indices = start:stop
    return indices, timestamps[indices]
end

"""
Read result tables using each key's time axis. `start_time` must be on that axis and
`len` counts its entries. In a mixed request, the same window arguments are applied
independently to each key. Use `cols` to select a nonempty vector of component names for
variables, expressions and duals. The default `:` reads all components and wide tables
preserve the requested column order.
"""
function IOM.read_outputs_with_keys(
    results::InvestmentProblemResults,
    keys::Vector{<:OptimizationContainerKey};
    start_time::Union{Nothing, Dates.DateTime}=nothing,
    len::Union{Nothing, Int}=nothing,
    table_format::IS.TableFormat.Value=IS.TableFormat.LONG,
    cols::Union{Colon, Vector{String}}=(:),
)
    cols isa Vector &&
        isempty(cols) &&
        throw(ArgumentError("cols must contain at least one component name."))
    tables = Dict{OptimizationContainerKey, DataFrames.DataFrame}()
    for key in keys
        _read_outputs!(tables, results, key, start_time, len, table_format, cols)
    end
    return tables
end

function _read_outputs!(
    tables::Dict{OptimizationContainerKey, DataFrames.DataFrame},
    results::InvestmentProblemResults,
    key::OptimizationContainerKey,
    start_time::Union{Nothing, Dates.DateTime},
    len::Union{Nothing, Int},
    table_format::IS.TableFormat.Value,
    cols::Union{Colon, Vector{String}},
)
    cols isa Colon || throw(
        ArgumentError(
            "Column selection is supported for variables, expressions and duals.",
        ),
    )
    merge!(
        tables,
        IOM.read_outputs_with_keys(
            results.results,
            [key];
            start_time=start_time,
            len=len,
            table_format=table_format,
        ),
    )
    return
end

function _read_outputs!(
    tables::Dict{OptimizationContainerKey, DataFrames.DataFrame},
    results::InvestmentProblemResults,
    key::Union{VariableKey, ExpressionKey, ConstraintKey},
    start_time::Union{Nothing, Dates.DateTime},
    len::Union{Nothing, Int},
    table_format::IS.TableFormat.Value,
    cols::Union{Colon, Vector{String}},
)
    values = IOM.get_output_values(results, key)
    IOM._validate_keys(Base.keys(values), [key])
    table = values[key]
    timestamps = get_timestamps(results, key)
    component_column = IOM.get_first_dimension_output_column_name(key)
    if cols isa Vector
        for name in cols
            name in table[!, component_column] || throw(KeyError(name))
        end
        table = filter(component_column => in(cols), table)
    end
    for component in DataFrames.groupby(table, component_column)
        if sort(component.time_index) != eachindex(timestamps)
            throw(
                ArgumentError(
                    "$(encode_key_as_string(key)) must contain one value per time index " *
                    "for each component.",
                ),
            )
        end
    end
    indices, selected_timestamps = IOM._process_timestamps(results, key, start_time, len)
    merge!(
        tables,
        IOM._read_outputs(
            Dict(key => table),
            [key],
            selected_timestamps,
            indices,
            get_global_normalization_constant(results),
            timestamps,
            table_format,
        ),
    )
    if cols isa Vector && table_format == IS.TableFormat.WIDE
        DataFrames.select!(tables[key], ["DateTime"; cols])
    end
    return
end

export_outputs(results::InvestmentProblemResults; kwargs...) =
    export_outputs(results.results; kwargs...)
export_outputs(
    results::InvestmentProblemResults,
    exports::IOM.OptimizationProblemOutputsExport;
    kwargs...,
) = export_outputs(results.results, exports; kwargs...)

"""
Save investment results and their time mapping in `directory`. The optimization outputs
remain readable with `OptimizationProblemOutputs(directory)`. Keep both binary files
together when moving or copying the saved results.
"""
function serialize_outputs(results::InvestmentProblemResults, directory::AbstractString)
    serialize_outputs(OptimizationProblemOutputs(results), directory)
    metadata = (
        time_mapping=get_time_mapping(results),
        results_hash=IS.compute_sha256(joinpath(directory, IOM._PROBLEM_OUTPUTS_FILENAME)),
    )
    Serialization.serialize(
        joinpath(directory, _INVESTMENT_RESULTS_METADATA_FILENAME),
        metadata,
    )
    return
end
