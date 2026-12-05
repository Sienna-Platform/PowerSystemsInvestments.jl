const RETROFIT_THERMAL = PSIP.SupplyTechnology{PSY.ThermalStandard}
const RETROFIT_DAYS = [
    collect(DateTime(year, 1, 1, 0):Hour(1):DateTime(year, 1, 1, 23)) for
    year in (2030, 2035)
]
const RETROFIT_FEASIBILITY_DAY =
    collect(DateTime(2030, 7, 15, 0):Hour(1):DateTime(2030, 7, 15, 23))

function _retrofit_thermal(name, zone, cost, limits; capex=0.0)
    return RETROFIT_THERMAL(;
        name=name,
        id=1,
        available=true,
        region=[zone],
        power_systems_type="ThermalStandard",
        prime_mover_type=PrimeMovers.ST,
        fuel=[ThermalFuels.COAL],
        capital_costs=PSIP.CapitalCost(LinearCurve(capex), 0.0),
        operation_costs=ThermalGenerationCost(;
            variable=CostCurve(LinearCurve(cost)),
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
        capacity_limits=limits,
        outage_factors=(planned=0.0, forced=0.0),
        financial_data=TechnologyFinancialData(;
            capital_recovery_period=30,
            technology_base_year=2025,
            debt_fraction=0.6,
            debt_rate=0.04,
            return_on_equity=0.10,
            tax_rate=0.21,
        ),
    )
end

# 150 MW flat demand, coal1 (100 MW) and coal2 (50 MW) at 60 $/MWh, gas at 100 $/MWh and
# retrofit options at 20 $/MWh. `options` lists (name, $/MW, eligible units, efficiency).
function _retrofit_model(;
    options=[("coal_ccs", 1e5, ["coal1", "coal2"], 1.0)],
    capex_multipliers=nothing,
    source_limits=(min=0.0, max=150.0),
    attach_to_source=true,
    option_zone=nothing,
    source_capex=1e8,
    feasibility=false,
    retirement=nothing,
    op_days=RETROFIT_DAYS,
    weights=[365, 365],
)
    sys = PSY.System(100.0)
    set_units_base_system!(sys, "NATURAL_UNITS")
    bus = ACBus(nothing)
    PSY.set_bustype!(bus, PSY.ACBusTypes.REF)
    add_component!(sys, bus)
    for (name, capacity) in (("coal1", 100.0), ("coal2", 50.0))
        unit = ThermalStandard(nothing)
        PSY.set_name!(unit, name)
        PSY.set_bus!(unit, bus)
        add_component!(sys, unit)
        PSY.set_active_power_limits!(unit, (min=0.0, max=capacity))
    end

    portfolio =
        Portfolio(sys; financial_data=PortfolioFinancialData(2025, 0.07, 0.02, 0.04))
    zone = Zone(; name="zone", id=1)
    PSIP.add_region!(portfolio, zone)
    coal = _retrofit_thermal("coal", zone, 60.0, source_limits; capex=source_capex)
    PSIP.add_technology!(portfolio, coal)
    PSIP.add_supplemental_attribute!(
        portfolio,
        coal,
        PSIP.ExistingDevices(; id=1, existing_devices=["coal1", "coal2"]),
    )
    isnothing(retirement) || PSIP.add_supplemental_attribute!(portfolio, coal, retirement)
    PSIP.add_technology!(
        portfolio,
        _retrofit_thermal("gas", zone, 100.0, (min=1000.0, max=1000.0)),
    )
    for (ix, (name, cost, eligible, efficiency)) in enumerate(options)
        region = isnothing(option_zone) ? zone : option_zone
        if !(region in PSIP.get_regions(PSIP.Zone, portfolio))
            PSIP.add_region!(portfolio, region)
        end
        option = _retrofit_thermal(name, region, 20.0, (min=0.0, max=1e8); capex=cost)
        PSIP.add_technology!(portfolio, option)
        retrofit = PSIP.RetrofitPotential(;
            id=ix,
            eligible_generators=eligible,
            retrofit_efficiency=efficiency,
        )
        PSIP.add_supplemental_attribute!(portfolio, option, retrofit)
        attach_to_source && PSIP.add_supplemental_attribute!(portfolio, coal, retrofit)
        if ix == 1 && !isnothing(capex_multipliers)
            PSIP.add_time_series!(
                portfolio,
                option,
                SingleTimeSeries(
                    "inv_capex",
                    TimeArray(first.(RETROFIT_DAYS), capex_multipliers),
                ),
            )
        end
    end
    demand = PSIP.ProjectedDemand{PSY.PowerLoad}(;
        name="demand",
        id=2,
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
            year=string(Dates.year(first(hours))),
            rep_day=rep_day,
        )
    end
    if feasibility
        PSIP.add_time_series!(
            portfolio,
            demand,
            SingleTimeSeries(;
                name="ops_demand",
                data=TimeArray(RETROFIT_FEASIBILITY_DAY, ones(24)),
            );
            year="2030",
            rep_day=length(op_days) + 1,
        )
    end

    template = InvestmentModelTemplate(
        DiscountedCashFlow(
            0.07,
            Year(2025),
            [
                (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
                (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
            ],
        ),
        OperationalRepresentativeDays(op_days, weights),
        RepresentativePeriods(
            feasibility ? [RETROFIT_FEASIBILITY_DAY] : Vector{Vector{DateTime}}(),
        ),
        TransportModel(SingleRegionBalanceModel),
    )
    set_technology_model!(
        template,
        ["coal", "gas"],
        RETROFIT_THERMAL,
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    set_technology_model!(
        template,
        first.(options),
        RETROFIT_THERMAL,
        RetrofitInvestment,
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
    return InvestmentModel(
        template,
        SingleInstanceSolve,
        portfolio;
        optimizer=HiGHS.Optimizer,
        portfolio_to_file=false,
    )
end

_retrofit_build_status(m) =
    build!(m; output_dir=mktempdir(; cleanup=true), console_level=Logging.AboveMaxLevel)

const RETROFIT_BUILT = IS.Optimization.ModelBuildStatusModule.ModelBuildStatus.BUILT

function _solve_retrofit(m)
    @test _retrofit_build_status(m) == RETROFIT_BUILT
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    return m
end

function _retrofits(m, name="coal_ccs")
    build = PSIN.get_variable(
        PSIN.get_optimization_container(m),
        BuildCapacity(),
        RETROFIT_THERMAL,
        "RetrofitInvestment",
    )
    return [JuMP.value(build[name, t]) for t in 1:2]
end

function _coal_capacity(m)
    capacity = PSIN.get_expression(
        PSIN.get_optimization_container(m),
        CumulativeCapacity(),
        RETROFIT_THERMAL,
        "ContinuousInvestment",
    )
    return [JuMP.value(capacity["coal", t]) for t in 1:2]
end

@testset "Retrofits convert source capacity" begin
    m = _solve_retrofit(_retrofit_model())
    @test _retrofits(m) ≈ [150.0, 0.0] atol = 1e-6
    @test _coal_capacity(m) ≈ [0.0, 0.0] atol = 1e-6
    m = _solve_retrofit(
        _retrofit_model(; options=[("coal_ccs", 1e8, ["coal1", "coal2"], 1.0)]),
    )
    @test _retrofits(m) ≈ [0.0, 0.0] atol = 1e-6
    @test _coal_capacity(m) ≈ [150.0, 150.0]
    m = _solve_retrofit(_retrofit_model(; options=[("coal_ccs", 1e5, ["coal1"], 1.0)]))
    @test sum(_retrofits(m)) ≈ 100.0
    @test _coal_capacity(m) ≈ [50.0, 50.0]
    # 0.8 MW of option per MW of coal
    m = _solve_retrofit(
        _retrofit_model(; options=[("coal_ccs", 1e5, ["coal1", "coal2"], 0.8)]),
    )
    @test sum(_retrofits(m)) ≈ 120.0
    @test _coal_capacity(m) ≈ [0.0, 0.0] atol = 1e-6
end

@testset "Retrofits take effect from the period they are built" begin
    m = _solve_retrofit(_retrofit_model(; capex_multipliers=[1e3, 1.0]))
    @test _retrofits(m) ≈ [0.0, 150.0] atol = 1e-6
    @test _coal_capacity(m) ≈ [150.0, 0.0] atol = 1e-6
    allocation = PSIN.get_variable(
        PSIN.get_optimization_container(m),
        RetrofitAllocationVariable(),
        PSIP.Portfolio,
    )
    coal2 = [JuMP.value(allocation["coal_ccs__coal2", t]) for t in 1:2]
    @test coal2 ≈ [0.0, 50.0] atol = 1e-6
    dispatch = PSIN.get_variable(
        PSIN.get_optimization_container(m),
        ActivePowerVariable(),
        RETROFIT_THERMAL,
        "BasicDispatch",
    )
    @test JuMP.value(dispatch["coal", 1]) ≈ 150.0
    @test JuMP.value(dispatch["coal", 25]) ≈ 0.0 atol = 1e-6
    results = InvestmentProblemResults(m)
    keys = list_variable_keys(results)
    @test !any(key -> PSIN.get_entry_type(key) == RetrofitAllocationVariable, keys)
    @test length(IS.Optimization.read_variables(results, keys)) == length(keys)
end

@testset "Several retrofit options share their source" begin
    m = _solve_retrofit(
        _retrofit_model(;
            options=[
                ("coal_ccs", 1e5, ["coal1", "coal2"], 1.0),
                ("coal_h2", 2e5, ["coal1", "coal2"], 1.0),
            ],
        ),
    )
    @test sum(_retrofits(m, "coal_ccs")) + sum(_retrofits(m, "coal_h2")) ≈ 150.0
    @test _coal_capacity(m) ≈ [0.0, 0.0] atol = 1e-6
    m = _solve_retrofit(
        _retrofit_model(;
            options=[("coal_ccs", 1e5, ["coal1"], 1.0), ("coal_h2", 2e5, ["coal2"], 1.0)],
        ),
    )
    @test sum(_retrofits(m, "coal_ccs")) ≈ 100.0
    @test sum(_retrofits(m, "coal_h2")) ≈ 50.0
    m = _solve_retrofit(
        _retrofit_model(;
            options=[
                ("coal_ccs", 1e5, ["coal1"], 1.0),
                ("coal_h2", 1e5, ["coal1"], 1.0),
                ("coal_gas", 2e5, ["coal2"], 1.0),
            ],
        ),
    )
    @test sum(_retrofits(m, "coal_ccs")) + sum(_retrofits(m, "coal_h2")) ≈ 100.0
    @test sum(_retrofits(m, "coal_gas")) ≈ 50.0
end

@testset "Named retirement eligibility" begin
    retirement = PSIP.RetirementPotential(; id=1, eligible_generators=["coal2", "coal2"])
    m = _retrofit_model(; retirement)
    portfolio = PSIN.get_portfolio(m)
    coal = PSIP.get_technology(RETROFIT_THERMAL, portfolio, "coal")
    units = PSIN._retirement_generators(portfolio, coal)
    @test units.capacities == Dict("coal2" => 50.0)
    @test isempty(units.planned_years)

    PSIP.set_eligible_generators!(retirement, ["coal3"])
    @test _retrofit_build_status(m) ==
          IS.Optimization.ModelBuildStatusModule.ModelBuildStatus.FAILED
    @test_throws r"coal3 is missing from the ExistingDevices of coal" PSIN._retirement_generators(
        portfolio,
        coal,
    )
end

@testset "Operational weights around a scheduled retirement" begin
    retirement =
        PSIP.RetirementPotential(; id=1, planned_retirement_year=Dict("coal1" => 2032))
    before, next_period = RETROFIT_DAYS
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
    failed = IS.Optimization.ModelBuildStatusModule.ModelBuildStatus.FAILED
    @test _retrofit_build_status(_retrofit_model(; retirement)) == failed
    @test _retrofit_build_status(
        _retrofit_model(; retirement, op_days, weights=[100, 50, 50, 80, 45, 40, 365]),
    ) == failed
    @test _retrofit_build_status(
        _retrofit_model(; retirement, op_days, weights=[70, 50, 26, 100, 80, 39, 365]),
    ) == RETROFIT_BUILT
end

@testset "Retrofit before a scheduled retirement" begin
    retirement =
        PSIP.RetirementPotential(; id=1, planned_retirement_year=Dict("coal1" => 2032))
    m = _retrofit_model(;
        retirement,
        op_days=[RETROFIT_DAYS[1], RETROFIT_DAYS[1] .+ Year(2), RETROFIT_DAYS[2]],
        weights=[146, 219, 365],
        options=[("late", 1e5, ["coal1"], 1.0), ("early", 1e5, ["coal1"], 0.8)],
        capex_multipliers=[1e3, 1.0],
    )
    portfolio = PSIN.get_portfolio(m)
    PSY.set_units_base_system!(PSIP.get_base_system(portfolio), "SYSTEM_BASE")
    coal = PSIP.get_technology(RETROFIT_THERMAL, portfolio, "coal")
    PSY.set_fixed!(PSIP.get_operation_costs(coal), 1.0)
    option = PSIP.get_technology(RETROFIT_THERMAL, portfolio, "early")
    PSIP.set_capacity_limits!(option, (min=0.0, max=32.0))
    _solve_retrofit(m)
    @test _retrofits(m, "late") ≈ [0.0, 0.0] atol = 1e-6
    container = PSIN.get_optimization_container(m)
    capacity(year) = JuMP.value(
        PSIN._supply_capacity_in_year(
            container,
            RETROFIT_THERMAL,
            "ContinuousInvestment",
            "coal",
            1,
            year,
        ),
    )
    # The 32 MW retrofit uses 32 / 0.8 = 40 MW of the original 150 MW of coal.
    @test _coal_capacity(m) ≈ [110.0, 50.0]
    @test capacity(2031) ≈ 110.0
    @test capacity(2032) ≈ 50.0
    fixed_cost = PSIN.get_expression(
        container,
        PSIN.FixedOperationModelCost(),
        RETROFIT_THERMAL,
        "ContinuousInvestment",
    )
    @test JuMP.value(fixed_cost["coal", 1]) ≈
          sum((y < 2032 ? 110.0 : 50.0) / 1.07^(y - 2025) for y in 2030:2034)
end

@testset "Minimum capacity after a scheduled retirement" begin
    retirement =
        PSIP.RetirementPotential(; id=1, planned_retirement_year=Dict("coal1" => 2037))
    m = _retrofit_model(;
        retirement,
        source_limits=(min=120.0, max=250.0),
        op_days=[RETROFIT_DAYS; [RETROFIT_DAYS[2] .+ Year(2)]],
        weights=[365, 146, 219],
    )
    option = PSIP.get_technology(RETROFIT_THERMAL, PSIN.get_portfolio(m), "coal_ccs")
    PSIP.set_available!(option, false)
    _solve_retrofit(m)
    # The 2035 opening must cover the 120 MW minimum and the 100 MW retirement in 2037.
    @test _coal_capacity(m) ≈ [150.0, 220.0]
end

@testset "Endogenous retirement closes the remaining source capacity" begin
    retirement = PSIP.RetirementPotential(;
        id=1,
        eligible_generators=["coal1"],
        planned_retirement_year=Dict("coal1" => 2036),
    )
    m = _retrofit_model(;
        retirement,
        op_days=[RETROFIT_DAYS; [RETROFIT_DAYS[2] .+ Year(1)]],
        weights=[365, 73, 292],
        options=[("late", 1e5, ["coal1"], 1.0), ("early", 1e5, ["coal1"], 0.8)],
        capex_multipliers=[1e6, 1.0],
    )
    portfolio = PSIN.get_portfolio(m)
    coal = PSIP.get_technology(RETROFIT_THERMAL, portfolio, "coal")
    PSY.set_fixed!(PSIP.get_operation_costs(coal), 1e6)
    option = PSIP.get_technology(RETROFIT_THERMAL, portfolio, "early")
    PSIP.set_capacity_limits!(option, (min=32.0, max=32.0))
    _solve_retrofit(m)
    meta = "ContinuousInvestment"
    retired = read_expression(
        m,
        PSIN.ExpressionKey(EndogenousRetirementCapacity, RETROFIT_THERMAL, meta),
    )
    @test retired.value ≈ [60.0, 0.0] atol = 1e-6
    @test _retrofits(m, "late") ≈ [0.0, 0.0] atol = 1e-6
    @test _coal_capacity(m) ≈ [50.0, 50.0]
    scheduled = PSIN.get_expression(
        PSIN.get_optimization_container(m),
        PSIN.ScheduledRetirementCapacity(),
        RETROFIT_THERMAL,
        meta,
    )
    @test JuMP.value(scheduled["coal", 2036]) ≈ 0.0 atol = 1e-6
end

@testset "Partial demand keeps the whole generator in service" begin
    retirement = PSIP.RetirementPotential(;
        id=1,
        eligible_generators=["coal2"],
        planned_retirement_year=Dict("coal1" => 2035, "coal2" => 2035),
    )
    m = _retrofit_model(; retirement, options=[("late", 1e8, ["coal1"], 1.0)])
    portfolio = PSIN.get_portfolio(m)
    coal = PSIP.get_technology(RETROFIT_THERMAL, portfolio, "coal")
    PSY.set_fixed!(PSIP.get_operation_costs(coal), 1000.0)
    demand = PSIP.get_technology(PSIP.ProjectedDemand{PSY.PowerLoad}, portfolio, "demand")
    PSIP.set_peak_demand_mw!(demand, 125.0)
    _solve_retrofit(m)
    key = PSIN.ExpressionKey(
        EndogenousRetirementCapacity,
        RETROFIT_THERMAL,
        "ContinuousInvestment",
    )
    retired = read_expression(m, key)
    @test all(==("coal__coal2"), retired.name)
    @test retired.value ≈ [0.0, 0.0] atol = 1e-6
    @test _coal_capacity(m) ≈ [150.0, 0.0] atol = 1e-6
end

@testset "Unavailable retrofit options are skipped" begin
    m = _retrofit_model()
    option = PSIP.get_technology(RETROFIT_THERMAL, PSIN.get_portfolio(m), "coal_ccs")
    PSIP.set_available!(option, false)
    @test _retrofit_build_status(m) == RETROFIT_BUILT
    @test !PSIN.has_container_key(
        PSIN.get_optimization_container(m),
        RetrofitCapacity,
        PSIP.Portfolio,
    )
end

@testset "Feasibility periods see the retrofitted source capacity" begin
    m = _retrofit_model(;
        options=[("coal_ccs", 1e5, ["coal1", "coal2"], 0.8)],
        feasibility=true,
    )
    @test _retrofit_build_status(m) == RETROFIT_BUILT
    container = PSIN.get_optimization_container(m)
    limits = PSIN.get_constraint(
        container,
        PSIN.ActivePowerLimitsConstraint(),
        RETROFIT_THERMAL,
        "BasicDispatch",
    )
    build = PSIN.get_variable(
        container,
        BuildCapacity(),
        RETROFIT_THERMAL,
        "RetrofitInvestment",
    )
    t = first(PSIN.get_feasibility_time_steps(PSIN.get_time_mapping(container)))
    @test JuMP.normalized_coefficient(limits["coal", t], build["coal_ccs", 1]) ≈ 1 / 0.8
    @test JuMP.normalized_coefficient(limits["coal_ccs", t], build["coal_ccs", 1]) ≈ -1.0
end

@testset "Retrofitted capacity counts toward the source's maximum" begin
    m = _solve_retrofit(
        _retrofit_model(;
            options=[("coal_ccs", 1e5, ["coal1", "coal2"], 0.8)],
            source_capex=0.0,
        ),
    )
    @test _coal_capacity(m) ≈ [0.0, 0.0] atol = 1e-6
    retrofitted = PSIN.get_expression(
        PSIN.get_optimization_container(m),
        RetrofitCapacity(),
        PSIP.Portfolio,
    )
    @test [JuMP.value(retrofitted["coal", t]) for t in 1:2] ≈ [150.0, 150.0]
    m = _solve_retrofit(
        _retrofit_model(;
            options=[("coal_ccs", 1e5, ["coal1", "coal2"], 0.8)],
            source_capex=0.0,
            source_limits=(min=0.0, max=200.0),
        ),
    )
    @test _coal_capacity(m) ≈ [30.0, 30.0]
end

@testset "Retrofit options can be in another region" begin
    m = _solve_retrofit(_retrofit_model(; option_zone=Zone(; name="other", id=2)))
    @test sum(_retrofits(m)) ≈ 150.0
    @test _coal_capacity(m) ≈ [0.0, 0.0] atol = 1e-6
end

@testset "Invalid retrofits fail at build" begin
    function link_error(m)
        @test _retrofit_build_status(m) ==
              IS.Optimization.ModelBuildStatusModule.ModelBuildStatus.FAILED
        template = PSIN.get_template(m)
        return PSIN.link_retrofits!(
            PSIN.get_optimization_container(m),
            PSIN.get_portfolio(m),
            PSIN.names_to_technology_model_map(template.technology_models),
        )
    end
    @test_throws r"attached to it and to one source" link_error(
        _retrofit_model(; attach_to_source=false),
    )
    @test_throws r"minimum capacity" link_error(
        _retrofit_model(; source_limits=(min=10.0, max=150.0)),
    )
    @test_throws r"coal3 of coal are not among its ExistingDevices" link_error(
        _retrofit_model(; options=[("coal_ccs", 1e5, ["coal1", "coal3"], 1.0)]),
    )
    @test_throws r"retrofit_efficiency" link_error(
        _retrofit_model(; options=[("coal_ccs", 1e5, ["coal1"], 0.0)]),
    )
    @test_throws r"retrofit_efficiency" link_error(
        _retrofit_model(; options=[("coal_ccs", 1e5, ["coal1"], Inf)]),
    )
    m = _retrofit_model()
    p = PSIN.get_portfolio(m)
    PSIP.add_supplemental_attribute!(
        p,
        PSIP.get_technology(RETROFIT_THERMAL, p, "coal"),
        PSIP.ExistingDevices(; id=3, existing_devices=["coal2"]),
    )
    @test_throws r"coal of retrofit option coal_ccs needs one ExistingDevices" link_error(m)
end
