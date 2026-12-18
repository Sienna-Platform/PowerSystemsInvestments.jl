
const LIMIT_THERMAL = PSIP.SupplyTechnology{PSY.ThermalStandard}

function _limit_container(p, op_days, tech_type, names)
    capital = DiscountedCashFlow(
        Year(2025),
        [
            (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
            (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
        ],
    )
    template = InvestmentModelTemplate(
        capital,
        PSIN.OperationalRepresentativeDays(op_days, [365, 365]),
        RepresentativePeriods(Vector{Vector{Dates}}()),
        TransportModel(SingleRegionBalanceModel),
    )
    container = PSIN.OptimizationContainer(IOM.Settings(p), JuMP.Model())
    IOM.init_optimization_container!(container, template, p)
    IOM.set_time_mapping!(container, PSIN.InvestmentTimeMapping(template))
    transport_model = PSIN.get_transport_model(template)
    PSIN.initialize_system_expressions!(container, transport_model, p)
    models = [
        TechnologyModel(
            tech_type,
            ContinuousInvestment,
            BasicDispatch,
            BasicDispatchFeasibility,
        ) for _ in names
    ]
    for stage in (PSIN.ArgumentConstructStage(), PSIN.ModelConstructStage())
        PSIN.construct_technologies!(
            container,
            p,
            names,
            stage,
            capital,
            tech_type,
            ContinuousInvestment,
            transport_model,
            models,
        )
    end
    return container
end

# (lower, upper) of the cumulative limit of a technology in each investment period
function _cumulative_limits(container, constraint_type, tech_type, name)
    constraints =
        PSIN.get_constraint(container, constraint_type(), tech_type, "ContinuousInvestment")
    return [
        (
            JuMP.constraint_object(constraints[name, t]).set.lower,
            JuMP.constraint_object(constraints[name, t]).set.upper,
        ) for t in axes(constraints, 2)
    ]
end

@testset "Capacity limits apply to cumulative capacity" begin
    p, op_days = test_2_zone_portfolio()
    thermal = PSIP.get_technology(LIMIT_THERMAL, p, "cheap_thermal")
    PSIP.set_capacity_limits!(thermal, (min=50.0u"MW", max=400.0u"MW"))
    container = _limit_container(p, op_days, LIMIT_THERMAL, ["cheap_thermal"])
    @test _cumulative_limits(
        container,
        PSIN.CumulativeCapacityLimit,
        LIMIT_THERMAL,
        "cheap_thermal",
    ) == [(50.0, 400.0), (50.0, 400.0)]
    build =
        PSIN.get_variable(container, BuildCapacity(), LIMIT_THERMAL, "ContinuousInvestment")
    @test all(JuMP.lower_bound(build["cheap_thermal", t]) == 0.0 for t in 1:2)
    @test !any(JuMP.has_upper_bound(build["cheap_thermal", t]) for t in 1:2)

    p, op_days = test_2_zone_portfolio()
    storage_type = PSIP.StorageTechnology{PSY.EnergyReservoirStorage}
    storage = PSIP.get_technology(storage_type, p, "test_storage")
    PSIP.set_capacity_limits_discharge!(storage, (min=20.0u"MW", max=300.0u"MW"))
    PSIP.set_capacity_limits_energy!(storage, (min=80.0u"MWh", max=1000.0u"MWh"))
    container = _limit_container(p, op_days, storage_type, ["test_storage"])
    @test _cumulative_limits(
        container,
        PSIN.CumulativePowerCapacityLimit,
        storage_type,
        "test_storage",
    ) == [(20.0, 300.0), (20.0, 300.0)]
    @test _cumulative_limits(
        container,
        PSIN.CumulativeEnergyCapacityLimit,
        storage_type,
        "test_storage",
    ) == [(80.0, 1000.0), (80.0, 1000.0)]

    # TODO: co-located limits, once the co-located formulations are ported to psy6

    p, op_days = test_2_zone_portfolio()
    line_type = PSIP.AggregateTransportTechnology{PSY.ACBranch}
    line = PSIP.get_technology(line_type, p, "test_branch")
    PSIP.set_capacity_limits!(line, (min=100.0u"MW", max=1000.0u"MW"))
    container = _limit_container(p, op_days, line_type, ["test_branch"])
    @test _cumulative_limits(
        container,
        PSIN.CumulativeCapacityLimit,
        line_type,
        "test_branch",
    ) == [(100.0, 1000.0), (100.0, 1000.0)]
end

const LIMIT_DAYS = [
    collect(DateTime(year, 1, 1, 0):Hour(1):DateTime(year, 1, 1, 23)) for
    year in (2030, 2035)
]

# One zone, a 100 MW flat demand and gas with the given limits over two periods; with
# `existing`, gas also has a 200 MW generator in the base system
function _limit_model(limits; existing=false, lifetime=100)
    sys = PSY.System(100.0)
    bus = ACBus(nothing)
    PSY.set_bustype!(bus, PSY.ACBusTypes.REF)
    add_component!(sys, bus)
    generator = ThermalStandard(nothing)
    PSY.set_name!(generator, "existing_gas")
    PSY.set_bus!(generator, bus)
    add_component!(sys, generator)
    PSY.set_active_power_limits!(generator, (min=0.0u"MW", max=200.0u"MW"))

    portfolio = Portfolio(sys)
    zone = test_zone("zone")
    PSIP.add_topology!(portfolio, zone)
    gas = LIMIT_THERMAL(;
        name="gas",
        available=true,
        region=[zone],
        power_systems_type="ThermalStandard",
        prime_mover_type=PrimeMovers.CC,
        fuel=[ThermalFuels.NATURAL_GAS],
        capital_costs=PSIP.CapitalCost(LinearCurve(1e5), 0.0),
        operation_costs=ThermalGenerationCost(;
            variable_operation_cost=CostCurve(LinearCurve(30.0)),
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
        capacity_limits=limits,
        outage_factor=(planned=0.0, forced=0.0),
        lifetime=lifetime,
        financial_data=TechnologyFinancialData(;
            capital_recovery_period=30,
            technology_base_year=2025,
            debt_fraction=0.6,
            debt_rate=0.04,
            return_on_equity=0.10,
            tax_rate=0.21,
            discount_rate=0.07,
            inflation_rate=0.02,
            interest_rate=0.04,
        ),
    )
    PSIP.add_technology!(portfolio, gas)
    if existing
        PSIP.add_supplemental_attribute!(
            portfolio,
            gas,
            PSIP.ExistingDevices(; existing_devices=["existing_gas"]),
        )
    end
    demand = PSIP.ProjectedDemand{PSY.PowerLoad}(;
        financial_data=TechnologyFinancialData(;
            capital_recovery_period=30,
            technology_base_year=2025,
            debt_fraction=0.6,
            debt_rate=0.04,
            return_on_equity=0.10,
            tax_rate=0.21,
            discount_rate=0.07,
            inflation_rate=0.02,
            interest_rate=0.04,
        ),
        name="demand",
        available=true,
        region=[zone],
        power_systems_type="PowerLoad",
        conformity=PSY.LoadConformity.NON_CONFORMING,
        peak_demand_mw=100.0,
        construction_year=2030,
    )
    PSIP.add_technology!(portfolio, demand)
    for (rep_day, hours) in enumerate(LIMIT_DAYS)
        PSIP.add_time_series!(
            portfolio,
            demand,
            SingleTimeSeries(; name="ops_demand", data=TimeArray(hours, ones(24)));
            features=Dict("year" => string(Dates.year(first(hours))), "rep_day" => rep_day),
        )
    end

    template = InvestmentModelTemplate(
        DiscountedCashFlow(
            Year(2025),
            [
                (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
                (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
            ],
        ),
        OperationalRepresentativeDays(LIMIT_DAYS, [365, 365]),
        RepresentativePeriods(Vector{Vector{DateTime}}()),
        TransportModel(SingleRegionBalanceModel),
    )
    set_technology_model!(
        template,
        ["gas"],
        LIMIT_THERMAL,
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    set_technology_model!(
        template,
        ["demand"],
        PSIP.ProjectedDemand{PSY.PowerLoad},
        StaticLoadInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    return DecisionModel{SingleInstanceSolve}(
        template,
        portfolio;
        optimizer=HiGHS.Optimizer,
        system_to_file=false,
    )
end

function _solved_builds(m)
    @test build!(
        m;
        output_dir=mktempdir(; cleanup=true),
        console_level=Logging.AboveMaxLevel,
    ) == IOM.ModelBuildStatus.BUILT
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    build = PSIN.get_variable(
        PSIN.get_optimization_container(m),
        BuildCapacity(),
        LIMIT_THERMAL,
        "ContinuousInvestment",
    )
    return [JuMP.value(build["gas", t]) for t in 1:2]
end

@testset "Capacity limits over several investment periods" begin
    @test _solved_builds(_limit_model((min=150.0, max=150.0))) ≈ [150.0, 0.0] atol = 1e-6
    @test _solved_builds(_limit_model((min=120.0, max=1e8))) ≈ [120.0, 0.0] atol = 1e-6
    @test _solved_builds(_limit_model((min=150.0, max=1e8); existing=true)) ≈ [0.0, 0.0] atol =
        1e-6
    @test _solved_builds(_limit_model((min=250.0, max=1e8); existing=true)) ≈ [50.0, 0.0] atol =
        1e-6
end

@testset "Builds retire at the end of their lifetime" begin
    @test _solved_builds(_limit_model((min=0.0, max=1e8); lifetime=5)) ≈ [100.0, 100.0] atol =
        1e-6
    @test _solved_builds(_limit_model((min=0.0, max=1e8); lifetime=6)) ≈ [100.0, 0.0] atol =
        1e-6
end

@testset "Capital costs are charged for the years in service within the horizon" begin
    coefficients = map((5, 100)) do lifetime
        m = _limit_model((min=0.0, max=1e8); lifetime=lifetime)
        build!(m; output_dir=mktempdir(; cleanup=true), console_level=Logging.AboveMaxLevel)
        container = PSIN.get_optimization_container(m)
        cost = PSIN.get_expression(
            container,
            PSIN.CapitalCostExpression(),
            LIMIT_THERMAL,
            "ContinuousInvestment",
        )
        build = PSIN.get_variable(
            container,
            BuildCapacity(),
            LIMIT_THERMAL,
            "ContinuousInvestment",
        )
        [JuMP.coefficient(cost["gas", t], build["gas", t]) for t in 1:2]
    end
    annuity(n) = (1 - 1.07^-n) / 0.07
    @test coefficients[1][1] / coefficients[2][1] ≈ annuity(5) / annuity(10)
    @test coefficients[1][2] ≈ coefficients[2][2]
end
