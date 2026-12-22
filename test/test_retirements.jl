const RETIREMENT_THERMAL = PSIP.SupplyTechnology{PSY.ThermalStandard}
const RETIREMENT_DAYS = [
    collect(DateTime(year, 1, 1, 0):Hour(1):DateTime(year, 1, 1, 23)) for
    year in (2030, 2035)
]

function _retirement_thermal(name, zone, cost, limits; capex=0.0)
    return RETIREMENT_THERMAL(;
        name=name,
        available=true,
        region=[zone],
        power_systems_type="ThermalStandard",
        prime_mover_type=PrimeMovers.ST,
        fuel=[ThermalFuels.COAL],
        capital_costs=PSIP.CapitalCost(LinearCurve(capex), 0.0),
        operation_costs=ThermalGenerationCost(;
            variable_operation_cost=CostCurve(LinearCurve(cost)),
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
        capacity_limits=limits,
        outage_factor=(planned=0.0, forced=0.0),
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
end

function _retirement_model(;
    retirement,
    options=(),
    capex_multipliers=nothing,
    source_limits=(min=0.0, max=150.0),
    source_capex=1e8,
    operation_formulation=BasicDispatch,
    op_days=RETIREMENT_DAYS,
    weights=[365, 365],
)
    sys = PSY.System(100.0)
    bus = ACBus(nothing)
    PSY.set_bustype!(bus, PSY.ACBusTypes.REF)
    add_component!(sys, bus)
    for (name, capacity) in (("coal1", 100.0), ("coal2", 50.0))
        unit = ThermalStandard(nothing)
        PSY.set_name!(unit, name)
        PSY.set_bus!(unit, bus)
        add_component!(sys, unit)
        PSY.set_active_power_limits!(unit, (min=0.0u"MW", max=capacity * u"MW"))
    end

    portfolio = Portfolio(sys)
    zone = test_zone("zone")
    PSIP.add_topology!(portfolio, zone)
    coal = _retirement_thermal("coal", zone, 60.0, source_limits; capex=source_capex)
    PSIP.add_technology!(portfolio, coal)
    PSIP.add_supplemental_attribute!(
        portfolio,
        coal,
        PSIP.ExistingDevices(; existing_devices=["coal1", "coal2"]),
    )
    PSIP.add_supplemental_attribute!(portfolio, coal, retirement)
    PSIP.add_technology!(
        portfolio,
        _retirement_thermal("gas", zone, 100.0, (min=1000.0, max=1000.0)),
    )
    for (ix, (name, cost, eligible, efficiency)) in enumerate(options)
        option = _retirement_thermal(name, zone, 20.0, (min=0.0, max=1e8); capex=cost)
        PSIP.add_technology!(portfolio, option)
        retrofit = PSIP.RetrofitPotential(;
            eligible_generators=eligible,
            retrofit_efficiency=efficiency,
        )
        PSIP.add_supplemental_attribute!(portfolio, option, retrofit)
        PSIP.add_supplemental_attribute!(portfolio, coal, retrofit)
        if ix == 1 && !isnothing(capex_multipliers)
            PSIP.add_time_series!(
                portfolio,
                option,
                SingleTimeSeries(
                    "inv_capex",
                    TimeArray(first.(RETIREMENT_DAYS), capex_multipliers),
                ),
            )
        end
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
        peak_demand_mw=150.0,
        construction_year=2030,
    )
    PSIP.add_technology!(portfolio, demand)
    for (rep_day, hours) in enumerate(op_days)
        PSIP.add_time_series!(
            portfolio,
            demand,
            SingleTimeSeries(;
                name="ops_demand",
                data=TimeArray(hours, ones(length(hours))),
            );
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
        OperationalRepresentativeDays(op_days, weights),
        RepresentativePeriods(Vector{Vector{DateTime}}()),
        TransportModel(SingleRegionBalanceModel),
    )
    set_technology_model!(
        template,
        ["coal", "gas"],
        RETIREMENT_THERMAL,
        ContinuousInvestment,
        operation_formulation,
        BasicDispatchFeasibility,
    )
    if !isempty(options)
        set_technology_model!(
            template,
            first.(options),
            RETIREMENT_THERMAL,
            RetrofitInvestment,
            BasicDispatch,
            BasicDispatchFeasibility,
        )
    end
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

_retirement_build_status(m) =
    build!(m; output_dir=mktempdir(; cleanup=true), console_level=Logging.AboveMaxLevel)

const RETIREMENT_BUILT = IOM.ModelBuildStatus.BUILT

function _solve_retirement(m)
    @test _retirement_build_status(m) == RETIREMENT_BUILT
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    return m
end

function _retirement_coal_capacity(m)
    capacity = PSIN.get_expression(
        PSIN.get_optimization_container(m),
        CumulativeCapacity(),
        RETIREMENT_THERMAL,
        "ContinuousInvestment",
    )
    return [JuMP.value(capacity["coal", t]) for t in 1:2]
end

function _retirement_retrofit_builds(m, name)
    build = PSIN.get_variable(
        PSIN.get_optimization_container(m),
        BuildCapacity(),
        RETIREMENT_THERMAL,
        "RetrofitInvestment",
    )
    return [JuMP.value(build[name, t]) for t in 1:2]
end

@testset "Named retirement eligibility" begin
    retirement = PSIP.RetirementPotential(;
        eligible_generators=["coal2", "coal2"],
        retirement_cost=LinearCurve(0.0),
    )
    m = _retirement_model(; retirement)
    portfolio = PSIN.get_portfolio(m)
    coal = PSIP.get_technology(RETIREMENT_THERMAL, portfolio, "coal")
    units = PSIN._retirement_generators(portfolio, coal)
    @test units.capacities == Dict("coal2" => 50.0)
    @test only(units.eligible) == "coal2"

    PSIP.set_eligible_generators!(retirement, ["coal3"])
    build_log = build_expecting_failure(m)
    @test occursin("coal3 is missing from the ExistingDevices of coal", build_log)
end

@testset "Operational weights around a scheduled retirement" begin
    retirement = PSIP.RetirementPotential(;
        planned_retirement_year=Dict("coal1" => 2032),
        eligible_generators=String[],
        retirement_cost=LinearCurve(0.0),
    )
    before, next_period = RETIREMENT_DAYS
    after = before .+ Year(2)
    op_days = [
        before,
        before .+ Day(1),
        before .+ Day(2),
        after,
        after .+ Day(1),
        after .+ Day(2),
        next_period,
    ]
    for (days, weights, warning) in (
        (RETIREMENT_DAYS, [365, 365], "positive weight represent 2032-2034"),
        (RETIREMENT_DAYS, [0, 365], "represent 0.0 years of operation"),
        (op_days, [100, 50, 50, 80, 45, 40, 365], "146 in 2030-2031 and 219 in 2032-2034"),
    )
        model = _retirement_model(; retirement, op_days=days, weights)
        @test _retirement_build_status(model) == RETIREMENT_BUILT
        log_file = joinpath(PSIN.get_output_dir(model), PSIN.PROBLEM_LOG_FILENAME)
        @test any(
            line -> occursin("Warning:", line) && occursin(warning, line),
            eachline(log_file),
        )
    end
    @test _retirement_build_status(
        _retirement_model(; retirement, op_days, weights=[70, 50, 26, 100, 80, 39, 365]),
    ) == RETIREMENT_BUILT
end

@testset "Dispatch across a scheduled retirement" begin
    retirement = PSIP.RetirementPotential(;
        planned_retirement_year=Dict("coal1" => 2032),
        eligible_generators=String[],
        retirement_cost=LinearCurve(0.0),
    )
    before = DateTime(2031, 12, 31) .+ Hour.(0:23)
    after = DateTime(2032, 2, 1) .+ Hour.(0:23)
    model(offset, weights, operation_formulation=ContinuousThermalCommitment) =
        _retirement_model(;
            retirement,
            operation_formulation,
            op_days=[before .+ offset, after, RETIREMENT_DAYS[2]],
            weights,
        )
    @test _retirement_build_status(model(Hour(0), [146, 219, 365])) == RETIREMENT_BUILT
    for (offset, weights) in ((Minute(30), [146, 219, 365]), (Hour(12), [292, 73, 365]))
        build_log = build_expecting_failure(model(offset, weights))
        @test occursin("crosses a scheduled retirement of coal", build_log)
    end
    @test _retirement_build_status(model(Hour(12), [292, 73, 365], BasicDispatch)) ==
          RETIREMENT_BUILT
    build_log = build_expecting_failure(model(Minute(30), [146, 219, 365], BasicDispatch))
    @test occursin("time step crosses a scheduled retirement", build_log)
end

@testset "Minimum capacity after a scheduled retirement" begin
    retirement = PSIP.RetirementPotential(;
        planned_retirement_year=Dict("coal1" => 2037),
        eligible_generators=String[],
        retirement_cost=LinearCurve(0.0),
    )
    m = _retirement_model(;
        retirement,
        source_limits=(min=120.0, max=250.0),
        op_days=[RETIREMENT_DAYS; [RETIREMENT_DAYS[2] .+ Year(2)]],
        weights=[365, 146, 219],
    )
    _solve_retirement(m)
    # Capacity at the start of the 2035 investment period must be at least 220 MW
    # so that 120 MW remains after 100 MW retires in 2037.
    @test _retirement_coal_capacity(m) ≈ [150.0, 220.0]
end

@testset "Endogenous retirement counts toward the source maximum until the planned retirement year" begin
    retirement = PSIP.RetirementPotential(;
        eligible_generators=["coal1", "coal2"],
        planned_retirement_year=Dict("coal1" => 2035),
        retirement_cost=LinearCurve(0.0),
    )
    m = _retirement_model(;
        retirement,
        source_capex=0.0,
        source_limits=(min=0.0, max=160.0),
    )
    portfolio = PSIN.get_portfolio(m)
    coal = PSIP.get_technology(RETIREMENT_THERMAL, portfolio, "coal")
    PSIP.set_operation_costs!(
        coal,
        ThermalGenerationCost(;
            variable_operation_cost=CostCurve(LinearCurve(60.0)),
            fixed=2e5,
            start_up=0.0,
            shut_down=0.0,
        ),
    )
    demand = PSIP.get_technology(PSIP.ProjectedDemand{PSY.PowerLoad}, portfolio, "demand")
    PSIP.set_construction_year!(demand, 2035)
    _solve_retirement(m)
    # The 100 MW retiring in 2035 adds to the 10 MW of room under the maximum.
    @test _retirement_coal_capacity(m) ≈ [0.0, 110.0] atol = 1e-6
end

@testset "Endogenous retirement brings an existing fleet below its maximum" begin
    retirement = PSIP.RetirementPotential(;
        eligible_generators=["coal2"],
        planned_retirement_year=Dict("coal1" => 2035),
        retirement_cost=LinearCurve(0.0),
    )
    m = _retirement_model(;
        retirement,
        source_capex=0.0,
        source_limits=(min=0.0, max=110.0),
    )
    @test _retirement_build_status(m) == RETIREMENT_BUILT
    @test solve!(m; write_investment_schedule=true) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    # Retiring 50 MW leaves 100 MW. Only the scheduled retirement opens room to build.
    @test _retirement_coal_capacity(m) ≈ [100.0, 60.0] atol = 1e-6

    schedule = PSIP.get_investment_schedule(PSIN.get_portfolio(m))
    decision = PSIP.get_decision(schedule, PSIP.Retirement, "coal")
    @test decision.devices == Dict(2030 => ["coal2"], 2035 => ["coal1"])
    @test decision.capacity[2030] ≈ 50.0
    @test decision.capacity[2035] ≈ 100.0
    @test keys(decision.planned) == Set([2035])
    @test decision.planned[2035] ≈ 100.0
    build = PSIP.get_decision(schedule, PSIP.CapacityBuild, "coal")
    @test keys(build.capacity) == Set(["zone"])
    @test keys(build.capacity["zone"]) == Set([2035])
    @test build.capacity["zone"][2035] ≈ 60.0
    @test isempty(build.units)
    @test PSIP.get_cumulative_capacity(
        PSIP.get_decision(schedule, PSIP.CapacityBuild, "gas"),
        2039,
    ) ≈ 1000.0
    @test isempty(PSIP.get_retrofits(schedule))
    projection = PSIP.get_decision(schedule, PSIP.DemandProjection, "demand")
    @test projection.region == "zone"
    @test projection.peak == Dict(2030 => 150.0, 2035 => 150.0)
end

@testset "Partial demand keeps the whole generator in service" begin
    retirement = PSIP.RetirementPotential(;
        eligible_generators=["coal2"],
        planned_retirement_year=Dict("coal1" => 2035, "coal2" => 2035),
        retirement_cost=LinearCurve(0.0),
    )
    m = _retirement_model(; retirement)
    portfolio = PSIN.get_portfolio(m)
    coal = PSIP.get_technology(RETIREMENT_THERMAL, portfolio, "coal")
    PSIP.set_operation_costs!(
        coal,
        ThermalGenerationCost(;
            variable_operation_cost=CostCurve(LinearCurve(60.0)),
            fixed=1000.0,
            start_up=0.0,
            shut_down=0.0,
        ),
    )
    demand = PSIP.get_technology(PSIP.ProjectedDemand{PSY.PowerLoad}, portfolio, "demand")
    PSIP.set_peak_demand_mw!(demand, 125.0u"MW")
    _solve_retirement(m)
    key = PSIN.ExpressionKey(
        EndogenousRetirementCapacity,
        RETIREMENT_THERMAL,
        "ContinuousInvestment",
    )
    retired = read_expression(m, key)
    @test all(==("coal__coal2"), retired.name)
    @test retired.value ≈ [0.0, 0.0] atol = 1e-6
    @test _retirement_coal_capacity(m) ≈ [150.0, 0.0] atol = 1e-6
end

@testset "Retrofit before a scheduled retirement" begin
    retirement = PSIP.RetirementPotential(;
        planned_retirement_year=Dict("coal1" => 2032),
        eligible_generators=String[],
        retirement_cost=LinearCurve(0.0),
    )
    m = _retirement_model(;
        retirement,
        op_days=[RETIREMENT_DAYS[1], RETIREMENT_DAYS[1] .+ Year(2), RETIREMENT_DAYS[2]],
        weights=[146, 219, 365],
        options=[("late", 1e5, ["coal1"], 1.0), ("early", 1e5, ["coal1"], 0.8)],
        capex_multipliers=[1e3, 1.0],
    )
    portfolio = PSIN.get_portfolio(m)
    coal = PSIP.get_technology(RETIREMENT_THERMAL, portfolio, "coal")
    PSIP.set_operation_costs!(
        coal,
        ThermalGenerationCost(;
            variable_operation_cost=CostCurve(LinearCurve(60.0)),
            fixed=1.0,
            start_up=0.0,
            shut_down=0.0,
        ),
    )
    option = PSIP.get_technology(RETIREMENT_THERMAL, portfolio, "early")
    PSIP.set_capacity_limits!(option, (min=0.0u"MW", max=32.0u"MW"))
    _solve_retirement(m)
    @test _retirement_retrofit_builds(m, "late") ≈ [0.0, 0.0] atol = 1e-6
    container = PSIN.get_optimization_container(m)
    capacity(year) = JuMP.value(
        PSIN._supply_capacity_in_year(
            container,
            RETIREMENT_THERMAL,
            "ContinuousInvestment",
            "coal",
            1,
            year,
        ),
    )
    # The 32 MW retrofit uses 32 / 0.8 = 40 MW of the original 150 MW of coal.
    @test _retirement_coal_capacity(m) ≈ [110.0, 50.0]
    @test capacity(2031) ≈ 110.0
    @test capacity(2032) ≈ 50.0
    fixed_cost = PSIN.get_expression(
        container,
        PSIN.FixedOperationModelCost(),
        RETIREMENT_THERMAL,
        "ContinuousInvestment",
    )
    @test JuMP.value(fixed_cost["coal", 1]) ≈
          sum((y < 2032 ? 110.0 : 50.0) / 1.07^(y - 2025) for y in 2030:2034)

    # The retirement takes the 60 MW of coal1 left after the retrofit
    @test isnothing(PSIP.get_investment_schedule(portfolio))
    schedule = PSIP.InvestmentScheduleResults(InvestmentProblemResults(m))
    retrofit = PSIP.get_decision(schedule, PSIP.Retrofit, "coal", "early")
    @test keys(retrofit.devices) == Set([2030])
    @test retrofit.devices[2030]["coal1"] ≈ 40.0
    @test retrofit.converted[2030] ≈ 40.0
    @test retrofit.retrofitted[2030] ≈ 32.0
    @test isnothing(PSIP.get_decision(schedule, PSIP.Retrofit, "coal", "late"))
    @test isnothing(PSIP.get_decision(schedule, PSIP.CapacityBuild, "early"))
    decision = PSIP.get_decision(schedule, PSIP.Retirement, "coal")
    @test decision.devices == Dict(2032 => ["coal1"])
    @test decision.capacity[2032] ≈ 60.0
    @test decision.planned[2032] ≈ 60.0
end

@testset "Endogenous retirement closes the remaining source capacity" begin
    retirement = PSIP.RetirementPotential(;
        eligible_generators=["coal1"],
        planned_retirement_year=Dict("coal1" => 2036),
        retirement_cost=LinearCurve(0.0),
    )
    m = _retirement_model(;
        retirement,
        op_days=[RETIREMENT_DAYS; [RETIREMENT_DAYS[2] .+ Year(1)]],
        weights=[365, 73, 292],
        options=[("late", 1e5, ["coal1"], 1.0), ("early", 1e5, ["coal1"], 0.8)],
        capex_multipliers=[1e6, 1.0],
    )
    portfolio = PSIN.get_portfolio(m)
    coal = PSIP.get_technology(RETIREMENT_THERMAL, portfolio, "coal")
    PSIP.set_operation_costs!(
        coal,
        ThermalGenerationCost(;
            variable_operation_cost=CostCurve(LinearCurve(60.0)),
            fixed=1e6,
            start_up=0.0,
            shut_down=0.0,
        ),
    )
    option = PSIP.get_technology(RETIREMENT_THERMAL, portfolio, "early")
    PSIP.set_capacity_limits!(option, (min=32.0u"MW", max=32.0u"MW"))
    _solve_retirement(m)
    meta = "ContinuousInvestment"
    retired = read_expression(
        m,
        PSIN.ExpressionKey(EndogenousRetirementCapacity, RETIREMENT_THERMAL, meta),
    )
    @test retired.value ≈ [60.0, 0.0] atol = 1e-6
    @test _retirement_retrofit_builds(m, "late") ≈ [0.0, 0.0] atol = 1e-6
    @test _retirement_coal_capacity(m) ≈ [50.0, 50.0]
    scheduled = PSIN.get_expression(
        PSIN.get_optimization_container(m),
        PSIN.ScheduledRetirementCapacity(),
        RETIREMENT_THERMAL,
        meta,
    )
    @test JuMP.value(scheduled["coal", 2036]) ≈ 0.0 atol = 1e-6
end

@testset "Retrofit allocations affect replacement builds for an over-limit fleet" begin
    for (converted, replacement) in ((10.0, 10.0), (30.0, 0.0))
        retirement = PSIP.RetirementPotential(;
            eligible_generators=["coal1"],
            planned_retirement_year=Dict("coal2" => 2035),
            retirement_cost=LinearCurve(0.0),
        )
        m = _retirement_model(;
            retirement,
            options=[("coal_ccs", 0.0, ["coal2"], 1.0)],
            source_capex=0.0,
            source_limits=(min=0.0, max=120.0),
        )
        option = PSIP.get_technology(RETIREMENT_THERMAL, PSIN.get_portfolio(m), "coal_ccs")
        PSIP.set_capacity_limits!(option, (min=converted * u"MW", max=converted * u"MW"))
        _solve_retirement(m)
        @test _retirement_coal_capacity(m) ≈ [50.0 - converted, replacement] atol = 1e-6
    end
end
