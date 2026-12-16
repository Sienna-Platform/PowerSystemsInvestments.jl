# Capital terms of the objective are the amortized NPV cost per MW times BuildVar[name, t];
# the tests read that coefficient with JuMP.coefficient.

function _capital_cost_template(op_days)
    capital = DiscountedCashFlow(
        Year(2025), # base year
        [
            (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
            (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
        ],
    )
    weights = [365, 365]
    operations = PSIN.OperationalRepresentativeDays(op_days, weights)
    feasibility = RepresentativePeriods(Vector{Vector{Dates}}())
    template = InvestmentModelTemplate(
        capital,
        operations,
        feasibility,
        TransportModel(SingleRegionBalanceModel),
    )
    return template, capital
end

# Build a container and run only the capital-cost argument + model construction stages
# for a single technology type, so `CapitalCostExpression` is populated.
function _build_capital_container(p, template, capital, tech_type, tech_model, names)
    settings = IOM.Settings(p)
    model = JuMP.Model(HiGHS.Optimizer)
    container = PSIN.OptimizationContainer(settings, model)
    IOM.init_optimization_container!(container, template, p)
    IOM.set_time_mapping!(container, PSIN.InvestmentTimeMapping(template))
    transport_model = PSIN.get_transport_model(template)
    PSIN.initialize_system_expressions!(container, transport_model, p)

    models = [tech_model for _ in names]
    PSIN.construct_technologies!(
        container,
        p,
        names,
        PSIN.ArgumentConstructStage(),
        capital,
        tech_type,
        PSIN.ContinuousInvestment,
        transport_model,
        models,
    )
    PSIN.construct_technologies!(
        container,
        p,
        names,
        PSIN.ModelConstructStage(),
        capital,
        tech_type,
        PSIN.ContinuousInvestment,
        transport_model,
        models,
    )
    return container
end

# Per-investment-step capital cost coefficient on `build_var` for technology `name`.
function _capital_coefficients(container, build_var, tech_type, name)
    capital_terms = PSIN.get_capital_terms(container.objective_function)
    vars = PSIN.get_variable(container, build_var, tech_type, "ContinuousInvestment")
    inv_steps = PSIN.get_investment_time_steps(container.time_mapping)
    return [JuMP.coefficient(capital_terms, vars[name, t]) for t in inv_steps]
end

_curve_slope(vc) = PSY.get_proportional_term(PSY.get_function_data(vc))

# Capital cost slopes of the 2030 and 2035 investment periods
_period_slopes(technology) = [
    _curve_slope(
        IS.build_static_curve(
            PSIP.get_capital_cost(PSIP.get_capital_costs(technology), u"NU"),
            technology,
            DateTime(year),
        ),
    ) for year in (2030, 2035)
]

# Annuity of the overnight cost over 30 years at WACC 0.6·0.04·(1 − 0.21) + 0.4·0.10 unless
# given, discounted at 7% to 2025, for the slopes of each period
# Builds in 2030 and 2035 pay 10 and 5 of their 30 payments within the 2030-2039 horizon
function _hand_capital_coefficients(slopes; wacc=0.05896)
    recovery = iszero(wacc) ? 1 / 30 : wacc / (1 - (1 + wacc)^-30)
    annualized = [recovery * (1 - 1.07^-n) / 0.07 for n in (10, 5)]
    return slopes .* annualized .* [1.07^-5, 1.07^-10]
end

@testset "Capital Cost Calculation" begin
    tech_type = PSIP.SupplyTechnology{PSY.ThermalStandard}

    @testset "Supply capital scales with the capital curve (no interconnection)" begin
        p, op_days = test_2_zone_portfolio()
        template, capital = _capital_cost_template(op_days)
        container = _build_capital_container(
            p,
            template,
            capital,
            tech_type,
            PSIN.TechnologyModel(
                tech_type,
                PSIN.ContinuousInvestment,
                PSIN.BasicDispatch,
                PSIN.BasicDispatchFeasibility,
            ),
            ["cheap_thermal", "expensive_thermal"],
        )

        cheap = PSIP.get_technology(tech_type, p, "cheap_thermal")
        expensive = PSIP.get_technology(tech_type, p, "expensive_thermal")
        slopes_cheap = _period_slopes(cheap)
        slopes_expensive = _period_slopes(expensive)

        coef_cheap = _capital_coefficients(
            container,
            PSIN.BuildCapacity(),
            tech_type,
            "cheap_thermal",
        )
        coef_expensive = _capital_coefficients(
            container,
            PSIN.BuildCapacity(),
            tech_type,
            "expensive_thermal",
        )

        @test all(>(0), coef_cheap)
        @test all(>(0), coef_expensive)
        @test coef_cheap ./ coef_expensive ≈ slopes_cheap ./ slopes_expensive
        @test coef_expensive ≈ _hand_capital_coefficients(slopes_expensive)

        capital_cost = PSIN.get_expression(
            container,
            PSIN.CapitalCostExpression(),
            tech_type,
            "ContinuousInvestment",
        )
        build = PSIN.get_variable(
            container,
            PSIN.BuildCapacity(),
            tech_type,
            "ContinuousInvestment",
        )
        for (t, coefficient) in
            zip(PSIN.get_investment_time_steps(container.time_mapping), coef_cheap)
            @test JuMP.coefficient(
                capital_cost["cheap_thermal", t],
                build["cheap_thermal", t],
            ) ≈ coefficient
        end
    end

    @testset "Supply interconnection cost adds to the per-MW capital term" begin
        p, op_days = test_2_zone_portfolio()
        template, capital = _capital_cost_template(op_days)
        tm = PSIN.TechnologyModel(
            tech_type,
            PSIN.ContinuousInvestment,
            PSIN.BasicDispatch,
            PSIN.BasicDispatchFeasibility,
        )

        # Baseline: interconnection_cost == 0.0
        base_coef = _capital_coefficients(
            _build_capital_container(
                p,
                template,
                capital,
                tech_type,
                tm,
                ["cheap_thermal"],
            ),
            PSIN.BuildCapacity(),
            tech_type,
            "cheap_thermal",
        )

        cheap = PSIP.get_technology(tech_type, p, "cheap_thermal")
        curve = PSIP.get_capital_cost(PSIP.get_capital_costs(cheap), u"NU")
        slopes = _period_slopes(cheap)
        interconnection = 0.25 * first(slopes)
        PSIP.set_capital_costs!(cheap, PSIP.CapitalCost(curve, interconnection))

        ic_coef = _capital_coefficients(
            _build_capital_container(
                p,
                template,
                capital,
                tech_type,
                tm,
                ["cheap_thermal"],
            ),
            PSIN.BuildCapacity(),
            tech_type,
            "cheap_thermal",
        )

        for (b, w, slope) in zip(base_coef, ic_coef, slopes)
            @test w > b
            # Interconnection ($/MW) is added directly to the capital slope ($/MW).
            @test w ≈ b * (slope + interconnection) / slope
        end
    end

    @testset "Storage interconnection applies to power capacity, not energy" begin
        storage_type = PSIP.StorageTechnology{PSY.EnergyReservoirStorage}
        p, op_days = test_2_zone_portfolio()
        template, capital = _capital_cost_template(op_days)
        tm = PSIN.TechnologyModel(
            storage_type,
            PSIN.ContinuousInvestment,
            PSIN.CyclicalStorageDispatch,
            PSIN.BasicDispatchFeasibility,
        )

        base_container = _build_capital_container(
            p,
            template,
            capital,
            storage_type,
            tm,
            ["test_storage"],
        )
        base_power = _capital_coefficients(
            base_container,
            PSIN.BuildPowerCapacity(),
            storage_type,
            "test_storage",
        )
        base_energy = _capital_coefficients(
            base_container,
            PSIN.BuildEnergyCapacity(),
            storage_type,
            "test_storage",
        )

        stor = PSIP.get_technology(storage_type, p, "test_storage")
        scost = PSIP.get_capital_costs(stor)
        discharge_slope = _curve_slope(PSIP.get_discharge_capital_cost(scost, u"NU"))
        interconnection = 0.5 * discharge_slope
        PSIP.set_capital_costs!(
            stor,
            PSIP.StorageCapitalCost(
                charge_capital_cost=PSIP.get_charge_capital_cost(scost, u"NU"),
                discharge_capital_cost=PSIP.get_discharge_capital_cost(scost, u"NU"),
                energy_capital_cost=PSIP.get_energy_capital_cost(scost, u"NU"),
                interconnection_cost=interconnection,
            ),
        )

        ic_container = _build_capital_container(
            p,
            template,
            capital,
            storage_type,
            tm,
            ["test_storage"],
        )
        ic_power = _capital_coefficients(
            ic_container,
            PSIN.BuildPowerCapacity(),
            storage_type,
            "test_storage",
        )
        ic_energy = _capital_coefficients(
            ic_container,
            PSIN.BuildEnergyCapacity(),
            storage_type,
            "test_storage",
        )

        # Power (discharge) capital picks up the interconnection cost ($/MW) ...
        for (b, w) in zip(base_power, ic_power)
            @test w > b
            @test w ≈ b * (discharge_slope + interconnection) / discharge_slope
        end
        # ... while energy capital ($/MWh) is unchanged.
        for (b, w) in zip(base_energy, ic_energy)
            @test w ≈ b
        end
    end

    @testset "Amortized NPV capital cost matches closed form" begin
        p, op_days = test_2_zone_portfolio()
        template, capital = _capital_cost_template(op_days)
        tm = PSIN.TechnologyModel(
            tech_type,
            PSIN.ContinuousInvestment,
            PSIN.BasicDispatch,
            PSIN.BasicDispatchFeasibility,
        )

        cheap = PSIP.get_technology(tech_type, p, "cheap_thermal")
        slopes = _period_slopes(cheap)

        container =
            _build_capital_container(p, template, capital, tech_type, tm, ["cheap_thermal"])
        coef = _capital_coefficients(
            container,
            PSIN.BuildCapacity(),
            tech_type,
            "cheap_thermal",
        )
        @test slopes ≈ [6937.377e3, 6869.263e3]
        @test coef ≈ _hand_capital_coefficients(slopes)
        @test coef ≈ [2.49583169e6, 1.02862576e6] rtol = 1e-8

        interconnection = 1234.5
        PSIP.set_capital_costs!(
            cheap,
            PSIP.CapitalCost(
                PSIP.get_capital_cost(PSIP.get_capital_costs(cheap), u"NU"),
                interconnection,
            ),
        )
        ic_container =
            _build_capital_container(p, template, capital, tech_type, tm, ["cheap_thermal"])
        ic_coef = _capital_coefficients(
            ic_container,
            PSIN.BuildCapacity(),
            tech_type,
            "cheap_thermal",
        )
        @test ic_coef ≈ _hand_capital_coefficients(slopes .+ interconnection)

        # Deflated to the base year at the portfolio's 5% inflation rate
        PSIP.set_technology_base_year!(PSIP.get_financial_data(cheap), 2030)
        inflated_container =
            _build_capital_container(p, template, capital, tech_type, tm, ["cheap_thermal"])
        inflated_coef = _capital_coefficients(
            inflated_container,
            PSIN.BuildCapacity(),
            tech_type,
            "cheap_thermal",
        )
        @test inflated_coef ≈ ic_coef * 1.05^-5
    end

    @testset "Technologies can only be built in periods their capital cost series covers" begin
        wind_type = PSIP.SupplyTechnology{PSY.RenewableDispatch}
        tm = PSIN.TechnologyModel(
            wind_type,
            PSIN.ContinuousInvestment,
            PSIN.BasicDispatch,
            PSIN.BasicDispatchFeasibility,
        )
        for (years, buildable) in (
            ((2030, 2031), [true, false]),
            ((2035, 2036), [false, true]),
            ((2030, 2035), [true, true]),
        )
            p, op_days = test_2_zone_portfolio()
            template, capital = _capital_cost_template(op_days)
            wind = PSIP.get_technology(wind_type, p, "wind")
            key = PSIP.add_time_series!(
                p,
                wind,
                SingleTimeSeries(;
                    name="windowed_capital_cost",
                    data=TimeArray(
                        DateTime.(collect(years)),
                        IS.LinearFunctionData.([1e6, 0.9e6]),
                    ),
                    resolution=Year(last(years) - first(years)),
                ),
            )
            PSIP.set_capital_costs!(
                wind,
                PSIP.CapitalCost(IS.TimeSeriesLinearCurve(key), 0.0),
            )
            container =
                _build_capital_container(p, template, capital, wind_type, tm, ["wind"])
            build = PSIN.get_variable(
                container,
                BuildCapacity(),
                wind_type,
                "ContinuousInvestment",
            )
            @test [!JuMP.is_fixed(build["wind", t]) for t in 1:2] == buildable
            for t in findall(!, buildable)
                @test JuMP.fix_value(build["wind", t]) == 0.0
            end
        end
    end

    @testset "Co-located capital costs read the series of the technology holding the curve" begin
        p, op_days = test_2_zone_portfolio()
        template, capital = _capital_cost_template(op_days)
        colocated_type = PSIP.ColocatedSupplyStorageTechnology{PSY.RenewableDispatch}
        tm = PSIN.TechnologyModel(
            colocated_type,
            PSIN.ContinuousInvestment,
            PSIN.CyclicalColocatedDispatch,
            PSIN.BasicDispatchFeasibility,
        )
        colocated = PSIP.get_technology(colocated_type, p, "colocated_test")
        storage = PSIP.get_storage_technology(colocated)
        solar = PSIP.get_supply_technology(colocated)
        curve(owner, years, slopes) = IS.TimeSeriesLinearCurve(
            PSIP.add_time_series!(
                p,
                owner,
                SingleTimeSeries(;
                    name="capital_cost",
                    data=TimeArray(
                        DateTime.(collect(years)),
                        IS.LinearFunctionData.(slopes),
                    ),
                    resolution=Year(5),
                ),
            ),
        )
        power_slopes = [2.0e5, 1.0e5]
        PSIP.set_capital_costs!(
            storage,
            PSIP.StorageCapitalCost(;
                charge_capital_cost=LinearCurve(0.0),
                discharge_capital_cost=curve(storage, (2030, 2035), power_slopes),
                energy_capital_cost=PSIP.get_energy_capital_cost(
                    PSIP.get_capital_costs(storage),
                    u"NU",
                ),
                interconnection_cost=0.0,
            ),
        )
        PSIP.set_capital_costs!(
            solar,
            PSIP.CapitalCost(curve(solar, (2035, 2040), [5.0e5, 4.0e5]), 0.0),
        )

        container = _build_capital_container(
            p,
            template,
            capital,
            colocated_type,
            tm,
            ["colocated_test"],
        )
        inverter_slope = _curve_slope(
            PSIP.get_capital_cost(PSIP.get_capital_costs_inverter(colocated), u"NU"),
        )
        per_dollar =
            _capital_coefficients(
                container,
                PSIN.BuildInverterCapacity(),
                colocated_type,
                "colocated_test",
            ) ./ inverter_slope
        @test _capital_coefficients(
            container,
            PSIN.BuildPowerCapacity(),
            colocated_type,
            "colocated_test",
        ) ≈ per_dollar .* power_slopes
        solar_build = PSIN.get_variable(
            container,
            PSIN.BuildSupplyCapacity(),
            colocated_type,
            "ContinuousInvestment",
        )
        @test JuMP.is_fixed(solar_build["colocated_test", 1])
        @test !JuMP.is_fixed(solar_build["colocated_test", 2])
    end

    @testset "Storage charge capital cost is not supported" begin
        storage_type = PSIP.StorageTechnology{PSY.EnergyReservoirStorage}
        p, op_days = test_2_zone_portfolio()
        template, capital = _capital_cost_template(op_days)
        tm = PSIN.TechnologyModel(
            storage_type,
            PSIN.ContinuousInvestment,
            PSIN.CyclicalStorageDispatch,
            PSIN.BasicDispatchFeasibility,
        )
        stor = PSIP.get_technology(storage_type, p, "test_storage")
        scost = PSIP.get_capital_costs(stor)
        PSIP.set_capital_costs!(
            stor,
            PSIP.StorageCapitalCost(;
                charge_capital_cost=LinearCurve(1000.0),
                discharge_capital_cost=PSIP.get_discharge_capital_cost(scost, u"NU"),
                energy_capital_cost=PSIP.get_energy_capital_cost(scost, u"NU"),
                interconnection_cost=0.0,
            ),
        )
        @test_throws r"has a charge capital cost" _build_capital_container(
            p,
            template,
            capital,
            storage_type,
            tm,
            ["test_storage"],
        )
    end

    @testset "Zero WACC recovers the capital cost evenly over the recovery period" begin
        p, op_days = test_2_zone_portfolio()
        template, capital = _capital_cost_template(op_days)
        tm = PSIN.TechnologyModel(
            tech_type,
            PSIN.ContinuousInvestment,
            PSIN.BasicDispatch,
            PSIN.BasicDispatchFeasibility,
        )
        cheap = PSIP.get_technology(tech_type, p, "cheap_thermal")
        fin = PSIP.get_financial_data(cheap)
        PSIP.set_financial_data!(
            cheap,
            PSIP.TechnologyFinancialData(;
                capital_recovery_period=PSIP.get_capital_recovery_period(fin),
                technology_base_year=PSIP.get_technology_base_year(fin),
                debt_fraction=PSIP.get_debt_fraction(fin),
                debt_rate=0.0,
                return_on_equity=0.0,
                tax_rate=PSIP.get_tax_rate(fin),
                discount_rate=PSIP.get_discount_rate(fin),
                inflation_rate=PSIP.get_inflation_rate(fin),
                interest_rate=PSIP.get_interest_rate(fin),
            ),
        )
        @test PSIP.get_wacc(PSIP.get_financial_data(cheap)) == 0.0
        container =
            _build_capital_container(p, template, capital, tech_type, tm, ["cheap_thermal"])
        coef = _capital_coefficients(
            container,
            PSIN.BuildCapacity(),
            tech_type,
            "cheap_thermal",
        )
        @test all(isfinite, coef)
        @test coef ≈ _hand_capital_coefficients(_period_slopes(cheap); wacc=0.0)
    end
end
