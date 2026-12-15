const HYDRO_PERIODS = [
    (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
    (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
]
const HYDRO_ROR_TYPE = PSIP.HydroTechnology{PSY.HydroDispatch}
const HYDRO_CAP_FACTOR = collect(range(0.4, 0.9; length=24))
const HYDRO_FORCED_OUTAGE = 0.05
const HYDRO_EXISTING_MW = 40.0
const HYDRO_FIXED_COST = 10.0
const HYDRO_VARIABLE_COST = 5.0

function _hydro_financials()
    return PSIP.TechnologyFinancialData(;
        capital_recovery_period=30,
        technology_base_year=2025,
        debt_fraction=0.6,
        debt_rate=0.04,
        return_on_equity=0.10,
        tax_rate=0.21,
        discount_rate=0.07,
        inflation_rate=0.05,
        interest_rate=0.04,
    )
end

function _hydro_technology(::Type{HYDRO_ROR_TYPE}, zone, capital_costs)
    return HYDRO_ROR_TYPE(;
        name="hydro",
        power_systems_type="HydroDispatch",
        region=[zone],
        capital_costs=capital_costs,
        operation_costs=PSY.HydroGenerationCost(;
            variable_operation_cost=PSY.CostCurve(PSY.LinearCurve(HYDRO_VARIABLE_COST)),
            fixed=HYDRO_FIXED_COST,
        ),
        capacity_limits=(min=0.0, max=500.0),
        outage_factor=(planned=0.0, forced=HYDRO_FORCED_OUTAGE),
        financial_data=_hydro_financials(),
    )
end

function _hydro_portfolio(
    technology_type;
    capital_costs=PSIP.CapitalCost(PSY.LinearCurve(2000.0 * 1000.0), 0.0),
    existing=false,
    requirements=PSIP.Requirement[],
    feasibility=false,
)
    days = [
        collect(DateTime(2030, 1, 1):Hour(1):DateTime(2030, 1, 1, 23)),
        collect(DateTime(2035, 1, 1):Hour(1):DateTime(2035, 1, 1, 23)),
    ]
    feasibility_days = Vector{DateTime}[]
    feasibility && push!(
        feasibility_days,
        collect(DateTime(2030, 7, 1):Hour(1):DateTime(2030, 7, 1, 23)),
    )
    zone = test_zone("Zone_1")
    hydro = _hydro_technology(technology_type, zone, capital_costs)
    demand = PSIP.ProjectedDemand{PSY.PowerLoad}(;
        name="demand",
        available=true,
        power_systems_type="PowerLoad",
        region=[zone],
        peak_demand_mw=120.0,
        conformity=PSY.LoadConformity.NON_CONFORMING,
        financial_data=_hydro_financials(),
    )
    p = PSIP.Portfolio()
    PSIP.set_name!(p, "hydro_test")
    PSIP.add_topology!(p, zone)
    PSIP.add_technology!(p, hydro)
    PSIP.add_technology!(p, demand)
    profiles = (fill(100.0 / 120.0, 24), fill(1.0, 24), fill(100.0 / 120.0, 24))
    for (rep_day, (day, demand_profile)) in
        enumerate(zip([days; feasibility_days], profiles))
        features = Dict("year" => string(Dates.year(first(day))), "rep_day" => rep_day)
        PSIP.add_time_series!(
            p,
            hydro,
            SingleTimeSeries(;
                name="ops_variable_cap_factor",
                data=TimeArray(day, HYDRO_CAP_FACTOR),
            );
            features=features,
        )
        PSIP.add_time_series!(
            p,
            demand,
            SingleTimeSeries(; name="ops_demand", data=TimeArray(day, demand_profile));
            features=features,
        )
    end
    if existing
        sys = PSIP.get_base_system(p)
        bus = PSY.ACBus(nothing)
        PSY.set_bustype!(bus, PSY.ACBusTypes.REF)
        PSY.add_component!(sys, bus)
        unit = PSY.HydroDispatch(nothing)
        PSY.set_name!(unit, "hydro1")
        PSY.set_bus!(unit, bus)
        PSY.add_component!(sys, unit)
        PSY.set_active_power_limits!(unit, (min=0.0u"MW", max=HYDRO_EXISTING_MW * u"MW"))
        PSIP.add_supplemental_attribute!(
            p,
            hydro,
            PSIP.ExistingDevices(; existing_devices=["hydro1"]),
        )
    end
    for requirement in requirements
        PSIP.add_requirement!(p, requirement)
    end
    if !isempty(requirements)
        PSIP.set_requirements!(hydro, requirements)
        PSIP.set_requirements!(demand, requirements)
    end
    return p, days, feasibility_days
end

function _hydro_model(
    technology_type=HYDRO_ROR_TYPE;
    operation_formulation=BasicDispatch,
    requirement_models=[],
    build_status=IOM.ModelBuildStatus.BUILT,
    kwargs...,
)
    p, days, feasibility_days = _hydro_portfolio(technology_type; kwargs...)
    template = InvestmentModelTemplate(
        DiscountedCashFlow(Year(2025), HYDRO_PERIODS),
        OperationalRepresentativeDays(days, [365, 365]),
        RepresentativePeriods(feasibility_days),
        TransportModel(SingleRegionBalanceModel),
    )
    set_technology_model!(
        template,
        ["demand"],
        PSIP.ProjectedDemand{PSY.PowerLoad},
        StaticLoadInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    set_technology_model!(
        template,
        ["hydro"],
        technology_type,
        ContinuousInvestment,
        operation_formulation,
        BasicDispatchFeasibility,
    )
    for (names, requirement_type, formulation) in requirement_models
        set_requirement_model!(template, names, requirement_type, formulation)
    end
    m = DecisionModel{SingleInstanceSolve}(
        template,
        p;
        optimizer=HiGHS.Optimizer,
        system_to_file=false,
        store_variable_names=true,
    )
    console_level =
        build_status == IOM.ModelBuildStatus.FAILED ? Logging.AboveMaxLevel : Logging.Error
    @test build!(m; output_dir=mktempdir(; cleanup=true), console_level=console_level) ==
          build_status
    return m
end

function _hydro_reserve_margin()
    return PSIP.CapacityReserveMargin(;
        name="reserve_margin",
        available=true,
        target_year=2030,
        capacity_reserve_fraction=0.0,
    )
end

@testset "Run-of-river hydro dispatch limit" begin
    m = _hydro_model(; existing=true)
    container = PSIN.get_optimization_container(m)
    time_mapping = IOM.get_time_mapping(container)
    build = PSIN.get_variable(
        container,
        BuildCapacity(),
        HYDRO_ROR_TYPE,
        "ContinuousInvestment",
    )
    dispatch =
        PSIN.get_variable(container, ActivePowerVariable(), HYDRO_ROR_TYPE, "BasicDispatch")
    limit = PSIN.get_constraint(
        container,
        PSIN.ActivePowerLimitsConstraint(),
        HYDRO_ROR_TYPE,
        "BasicDispatch",
    )
    cumulative = PSIN.get_expression(
        container,
        CumulativeCapacity(),
        HYDRO_ROR_TYPE,
        "ContinuousInvestment",
    )
    availability = 1.0 - HYDRO_FORCED_OUTAGE
    @test PSIN.get_availability(
        PSIP.get_technology(HYDRO_ROR_TYPE, PSIN.get_portfolio(m), "hydro"),
    ) ≈ availability
    for t in 1:24
        @test JuMP.normalized_coefficient(limit["hydro", t], dispatch["hydro", t]) == 1.0
        @test JuMP.normalized_coefficient(limit["hydro", t], build["hydro", 1]) ≈
              -availability * HYDRO_CAP_FACTOR[t]
        @test JuMP.normalized_coefficient(limit["hydro", t], build["hydro", 2]) == 0.0
        @test JuMP.normalized_rhs(limit["hydro", t]) ≈
              availability * HYDRO_CAP_FACTOR[t] * HYDRO_EXISTING_MW
    end
    for t in 25:48
        for period in 1:2
            @test JuMP.normalized_coefficient(limit["hydro", t], build["hydro", period]) ≈
                  -availability * HYDRO_CAP_FACTOR[t - 24]
        end
    end
    @test JuMP.constant(cumulative["hydro", 1]) == HYDRO_EXISTING_MW
    @test JuMP.coefficient(cumulative["hydro", 2], build["hydro", 1]) == 1.0
    @test JuMP.coefficient(cumulative["hydro", 2], build["hydro", 2]) == 1.0
    @test JuMP.constant(cumulative["hydro", 2]) == HYDRO_EXISTING_MW

    balance = PSIN.get_expression(container, EnergyBalance(), PSIP.Portfolio)
    for t in PSIN.get_time_steps(time_mapping)
        @test JuMP.coefficient(balance[PSIN.SINGLE_REGION, t], dispatch["hydro", t]) == 1.0
    end
end

@testset "Run-of-river hydro without spill" begin
    m = _hydro_model(; operation_formulation=FixedOutput, existing=true)
    container = PSIN.get_optimization_container(m)
    build = PSIN.get_variable(
        container,
        BuildCapacity(),
        HYDRO_ROR_TYPE,
        "ContinuousInvestment",
    )
    dispatch =
        PSIN.get_variable(container, ActivePowerVariable(), HYDRO_ROR_TYPE, "FixedOutput")
    fixed = PSIN.get_constraint(
        container,
        PSIN.ActivePowerLimitsConstraint(),
        HYDRO_ROR_TYPE,
        "FixedOutput",
    )
    availability = 1.0 - HYDRO_FORCED_OUTAGE
    for t in 1:24
        @test JuMP.constraint_object(fixed["hydro", t]).set isa MathOptInterface.EqualTo
        @test JuMP.normalized_coefficient(fixed["hydro", t], dispatch["hydro", t]) == 1.0
        @test JuMP.normalized_coefficient(fixed["hydro", t], build["hydro", 1]) ≈
              -availability * HYDRO_CAP_FACTOR[t]
        @test JuMP.normalized_rhs(fixed["hydro", t]) ≈
              availability * HYDRO_CAP_FACTOR[t] * HYDRO_EXISTING_MW
    end
end

@testset "Run-of-river hydro with a feasibility day" begin
    m = _hydro_model(; feasibility=true)
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

@testset "Run-of-river hydro costs" begin
    m = _hydro_model(; existing=true)
    container = PSIN.get_optimization_container(m)
    objective = JuMP.objective_function(PSIN.get_jump_model(container))
    build = PSIN.get_variable(
        container,
        BuildCapacity(),
        HYDRO_ROR_TYPE,
        "ContinuousInvestment",
    )
    dispatch =
        PSIN.get_variable(container, ActivePowerVariable(), HYDRO_ROR_TYPE, "BasicDispatch")
    for (expression_type, meta) in (
        (PSIN.CapitalCostExpression, "ContinuousInvestment"),
        (FixedOperationModelCost, "ContinuousInvestment"),
        (VariableOMCost, "BasicDispatch"),
    )
        @test haskey(
            IOM.get_expressions(container),
            IOM.ExpressionKey(expression_type, HYDRO_ROR_TYPE, meta),
        )
    end
    @test JuMP.coefficient(objective, build["hydro", 1]) > 0.0
    @test JuMP.coefficient(objective, dispatch["hydro", 1]) > 0.0
    @test JuMP.constant(objective) > 0.0
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

@testset "Run-of-river hydro in requirements" begin
    reserve = _hydro_reserve_margin()
    share = PSIP.EnergyShareRequirements(;
        name="hydro_share",
        available=true,
        target_year=2030,
        generation_fraction_requirement=0.5,
    )
    minimum_capacity = PSIP.MinimumCapacityRequirements(;
        name="minimum_capacity",
        available=true,
        target_year=2030,
        min_capacity_mw=450.0,
    )
    maximum_capacity = PSIP.MaximumCapacityRequirements(;
        name="maximum_capacity",
        available=true,
        target_year=2030,
        max_capacity_mw=480.0,
    )
    hourly = PSIP.HourlyMatching(; name="hourly_matching", available=true)

    m = _hydro_model(;
        existing=true,
        requirements=[reserve, share, minimum_capacity, maximum_capacity, hourly],
        requirement_models=[
            (
                ["reserve_margin"],
                PSIP.CapacityReserveMargin,
                RequirementCapacityReserveMargin,
            ),
            (["hydro_share"], PSIP.EnergyShareRequirements, RequirementEnergyShare),
            (
                ["minimum_capacity"],
                PSIP.MinimumCapacityRequirements,
                RequirementMinimumCapacity,
            ),
            (
                ["maximum_capacity"],
                PSIP.MaximumCapacityRequirements,
                RequirementMaximumCapacity,
            ),
            (["hourly_matching"], PSIP.HourlyMatching, RequirementHourlyMatching),
        ],
    )
    container = PSIN.get_optimization_container(m)
    build = PSIN.get_variable(
        container,
        BuildCapacity(),
        HYDRO_ROR_TYPE,
        "ContinuousInvestment",
    )
    dispatch =
        PSIN.get_variable(container, ActivePowerVariable(), HYDRO_ROR_TYPE, "BasicDispatch")

    margin = PSIN.get_constraint(
        container,
        CapacityReserveMarginConstraint(),
        PSIP.CapacityReserveMargin,
    )
    for t in 1:24
        func = JuMP.constraint_object(margin["reserve_margin", t]).func
        @test JuMP.coefficient(func, build["hydro", 1]) ≈ HYDRO_CAP_FACTOR[t]
    end

    generation = PSIN.get_expression(
        container,
        WeightedEnergyShareGeneration(),
        PSIP.EnergyShareRequirements,
    )
    weighted = PSIN.get_expression(
        container,
        WeightedEnergyGeneration(),
        HYDRO_ROR_TYPE,
        "BasicDispatch",
    )
    @test JuMP.coefficient(generation["hydro_share", 1], dispatch["hydro", 1]) ≈
          JuMP.coefficient(weighted["hydro", 1], dispatch["hydro", 1])
    @test JuMP.coefficient(generation["hydro_share", 1], dispatch["hydro", 1]) > 0.0

    for (requirement_type, name) in (
        (PSIP.MinimumCapacityRequirements, "minimum_capacity"),
        (PSIP.MaximumCapacityRequirements, "maximum_capacity"),
    )
        capacity_constraint = PSIN.get_constraint(
            container,
            CapacityRequirementConstraint(),
            requirement_type,
        )
        func = JuMP.constraint_object(capacity_constraint[name, 1]).func
        @test JuMP.coefficient(func, build["hydro", 1]) == 1.0
    end

    matching =
        PSIN.get_constraint(container, HourlyMatchingConstraint(), PSIP.HourlyMatching)
    for t in 1:24
        func = JuMP.constraint_object(matching["hourly_matching", t]).func
        @test JuMP.coefficient(func, dispatch["hydro", t]) == 1.0
    end

    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    cumulative = PSIN.get_expression(
        container,
        CumulativeCapacity(),
        HYDRO_ROR_TYPE,
        "ContinuousInvestment",
    )
    @test 450.0 - 1e-6 <= JuMP.value(cumulative["hydro", 1]) <= 480.0 + 1e-6
end

@testset "Run-of-river hydro supported formulations" begin
    @test_throws ArgumentError TechnologyModel(
        HYDRO_ROR_TYPE,
        IntegerInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    @test_throws r"Supported operation formulations: ReservoirDispatch" TechnologyModel(
        PSIP.HydroTechnology{PSY.HydroTurbine},
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    @test TechnologyModel(
        HYDRO_ROR_TYPE,
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    ) isa TechnologyModel

    capital_costs = PSIP.StorageCapitalCost(
        PSY.LinearCurve(0.0),
        PSY.LinearCurve(1e6),
        PSY.LinearCurve(1e4),
        0.0,
    )
    m = _hydro_model(;
        capital_costs=capital_costs,
        build_status=IOM.ModelBuildStatus.FAILED,
    )
    hydro = PSIP.get_technology(HYDRO_ROR_TYPE, PSIN.get_portfolio(m), "hydro")
    @test_throws r"run-of-river and needs a CapitalCost" PSIN.check_run_of_river(hydro)
end

@testset "Hydro in more than one region" begin
    p, _, _ = _hydro_portfolio(HYDRO_ROR_TYPE)
    hydro = PSIP.get_technology(HYDRO_ROR_TYPE, p, "hydro")
    PSIP.set_region!(hydro, [test_zone("Zone_1"), test_zone("Zone_2")])
    @test_throws IS.DataFormatError PSIN.check_multi_region_technology(hydro, 0.0)
    @test_throws r"hydro is located in more than one region" PSIN.check_multi_region_technology(
        hydro,
        0.0,
    )
end

const PUMPED_TYPE = PSIP.HydroTechnology{PSY.HydroPumpTurbine}
const PUMPED_EXISTING_MW = 30.0
const PUMPED_RATIO = 0.8
const PUMPED_EFFICIENCY = 0.85
const PUMPED_DURATION_HOURS = (min=4.0, max=8.0)
const PUMPED_LEVELS = (min=0.1, max=0.9)
const PUMPED_META = "CyclicalStorageDispatch"

function _pumped_portfolio(;
    capital_costs=PSIP.CapitalCost(PSY.LinearCurve(1000.0 * 1000.0), 0.0),
    existing=false,
    requirements=PSIP.Requirement[],
    capacity_limits=(min=0.0, max=500.0),
    durations=PUMPED_DURATION_HOURS,
)
    days = [
        collect(DateTime(2030, 1, 1):Hour(1):DateTime(2030, 1, 1, 23)),
        collect(DateTime(2035, 1, 1):Hour(1):DateTime(2035, 1, 1, 23)),
    ]
    zone = test_zone("Zone_1")
    pumped = PUMPED_TYPE(;
        name="pumped",
        power_systems_type="HydroPumpTurbine",
        region=[zone],
        capital_costs=capital_costs,
        operation_costs=PSY.HydroGenerationCost(;
            variable_operation_cost=PSY.CostCurve(PSY.LinearCurve(HYDRO_VARIABLE_COST)),
            fixed=HYDRO_FIXED_COST,
        ),
        capacity_limits=capacity_limits,
        outage_factor=(planned=0.0, forced=HYDRO_FORCED_OUTAGE),
        reservoir_duration_limits=(min=60.0 * durations.min, max=60.0 * durations.max),
        reservoir_level_limits=PUMPED_LEVELS,
        pump_capacity_ratio=PUMPED_RATIO,
        pump_efficiency=PUMPED_EFFICIENCY,
        financial_data=_hydro_financials(),
    )
    thermal(name, cost, limit) = PSIP.SupplyTechnology{PSY.ThermalStandard}(;
        name=name,
        available=true,
        region=[zone],
        power_systems_type="ThermalStandard",
        prime_mover_type=PSY.PrimeMovers.ST,
        fuel=[PSY.ThermalFuels.COAL],
        capital_costs=PSIP.CapitalCost(PSY.LinearCurve(1000.0), 0.0),
        operation_costs=PSY.ThermalGenerationCost(;
            variable_operation_cost=PSY.CostCurve(PSY.LinearCurve(cost)),
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
        capacity_limits=(min=0.0, max=limit),
        financial_data=_hydro_financials(),
    )
    demand = PSIP.ProjectedDemand{PSY.PowerLoad}(;
        name="demand",
        available=true,
        power_systems_type="PowerLoad",
        region=[zone],
        peak_demand_mw=100.0,
        conformity=PSY.LoadConformity.NON_CONFORMING,
        financial_data=_hydro_financials(),
    )
    p = PSIP.Portfolio()
    PSIP.set_name!(p, "pumped_test")
    PSIP.add_topology!(p, zone)
    for technology in
        (pumped, thermal("cheap", 10.0, 60.0), thermal("peaker", 100.0, 100.0), demand)
        PSIP.add_technology!(p, technology)
    end
    for (rep_day, day) in enumerate(days)
        features = Dict("year" => string(Dates.year(first(day))), "rep_day" => rep_day)
        PSIP.add_time_series!(
            p,
            demand,
            SingleTimeSeries(;
                name="ops_demand",
                data=TimeArray(day, [fill(0.4, 12); fill(1.0, 12)]),
            );
            features=features,
        )
    end
    if existing
        sys = PSIP.get_base_system(p)
        bus = PSY.ACBus(nothing)
        PSY.set_bustype!(bus, PSY.ACBusTypes.REF)
        PSY.add_component!(sys, bus)
        unit = PSY.HydroPumpTurbine(nothing)
        PSY.set_name!(unit, "pumped1")
        PSY.set_bus!(unit, bus)
        PSY.add_component!(sys, unit)
        PSY.set_active_power_limits!(unit, (min=0.0u"MW", max=PUMPED_EXISTING_MW * u"MW"))
        PSIP.add_supplemental_attribute!(
            p,
            pumped,
            PSIP.ExistingDevices(; existing_devices=["pumped1"]),
        )
    end
    for requirement in requirements
        PSIP.add_requirement!(p, requirement)
    end
    if !isempty(requirements)
        PSIP.set_requirements!(pumped, requirements)
        PSIP.set_requirements!(demand, requirements)
    end
    return p, days
end

function _pumped_model(;
    requirement_models=[],
    build_status=IOM.ModelBuildStatus.BUILT,
    operation_formulation=CyclicalStorageDispatch,
    period_sequences=Vector{Int}[],
    kwargs...,
)
    p, days = _pumped_portfolio(; kwargs...)
    template = InvestmentModelTemplate(
        DiscountedCashFlow(Year(2025), HYDRO_PERIODS),
        OperationalRepresentativeDays(days, [365, 365]; period_sequences=period_sequences),
        RepresentativePeriods(Vector{Vector{DateTime}}()),
        TransportModel(SingleRegionBalanceModel),
    )
    set_technology_model!(
        template,
        ["demand"],
        PSIP.ProjectedDemand{PSY.PowerLoad},
        StaticLoadInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    for (name, cost) in (("cheap", 10.0), ("peaker", 100.0))
        set_technology_model!(
            template,
            [name],
            PSIP.SupplyTechnology{PSY.ThermalStandard},
            ContinuousInvestment,
            BasicDispatch,
            BasicDispatchFeasibility,
        )
    end
    set_technology_model!(
        template,
        ["pumped"],
        PUMPED_TYPE,
        ContinuousInvestment,
        operation_formulation,
        BasicDispatchFeasibility,
    )
    for (names, requirement_type, formulation) in requirement_models
        set_requirement_model!(template, names, requirement_type, formulation)
    end
    m = DecisionModel{SingleInstanceSolve}(
        template,
        p;
        optimizer=HiGHS.Optimizer,
        system_to_file=false,
        store_variable_names=true,
    )
    @test build!(m; output_dir=mktempdir(; cleanup=true)) == build_status
    return m
end

function _pumped_objects(m, meta=PUMPED_META)
    container = PSIN.get_optimization_container(m)
    variable(variable_type, meta) =
        PSIN.get_variable(container, variable_type, PUMPED_TYPE, meta)
    return (
        container=container,
        build_power=variable(BuildPowerCapacity(), "ContinuousInvestment"),
        build_energy=variable(BuildEnergyCapacity(), "ContinuousInvestment"),
        pump=variable(ActiveInPowerVariable(), meta),
        turbine=variable(ActiveOutPowerVariable(), meta),
        reservoir=variable(StateOfChargeVariable(), meta),
    )
end

function _pumped_constraint(container, constraint_type, meta)
    return PSIN.get_constraint(container, constraint_type(), PUMPED_TYPE, meta)
end

@testset "Pumped hydro limits and reservoir balance" begin
    m = _pumped_model(; existing=true)
    o = _pumped_objects(m)
    availability = 1.0 - HYDRO_FORCED_OUTAGE
    existing_energy = PUMPED_EXISTING_MW * PUMPED_DURATION_HOURS.min

    turbine_limit = _pumped_constraint(
        o.container,
        PSIN.OutputActivePowerVariableLimitsConstraint,
        PUMPED_META,
    )
    pump_limit = _pumped_constraint(
        o.container,
        PSIN.InputActivePowerVariableLimitsConstraint,
        PUMPED_META,
    )
    balance = _pumped_constraint(o.container, PSIN.EnergyBalanceConstraint, PUMPED_META)
    level_ub = _pumped_constraint(
        o.container,
        PSIN.StateOfChargeLimitsConstraint,
        "$(PUMPED_META)_ub",
    )
    level_lb = _pumped_constraint(
        o.container,
        PSIN.StateOfChargeLimitsConstraint,
        "$(PUMPED_META)_lb",
    )
    for t in 1:48
        period = t <= 24 ? 1 : 2
        @test JuMP.normalized_coefficient(
            turbine_limit["pumped", t],
            o.turbine["pumped", t],
        ) == 1.0
        @test JuMP.normalized_coefficient(
            turbine_limit["pumped", t],
            o.build_power["pumped", period],
        ) ≈ -availability
        @test JuMP.normalized_rhs(turbine_limit["pumped", t]) ≈
              availability * PUMPED_EXISTING_MW
        @test JuMP.normalized_coefficient(pump_limit["pumped", t], o.pump["pumped", t]) ==
              1.0
        @test JuMP.normalized_coefficient(
            pump_limit["pumped", t],
            o.build_power["pumped", period],
        ) ≈ -availability * PUMPED_RATIO
        @test JuMP.normalized_rhs(pump_limit["pumped", t]) ≈
              availability * PUMPED_RATIO * PUMPED_EXISTING_MW

        previous = t in (1, 25) ? t + 23 : t - 1
        @test JuMP.normalized_coefficient(balance["pumped", t], o.reservoir["pumped", t]) ==
              1.0
        @test JuMP.normalized_coefficient(
            balance["pumped", t],
            o.reservoir["pumped", previous],
        ) == -1.0
        @test JuMP.normalized_coefficient(balance["pumped", t], o.pump["pumped", t]) ≈
              -PUMPED_EFFICIENCY
        @test JuMP.normalized_coefficient(balance["pumped", t], o.turbine["pumped", t]) ==
              1.0
        @test JuMP.normalized_rhs(balance["pumped", t]) == 0.0

        for (limit, fraction) in
            ((level_ub, PUMPED_LEVELS.max), (level_lb, PUMPED_LEVELS.min))
            func = JuMP.constraint_object(limit["pumped", t]).func
            @test JuMP.coefficient(func, o.reservoir["pumped", t]) == 1.0
            @test JuMP.coefficient(func, o.build_energy["pumped", period]) ≈ -fraction
            @test JuMP.normalized_rhs(limit["pumped", t]) ≈ fraction * existing_energy
        end
    end

    duration_lb = _pumped_constraint(
        o.container,
        PSIN.StorageDurationLowerBoundConstraint,
        "ContinuousInvestment",
    )
    duration_ub = _pumped_constraint(
        o.container,
        PSIN.StorageDurationUpperBoundConstraint,
        "ContinuousInvestment",
    )
    for period in 1:2,
        (constraint, hours) in
        ((duration_lb, PUMPED_DURATION_HOURS.min), (duration_ub, PUMPED_DURATION_HOURS.max))

        func = JuMP.constraint_object(constraint["pumped", period]).func
        for built in 1:2
            @test JuMP.coefficient(func, o.build_energy["pumped", built]) ==
                  (built <= period ? 1.0 : 0.0)
            @test JuMP.coefficient(func, o.build_power["pumped", built]) ≈
                  (built <= period ? -hours : 0.0)
        end
    end

    cumulative_power = PSIN.get_expression(
        o.container,
        CumulativePowerCapacity(),
        PUMPED_TYPE,
        "ContinuousInvestment",
    )
    cumulative_energy = PSIN.get_expression(
        o.container,
        CumulativeEnergyCapacity(),
        PUMPED_TYPE,
        "ContinuousInvestment",
    )
    @test JuMP.constant(cumulative_power["pumped", 2]) == PUMPED_EXISTING_MW
    @test JuMP.constant(cumulative_energy["pumped", 2]) ≈ existing_energy
    @test JuMP.coefficient(cumulative_energy["pumped", 2], o.build_energy["pumped", 1]) ==
          1.0

    energy_balance = PSIN.get_expression(o.container, EnergyBalance(), PSIP.Portfolio)
    weighted = PSIN.get_expression(
        o.container,
        WeightedEnergyGeneration(),
        PUMPED_TYPE,
        PUMPED_META,
    )
    for t in (1, 24, 48)
        @test JuMP.coefficient(
            energy_balance[PSIN.SINGLE_REGION, t],
            o.turbine["pumped", t],
        ) == 1.0
        @test JuMP.coefficient(
            energy_balance[PSIN.SINGLE_REGION, t],
            o.pump["pumped", t],
        ) == -1.0
    end
    @test JuMP.coefficient(weighted["pumped", 1], o.turbine["pumped", 3]) == 365.0
    @test JuMP.coefficient(weighted["pumped", 1], o.pump["pumped", 3]) == -365.0
end

function _pumped_build_costs(; kwargs...)
    m = _pumped_model(; kwargs...)
    o = _pumped_objects(m)
    objective = JuMP.objective_function(PSIN.get_jump_model(o.container))
    return (
        JuMP.coefficient(objective, o.build_power["pumped", 1]),
        JuMP.coefficient(objective, o.build_energy["pumped", 1]),
    )
end

@testset "Pumped hydro capital costs" begin
    cost = 1.0e6
    reference, _ =
        _pumped_build_costs(; capital_costs=PSIP.CapitalCost(PSY.LinearCurve(cost), 0.0))
    fixed_om, _ =
        _pumped_build_costs(; capital_costs=PSIP.CapitalCost(PSY.LinearCurve(0.0), 0.0))
    per_dollar = (reference - fixed_om) / cost
    @test fixed_om > 0.0
    @test per_dollar > 0.0

    plain, plain_energy =
        _pumped_build_costs(; capital_costs=PSIP.CapitalCost(PSY.LinearCurve(cost), 5000.0))
    @test plain - fixed_om ≈ per_dollar * (cost + 5000.0)
    @test plain_energy == 0.0

    storage_costs(; charge, interconnection=0.0) = PSIP.StorageCapitalCost(;
        charge_capital_cost=PSY.LinearCurve(charge),
        discharge_capital_cost=PSY.LinearCurve(cost),
        energy_capital_cost=PSY.LinearCurve(2.0e4),
        interconnection_cost=interconnection,
    )
    without_pump, energy = _pumped_build_costs(; capital_costs=storage_costs(; charge=0.0))
    @test without_pump ≈ reference
    @test energy ≈ per_dollar * 2.0e4
    with_pump, _ = _pumped_build_costs(;
        capital_costs=storage_costs(; charge=3.0e5, interconnection=1000.0),
    )
    @test with_pump - fixed_om ≈ per_dollar * (cost + PUMPED_RATIO * 3.0e5 + 1000.0)

    m = _pumped_model(; existing=true)
    o = _pumped_objects(m)
    objective = JuMP.objective_function(PSIN.get_jump_model(o.container))
    @test JuMP.coefficient(objective, o.turbine["pumped", 1]) > 0.0
    @test JuMP.coefficient(objective, o.pump["pumped", 1]) == 0.0
    @test JuMP.constant(objective) > 0.0
end

@testset "Pumped hydro in requirements" begin
    reserve = _hydro_reserve_margin()
    share = PSIP.EnergyShareRequirements(;
        name="pumped_share",
        available=true,
        target_year=2030,
        generation_fraction_requirement=0.5,
    )
    minimum_capacity = PSIP.MinimumCapacityRequirements(;
        name="minimum_capacity",
        available=true,
        target_year=2030,
        min_capacity_mw=10.0,
    )
    maximum_capacity = PSIP.MaximumCapacityRequirements(;
        name="maximum_capacity",
        available=true,
        target_year=2030,
        max_capacity_mw=480.0,
    )
    hourly = PSIP.HourlyMatching(; name="hourly_matching", available=true)
    m = _pumped_model(;
        existing=true,
        requirements=[reserve, share, minimum_capacity, maximum_capacity, hourly],
        requirement_models=[
            (
                ["reserve_margin"],
                PSIP.CapacityReserveMargin,
                RequirementCapacityReserveMargin,
            ),
            (["pumped_share"], PSIP.EnergyShareRequirements, RequirementEnergyShare),
            (
                ["minimum_capacity"],
                PSIP.MinimumCapacityRequirements,
                RequirementMinimumCapacity,
            ),
            (
                ["maximum_capacity"],
                PSIP.MaximumCapacityRequirements,
                RequirementMaximumCapacity,
            ),
            (["hourly_matching"], PSIP.HourlyMatching, RequirementHourlyMatching),
        ],
    )
    o = _pumped_objects(m)

    margin = PSIN.get_constraint(
        o.container,
        CapacityReserveMarginConstraint(),
        PSIP.CapacityReserveMargin,
    )
    matching =
        PSIN.get_constraint(o.container, HourlyMatchingConstraint(), PSIP.HourlyMatching)
    for t in 1:24
        func = JuMP.constraint_object(margin["reserve_margin", t]).func
        @test JuMP.coefficient(func, o.turbine["pumped", t]) == 1.0
        @test JuMP.coefficient(func, o.pump["pumped", t]) == -1.0
        @test JuMP.coefficient(func, o.build_power["pumped", 1]) == 0.0
        func = JuMP.constraint_object(matching["hourly_matching", t]).func
        @test JuMP.coefficient(func, o.turbine["pumped", t]) == 1.0
        @test JuMP.coefficient(func, o.pump["pumped", t]) == -1.0
    end

    generation = PSIN.get_expression(
        o.container,
        WeightedEnergyShareGeneration(),
        PSIP.EnergyShareRequirements,
    )
    demand = PSIN.get_expression(
        o.container,
        WeightedEnergyShareDemand(),
        PSIP.EnergyShareRequirements,
    )
    for t in (1, 24)
        @test JuMP.coefficient(demand["pumped_share", 1], o.pump["pumped", t]) == 365.0
        @test JuMP.coefficient(demand["pumped_share", 1], o.turbine["pumped", t]) == -365.0
        @test JuMP.coefficient(generation["pumped_share", 1], o.pump["pumped", t]) == 0.0
        @test JuMP.coefficient(generation["pumped_share", 1], o.turbine["pumped", t]) == 0.0
    end

    for (requirement_type, name) in (
        (PSIP.MinimumCapacityRequirements, "minimum_capacity"),
        (PSIP.MaximumCapacityRequirements, "maximum_capacity"),
    )
        capacity_constraint = PSIN.get_constraint(
            o.container,
            CapacityRequirementConstraint(),
            requirement_type,
        )
        func = JuMP.constraint_object(capacity_constraint[name, 1]).func
        @test JuMP.coefficient(func, o.build_power["pumped", 1]) == 1.0
        @test JuMP.coefficient(func, o.build_energy["pumped", 1]) == 0.0
    end
end

@testset "Pumped hydro arbitrage" begin
    m = _pumped_model(;
        capacity_limits=(min=50.0, max=50.0),
        durations=(min=PUMPED_DURATION_HOURS.min, max=PUMPED_DURATION_HOURS.min),
    )
    o = _pumped_objects(m)
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    value(variable, name, steps) = [JuMP.value(variable[name, t]) for t in steps]
    for day in (1:24, 25:48)
        night, peak = day[1:12], day[13:24]
        @test sum(value(o.pump, "pumped", night)) > 1.0
        @test sum(value(o.turbine, "pumped", peak)) > 1.0
        @test all(<=(1e-6), value(o.turbine, "pumped", night))
        @test all(<=(1e-6), value(o.pump, "pumped", peak))
        @test sum(PUMPED_EFFICIENCY .* value(o.pump, "pumped", day)) ≈
              sum(value(o.turbine, "pumped", day)) rtol = 1e-6
        reservoir = value(o.reservoir, "pumped", day)
        energy = 50.0 * PUMPED_DURATION_HOURS.min
        @test all(
            PUMPED_LEVELS.min * energy - 1e-6 .<=
            reservoir .<=
            PUMPED_LEVELS.max * energy + 1e-6,
        )
    end
    @test JuMP.value(o.build_energy["pumped", 1]) ≈ 50.0 * PUMPED_DURATION_HOURS.min
end

@testset "Pumped hydro supported formulations" begin
    for (investment, operation) in (
        (ContinuousInvestment, ChronologicalStorageDispatch),
        (ContinuousInvestment, BasicDispatch),
        (IntegerInvestment, CyclicalStorageDispatch),
    )
        @test_throws ArgumentError TechnologyModel(
            PUMPED_TYPE,
            investment,
            operation,
            BasicDispatchFeasibility,
        )
    end
    @test TechnologyModel(
        PUMPED_TYPE,
        ContinuousInvestment,
        CyclicalStorageDispatch,
        BasicDispatchFeasibility,
    ) isa TechnologyModel
end

const RESERVOIR_TYPE = PSIP.HydroTechnology{PSY.HydroTurbine}
const RESERVOIR_INFLOW = collect(range(0.3, 0.6; length=24))
const RESERVOIR_DURATION_HOURS = (min=6.0, max=12.0)
const RESERVOIR_LEVELS = (min=0.2, max=0.95)
const RESERVOIR_MIN_OUTFLOW = 0.1
const RESERVOIR_RAMP = (up=0.005, down=0.004)
const RESERVOIR_SPILLAGE_COST = 2.0
const RESERVOIR_META = "ReservoirDispatch"

function _reservoir_portfolio(;
    capital_costs=PSIP.CapitalCost(PSY.LinearCurve(1000.0 * 1000.0), 0.0),
    existing=false,
    requirements=PSIP.Requirement[],
    capacity_limits=(min=0.0, max=500.0),
    durations=RESERVOIR_DURATION_HOURS,
    ramp_limits=RESERVOIR_RAMP,
    pump_capacity_ratio=0.0,
    days=[
        collect(DateTime(2030, 1, 1):Hour(1):DateTime(2030, 1, 1, 23)),
        collect(DateTime(2035, 1, 1):Hour(1):DateTime(2035, 1, 1, 23)),
    ],
    inflows=fill(RESERVOIR_INFLOW, length(days)),
)
    zone = test_zone("Zone_1")
    reservoir = RESERVOIR_TYPE(;
        name="reservoir",
        power_systems_type="HydroTurbine",
        region=[zone],
        capital_costs=capital_costs,
        operation_costs=PSY.HydroGenerationCost(;
            variable_operation_cost=PSY.CostCurve(PSY.LinearCurve(HYDRO_VARIABLE_COST)),
            fixed=HYDRO_FIXED_COST,
        ),
        reservoir_costs=PSY.HydroReservoirCost(; spillage_cost=RESERVOIR_SPILLAGE_COST),
        capacity_limits=capacity_limits,
        outage_factor=(planned=0.0, forced=HYDRO_FORCED_OUTAGE),
        min_outflow_fraction=RESERVOIR_MIN_OUTFLOW,
        ramp_limits=ramp_limits,
        reservoir_duration_limits=(min=60.0 * durations.min, max=60.0 * durations.max),
        reservoir_level_limits=RESERVOIR_LEVELS,
        pump_capacity_ratio=pump_capacity_ratio,
        financial_data=_hydro_financials(),
    )
    thermal(name, cost, limit) = PSIP.SupplyTechnology{PSY.ThermalStandard}(;
        name=name,
        available=true,
        region=[zone],
        power_systems_type="ThermalStandard",
        prime_mover_type=PSY.PrimeMovers.ST,
        fuel=[PSY.ThermalFuels.COAL],
        capital_costs=PSIP.CapitalCost(PSY.LinearCurve(1000.0), 0.0),
        operation_costs=PSY.ThermalGenerationCost(;
            variable_operation_cost=PSY.CostCurve(PSY.LinearCurve(cost)),
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
        capacity_limits=(min=0.0, max=limit),
        financial_data=_hydro_financials(),
    )
    demand = PSIP.ProjectedDemand{PSY.PowerLoad}(;
        name="demand",
        available=true,
        power_systems_type="PowerLoad",
        region=[zone],
        peak_demand_mw=100.0,
        conformity=PSY.LoadConformity.NON_CONFORMING,
        financial_data=_hydro_financials(),
    )
    p = PSIP.Portfolio()
    PSIP.set_name!(p, "reservoir_test")
    PSIP.add_topology!(p, zone)
    for technology in
        (reservoir, thermal("cheap", 10.0, 60.0), thermal("peaker", 100.0, 100.0), demand)
        PSIP.add_technology!(p, technology)
    end
    for (rep_day, day) in enumerate(days)
        features = Dict("year" => string(Dates.year(first(day))), "rep_day" => rep_day)
        PSIP.add_time_series!(
            p,
            reservoir,
            SingleTimeSeries(;
                name="ops_hydro_inflow",
                data=TimeArray(day, inflows[rep_day]),
            );
            features=features,
        )
        PSIP.add_time_series!(
            p,
            demand,
            SingleTimeSeries(;
                name="ops_demand",
                data=TimeArray(day, [fill(0.4, 12); fill(1.0, 12)]),
            );
            features=features,
        )
    end
    if existing
        sys = PSIP.get_base_system(p)
        bus = PSY.ACBus(nothing)
        PSY.set_bustype!(bus, PSY.ACBusTypes.REF)
        PSY.add_component!(sys, bus)
        unit = PSY.HydroTurbine(nothing)
        PSY.set_name!(unit, "reservoir1")
        PSY.set_bus!(unit, bus)
        PSY.add_component!(sys, unit)
        PSY.set_active_power_limits!(unit, (min=0.0u"MW", max=HYDRO_EXISTING_MW * u"MW"))
        PSIP.add_supplemental_attribute!(
            p,
            reservoir,
            PSIP.ExistingDevices(; existing_devices=["reservoir1"]),
        )
    end
    for requirement in requirements
        PSIP.add_requirement!(p, requirement)
    end
    if !isempty(requirements)
        PSIP.set_requirements!(reservoir, requirements)
        PSIP.set_requirements!(demand, requirements)
    end
    return p, days
end

function _reservoir_model(;
    requirement_models=[],
    operation_formulation=ReservoirDispatch,
    weights=[365.0, 365.0],
    period_sequences=Vector{Int}[],
    kwargs...,
)
    p, days = _reservoir_portfolio(; kwargs...)
    template = InvestmentModelTemplate(
        DiscountedCashFlow(Year(2025), HYDRO_PERIODS),
        OperationalRepresentativeDays(days, weights; period_sequences=period_sequences),
        RepresentativePeriods(Vector{Vector{DateTime}}()),
        TransportModel(SingleRegionBalanceModel),
    )
    set_technology_model!(
        template,
        ["demand"],
        PSIP.ProjectedDemand{PSY.PowerLoad},
        StaticLoadInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    for name in ("cheap", "peaker")
        set_technology_model!(
            template,
            [name],
            PSIP.SupplyTechnology{PSY.ThermalStandard},
            ContinuousInvestment,
            BasicDispatch,
            BasicDispatchFeasibility,
        )
    end
    set_technology_model!(
        template,
        ["reservoir"],
        RESERVOIR_TYPE,
        ContinuousInvestment,
        operation_formulation,
        BasicDispatchFeasibility,
    )
    for (names, requirement_type, formulation) in requirement_models
        set_requirement_model!(template, names, requirement_type, formulation)
    end
    m = DecisionModel{SingleInstanceSolve}(
        template,
        p;
        optimizer=HiGHS.Optimizer,
        system_to_file=false,
        store_variable_names=true,
    )
    @test build!(m; output_dir=mktempdir(; cleanup=true)) == IOM.ModelBuildStatus.BUILT
    return m
end

function _reservoir_objects(m, meta=RESERVOIR_META)
    container = PSIN.get_optimization_container(m)
    variable(variable_type, meta) =
        PSIN.get_variable(container, variable_type, RESERVOIR_TYPE, meta)
    return (
        container=container,
        build_power=variable(BuildCapacity(), "ContinuousInvestment"),
        build_energy=variable(BuildEnergyCapacity(), "ContinuousInvestment"),
        turbine=variable(ActivePowerVariable(), meta),
        spill=variable(WaterSpillageVariable(), meta),
        reservoir=variable(StateOfChargeVariable(), meta),
    )
end

_reservoir_constraint(container, constraint_type, meta) =
    PSIN.get_constraint(container, constraint_type(), RESERVOIR_TYPE, meta)

@testset "Reservoir hydro limits and reservoir balance" begin
    m = _reservoir_model(; existing=true)
    o = _reservoir_objects(m)
    availability = 1.0 - HYDRO_FORCED_OUTAGE
    existing_energy = HYDRO_EXISTING_MW * RESERVOIR_DURATION_HOURS.min

    turbine_limit =
        _reservoir_constraint(o.container, PSIN.ActivePowerLimitsConstraint, RESERVOIR_META)
    balance =
        _reservoir_constraint(o.container, PSIN.EnergyBalanceConstraint, RESERVOIR_META)
    level_ub = _reservoir_constraint(
        o.container,
        PSIN.StateOfChargeLimitsConstraint,
        "$(RESERVOIR_META)_ub",
    )
    level_lb = _reservoir_constraint(
        o.container,
        PSIN.StateOfChargeLimitsConstraint,
        "$(RESERVOIR_META)_lb",
    )
    min_outflow = _reservoir_constraint(
        o.container,
        PSIN.HydroMinimumOutflowConstraint,
        RESERVOIR_META,
    )
    ramp_up =
        _reservoir_constraint(o.container, PSIN.RampRateConstraint, "$(RESERVOIR_META)_up")
    ramp_dn =
        _reservoir_constraint(o.container, PSIN.RampRateConstraint, "$(RESERVOIR_META)_dn")
    for t in 1:48
        period = t <= 24 ? 1 : 2
        inflow = RESERVOIR_INFLOW[mod1(t, 24)]
        previous = t in (1, 25) ? t + 23 : t - 1

        @test JuMP.normalized_coefficient(
            turbine_limit["reservoir", t],
            o.build_power["reservoir", period],
        ) ≈ -availability
        @test JuMP.normalized_rhs(turbine_limit["reservoir", t]) ≈
              availability * HYDRO_EXISTING_MW

        func = JuMP.constraint_object(balance["reservoir", t]).func
        @test JuMP.coefficient(func, o.reservoir["reservoir", t]) == 1.0
        @test JuMP.coefficient(func, o.reservoir["reservoir", previous]) == -1.0
        @test JuMP.coefficient(func, o.turbine["reservoir", t]) == 1.0
        @test JuMP.coefficient(func, o.spill["reservoir", t]) == 1.0
        @test JuMP.coefficient(func, o.build_power["reservoir", period]) ≈ -inflow
        @test JuMP.normalized_rhs(balance["reservoir", t]) ≈ inflow * HYDRO_EXISTING_MW

        for (limit, fraction) in
            ((level_ub, RESERVOIR_LEVELS.max), (level_lb, RESERVOIR_LEVELS.min))
            func = JuMP.constraint_object(limit["reservoir", t]).func
            @test JuMP.coefficient(func, o.build_energy["reservoir", period]) ≈ -fraction
            @test JuMP.normalized_rhs(limit["reservoir", t]) ≈ fraction * existing_energy
        end

        func = JuMP.constraint_object(min_outflow["reservoir", t]).func
        @test JuMP.coefficient(func, o.turbine["reservoir", t]) == 1.0
        @test JuMP.coefficient(func, o.spill["reservoir", t]) == 1.0
        @test JuMP.coefficient(func, o.build_power["reservoir", period]) ≈
              -RESERVOIR_MIN_OUTFLOW
        @test JuMP.normalized_rhs(min_outflow["reservoir", t]) ≈
              RESERVOIR_MIN_OUTFLOW * HYDRO_EXISTING_MW

        for (constraint, sign, limit) in
            ((ramp_up, 1.0, RESERVOIR_RAMP.up), (ramp_dn, -1.0, RESERVOIR_RAMP.down))
            func = JuMP.constraint_object(constraint["reservoir", t]).func
            @test JuMP.coefficient(func, o.turbine["reservoir", t]) == sign
            @test JuMP.coefficient(func, o.turbine["reservoir", previous]) == -sign
            @test JuMP.coefficient(func, o.build_power["reservoir", period]) ≈ -60.0 * limit
            @test JuMP.normalized_rhs(constraint["reservoir", t]) ≈
                  60.0 * limit * HYDRO_EXISTING_MW
        end
    end

    duration_lb = _reservoir_constraint(
        o.container,
        PSIN.StorageDurationLowerBoundConstraint,
        "ContinuousInvestment",
    )
    duration_ub = _reservoir_constraint(
        o.container,
        PSIN.StorageDurationUpperBoundConstraint,
        "ContinuousInvestment",
    )
    for period in 1:2,
        (constraint, hours) in (
            (duration_lb, RESERVOIR_DURATION_HOURS.min),
            (duration_ub, RESERVOIR_DURATION_HOURS.max),
        )

        func = JuMP.constraint_object(constraint["reservoir", period]).func
        @test JuMP.coefficient(func, o.build_energy["reservoir", 1]) == 1.0
        @test JuMP.coefficient(func, o.build_power["reservoir", 1]) ≈ -hours
    end
    cumulative_energy = PSIN.get_expression(
        o.container,
        CumulativeEnergyCapacity(),
        RESERVOIR_TYPE,
        "ContinuousInvestment",
    )
    @test JuMP.constant(cumulative_energy["reservoir", 2]) ≈ existing_energy

    energy_balance = PSIN.get_expression(o.container, EnergyBalance(), PSIP.Portfolio)
    @test JuMP.coefficient(
        energy_balance[PSIN.SINGLE_REGION, 5],
        o.turbine["reservoir", 5],
    ) == 1.0
    @test JuMP.coefficient(
        energy_balance[PSIN.SINGLE_REGION, 5],
        o.spill["reservoir", 5],
    ) == 0.0
end

@testset "Reservoir hydro costs" begin
    build_costs(capital_costs) = begin
        o = _reservoir_objects(_reservoir_model(; capital_costs=capital_costs))
        objective = JuMP.objective_function(PSIN.get_jump_model(o.container))
        (
            JuMP.coefficient(objective, o.build_power["reservoir", 1]),
            JuMP.coefficient(objective, o.build_energy["reservoir", 1]),
            JuMP.coefficient(objective, o.turbine["reservoir", 1]),
            JuMP.coefficient(objective, o.spill["reservoir", 1]),
        )
    end
    cost = 1.0e6
    reference, reference_energy, turbine_cost, spill_cost =
        build_costs(PSIP.CapitalCost(PSY.LinearCurve(cost), 0.0))
    fixed_om, _ = build_costs(PSIP.CapitalCost(PSY.LinearCurve(0.0), 0.0))
    per_dollar = (reference - fixed_om) / cost
    @test per_dollar > 0.0
    @test reference_energy == 0.0
    @test spill_cost > 0.0
    @test spill_cost / turbine_cost ≈ RESERVOIR_SPILLAGE_COST / HYDRO_VARIABLE_COST

    # Tests the pump is not priced for a reservoir
    storage_costs = PSIP.StorageCapitalCost(;
        charge_capital_cost=PSY.LinearCurve(3.0e5),
        discharge_capital_cost=PSY.LinearCurve(cost),
        energy_capital_cost=PSY.LinearCurve(2.0e4),
        interconnection_cost=1000.0,
    )
    o = _reservoir_objects(
        _reservoir_model(; capital_costs=storage_costs, pump_capacity_ratio=0.5),
    )
    objective = JuMP.objective_function(PSIN.get_jump_model(o.container))
    @test JuMP.coefficient(objective, o.build_power["reservoir", 1]) - fixed_om ≈
          per_dollar * (cost + 1000.0)
    @test JuMP.coefficient(objective, o.build_energy["reservoir", 1]) ≈ per_dollar * 2.0e4
end

@testset "Reservoir hydro in requirements" begin
    share = PSIP.EnergyShareRequirements(;
        name="reservoir_share",
        available=true,
        target_year=2030,
        generation_fraction_requirement=0.5,
    )
    minimum_capacity = PSIP.MinimumCapacityRequirements(;
        name="minimum_capacity",
        available=true,
        target_year=2030,
        min_capacity_mw=10.0,
    )
    hourly = PSIP.HourlyMatching(; name="hourly_matching", available=true)
    m = _reservoir_model(;
        existing=true,
        requirements=[_hydro_reserve_margin(), share, minimum_capacity, hourly],
        requirement_models=[
            (
                ["reserve_margin"],
                PSIP.CapacityReserveMargin,
                RequirementCapacityReserveMargin,
            ),
            (["reservoir_share"], PSIP.EnergyShareRequirements, RequirementEnergyShare),
            (
                ["minimum_capacity"],
                PSIP.MinimumCapacityRequirements,
                RequirementMinimumCapacity,
            ),
            (["hourly_matching"], PSIP.HourlyMatching, RequirementHourlyMatching),
        ],
    )
    o = _reservoir_objects(m)
    margin = PSIN.get_constraint(
        o.container,
        CapacityReserveMarginConstraint(),
        PSIP.CapacityReserveMargin,
    )
    matching =
        PSIN.get_constraint(o.container, HourlyMatchingConstraint(), PSIP.HourlyMatching)
    for t in 1:24
        func = JuMP.constraint_object(margin["reserve_margin", t]).func
        @test JuMP.coefficient(func, o.turbine["reservoir", t]) == 1.0
        @test JuMP.coefficient(func, o.build_power["reservoir", 1]) == 0.0
        func = JuMP.constraint_object(matching["hourly_matching", t]).func
        @test JuMP.coefficient(func, o.turbine["reservoir", t]) == 1.0
        @test JuMP.coefficient(func, o.spill["reservoir", t]) == 0.0
    end
    generation = PSIN.get_expression(
        o.container,
        WeightedEnergyShareGeneration(),
        PSIP.EnergyShareRequirements,
    )
    @test JuMP.coefficient(generation["reservoir_share", 1], o.turbine["reservoir", 3]) ==
          365.0
    capacity = PSIN.get_constraint(
        o.container,
        CapacityRequirementConstraint(),
        PSIP.MinimumCapacityRequirements,
    )
    func = JuMP.constraint_object(capacity["minimum_capacity", 1]).func
    @test JuMP.coefficient(func, o.build_power["reservoir", 1]) == 1.0
    @test JuMP.coefficient(func, o.build_energy["reservoir", 1]) == 0.0
end

@testset "Reservoir hydro shifts inflow to the peak" begin
    capacity = 50.0
    m = _reservoir_model(;
        capacity_limits=(min=capacity, max=capacity),
        ramp_limits=(up=1.0, down=1.0),
    )
    o = _reservoir_objects(m)
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    value(variable, steps) = [JuMP.value(variable["reservoir", t]) for t in steps]
    energy = JuMP.value(o.build_energy["reservoir", 1])
    @test RESERVOIR_DURATION_HOURS.min * capacity - 1e-6 <=
          energy <=
          RESERVOIR_DURATION_HOURS.max * capacity + 1e-6
    for day in (1:24, 25:48)
        night, peak = day[1:12], day[13:24]
        @test sum(value(o.turbine, peak)) > sum(value(o.turbine, night))
        @test sum(value(o.turbine, day)) + sum(value(o.spill, day)) ≈
              sum(RESERVOIR_INFLOW) * capacity rtol = 1e-6
        @test all(
            value(o.turbine, day) .+ value(o.spill, day) .>=
            RESERVOIR_MIN_OUTFLOW * capacity - 1e-6,
        )
        @test all(
            RESERVOIR_LEVELS.min * energy - 1e-6 .<=
            value(o.reservoir, day) .<=
            RESERVOIR_LEVELS.max * energy + 1e-6,
        )
    end
end

@testset "Reservoir hydro supported formulations" begin
    for (investment, operation) in (
        (ContinuousInvestment, BasicDispatch),
        (ContinuousInvestment, CyclicalStorageDispatch),
        (IntegerInvestment, ReservoirDispatch),
    )
        @test_throws ArgumentError TechnologyModel(
            RESERVOIR_TYPE,
            investment,
            operation,
            BasicDispatchFeasibility,
        )
    end
    @test_throws ArgumentError TechnologyModel(
        HYDRO_ROR_TYPE,
        ContinuousInvestment,
        ReservoirDispatch,
        BasicDispatchFeasibility,
    )
end

@testset "Linked pumped hydro" begin
    meta = "LinkedStorageDispatch"
    m = _pumped_model(;
        operation_formulation=LinkedStorageDispatch,
        period_sequences=[fill(1, 365), fill(2, 365)],
    )
    o = _pumped_objects(m, meta)
    balance = _pumped_constraint(o.container, PSIN.EnergyBalanceConstraint, meta)
    func = JuMP.constraint_object(balance["pumped", 25]).func
    @test JuMP.coefficient(func, o.reservoir["pumped", 48]) == 0.0
    @test JuMP.coefficient(func, o.pump["pumped", 25]) ≈ -PUMPED_EFFICIENCY

    inter = PSIN.get_variable(
        o.container,
        InterPeriodStateOfChargeVariable(),
        PUMPED_TYPE,
        meta,
    )
    level_max = PSIN.get_variable(
        o.container,
        IntraPeriodMaxStateOfChargeVariable(),
        PUMPED_TYPE,
        meta,
    )
    @test axes(inter, 2) == 1:2
    constraint(suffix) = _pumped_constraint(
        o.container,
        InterPeriodStateOfChargeConstraint,
        "$(meta)_$(suffix)",
    )
    func = JuMP.constraint_object(constraint("ub")["pumped", 2]).func
    @test JuMP.coefficient(func, inter["pumped", 2]) == 1.0
    @test JuMP.coefficient(func, level_max["pumped", 2]) == 1.0
    @test JuMP.coefficient(func, o.build_energy["pumped", 1]) ≈ -PUMPED_LEVELS.max
    func = JuMP.constraint_object(constraint("ub_end")["pumped", 2]).func
    @test JuMP.coefficient(func, o.reservoir["pumped", 48]) == 364.0
    func = JuMP.constraint_object(constraint("link")["pumped", 2]).func
    @test JuMP.coefficient(func, o.reservoir["pumped", 48]) == -365.0
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

@testset "Linked reservoir hydro carries water between seasons" begin
    capacity = 50.0
    days = [
        collect(DateTime(2030, 1, 1):Hour(1):DateTime(2030, 1, 1, 23)),
        collect(DateTime(2030, 7, 1):Hour(1):DateTime(2030, 7, 1, 23)),
        collect(DateTime(2035, 1, 1):Hour(1):DateTime(2035, 1, 1, 23)),
    ]
    dry_inflow = 0.1
    model(formulation, sequences) = _reservoir_model(;
        operation_formulation=formulation,
        days=days,
        inflows=[fill(0.8, 24), fill(dry_inflow, 24), fill(0.45, 24)],
        weights=[182.0, 183.0, 365.0],
        period_sequences=sequences,
        capacity_limits=(min=capacity, max=capacity),
        durations=(min=0.0, max=24.0 * 365.0),
        ramp_limits=(up=1.0, down=1.0),
    )
    dry_output(m, meta) = begin
        @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
        o = _reservoir_objects(m, meta)
        sum(JuMP.value(o.turbine["reservoir", t]) for t in 25:48)
    end
    sequences = [[fill(1, 182); fill(2, 183)], fill(3, 365)]
    linked =
        dry_output(model(LinkedReservoirDispatch, sequences), "LinkedReservoirDispatch")
    cyclic = dry_output(model(ReservoirDispatch, Vector{Int}[]), RESERVOIR_META)
    @test cyclic <= 24 * dry_inflow * capacity + 1e-6
    @test linked > 24 * dry_inflow * capacity + 1.0
end
