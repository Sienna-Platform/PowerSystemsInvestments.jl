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
    @test build!(m; output_dir=mktempdir(; cleanup=true)) == build_status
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
    @test_throws r"Supported operation formulations: none" TechnologyModel(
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
    kwargs...,
)
    p, days = _pumped_portfolio(; kwargs...)
    template = InvestmentModelTemplate(
        DiscountedCashFlow(Year(2025), HYDRO_PERIODS),
        OperationalRepresentativeDays(days, [365, 365]),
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
        CyclicalStorageDispatch,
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

function _pumped_objects(m)
    container = PSIN.get_optimization_container(m)
    variable(variable_type, meta) =
        PSIN.get_variable(container, variable_type, PUMPED_TYPE, meta)
    return (
        container=container,
        build_power=variable(BuildPowerCapacity(), "ContinuousInvestment"),
        build_energy=variable(BuildEnergyCapacity(), "ContinuousInvestment"),
        pump=variable(ActiveInPowerVariable(), PUMPED_META),
        turbine=variable(ActiveOutPowerVariable(), PUMPED_META),
        reservoir=variable(StateOfChargeVariable(), PUMPED_META),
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
