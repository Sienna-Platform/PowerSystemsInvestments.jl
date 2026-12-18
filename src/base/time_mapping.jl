struct InvestmentIntervals
    time_stamps::Vector{NTuple{2, Dates.Date}}
    map_to_operational_slices::Dict{Int, Vector{Int}}
    map_to_feasibility_slices::Dict{Int, Vector{Int}}
    # Operational slice standing for each period of the year, in chronological order; empty
    # without a sequence
    period_sequences::Vector{Vector{Int}}
end

struct OperationalPeriods
    time_stamps::Vector{Dates.DateTime}
    consecutive_slices::Vector{UnitRange{Int}}
    inverse_invest_mapping::Vector{Int}
    feasibility_indexes::Vector{Int}
    operational_indexes::Vector{Int}
    # One per slice; feasibility slices weigh 0.0 since they add nothing to annual totals
    weights::Vector{Float64}
    time_step_lengths::Vector{Float64}
end

# In hours
function _get_time_step_length(time_stamps::Vector{Dates.DateTime})
    if length(time_stamps) == 1
        @warn "The representative period starting at $(first(time_stamps)) has a single " *
              "time stamp and is assumed to last one hour."
        return 1.0
    end
    steps = diff(time_stamps)
    if first(steps) <= Dates.Millisecond(0) || !all(==(first(steps)), steps)
        throw(
            IS.DataFormatError(
                "The time stamps of the representative period starting at " *
                "$(first(time_stamps)) must be strictly increasing and evenly spaced.",
            ),
        )
    end
    return Dates.value(Dates.Millisecond(first(steps))) / MILLISECONDS_IN_HOUR
end

# Investment intervals (upper periods) containing operational and feasibility slices (blocks)
struct InvestmentTimeMapping <: IOM.AbstractTimeMapping
    investment::InvestmentIntervals
    operation::OperationalPeriods
    base_year::Int
end

function InvestmentTimeMapping(
    investment_intervals::Vector{NTuple{2, Dates.Date}},
    operational_periods::Vector{Vector{Dates.DateTime}},
    feasibility_periods::Vector{Vector{Dates.DateTime}};
    base_year::Int,
    operational_weights::Vector{Float64}=ones(length(operational_periods)),
    period_sequences::Vector{Vector{Int}}=Vector{Int}[],
)
    if length(operational_weights) != length(operational_periods)
        error(
            "operational_weights length ($(length(operational_weights))) must match the " *
            "number of operational slices ($(length(operational_periods)))",
        )
    end

    op_index_last_slice = length(operational_periods)
    all_operation_slices = [operational_periods; feasibility_periods]
    total_slice_count = length(all_operation_slices)
    time_stamps = Vector{Dates.DateTime}()
    consecutive_slices = Vector{UnitRange{Int}}(undef, total_slice_count)
    inverse_invest_mapping = Vector{Int}(undef, total_slice_count)
    time_step_lengths = Vector{Float64}(undef, total_slice_count)
    map_to_operational_slices =
        Dict{Int, Vector{Int}}(i => Vector{Int}() for i in 1:length(investment_intervals))
    map_to_feasibility_slices =
        Dict{Int, Vector{Int}}(i => Vector{Int}() for i in 1:length(investment_intervals))

    for (sx, slice) in enumerate(all_operation_slices)
        ivx = findfirst(
            interval -> first(slice) >= interval[1] && last(slice) <= interval[2],
            investment_intervals,
        )
        if ivx === nothing
            period = if sx <= op_index_last_slice
                "Operational period $sx"
            else
                "Feasibility period $(sx - op_index_last_slice)"
            end
            error(
                "$period ($(first(slice)) to $(last(slice))) does not fall within any " *
                "investment interval. Every operational and feasibility period must lie " *
                "entirely inside one of the investment intervals: $(investment_intervals)",
            )
        end
        if sx <= op_index_last_slice
            push!(map_to_operational_slices[ivx], sx)
        else
            push!(map_to_feasibility_slices[ivx], sx)
        end
        inverse_invest_mapping[sx] = ivx
        consecutive_slices[sx] = range(length(time_stamps) + 1; length=length(slice))
        time_step_lengths[sx] = _get_time_step_length(slice)
        append!(time_stamps, slice)
    end

    if isempty(period_sequences)
        period_sequences = [Int[] for _ in investment_intervals]
    end
    _check_period_sequences(
        period_sequences,
        investment_intervals,
        map_to_operational_slices,
        consecutive_slices,
        time_step_lengths,
        operational_weights,
    )

    tm = InvestmentTimeMapping(
        InvestmentIntervals(
            investment_intervals,
            map_to_operational_slices,
            map_to_feasibility_slices,
            period_sequences,
        ),
        OperationalPeriods(
            time_stamps,
            consecutive_slices,
            inverse_invest_mapping,
            collect((op_index_last_slice + 1):total_slice_count),
            collect(1:op_index_last_slice),
            [operational_weights; zeros(length(feasibility_periods))],
            time_step_lengths,
        ),
        base_year,
    )
    IOM.validate_time_mapping(tm)
    return tm
end

function InvestmentTimeMapping(template::InvestmentModelTemplate)
    operation_model = template.operation_model
    return InvestmentTimeMapping(
        template.capital_model.investment_years,
        operation_model.representative_series,
        template.feasibility_model.sample_periods;
        base_year=Dates.value(template.capital_model.base_year),
        operational_weights=operation_model.series_weights,
        period_sequences=operation_model.period_sequences,
    )
end

function _check_period_sequences(
    period_sequences,
    investment_intervals,
    map_to_operational_slices,
    consecutive_slices,
    time_step_lengths,
    operational_weights,
)
    length(period_sequences) == length(investment_intervals) || throw(
        IS.ConflictingInputsError(
            "There are $(length(period_sequences)) period sequences for " *
            "$(length(investment_intervals)) investment periods",
        ),
    )
    for (period, sequence) in enumerate(period_sequences)
        isempty(sequence) && continue
        interval = investment_intervals[period]
        slices = map_to_operational_slices[period]
        outside = setdiff(sequence, slices)
        isempty(outside) || throw(
            IS.ConflictingInputsError(
                "The period sequence of investment period $interval uses representative " *
                "periods $outside, which are not operational periods of that investment period",
            ),
        )
        durations = Set(
            length(consecutive_slices[op_ix]) * time_step_lengths[op_ix] for
            op_ix in sequence
        )
        length(durations) == 1 || throw(
            IS.ConflictingInputsError(
                "The representative periods in the period sequence of investment period " *
                "$interval have different durations",
            ),
        )
        for op_ix in slices
            count(==(op_ix), sequence) == operational_weights[op_ix] || throw(
                IS.ConflictingInputsError(
                    "Representative period $op_ix of investment period $interval has " *
                    "weight $(operational_weights[op_ix]) but appears " *
                    "$(count(==(op_ix), sequence)) times in its period sequence",
                ),
            )
        end
    end
    return
end

# AbstractTimeMapping interface
IOM.get_period_count(tm::InvestmentTimeMapping) = length(tm.investment.time_stamps)
IOM.get_block_ranges(tm::InvestmentTimeMapping) = tm.operation.consecutive_slices
IOM.get_block_period_index(tm::InvestmentTimeMapping) = tm.operation.inverse_invest_mapping
IOM.get_timestamps(tm::InvestmentTimeMapping) = tm.operation.time_stamps
IOM.get_block_weights(tm::InvestmentTimeMapping) = tm.operation.weights

# Investment names for the generic accessors
get_consecutive_slices(tm::InvestmentTimeMapping) = IOM.get_block_ranges(tm)
get_inverse_invest_mapping(tm::InvestmentTimeMapping) = IOM.get_block_period_index(tm)
get_investment_time_steps(tm::InvestmentTimeMapping) = IOM.get_periods(tm)
get_operational_weights(tm::InvestmentTimeMapping) = IOM.get_block_weights(tm)
get_operational_weights(container::OptimizationContainer) =
    get_operational_weights(IOM.get_time_mapping(container))

get_operational_indexes(tm::InvestmentTimeMapping) = tm.operation.operational_indexes
get_feasibility_indexes(tm::InvestmentTimeMapping) = tm.operation.feasibility_indexes
get_all_indexes(tm::InvestmentTimeMapping) =
    [tm.operation.operational_indexes; tm.operation.feasibility_indexes]
get_investment_time_stamps(tm::InvestmentTimeMapping) = tm.investment.time_stamps
get_period_sequence(tm::InvestmentTimeMapping, period::Int) =
    tm.investment.period_sequences[period]
# Consecutive entries of `period`'s sequence with the same representative period, as
# (representative period, number of entries)
function get_period_sequence_runs(tm::InvestmentTimeMapping, period::Int)
    runs = Tuple{Int, Int}[]
    for op_ix in get_period_sequence(tm, period)
        if !isempty(runs) && first(last(runs)) == op_ix
            runs[end] = (op_ix, last(runs[end]) + 1)
        else
            push!(runs, (op_ix, 1))
        end
    end
    return runs
end
# Position of the first run of `period`'s sequence among the runs of all periods
get_period_sequence_offset(tm::InvestmentTimeMapping, period::Int) =
    sum(length(get_period_sequence_runs(tm, p)) for p in 1:(period - 1); init=0)
get_base_year(tm::InvestmentTimeMapping) = tm.base_year
get_investment_map_to_operational_slices(tm::InvestmentTimeMapping) =
    tm.investment.map_to_operational_slices
is_feasibility_empty(tm::InvestmentTimeMapping) = isempty(tm.operation.feasibility_indexes)
get_time_step_length(tm::InvestmentTimeMapping, op_ix::Int) =
    tm.operation.time_step_lengths[op_ix]
get_total_period_count(tm::InvestmentTimeMapping) = length(get_timestamps(tm))

IOM.get_base_date(tm::InvestmentTimeMapping) = first(tm.investment.time_stamps)[1]
function IOM.get_total_operation_period_count(tm::InvestmentTimeMapping)
    operational_indexes = get_operational_indexes(tm)
    isempty(operational_indexes) && return 0
    return last(get_consecutive_slices(tm)[last(operational_indexes)])
end
get_feasibility_time_steps(tm::InvestmentTimeMapping) =
    (get_total_operation_period_count(tm) + 1):length(get_timestamps(tm))
get_operational_time_steps(tm::InvestmentTimeMapping) =
    1:get_total_operation_period_count(tm)
get_investment_map_to_feasibility_slices(tm::InvestmentTimeMapping) =
    tm.investment.map_to_feasibility_slices

# Representative periods are cyclic: the time step before the first one is the last one
function get_previous_time_step(
    tm::InvestmentTimeMapping,
    op_ix::Int,
    t::Int,
    steps_back::Int=1,
)
    time_slices = get_consecutive_slices(tm)[op_ix]
    position = t - first(time_slices) + 1
    IS.@assert_op position >= 1
    IS.@assert_op position <= length(time_slices)
    return time_slices[mod1(position - steps_back, length(time_slices))]
end
