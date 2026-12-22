# Peak (MW) of a demand in `year`. Only conforming demands grow (an undefined conformity is
# conforming), from the base year or, for new demands, from their construction year, before
# which they are zero.
function _projected_peak(d::PSIP.ProjectedDemand, base_peak, base_year, year)
    PSIP.is_new(d) && year < PSIP.get_construction_year(d) && return 0.0
    PSIP.get_conformity(d) == PSY.LoadConformity.NON_CONFORMING && return base_peak
    reference_year = PSIP.is_new(d) ? PSIP.get_construction_year(d) : base_year
    return base_peak * (1.0 + PSIP.get_growth_rate(d))^(year - reference_year)
end

# Demand of each ProjectedDemand in MW (DemandExpression): its normalized "ops_demand" shape
# times its peak in the year of each time step
function initialize_demands!(container::OptimizationContainer, p::PSIP.Portfolio)
    demands = collect(PSIP.get_technologies(PSIP.get_available, PSIP.ProjectedDemand, p))
    time_mapping = IOM.get_time_mapping(container)
    consecutive_slices = get_consecutive_slices(time_mapping)
    time_stamps = get_timestamps(time_mapping)
    last_year = Dates.year(maximum(time_stamps))
    series_name = get_default_time_series_names(PSIP.ProjectedDemand)
    expression = add_expression_container!(
        container,
        DemandExpression(),
        PSIP.Portfolio,
        PSIP.get_name.(demands),
        1:get_total_period_count(time_mapping),
    )

    for d in demands
        name = PSIP.get_name(d)
        conformity = PSIP.get_conformity(d)
        if PSIP.is_new(d)
            if conformity == PSY.LoadConformity.UNDEFINED
                throw(
                    IS.DataFormatError(
                        "New demand $name has an undefined conformity; set it to " *
                        "CONFORMING or NON_CONFORMING",
                    ),
                )
            end
            if PSIP.get_peak_demand_mw(d, u"NU") <= 0.0
                throw(
                    IS.DataFormatError("New demand $name needs a positive peak_demand_mw"),
                )
            end
            if PSIP.get_construction_year(d) > last_year
                @warn "Demand $name is built in $(PSIP.get_construction_year(d)), after " *
                      "the last modeled year ($last_year), so it is never active."
            end
        elseif PSIP.get_peak_demand_mw(d, u"NU") != 0.0
            @warn "Demand $name has existing loads, so its peak_demand_mw is ignored and " *
                  "its peak comes from the base system."
        end
        if !IS.has_time_series(d, IS.SingleTimeSeries, series_name)
            throw(IS.DataFormatError("Demand $name needs a \"$series_name\" time series"))
        end
        if conformity == PSY.LoadConformity.NON_CONFORMING && PSIP.get_growth_rate(d) != 0.0
            @warn "Demand $name is non-conforming, so its growth_rate is ignored."
        end

        base_peak = PSIP.get_peak_demand_mw(p, d)
        base_year = get_base_year(time_mapping)
        exceeds_peak = false
        for op_ix in get_all_indexes(time_mapping)
            time_slices = consecutive_slices[op_ix]
            time_series = retrieve_ops_time_series(d, op_ix, time_mapping)
            shape = TimeSeries.values(IS.get_data(time_series))
            exceeds_peak |= maximum(shape) > 1.0
            for (t, value) in zip(time_slices, shape)
                year = Dates.year(time_stamps[t])
                JuMP.add_to_expression!(
                    expression[name, t],
                    value * _projected_peak(d, base_peak, base_year, year),
                )
            end
        end
        if exceeds_peak
            @warn "The \"$series_name\" time series of demand $name exceeds 1, but it " *
                  "should be normalized to its peak."
        end
    end
    return
end
