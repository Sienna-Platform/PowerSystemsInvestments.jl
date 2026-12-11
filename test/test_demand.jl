const DEMAND_TEST_PERIODS = [
    (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
    (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
]
const DEMAND_TEST_DAYS = [
    collect(DateTime(year, 1, 1, 0):Hour(1):DateTime(year, 1, 1, 23)) for
    year in (2030, 2035)
]
const DEMAND_TYPE = PSIP.ProjectedDemand{PSY.PowerLoad}
const GAS_TYPE = PSIP.SupplyTechnology{PSY.ThermalStandard}

function _demand_financial_data()
    return TechnologyFinancialData(;
        capital_recovery_period=30,
        technology_base_year=2025,
        debt_fraction=0.6,
        debt_rate=0.04,
        return_on_equity=0.10,
        tax_rate=0.21,
        discount_rate=0.07,
        inflation_rate=0.02,
        interest_rate=0.04,
    )
end

# Base system with one bus and loads of (name, max active power, hourly profile in 2025 as a
# fraction of the max active power)
function _demand_base_system(loads)
    sys = PSY.System(100.0)
    bus = ACBus(nothing)
    PSY.set_bustype!(bus, PSY.ACBusTypes.REF)
    add_component!(sys, bus)
    for (name, max_power, profile) in loads
        load = PowerLoad(nothing)
        PSY.set_name!(load, name)
        PSY.set_bus!(load, bus)
        add_component!(sys, load)
        PSY.set_max_active_power!(load, max_power * u"MW")
        stamps = collect(
            DateTime(2025, 1, 1, 0):Hour(1):(DateTime(
                2025,
                1,
                1,
                0,
            ) + Hour(length(profile) - 1)),
        )
        PSY.add_time_series!(
            sys,
            load,
            SingleTimeSeries(
                "max_active_power",
                TimeArray(stamps, profile .* max_power);
                units="MW",
                quantity_kind="active_power",
            ),
        )
    end
    return sys
end

# Shift windows are given in hours here and stored in minutes
function _demand(name; max_demand_delay=0.0, max_demand_advance=0.0, kwargs...)
    return DEMAND_TYPE(;
        financial_data=_demand_financial_data(),
        name=name,
        available=true,
        power_systems_type="PowerLoad",
        max_demand_delay=60.0 * max_demand_delay,
        max_demand_advance=60.0 * max_demand_advance,
        kwargs...,
    )
end

# Single zone: gas (`gas_cost`, up to `gas_max` MW) and demands as (demand, normalized shape
# or nothing, existing load names or nothing), all with `formulation`
function _demand_test_model(
    demands;
    gas_cost=50.0,
    gas_max=1000.0,
    gas_investment=ContinuousInvestment,
    formulation=BasicDispatch,
    base_loads=[],
    days=DEMAND_TEST_DAYS,
    feasibility_days=Vector{Vector{DateTime}}(),
)
    zone = test_zone("Zone_1")
    portfolio = Portfolio(_demand_base_system(base_loads))
    PSIP.add_topology!(portfolio, zone)
    gas = GAS_TYPE(;
        name="gas",
        available=true,
        region=[zone],
        power_systems_type="ThermalStandard",
        prime_mover_type=PrimeMovers.CC,
        fuel=[ThermalFuels.NATURAL_GAS],
        capital_costs=PSIP.CapitalCost(LinearCurve(0.0), 0.0),
        operation_costs=ThermalGenerationCost(;
            variable_operation_cost=CostCurve(LinearCurve(gas_cost)),
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
        capacity_limits=(min=0.0, max=gas_max),
        unit_size=10.0,
        financial_data=_demand_financial_data(),
    )
    PSIP.add_technology!(portfolio, gas)
    for (demand, shape, existing) in demands
        PSIP.set_region!(demand, [zone])
        PSIP.add_technology!(portfolio, demand)
        if !isnothing(existing)
            PSIP.add_supplemental_attribute!(
                portfolio,
                demand,
                PSIP.ExistingDevices(; existing_devices=existing),
            )
        end
        isnothing(shape) && continue
        for (rep_day, time_stamps) in enumerate([days; feasibility_days])
            PSIP.add_time_series!(
                portfolio,
                demand,
                SingleTimeSeries(; name="ops_demand", data=TimeArray(time_stamps, shape));
                features=Dict(
                    "year" => string(Dates.year(first(time_stamps))),
                    "rep_day" => rep_day,
                ),
            )
        end
    end

    template = InvestmentModelTemplate(
        DiscountedCashFlow(Year(2025), DEMAND_TEST_PERIODS),
        OperationalRepresentativeDays(days, [365, 365]),
        RepresentativePeriods(feasibility_days),
        TransportModel(SingleRegionBalanceModel),
    )
    set_technology_model!(
        template,
        ["gas"],
        GAS_TYPE,
        gas_investment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    set_technology_model!(
        template,
        [PSIP.get_name(d) for (d, _, _) in demands],
        DEMAND_TYPE,
        StaticLoadInvestment,
        formulation,
        BasicDispatchFeasibility,
    )
    return DecisionModel{SingleInstanceSolve}(
        template,
        portfolio;
        optimizer=HiGHS.Optimizer,
        system_to_file=false,
        store_variable_names=true,
    )
end

_build_status(m) =
    build!(m; output_dir=mktempdir(; cleanup=true), console_level=Logging.AboveMaxLevel)

function _initialize_demands(m)
    p = PSIN.get_portfolio(m)
    container = PSIN.OptimizationContainer(IOM.Settings(p), JuMP.Model())
    IOM.init_optimization_container!(container, PSIN.get_template(m), p)
    IOM.set_time_mapping!(container, PSIN.InvestmentTimeMapping(PSIN.get_template(m)))
    PSIN.initialize_demands!(container, p)
    return PSIN.get_expression(container, DemandExpression(), PSIP.Portfolio)
end

_demand_values(demand, name) = JuMP.constant.(demand[name, :].data)

const BUILT = IOM.ModelBuildStatus.BUILT
const BUILD_FAILED = IOM.ModelBuildStatus.FAILED

@testset "Demand of new, existing, conforming and non-conforming loads" begin
    shape = [0.5 + 0.5 * (h == 18) for h in 0:23]
    flat = ones(24)
    m = _demand_test_model(
        [
            (
                _demand(
                    "existing_conforming";
                    conformity=PSY.LoadConformity.CONFORMING,
                    growth_rate=0.02,
                ),
                shape,
                ["load1", "load2"],
            ),
            (
                _demand(
                    "existing_non_conforming";
                    conformity=PSY.LoadConformity.NON_CONFORMING,
                    growth_rate=0.02,
                ),
                flat,
                ["load3"],
            ),
            (
                _demand(
                    "data_center";
                    conformity=PSY.LoadConformity.NON_CONFORMING,
                    peak_demand_mw=30.0,
                    construction_year=2035,
                ),
                flat,
                nothing,
            ),
            (
                _demand(
                    "new_conforming";
                    conformity=PSY.LoadConformity.CONFORMING,
                    peak_demand_mw=40.0,
                    construction_year=2030,
                    growth_rate=0.01,
                ),
                shape,
                nothing,
            ),
        ];
        # load1 and load2 peak in different hours: their coincident peak is 110 MW
        base_loads=[
            ("load1", 100.0, [1.0, 0.5, 0.2]),
            ("load2", 50.0, [0.2, 1.0, 0.4]),
            ("load3", 20.0, [1.0, 1.0, 1.0]),
        ],
    )
    @test _build_status(m) == BUILT
    demand = @test_logs (
        :warn,
        r"existing_non_conforming is non-conforming, so its growth_rate is ignored",
    ) match_mode = :any _initialize_demands(m)
    day_2030, day_2035 = 1:24, 25:48

    existing = _demand_values(demand, "existing_conforming")
    @test existing[day_2030] ≈ shape .* 110.0 * 1.02^5
    @test existing[day_2035] ≈ shape .* 110.0 * 1.02^10
    @test _demand_values(demand, "existing_non_conforming") ≈ fill(20.0, 48)
    data_center = _demand_values(demand, "data_center")
    @test all(iszero, data_center[day_2030])
    @test data_center[day_2035] ≈ fill(30.0, 24)
    new_conforming = _demand_values(demand, "new_conforming")
    @test new_conforming[day_2030] ≈ shape .* 40.0
    @test new_conforming[day_2035] ≈ shape .* 40.0 * 1.01^5
end

@testset "New demands start in the year of each time step" begin
    days = [
        collect(DateTime(2031, 12, 31, 12):Hour(1):DateTime(2032, 1, 1, 11)),
        DEMAND_TEST_DAYS[2],
    ]
    new_demand = _demand(
        "new";
        conformity=PSY.LoadConformity.NON_CONFORMING,
        peak_demand_mw=30.0,
        construction_year=2032,
    )
    m = _demand_test_model([(new_demand, ones(24), nothing)]; days=days)
    @test _build_status(m) == BUILT
    demand = _demand_values(_initialize_demands(m), "new")
    @test all(iszero, demand[1:12])
    @test demand[13:48] ≈ fill(30.0, 36)
end

@testset "Invalid demands fail at build" begin
    flat = ones(24)
    new_non_conforming(; kwargs...) =
        _demand("new"; conformity=PSY.LoadConformity.NON_CONFORMING, kwargs...)
    for (demands, message) in (
        ([(new_non_conforming(), flat, nothing)], r"positive peak_demand_mw"),
        ([(_demand("new"; peak_demand_mw=10.0), flat, nothing)], r"undefined conformity"),
        (
            [
                (new_non_conforming(; peak_demand_mw=10.0), nothing, nothing),
                (
                    _demand(
                        "shaped";
                        conformity=PSY.LoadConformity.NON_CONFORMING,
                        peak_demand_mw=10.0,
                    ),
                    flat,
                    nothing,
                ),
            ],
            r"needs a .*ops_demand.* time series",
        ),
    )
        m = _demand_test_model(demands)
        @test _build_status(m) == BUILD_FAILED
        @test_throws message _initialize_demands(m)
    end
end

# One demand of 100 MW in every hour, with the given value of lost load and curtailment
function _unserved_test_model(;
    value_of_lost_load,
    max_demand_curtailment=0.0,
    curtailment_cost=LinearCurve(0.0),
    kwargs...,
)
    demand = _demand(
        "demand";
        conformity=PSY.LoadConformity.NON_CONFORMING,
        peak_demand_mw=100.0,
        value_of_lost_load=value_of_lost_load,
        max_demand_curtailment=max_demand_curtailment,
        curtailment_cost=curtailment_cost,
    )
    return _demand_test_model(
        [(demand, ones(24), nothing)];
        formulation=UnservedDemandDispatch,
        kwargs...,
    )
end

# 20% of demand curtailable at 30 USD/MWh, 30% at 70 and the rest shed at 1000
_tiered_test_model(; kwargs...) = _unserved_test_model(;
    value_of_lost_load=1000.0,
    max_demand_curtailment=0.5,
    curtailment_cost=PiecewiseIncrementalCurve(0.0, [0.0, 0.2, 0.5], [30.0, 70.0]),
    kwargs...,
)

function _solved_unserved(m)
    @test _build_status(m) == BUILT
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    unserved = PSIN.get_variable(
        PSIN.get_optimization_container(m),
        UnservedDemandVariable(),
        DEMAND_TYPE,
        "UnservedDemandDispatch",
    )
    return Dict(name => JuMP.value(unserved[name, 1]) for name in axes(unserved, 1))
end

@testset "Unserved demand at the value of lost load" begin
    @test _solved_unserved(_unserved_test_model(; value_of_lost_load=30.0))["demand__tier1"] ≈
          100.0
    unserved =
        _solved_unserved(_unserved_test_model(; value_of_lost_load=80.0, gas_max=60.0))
    @test unserved["demand__tier1"] ≈ 40.0
    unserved = _solved_unserved(_unserved_test_model(; value_of_lost_load=80.0))
    @test unserved["demand__tier1"] ≈ 0.0 atol = 1e-6
end

@testset "Curtailment tiers shed in price order" begin
    unserved = _solved_unserved(_tiered_test_model())
    @test unserved["demand__tier1"] ≈ 20.0
    @test unserved["demand__tier2"] ≈ 0.0 atol = 1e-6
    @test unserved["demand__tier3"] ≈ 0.0 atol = 1e-6
    unserved = _solved_unserved(_tiered_test_model(; gas_max=60.0))
    @test unserved["demand__tier1"] ≈ 20.0
    @test unserved["demand__tier2"] ≈ 20.0
    @test unserved["demand__tier3"] ≈ 0.0 atol = 1e-6
    unserved = _solved_unserved(
        _unserved_test_model(;
            value_of_lost_load=1000.0,
            max_demand_curtailment=0.3,
            curtailment_cost=LinearCurve(30.0),
            gas_max=50.0,
        ),
    )
    @test unserved["demand__tier1"] ≈ 30.0
    @test unserved["demand__tier2"] ≈ 20.0

    tiers(; kwargs...) = PSIN._unserved_tiers(_demand("demand"; kwargs...))
    @test tiers(; value_of_lost_load=500.0) == [(1.0, 500.0)]
    @test_throws r"must start at 0" tiers(;
        max_demand_curtailment=0.5,
        curtailment_cost=PiecewiseIncrementalCurve(0.0, [0.1, 0.5], [30.0]),
    )
    @test_throws r"end at max_demand_curtailment" tiers(;
        max_demand_curtailment=0.5,
        curtailment_cost=PiecewiseIncrementalCurve(0.0, [0.0, 0.4], [30.0]),
    )
    @test_throws r"must not decrease" tiers(;
        max_demand_curtailment=0.5,
        curtailment_cost=PiecewiseIncrementalCurve(0.0, [0.0, 0.2, 0.5], [70.0, 30.0]),
    )
    @test_throws r"not supported" tiers(;
        max_demand_curtailment=0.5,
        curtailment_cost=PiecewisePointCurve([(0.0, 0.0), (0.5, 1.0)]),
    )
end

@testset "Curtailment fields that are set inconsistently warn" begin
    function add_unserved_variables(m)
        p = PSIN.get_portfolio(m)
        container = PSIN.OptimizationContainer(IOM.Settings(p), JuMP.Model())
        IOM.init_optimization_container!(container, PSIN.get_template(m), p)
        IOM.set_time_mapping!(container, PSIN.InvestmentTimeMapping(PSIN.get_template(m)))
        PSIN.initialize_demands!(container, p)
        demand = PSIP.get_technology(DEMAND_TYPE, p, "demand")
        return () -> PSIN.add_variable!(
            container,
            UnservedDemandVariable(),
            [demand],
            UnservedDemandDispatch(),
        )
    end

    free = add_unserved_variables(
        _unserved_test_model(; value_of_lost_load=1000.0, max_demand_curtailment=0.2),
    )
    @test_logs (:warn, r"at no cost") free()
    unused = add_unserved_variables(
        _unserved_test_model(;
            value_of_lost_load=1000.0,
            curtailment_cost=LinearCurve(30.0),
        ),
    )
    @test_logs (:warn, r"never curtailed") unused()
    consistent = add_unserved_variables(_tiered_test_model())
    @test_logs min_level = Logging.Warn consistent()
    @test_throws r"is max_demand_curtailment unset" PSIN._unserved_tiers(
        _demand(
            "demand";
            curtailment_cost=PiecewiseIncrementalCurve(0.0, [0.0, 0.2], [30.0]),
        ),
    )
end

function _unserved_coefficients(m, constraint_type, requirement_type, name)
    container = PSIN.get_optimization_container(m)
    unserved = PSIN.get_variable(
        container,
        UnservedDemandVariable(),
        DEMAND_TYPE,
        "UnservedDemandDispatch",
    )
    constraint =
        PSIN.get_constraint(container, constraint_type(), requirement_type)[name, 1]
    func = JuMP.constraint_object(constraint).func
    return Dict(
        tier => JuMP.coefficient(func, unserved[tier, 1]) for tier in axes(unserved, 1)
    )
end

function _attach_requirement!(m, requirement, formulation)
    p = PSIN.get_portfolio(m)
    PSIP.add_requirement!(p, requirement)
    for (type, name) in ((GAS_TYPE, "gas"), (DEMAND_TYPE, "demand"))
        PSIP.set_requirements!(PSIP.get_technology(type, p, name), [requirement])
    end
    set_requirement_model!(
        PSIN.get_template(m),
        [PSIP.get_name(requirement)],
        typeof(requirement),
        formulation,
    )
    return
end

_reserve_margin() = PSIP.CapacityReserveMargin(;
    name="reserve_margin",
    available=true,
    target_year=2030,
    capacity_reserve_fraction=0.1,
)

@testset "Unserved demand in requirements" begin
    m = _tiered_test_model()
    _attach_requirement!(m, _reserve_margin(), RequirementCapacityReserveMargin)
    @test _build_status(m) == BUILT
    @test _unserved_coefficients(
        m,
        CapacityReserveMarginConstraint,
        PSIP.CapacityReserveMargin,
        "reserve_margin",
    ) == Dict("demand__tier1" => 1.0, "demand__tier2" => 1.0, "demand__tier3" => 0.0)

    m = _unserved_test_model(; value_of_lost_load=1000.0)
    _attach_requirement!(m, _reserve_margin(), RequirementCapacityReserveMargin)
    @test _build_status(m) == BUILT
    @test _unserved_coefficients(
        m,
        CapacityReserveMarginConstraint,
        PSIP.CapacityReserveMargin,
        "reserve_margin",
    ) == Dict("demand__tier1" => 0.0)

    m = _tiered_test_model(;
        feasibility_days=[
            collect(DateTime(2030, 7, 15, 0):Hour(1):DateTime(2030, 7, 15, 23)),
        ],
    )
    _attach_requirement!(m, _reserve_margin(), RequirementCapacityReserveMargin)
    @test _build_status(m) == BUILT
    container = PSIN.get_optimization_container(m)
    constraint = PSIN.get_constraint(
        container,
        CapacityReserveMarginConstraint(),
        PSIP.CapacityReserveMargin,
    )[
        "reserve_margin",
        first(PSIN.get_feasibility_time_steps(IOM.get_time_mapping(container))),
    ]
    @test JuMP.normalized_rhs(constraint) ≈ 1.1 * 100.0
    @test isempty(
        filter(
            v -> occursin("UnservedDemandVariable", JuMP.name(v)),
            collect(keys(JuMP.constraint_object(constraint).func.terms)),
        ),
    )

    m = _tiered_test_model()
    _attach_requirement!(
        m,
        PSIP.HourlyMatching(; name="hourly_matching", available=true),
        RequirementHourlyMatching,
    )
    @test _build_status(m) == BUILT
    @test all(
        ==(1.0),
        values(
            _unserved_coefficients(
                m,
                HourlyMatchingConstraint,
                PSIP.HourlyMatching,
                "hourly_matching",
            ),
        ),
    )
end

# 100 MW flexible demand at 50%, 100% in hour 18 and (by default) 80% in hour 19, with up
# to 80 MW of gas; a small shift cost avoids gainless shifts
function _flexible_test_model(;
    gas_max=80.0,
    hour_19=0.8,
    shift_cost=LinearCurve(0.01),
    kwargs...,
)
    shape = [h == 18 ? 1.0 : h == 19 ? hour_19 : 0.5 for h in 0:23]
    demand = _demand(
        "demand";
        conformity=PSY.LoadConformity.NON_CONFORMING,
        peak_demand_mw=100.0,
        value_of_lost_load=10_000.0,
        flexible_fraction=0.2,
        shift_cost=shift_cost,
        kwargs...,
    )
    return _demand_test_model(
        [(demand, shape, nothing)];
        formulation=FlexibleDemandDispatch,
        gas_max=gas_max,
    )
end

function _flexible_values(m, variable_type, name="demand")
    variable = PSIN.get_variable(
        PSIN.get_optimization_container(m),
        variable_type(),
        DEMAND_TYPE,
        "FlexibleDemandDispatch",
    )
    return [JuMP.value(variable[name, h + 1]) for h in 0:23]
end

function _solved_flexible(m)
    @test _build_status(m) == BUILT
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    return m
end

@testset "Flexible demand without a window is its baseline" begin
    m = _solved_flexible(_flexible_test_model())
    @test _flexible_values(m, UnservedDemandVariable, "demand__tier1")[19] ≈ 20.0
    @test all(≈(0.0; atol=1e-6), _flexible_values(m, DemandDeferredVariable))
    @test all(≈(0.0; atol=1e-6), _flexible_values(m, DemandRecoveredVariable))
end

@testset "Flexible demand is delayed within its window" begin
    m = _solved_flexible(_flexible_test_model(; max_demand_delay=1.0))
    @test _flexible_values(m, UnservedDemandVariable, "demand__tier1")[19] ≈ 4.0
    m = _solved_flexible(_flexible_test_model(; max_demand_delay=2.0))
    unserved = _flexible_values(m, UnservedDemandVariable, "demand__tier1")
    deferred = _flexible_values(m, DemandDeferredVariable)
    recovered = _flexible_values(m, DemandRecoveredVariable)
    @test all(≈(0.0; atol=1e-6), unserved)
    @test deferred[19] ≈ 20.0
    @test recovered[21] ≈ 20.0
    @test sum(deferred) ≈ 20.0
    @test sum(recovered) ≈ 20.0
end

@testset "Flexible demand is advanced within its window" begin
    m = _solved_flexible(_flexible_test_model(; max_demand_advance=2.0))
    unserved = _flexible_values(m, UnservedDemandVariable, "demand__tier1")
    deferred = _flexible_values(m, DemandDeferredVariable)
    recovered = _flexible_values(m, DemandRecoveredVariable)
    backlog = _flexible_values(m, DemandBacklogVariable)
    @test all(≈(0.0; atol=1e-6), unserved)
    @test deferred[19] ≈ 20.0
    @test recovered[17] + recovered[18] ≈ 20.0
    @test backlog[18] ≈ -20.0
    @test all(≈(0.0; atol=1e-6), recovered[19:24])
end

@testset "Shifting losses increase consumption" begin
    m = _solved_flexible(
        _flexible_test_model(; hour_19=0.5, max_demand_delay=2.0, shift_efficiency=0.8),
    )
    deferred = _flexible_values(m, DemandDeferredVariable)
    recovered = _flexible_values(m, DemandRecoveredVariable)
    @test sum(deferred) ≈ 20.0
    # 20 MWh deferred take 25 MWh to serve, and the backlog closes over the day
    @test sum(recovered) ≈ 25.0
    @test sum(deferred .- 0.8 .* recovered) ≈ 0.0 atol = 1e-6
end

@testset "Flexible demand constraints and costs" begin
    m = _flexible_test_model(;
        max_demand_delay=2.0,
        shift_cost=LinearCurve(5.0),
        max_demand_curtailment=0.1,
        curtailment_cost=LinearCurve(500.0),
    )
    @test _build_status(m) == BUILT
    container = PSIN.get_optimization_container(m)
    variable(type) =
        PSIN.get_variable(container, type(), DEMAND_TYPE, "FlexibleDemandDispatch")
    deferred = variable(DemandDeferredVariable)
    recovered = variable(DemandRecoveredVariable)
    unserved = variable(UnservedDemandVariable)

    objective = JuMP.objective_function(PSIN.get_jump_model(container))
    @test JuMP.coefficient(objective, deferred["demand", 19]) / 5.0 ≈
          JuMP.coefficient(objective, unserved["demand__tier2", 19]) / 10_000.0
    @test JuMP.coefficient(objective, recovered["demand", 19]) == 0.0

    limit = JuMP.constraint_object(
        PSIN.get_constraint(
            container,
            DemandDeferralLimitConstraint(),
            DEMAND_TYPE,
            "FlexibleDemandDispatch",
        )[
            "demand",
            19,
        ],
    )
    @test JuMP.coefficient(limit.func, deferred["demand", 19]) == 1.0
    @test JuMP.coefficient(limit.func, unserved["demand__tier1", 19]) == 1.0
    @test JuMP.coefficient(limit.func, unserved["demand__tier2", 19]) == 1.0
    @test limit.set.upper ≈ 100.0

    @test JuMP.upper_bound(deferred["demand", 1]) ≈ 10.0
    @test JuMP.upper_bound(recovered["demand", 1]) ≈ 20.0
end

@testset "Flexible demand in requirements" begin
    function coefficient(m, constraint_type, requirement_type, name, variable_type)
        container = PSIN.get_optimization_container(m)
        constraint =
            PSIN.get_constraint(container, constraint_type(), requirement_type)[name, 1]
        variable = PSIN.get_variable(
            container,
            variable_type(),
            DEMAND_TYPE,
            "FlexibleDemandDispatch",
        )
        return JuMP.coefficient(
            JuMP.constraint_object(constraint).func,
            variable["demand", 1],
        )
    end

    m = _flexible_test_model(; max_demand_delay=2.0)
    _attach_requirement!(m, _reserve_margin(), RequirementCapacityReserveMargin)
    @test _build_status(m) == BUILT
    args = (CapacityReserveMarginConstraint, PSIP.CapacityReserveMargin, "reserve_margin")
    @test coefficient(m, args..., DemandDeferredVariable) == 1.0
    @test coefficient(m, args..., DemandRecoveredVariable) == -1.0

    m = _flexible_test_model(; max_demand_delay=2.0)
    _attach_requirement!(
        m,
        PSIP.HourlyMatching(; name="hourly_matching", available=true),
        RequirementHourlyMatching,
    )
    @test _build_status(m) == BUILT
    args = (HourlyMatchingConstraint, PSIP.HourlyMatching, "hourly_matching")
    @test coefficient(m, args..., DemandDeferredVariable) == 1.0
    @test coefficient(m, args..., DemandRecoveredVariable) == -1.0
end

@testset "Flexible demand checks" begin
    flexible(; kwargs...) = _demand("demand"; flexible_fraction=0.2, kwargs...)
    @test_throws r"not supported" PSIN.check_flexible_demand(
        flexible(;
            max_demand_delay=2.0,
            shift_cost=PiecewiseIncrementalCurve(0.0, [0.0, 1.0], [5.0]),
        ),
    )
    @test_logs (:warn, r"none of its demand can be shifted") PSIN.check_flexible_demand(
        flexible(),
    )
    @test_logs PSIN.check_flexible_demand(flexible(; max_demand_advance=1.0))

    m = _flexible_test_model()
    @test _build_status(m) == BUILT
    time_mapping = IOM.get_time_mapping(PSIN.get_optimization_container(m))
    @test PSIN._shift_window(time_mapping, 1, 0.0) == 0
    @test PSIN._shift_window(time_mapping, 1, 2.5) == 2
    @test PSIN._shift_window(time_mapping, 1, 0.5) == 0
    @test PSIN._shift_window(time_mapping, 1, 100.0) == 23
end
