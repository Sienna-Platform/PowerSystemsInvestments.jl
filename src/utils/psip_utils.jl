function get_available_technologies(
    model::TechnologyModel{D, A, B, C},
    port::PSIP.Portfolio,
) where {
    D <: PSIP.Technology,
    A <: InvestmentTechnologyFormulation,
    B <: OperationsTechnologyFormulation,
    C <: FeasibilityTechnologyFormulation,
}
    return PSIP.get_technologies(PSIP.get_available, D, port;)
end

make_portfolio_filename(port::PSIP.Portfolio) = make_portfolio_filename(IS.get_uuid(port))
make_portfolio_filename(port_uuid::Union{Base.UUID, AbstractString}) =
    "portfolio-$(port_uuid).json"

function retrieve_ops_time_series(
    d::PSIP.Technology,
    op_ix::Int,
    time_mapping::TimeMapping,
    ts_name::String=get_default_time_series_names(typeof(d)),
)
    time_stamps = get_time_stamps(time_mapping)[get_consecutive_slices(time_mapping)[op_ix]]
    time_series = IS.get_time_series(
        IS.SingleTimeSeries,
        d,
        ts_name;
        year=string(Dates.year(first(time_stamps))),
        rep_day=op_ix,
    )
    if TimeSeries.timestamp(time_series.data) != time_stamps
        throw(
            IS.DataFormatError(
                "Time series $(IS.get_name(time_series)) of technology " *
                "$(PSIP.get_name(d)) does not have the time stamps of representative " *
                "period $op_ix",
            ),
        )
    end
    return time_series
end
