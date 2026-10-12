"""
Abstract supertype for the models used to account for capital costs.
"""
abstract type CapitalCostModel end

"""
Capital model that discounts every cost to `base_year`, the model base year. Each technology
discounts at the rates in its own `TechnologyFinancialData`. It also defines the investment
periods of the model.

# Arguments

  - `base_year::Dates.Year`: Year that costs are discounted to
  - `investment_years::Vector{NTuple{2, Dates.Date}}`: Start and end dates of each
    investment period, in chronological order

# Example

```julia
capital = DiscountedCashFlow(
    Year(2025),
    [(Date(2030, 1, 1), Date(2034, 12, 31)), (Date(2035, 1, 1), Date(2039, 12, 31))],
)
```
"""
struct DiscountedCashFlow <: CapitalCostModel
    base_year::Dates.Year
    investment_years::Vector{NTuple{2, Dates.Date}}
end
