# Scheduled retirements

A `RetirementPotential` attached to a supply technology can give its existing units a
`planned_retirement_year`. A unit's capacity is available until the start of that year
(January 1) and is gone from then on, so representative periods dated before the retirement
dispatch the unit and those dated after it do not.

## Operational weights around a retirement

The operational weights of an investment period add up to one year of operation. When a
retirement falls inside an investment period, split the weights between the representative
periods before and after the retirement in proportion to the years each side covers.

For example, in an investment period from 2030 to 2034 with a retirement in 2032, the years
before the retirement (2030 to 2031) are 2 of the period's 5 years (40%) and the years after
it (2032 to 2034) are 3 (60%). With one 24-hour representative day on each side, use weights
of 0.4 × 365 = 146 and 0.6 × 365 = 219.

When the weights do not follow this split, the model warns at build time and suggests
weights for one representative day per interval. When an interval has no representative
period at all, operation in those years is not represented: add a representative period in
that interval and redistribute the weights.

## Time steps

No operational time step may cross a scheduled retirement. The start of the retirement year
must be a time step boundary, otherwise the build fails.
