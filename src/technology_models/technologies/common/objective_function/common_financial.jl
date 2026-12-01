function amortize_overnight_term_to_base_year_dollars(
    technology::PSIP.Technology,
    proportional_term::Float64,
    base_year::Int,
)
    financials = PSIP.get_financial_data(technology)
    discount_rate = PSIP.get_discount_rate(financials)
    inflation_rate = PSIP.get_inflation_rate(financials)
    wacc = PSIP.get_wacc(financials)
    tech_base_year = PSIP.get_technology_base_year(financials)
    capital_recovery_period = PSIP.get_capital_recovery_period(financials)
    # Its limit at a zero WACC is one over the period
    capital_recovery_factor = if iszero(wacc)
        1 / capital_recovery_period
    else
        wacc / (1 - (1 + wacc)^(-(capital_recovery_period)))
    end
    # Present value of an annuity; its limit is the period itself at a zero discount rate.
    lump_amortized_payments = if iszero(discount_rate)
        Float64(capital_recovery_period)
    else
        (1 - (1 + discount_rate)^(-(capital_recovery_period))) / discount_rate
    end
    discount_factor = 1 / (1 + discount_rate)
    dollars_to_base_year = (1.0 + inflation_rate)^(-(tech_base_year - base_year))
    amortized_proportional_term =
        proportional_term *
        capital_recovery_factor *
        lump_amortized_payments *
        dollars_to_base_year
    return amortized_proportional_term, discount_factor
end

"""
Present value, at the start of an investment period, of one unit paid at the start of each
year of the period.
"""
function investment_period_annuity_factor(discount_rate::Float64, inv_tuple)
    num_years =
        Dates.value(Dates.Year(inv_tuple[2])) - Dates.value(Dates.Year(inv_tuple[1])) + 1
    discount_factor = 1.0 / (1.0 + discount_rate)
    return sum(discount_factor^k for k in 0:(num_years - 1))
end

get_capex_time_series_name(::InvestmentVariableType, ::PSIP.Technology) = "inv_capex"

# Capital cost multiplier of each investment period, read from the capex time series at the
# first year of the period; 1.0 when the technology has no such time series
function get_capex_multipliers(
    technology::PSIP.Technology,
    variable_type::InvestmentVariableType,
    inv_tuples,
)
    name = get_capex_time_series_name(variable_type, technology)
    if !IS.has_time_series(technology, IS.SingleTimeSeries, name)
        return ones(length(inv_tuples))
    end
    data = IS.get_data(IS.get_time_series(IS.SingleTimeSeries, technology, name))
    values = Dict(zip(Dates.year.(TimeSeries.timestamp(data)), TimeSeries.values(data)))
    return map(inv_tuples) do inv_tuple
        year = Dates.year(first(inv_tuple))
        get(values, year) do
            error(
                "Time series $name of technology $(PSIP.get_name(technology)) has no " *
                "value for the investment period starting in $year.",
            )
        end
    end
end
