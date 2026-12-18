const HYDRO_PERIODS = [
    (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
    (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
]
const HYDRO_DAYS = [
    collect(DateTime(2030, 1, 1):Hour(1):DateTime(2030, 1, 1, 23)),
    collect(DateTime(2035, 1, 1):Hour(1):DateTime(2035, 1, 1, 23)),
]
const HYDRO_FEASIBILITY_DAY = collect(DateTime(2030, 7, 1):Hour(1):DateTime(2030, 7, 1, 23))
const HYDRO_DEMAND_PROFILE = [fill(0.4, 12); fill(1.0, 12)]
const HYDRO_THERMAL_TYPE = PSIP.SupplyTechnology{PSY.ThermalStandard}
const HYDRO_THERMAL_VARIABLE_COST = 10.0
const HYDRO_FORCED_OUTAGE = 0.05
const HYDRO_AVAILABILITY = 1.0 - HYDRO_FORCED_OUTAGE
const HYDRO_EXISTING_MW = 40.0
const HYDRO_FIXED_COST = 10.0
const HYDRO_VARIABLE_COST = 5.0

const HYDRO_ROR_TYPE = PSIP.HydroTechnology{PSY.HydroDispatch}
const HYDRO_CAP_FACTOR = collect(range(0.4, 0.9; length=24))

const PUMPED_TYPE = PSIP.HydroTechnology{PSY.HydroPumpTurbine}
const PUMPED_EXISTING_MW = 30.0
const PUMPED_RATIO = 0.8
const PUMPED_EFFICIENCY = 0.85
const PUMPED_DURATION_HOURS = (min=4.0, max=8.0)
const PUMPED_LEVELS = (min=0.1, max=0.9)
const PUMPED_META = "CyclicalStorageDispatch"

const RESERVOIR_TYPE = PSIP.HydroTechnology{PSY.HydroTurbine}
const RESERVOIR_INFLOW = collect(range(0.3, 0.6; length=24))
const RESERVOIR_DURATION_HOURS = (min=6.0, max=12.0)
const RESERVOIR_LEVELS = (min=0.2, max=0.95)
const RESERVOIR_MIN_OUTFLOW = 0.1
const RESERVOIR_RAMP = (up=0.005, down=0.004)
const RESERVOIR_SPILLAGE_COST = 2.0
const RESERVOIR_META = "ReservoirDispatch"

function _add_existing_unit!(p, technology, unit_type, name, mw)
    sys = PSIP.get_base_system(p)
    bus = PSY.ACBus(nothing)
    PSY.set_bustype!(bus, PSY.ACBusTypes.REF)
    PSY.add_component!(sys, bus)
    unit = unit_type(nothing)
    PSY.set_name!(unit, name)
    PSY.set_bus!(unit, bus)
    PSY.add_component!(sys, unit)
    PSY.set_active_power_limits!(unit, (min=0.0u"MW", max=mw * u"MW"))
    PSIP.add_supplemental_attribute!(
        p,
        technology,
        PSIP.ExistingDevices(; existing_devices=[name]),
    )
    return
end

# `series` maps a time series name of the hydro technology to its values on each day.
function _hydro_test_portfolio(
    hydro,
    days;
    series=Dict{String, Vector{Vector{Float64}}}(),
    existing=nothing,
    requirements=PSIP.Requirement[],
)
    zone = only(PSIP.get_region(hydro))
    demand = PSIP.ProjectedDemand{PSY.PowerLoad}(;
        name="demand",
        available=true,
        power_systems_type="PowerLoad",
        region=[zone],
        peak_demand_mw=100.0,
        conformity=PSY.LoadConformity.NON_CONFORMING,
        financial_data=test_financial_data(),
    )
    p = PSIP.Portfolio()
    PSIP.set_name!(p, "hydro_test")
    PSIP.add_topology!(p, zone)
    for technology in (
        hydro,
        test_thermal_technology("cheap", zone, HYDRO_THERMAL_VARIABLE_COST, 60.0),
        test_thermal_technology("peaker", zone, 100.0, 100.0),
        demand,
    )
        PSIP.add_technology!(p, technology)
    end
    for (rep_day, day) in enumerate(days)
        features = Dict("year" => string(Dates.year(first(day))), "rep_day" => rep_day)
        for (name, values) in series
            PSIP.add_time_series!(
                p,
                hydro,
                SingleTimeSeries(; name=name, data=TimeArray(day, values[rep_day]));
                features=features,
            )
        end
        PSIP.add_time_series!(
            p,
            demand,
            SingleTimeSeries(;
                name="ops_demand",
                data=TimeArray(day, HYDRO_DEMAND_PROFILE),
            );
            features=features,
        )
    end
    isnothing(existing) || _add_existing_unit!(p, hydro, existing...)
    for requirement in requirements
        PSIP.add_requirement!(p, requirement)
    end
    if !isempty(requirements)
        PSIP.set_requirements!(hydro, requirements)
        PSIP.set_requirements!(demand, requirements)
    end
    return p
end

function _hydro_test_model(
    p,
    days,
    technology_type,
    name,
    formulation;
    investment=ContinuousInvestment,
    feasibility_days=Vector{DateTime}[],
    weights=fill(365.0, length(days)),
    period_sequences=Vector{Int}[],
    requirement_models=[],
)
    template = InvestmentModelTemplate(
        DiscountedCashFlow(Year(2025), HYDRO_PERIODS),
        OperationalRepresentativeDays(days, weights; period_sequences=period_sequences),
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
        ["cheap", "peaker"],
        HYDRO_THERMAL_TYPE,
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    set_technology_model!(
        template,
        [name],
        technology_type,
        investment,
        formulation,
        BasicDispatchFeasibility,
    )
    for (names, requirement_type, requirement_formulation) in requirement_models
        set_requirement_model!(template, names, requirement_type, requirement_formulation)
    end
    return DecisionModel{SingleInstanceSolve}(
        template,
        p;
        optimizer=HiGHS.Optimizer,
        system_to_file=false,
        store_variable_names=true,
    )
end

function _build_hydro_model(m)
    @test build!(m; output_dir=mktempdir(; cleanup=true), console_level=Logging.Error) ==
          IOM.ModelBuildStatus.BUILT
    return m
end

function _hydro_requirements(min_capacity_mw)
    requirements = (
        (
            PSIP.CapacityReserveMargin(;
                name="reserve_margin",
                available=true,
                target_year=2030,
                capacity_reserve_fraction=0.0,
            ),
            RequirementCapacityReserveMargin,
        ),
        (
            PSIP.EnergyShareRequirements(;
                name="hydro_share",
                available=true,
                target_year=2030,
                generation_fraction_requirement=0.5,
            ),
            RequirementEnergyShare,
        ),
        (
            PSIP.MinimumCapacityRequirements(;
                name="minimum_capacity",
                available=true,
                target_year=2030,
                min_capacity_mw=min_capacity_mw,
            ),
            RequirementMinimumCapacity,
        ),
        (
            PSIP.MaximumCapacityRequirements(;
                name="maximum_capacity",
                available=true,
                target_year=2030,
                max_capacity_mw=480.0,
            ),
            RequirementMaximumCapacity,
        ),
        (
            PSIP.HourlyMatching(; name="hourly_matching", available=true),
            RequirementHourlyMatching,
        ),
    )
    return (
        requirements=PSIP.Requirement[first(r) for r in requirements],
        requirement_models=[
            ([PSIP.get_name(r)], typeof(r), formulation) for
            (r, formulation) in requirements
        ],
    )
end

# Cost per dollar of capital cost and of variable cost, from the cheap thermal unit
function _cost_factors(container)
    objective = JuMP.objective_function(PSIN.get_jump_model(container))
    build = PSIN.get_variable(
        container,
        BuildCapacity(),
        HYDRO_THERMAL_TYPE,
        "ContinuousInvestment",
    )
    dispatch = PSIN.get_variable(
        container,
        ActivePowerVariable(),
        HYDRO_THERMAL_TYPE,
        "BasicDispatch",
    )
    return (
        capital=JuMP.coefficient(objective, build["cheap", 1]) / TEST_THERMAL_CAPITAL_COST,
        variable=JuMP.coefficient(objective, dispatch["cheap", 1]) /
                 HYDRO_THERMAL_VARIABLE_COST,
    )
end

_objective_coefficient(o, variable) =
    JuMP.coefficient(JuMP.objective_function(PSIN.get_jump_model(o.container)), variable)

_hydro_constraint(o, constraint_type, meta) =
    PSIN.get_constraint(o.container, constraint_type(), o.technology_type, meta)

function _ror_portfolio(;
    capital_costs=PSIP.HydroCapitalCost(;
        turbine_capital_cost=PSY.LinearCurve(2000.0 * 1000.0),
    ),
    existing=false,
    requirements=PSIP.Requirement[],
    feasibility=false,
)
    days = feasibility ? [HYDRO_DAYS; [HYDRO_FEASIBILITY_DAY]] : HYDRO_DAYS
    hydro = HYDRO_ROR_TYPE(;
        name="hydro",
        power_systems_type="HydroDispatch",
        region=[test_zone("Zone_1")],
        capital_costs=capital_costs,
        operation_costs=PSY.HydroGenerationCost(;
            variable_operation_cost=PSY.CostCurve(PSY.LinearCurve(HYDRO_VARIABLE_COST)),
            fixed=HYDRO_FIXED_COST,
        ),
        capacity_limits=(min=0.0, max=500.0),
        outage_factor=(planned=0.0, forced=HYDRO_FORCED_OUTAGE),
        financial_data=test_financial_data(),
    )
    return _hydro_test_portfolio(
        hydro,
        days;
        series=Dict("ops_variable_cap_factor" => fill(HYDRO_CAP_FACTOR, length(days))),
        existing=existing ? (PSY.HydroDispatch, "hydro1", HYDRO_EXISTING_MW) : nothing,
        requirements=requirements,
    )
end

function _ror_model(;
    operation_formulation=BasicDispatch,
    requirement_models=[],
    feasibility=false,
    kwargs...,
)
    m = _hydro_test_model(
        _ror_portfolio(; feasibility=feasibility, kwargs...),
        HYDRO_DAYS,
        HYDRO_ROR_TYPE,
        "hydro",
        operation_formulation;
        feasibility_days=feasibility ? [HYDRO_FEASIBILITY_DAY] : Vector{DateTime}[],
        requirement_models=requirement_models,
    )
    return _build_hydro_model(m)
end

function _ror_objects(m, meta="BasicDispatch")
    container = PSIN.get_optimization_container(m)
    return (
        container=container,
        technology_type=HYDRO_ROR_TYPE,
        build=PSIN.get_variable(
            container,
            BuildCapacity(),
            HYDRO_ROR_TYPE,
            "ContinuousInvestment",
        ),
        dispatch=PSIN.get_variable(container, ActivePowerVariable(), HYDRO_ROR_TYPE, meta),
    )
end

function _pumped_portfolio(;
    capital_costs=PSIP.HydroCapitalCost(;
        turbine_capital_cost=PSY.LinearCurve(1000.0 * 1000.0),
    ),
    existing=false,
    requirements=PSIP.Requirement[],
    capacity_limits=(min=0.0, max=500.0),
    durations=PUMPED_DURATION_HOURS,
)
    pumped = PUMPED_TYPE(;
        name="pumped",
        power_systems_type="HydroPumpTurbine",
        region=[test_zone("Zone_1")],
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
        financial_data=test_financial_data(),
    )
    return _hydro_test_portfolio(
        pumped,
        HYDRO_DAYS;
        existing=existing ? (PSY.HydroPumpTurbine, "pumped1", PUMPED_EXISTING_MW) : nothing,
        requirements=requirements,
    )
end

function _pumped_model(;
    investment=ContinuousInvestment,
    operation_formulation=CyclicalStorageDispatch,
    period_sequences=Vector{Int}[],
    requirement_models=[],
    kwargs...,
)
    m = _hydro_test_model(
        _pumped_portfolio(; kwargs...),
        HYDRO_DAYS,
        PUMPED_TYPE,
        "pumped",
        operation_formulation;
        investment=investment,
        period_sequences=period_sequences,
        requirement_models=requirement_models,
    )
    return _build_hydro_model(m)
end

function _pumped_objects(m, meta=PUMPED_META; investment="ContinuousInvestment")
    container = PSIN.get_optimization_container(m)
    variable(variable_type, meta) =
        PSIN.get_variable(container, variable_type, PUMPED_TYPE, meta)
    return (
        container=container,
        technology_type=PUMPED_TYPE,
        build_power=variable(BuildPowerCapacity(), investment),
        build_energy=variable(BuildEnergyCapacity(), investment),
        pump=variable(ActiveInPowerVariable(), meta),
        turbine=variable(ActiveOutPowerVariable(), meta),
        reservoir=variable(StateOfChargeVariable(), meta),
    )
end

function _reservoir_portfolio(;
    capital_costs=PSIP.HydroCapitalCost(;
        turbine_capital_cost=PSY.LinearCurve(1000.0 * 1000.0),
    ),
    existing=false,
    requirements=PSIP.Requirement[],
    capacity_limits=(min=0.0, max=500.0),
    durations=RESERVOIR_DURATION_HOURS,
    ramp_limits=RESERVOIR_RAMP,
    pump_capacity_ratio=0.0,
    days=HYDRO_DAYS,
    inflows=fill(RESERVOIR_INFLOW, length(days)),
)
    reservoir = RESERVOIR_TYPE(;
        name="reservoir",
        power_systems_type="HydroTurbine",
        region=[test_zone("Zone_1")],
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
        financial_data=test_financial_data(),
    )
    return _hydro_test_portfolio(
        reservoir,
        days;
        series=Dict("ops_hydro_inflow" => inflows),
        existing=existing ? (PSY.HydroTurbine, "reservoir1", HYDRO_EXISTING_MW) : nothing,
        requirements=requirements,
    )
end

function _reservoir_model(;
    operation_formulation=ReservoirDispatch,
    weights=[365.0, 365.0],
    period_sequences=Vector{Int}[],
    requirement_models=[],
    days=HYDRO_DAYS,
    kwargs...,
)
    m = _hydro_test_model(
        _reservoir_portfolio(; days=days, kwargs...),
        days,
        RESERVOIR_TYPE,
        "reservoir",
        operation_formulation;
        weights=weights,
        period_sequences=period_sequences,
        requirement_models=requirement_models,
    )
    return _build_hydro_model(m)
end

function _reservoir_objects(m, meta=RESERVOIR_META)
    container = PSIN.get_optimization_container(m)
    variable(variable_type, meta) =
        PSIN.get_variable(container, variable_type, RESERVOIR_TYPE, meta)
    return (
        container=container,
        technology_type=RESERVOIR_TYPE,
        build_power=variable(BuildCapacity(), "ContinuousInvestment"),
        build_energy=variable(BuildEnergyCapacity(), "ContinuousInvestment"),
        turbine=variable(ActivePowerVariable(), meta),
        spill=variable(WaterSpillageVariable(), meta),
        reservoir=variable(StateOfChargeVariable(), meta),
    )
end

@testset "Hydro supported formulations" begin
    for (technology_type, investment, operation) in (
        (HYDRO_ROR_TYPE, IntegerAsymmetricInvestment, BasicDispatch),
        (HYDRO_ROR_TYPE, ContinuousInvestment, ReservoirDispatch),
        (PUMPED_TYPE, ContinuousInvestment, BasicDispatch),
        (RESERVOIR_TYPE, ContinuousAsymmetricInvestment, ReservoirDispatch),
        (RESERVOIR_TYPE, IntegerAsymmetricInvestment, ReservoirDispatch),
        (RESERVOIR_TYPE, ContinuousInvestment, BasicDispatch),
        (RESERVOIR_TYPE, ContinuousInvestment, CyclicalStorageDispatch),
        (PSIP.SupplyTechnology{PSY.HydroDispatch}, ContinuousInvestment, BasicDispatch),
    )
        @test_throws ArgumentError TechnologyModel(
            technology_type,
            investment,
            operation,
            BasicDispatchFeasibility,
        )
    end
    for (technology_type, operation) in (
        (HYDRO_ROR_TYPE, BasicDispatch),
        (HYDRO_ROR_TYPE, BasicDispatchWithBudget),
        (HYDRO_ROR_TYPE, FixedOutput),
        (PUMPED_TYPE, CyclicalStorageDispatch),
        (PUMPED_TYPE, LinkedStorageDispatch),
        (RESERVOIR_TYPE, ReservoirDispatch),
        (RESERVOIR_TYPE, LinkedReservoirDispatch),
    )
        @test TechnologyModel(
            technology_type,
            ContinuousInvestment,
            operation,
            BasicDispatchFeasibility,
        ) isa TechnologyModel
    end
    for (technology_type, investment, operation) in (
        (HYDRO_ROR_TYPE, IntegerInvestment, BasicDispatch),
        (HYDRO_ROR_TYPE, BinaryInvestment, BasicDispatch),
        (PUMPED_TYPE, IntegerInvestment, CyclicalStorageDispatch),
        (PUMPED_TYPE, BinaryInvestment, CyclicalStorageDispatch),
        (PUMPED_TYPE, IntegerAsymmetricInvestment, CyclicalStorageDispatch),
        (RESERVOIR_TYPE, IntegerInvestment, ReservoirDispatch),
        (RESERVOIR_TYPE, BinaryInvestment, ReservoirDispatch),
    )
        @test TechnologyModel(
            technology_type,
            investment,
            operation,
            BasicDispatchFeasibility,
        ) isa TechnologyModel
    end
    @test_throws r"Supported operation formulations: ReservoirDispatch" TechnologyModel(
        RESERVOIR_TYPE,
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
end

@testset "Run-of-river hydro dispatch limit" begin
    m = _ror_model(; existing=true)
    o = _ror_objects(m)
    time_mapping = IOM.get_time_mapping(o.container)
    limit = _hydro_constraint(o, PSIN.ActivePowerLimitsConstraint, "BasicDispatch")
    cumulative = PSIN.get_expression(
        o.container,
        CumulativeCapacity(),
        HYDRO_ROR_TYPE,
        "ContinuousInvestment",
    )
    @test PSIN.get_availability(
        PSIP.get_technology(HYDRO_ROR_TYPE, PSIN.get_portfolio(m), "hydro"),
    ) ≈ HYDRO_AVAILABILITY
    for t in 1:24
        @test JuMP.normalized_coefficient(limit["hydro", t], o.dispatch["hydro", t]) == 1.0
        @test JuMP.normalized_coefficient(limit["hydro", t], o.build["hydro", 1]) ≈
              -HYDRO_AVAILABILITY * HYDRO_CAP_FACTOR[t]
        @test JuMP.normalized_coefficient(limit["hydro", t], o.build["hydro", 2]) == 0.0
        @test JuMP.normalized_rhs(limit["hydro", t]) ≈
              HYDRO_AVAILABILITY * HYDRO_CAP_FACTOR[t] * HYDRO_EXISTING_MW
    end
    for t in 25:48, period in 1:2
        @test JuMP.normalized_coefficient(limit["hydro", t], o.build["hydro", period]) ≈
              -HYDRO_AVAILABILITY * HYDRO_CAP_FACTOR[t - 24]
    end
    @test JuMP.constant(cumulative["hydro", 1]) == HYDRO_EXISTING_MW
    @test JuMP.coefficient(cumulative["hydro", 2], o.build["hydro", 1]) == 1.0
    @test JuMP.coefficient(cumulative["hydro", 2], o.build["hydro", 2]) == 1.0
    @test JuMP.constant(cumulative["hydro", 2]) == HYDRO_EXISTING_MW

    balance = PSIN.get_expression(o.container, EnergyBalance(), PSIP.Portfolio)
    for t in PSIN.get_time_steps(time_mapping)
        @test JuMP.coefficient(balance[PSIN.SINGLE_REGION, t], o.dispatch["hydro", t]) ==
              1.0
    end
end

@testset "Run-of-river hydro without spill" begin
    o = _ror_objects(
        _ror_model(; operation_formulation=FixedOutput, existing=true),
        "FixedOutput",
    )
    fixed = _hydro_constraint(o, PSIN.ActivePowerLimitsConstraint, "FixedOutput")
    for t in 1:24
        @test JuMP.constraint_object(fixed["hydro", t]).set isa MOI.EqualTo
        @test JuMP.normalized_coefficient(fixed["hydro", t], o.dispatch["hydro", t]) == 1.0
        @test JuMP.normalized_coefficient(fixed["hydro", t], o.build["hydro", 1]) ≈
              -HYDRO_AVAILABILITY * HYDRO_CAP_FACTOR[t]
        @test JuMP.normalized_rhs(fixed["hydro", t]) ≈
              HYDRO_AVAILABILITY * HYDRO_CAP_FACTOR[t] * HYDRO_EXISTING_MW
    end
end

@testset "Run-of-river hydro with a feasibility day" begin
    m = _ror_model(; feasibility=true)
    o = _ror_objects(m)
    limit = _hydro_constraint(o, PSIN.ActivePowerLimitsConstraint, "BasicDispatch")
    for t in 49:72
        @test JuMP.normalized_coefficient(limit["hydro", t], o.build["hydro", 1]) ≈
              -HYDRO_AVAILABILITY * HYDRO_CAP_FACTOR[t - 48]
    end
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

@testset "Run-of-river hydro costs" begin
    capital_cost = 2.0e6
    o = _ror_objects(
        _ror_model(;
            capital_costs=PSIP.HydroCapitalCost(;
                turbine_capital_cost=PSY.LinearCurve(capital_cost),
            ),
        ),
    )
    fixed = _ror_objects(
        _ror_model(;
            capital_costs=PSIP.HydroCapitalCost(;
                turbine_capital_cost=PSY.LinearCurve(0.0),
            ),
        ),
    )
    factors = _cost_factors(o.container)
    @test _objective_coefficient(o, o.build["hydro", 1]) -
          _objective_coefficient(fixed, fixed.build["hydro", 1]) ≈
          factors.capital * capital_cost
    @test _objective_coefficient(o, o.dispatch["hydro", 1]) ≈
          factors.variable * HYDRO_VARIABLE_COST
end

@testset "Run-of-river hydro in requirements" begin
    m = _ror_model(; existing=true, _hydro_requirements(450.0)...)
    o = _ror_objects(m)

    margin = PSIN.get_constraint(
        o.container,
        CapacityReserveMarginConstraint(),
        PSIP.CapacityReserveMargin,
    )
    matching =
        PSIN.get_constraint(o.container, HourlyMatchingConstraint(), PSIP.HourlyMatching)
    for t in 1:24
        func = JuMP.constraint_object(margin["reserve_margin", t]).func
        @test JuMP.coefficient(func, o.build["hydro", 1]) ≈ HYDRO_CAP_FACTOR[t]
        func = JuMP.constraint_object(matching["hourly_matching", t]).func
        @test JuMP.coefficient(func, o.dispatch["hydro", t]) == 1.0
    end

    generation = PSIN.get_expression(
        o.container,
        WeightedEnergyShareGeneration(),
        PSIP.EnergyShareRequirements,
    )
    @test JuMP.coefficient(generation["hydro_share", 1], o.dispatch["hydro", 1]) == 365.0

    for (requirement_type, name) in (
        (PSIP.MinimumCapacityRequirements, "minimum_capacity"),
        (PSIP.MaximumCapacityRequirements, "maximum_capacity"),
    )
        capacity = PSIN.get_constraint(
            o.container,
            CapacityRequirementConstraint(),
            requirement_type,
        )
        func = JuMP.constraint_object(capacity[name, 1]).func
        @test JuMP.coefficient(func, o.build["hydro", 1]) == 1.0
    end

    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

@testset "Hydro capital costs of parts it does not build" begin
    for (portfolio, technology_type, name, operation, costs, part) in (
        (
            _ror_portfolio,
            HYDRO_ROR_TYPE,
            "hydro",
            BasicDispatch,
            (reservoir_capital_cost=PSY.LinearCurve(1e4),),
            "reservoir",
        ),
        (
            _ror_portfolio,
            HYDRO_ROR_TYPE,
            "hydro",
            BasicDispatch,
            (pump_capital_cost=PSY.LinearCurve(3.0e5),),
            "pump",
        ),
        (
            _reservoir_portfolio,
            RESERVOIR_TYPE,
            "reservoir",
            ReservoirDispatch,
            (pump_capital_cost=PSY.LinearCurve(3.0e5),),
            "pump",
        ),
    )
        capital_costs =
            PSIP.HydroCapitalCost(; turbine_capital_cost=PSY.LinearCurve(1e6), costs...)
        m = _hydro_test_model(
            portfolio(; capital_costs=capital_costs),
            HYDRO_DAYS,
            technology_type,
            name,
            operation,
        )
        @test occursin(
            "$name has a $part capital cost, but it builds no $part",
            build_expecting_failure(m),
        )
    end
end

@testset "Hydro in more than one region" begin
    p = _ror_portfolio()
    hydro = PSIP.get_technology(HYDRO_ROR_TYPE, p, "hydro")
    PSIP.set_region!(hydro, [test_zone("Zone_1"), test_zone("Zone_2")])
    @test_throws r"hydro is located in more than one region" PSIN.check_multi_region_technology(
        hydro,
        0.0,
    )
end

@testset "Pumped hydro limits and reservoir balance" begin
    o = _pumped_objects(_pumped_model(; existing=true))
    existing_energy = PUMPED_EXISTING_MW * PUMPED_DURATION_HOURS.min

    turbine_limit =
        _hydro_constraint(o, PSIN.OutputActivePowerVariableLimitsConstraint, PUMPED_META)
    pump_limit =
        _hydro_constraint(o, PSIN.InputActivePowerVariableLimitsConstraint, PUMPED_META)
    balance = _hydro_constraint(o, PSIN.EnergyBalanceConstraint, PUMPED_META)
    level_ub = _hydro_constraint(o, PSIN.StateOfChargeLimitsConstraint, "$(PUMPED_META)_ub")
    level_lb = _hydro_constraint(o, PSIN.StateOfChargeLimitsConstraint, "$(PUMPED_META)_lb")
    for t in 1:48
        period = t <= 24 ? 1 : 2
        @test JuMP.normalized_coefficient(
            turbine_limit["pumped", t],
            o.turbine["pumped", t],
        ) == 1.0
        @test JuMP.normalized_coefficient(
            turbine_limit["pumped", t],
            o.build_power["pumped", period],
        ) ≈ -HYDRO_AVAILABILITY
        @test JuMP.normalized_rhs(turbine_limit["pumped", t]) ≈
              HYDRO_AVAILABILITY * PUMPED_EXISTING_MW
        @test JuMP.normalized_coefficient(pump_limit["pumped", t], o.pump["pumped", t]) ==
              1.0
        @test JuMP.normalized_coefficient(
            pump_limit["pumped", t],
            o.build_power["pumped", period],
        ) ≈ -HYDRO_AVAILABILITY * PUMPED_RATIO
        @test JuMP.normalized_rhs(pump_limit["pumped", t]) ≈
              HYDRO_AVAILABILITY * PUMPED_RATIO * PUMPED_EXISTING_MW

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

    duration_lb = _hydro_constraint(
        o,
        PSIN.StorageDurationLowerBoundConstraint,
        "ContinuousInvestment",
    )
    duration_ub = _hydro_constraint(
        o,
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

function _pumped_cost_coefficients(capital_costs)
    o = _pumped_objects(_pumped_model(; capital_costs=capital_costs))
    return (
        power=_objective_coefficient(o, o.build_power["pumped", 1]),
        energy=_objective_coefficient(o, o.build_energy["pumped", 1]),
        turbine=_objective_coefficient(o, o.turbine["pumped", 1]),
        pump=_objective_coefficient(o, o.pump["pumped", 1]),
        factors=_cost_factors(o.container),
    )
end

@testset "Pumped hydro costs" begin
    cost = 1.0e6
    fixed_om =
        _pumped_cost_coefficients(
            PSIP.HydroCapitalCost(; turbine_capital_cost=PSY.LinearCurve(0.0)),
        ).power
    plain = _pumped_cost_coefficients(
        PSIP.HydroCapitalCost(;
            turbine_capital_cost=PSY.LinearCurve(cost),
            interconnection_cost=5000.0,
        ),
    )
    per_dollar = plain.factors.capital
    @test plain.power - fixed_om ≈ per_dollar * (cost + 5000.0)
    @test plain.energy == 0.0
    @test plain.turbine ≈ plain.factors.variable * HYDRO_VARIABLE_COST
    @test plain.pump == 0.0

    storage_costs(; charge, interconnection=0.0) = PSIP.HydroCapitalCost(;
        pump_capital_cost=PSY.LinearCurve(charge),
        turbine_capital_cost=PSY.LinearCurve(cost),
        reservoir_capital_cost=PSY.LinearCurve(2.0e4),
        interconnection_cost=interconnection,
    )
    without_pump = _pumped_cost_coefficients(storage_costs(; charge=0.0))
    @test without_pump.power - fixed_om ≈ per_dollar * cost
    @test without_pump.energy ≈ per_dollar * 2.0e4
    with_pump =
        _pumped_cost_coefficients(storage_costs(; charge=3.0e5, interconnection=1000.0))
    @test with_pump.power - fixed_om ≈ per_dollar * (cost + PUMPED_RATIO * 3.0e5 + 1000.0)
end

@testset "Pumped hydro with a separately sized pump" begin
    investment = "ContinuousAsymmetricInvestment"
    discharge_cost, charge_cost = 1.0e6, 3.0e5
    m = _pumped_model(;
        investment=ContinuousAsymmetricInvestment,
        capital_costs=PSIP.HydroCapitalCost(;
            pump_capital_cost=PSY.LinearCurve(charge_cost),
            turbine_capital_cost=PSY.LinearCurve(discharge_cost),
            reservoir_capital_cost=PSY.LinearCurve(2.0e4),
            interconnection_cost=0.0,
        ),
    )
    o = _pumped_objects(m; investment=investment)
    build_charge =
        PSIN.get_variable(o.container, BuildChargeCapacity(), PUMPED_TYPE, investment)

    pump_limit =
        _hydro_constraint(o, PSIN.InputActivePowerVariableLimitsConstraint, PUMPED_META)
    turbine_limit =
        _hydro_constraint(o, PSIN.OutputActivePowerVariableLimitsConstraint, PUMPED_META)
    for t in (1, 30)
        period = t <= 24 ? 1 : 2
        @test JuMP.normalized_coefficient(
            pump_limit["pumped", t],
            build_charge["pumped", period],
        ) ≈ -HYDRO_AVAILABILITY
        @test JuMP.normalized_coefficient(
            pump_limit["pumped", t],
            o.build_power["pumped", period],
        ) == 0.0
        @test JuMP.normalized_coefficient(
            turbine_limit["pumped", t],
            o.build_power["pumped", period],
        ) ≈ -HYDRO_AVAILABILITY
    end

    fixed = _pumped_objects(
        _pumped_model(;
            investment=ContinuousAsymmetricInvestment,
            capital_costs=PSIP.HydroCapitalCost(;
                turbine_capital_cost=PSY.LinearCurve(0.0),
            ),
        );
        investment=investment,
    )
    factors = _cost_factors(o.container)
    @test _objective_coefficient(o, o.build_power["pumped", 1]) -
          _objective_coefficient(fixed, fixed.build_power["pumped", 1]) ≈
          factors.capital * discharge_cost
    @test _objective_coefficient(o, build_charge["pumped", 1]) ≈
          factors.capital * charge_cost
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

@testset "Discrete hydro investment" begin
    turbine = (BuildCapacity, CapacityAdditions, 25.0)
    power = (BuildPowerCapacity, PowerCapacityAdditions, 25.0)
    reservoir = (BuildEnergyCapacity, EnergyCapacityAdditions, 150.0)
    pump = (BuildChargeCapacity, ChargeCapacityAdditions, 10.0)
    storage_capital_costs = PSIP.HydroCapitalCost(;
        pump_capital_cost=PSY.LinearCurve(3.0e5),
        turbine_capital_cost=PSY.LinearCurve(1.0e6),
        reservoir_capital_cost=PSY.LinearCurve(2.0e4),
        interconnection_cost=0.0,
    )
    reservoir_capital_costs = PSIP.HydroCapitalCost(;
        pump_capital_cost=PSY.LinearCurve(0.0),
        turbine_capital_cost=PSY.LinearCurve(1.0e6),
        reservoir_capital_cost=PSY.LinearCurve(2.0e4),
        interconnection_cost=0.0,
    )
    for (technology_type, name, operation, portfolio, investment, continuous, builds) in (
        (
            HYDRO_ROR_TYPE,
            "hydro",
            BasicDispatch,
            _ror_portfolio,
            IntegerInvestment,
            ContinuousInvestment,
            [turbine],
        ),
        (
            HYDRO_ROR_TYPE,
            "hydro",
            BasicDispatch,
            _ror_portfolio,
            BinaryInvestment,
            ContinuousInvestment,
            [turbine],
        ),
        (
            RESERVOIR_TYPE,
            "reservoir",
            ReservoirDispatch,
            () -> _reservoir_portfolio(; capital_costs=reservoir_capital_costs),
            IntegerInvestment,
            ContinuousInvestment,
            [turbine, reservoir],
        ),
        (
            RESERVOIR_TYPE,
            "reservoir",
            ReservoirDispatch,
            () -> _reservoir_portfolio(; capital_costs=reservoir_capital_costs),
            BinaryInvestment,
            ContinuousInvestment,
            [turbine, reservoir],
        ),
        (
            PUMPED_TYPE,
            "pumped",
            CyclicalStorageDispatch,
            () -> _pumped_portfolio(; capital_costs=storage_capital_costs),
            IntegerInvestment,
            ContinuousInvestment,
            [power, reservoir],
        ),
        (
            PUMPED_TYPE,
            "pumped",
            CyclicalStorageDispatch,
            () -> _pumped_portfolio(; capital_costs=storage_capital_costs),
            BinaryInvestment,
            ContinuousInvestment,
            [power, reservoir],
        ),
        (
            PUMPED_TYPE,
            "pumped",
            CyclicalStorageDispatch,
            () -> _pumped_portfolio(; capital_costs=storage_capital_costs),
            IntegerAsymmetricInvestment,
            ContinuousAsymmetricInvestment,
            [power, reservoir, pump],
        ),
    )
        models = map((investment, continuous)) do formulation
            p = portfolio()
            technology = PSIP.get_technology(technology_type, p, name)
            PSIP.set_unit_size!(technology, turbine[3] * u"MW")
            PSIP.set_unit_size_reservoir!(technology, reservoir[3] * u"MWh")
            PSIP.set_unit_size_pump!(technology, pump[3] * u"MW")
            return _build_hydro_model(
                _hydro_test_model(
                    p,
                    HYDRO_DAYS,
                    technology_type,
                    name,
                    operation;
                    investment=formulation,
                ),
            )
        end
        container, continuous_container = PSIN.get_optimization_container.(models)
        meta, continuous_meta = string.((investment, continuous))
        for (build_type, additions_type, unit_size) in builds
            build = PSIN.get_variable(container, build_type(), technology_type, meta)
            additions =
                PSIN.get_expression(container, additions_type(), technology_type, meta)
            @test JuMP.coefficient(additions[name, 1], build[name, 1]) == unit_size
            if investment == BinaryInvestment
                @test JuMP.is_binary(build[name, 1])
                single_unit = PSIN.get_constraint(
                    container,
                    PSIN.SingleUnitInvestmentConstraint(),
                    technology_type,
                    "$(meta)_$(nameof(build_type))",
                )
                @test JuMP.normalized_rhs(single_unit[name]) == 1.0
            else
                @test JuMP.is_integer(build[name, 1])
            end
            continuous_build = PSIN.get_variable(
                continuous_container,
                build_type(),
                technology_type,
                continuous_meta,
            )
            @test _objective_coefficient((container=container,), build[name, 1]) ≈
                  unit_size * _objective_coefficient(
                (container=continuous_container,),
                continuous_build[name, 1],
            )
        end
        @test solve!(first(models)) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    end
end

@testset "Pumped hydro in requirements" begin
    o = _pumped_objects(_pumped_model(; existing=true, _hydro_requirements(10.0)...))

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
        @test JuMP.coefficient(demand["hydro_share", 1], o.pump["pumped", t]) == 365.0
        @test JuMP.coefficient(demand["hydro_share", 1], o.turbine["pumped", t]) == -365.0
        @test JuMP.coefficient(generation["hydro_share", 1], o.pump["pumped", t]) == 0.0
        @test JuMP.coefficient(generation["hydro_share", 1], o.turbine["pumped", t]) == 0.0
    end

    for (requirement_type, name) in (
        (PSIP.MinimumCapacityRequirements, "minimum_capacity"),
        (PSIP.MaximumCapacityRequirements, "maximum_capacity"),
    )
        capacity = PSIN.get_constraint(
            o.container,
            CapacityRequirementConstraint(),
            requirement_type,
        )
        func = JuMP.constraint_object(capacity[name, 1]).func
        @test JuMP.coefficient(func, o.build_power["pumped", 1]) == 1.0
        @test JuMP.coefficient(func, o.build_energy["pumped", 1]) == 0.0
    end
end

@testset "Pumped hydro retirements" begin
    p = _pumped_portfolio(; existing=true)
    PSIP.add_supplemental_attribute!(
        p,
        PSIP.get_technology(PUMPED_TYPE, p, "pumped"),
        PSIP.RetirementPotential(;
            eligible_generators=["pumped1"],
            retirement_cost=PSY.LinearCurve(0.0),
        ),
    )
    m = _hydro_test_model(p, HYDRO_DAYS, PUMPED_TYPE, "pumped", CyclicalStorageDispatch)
    @test occursin(
        "Retirements are not supported for pumped hydro technology pumped",
        build_expecting_failure(m),
    )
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

@testset "Reservoir hydro limits and reservoir balance" begin
    o = _reservoir_objects(_reservoir_model(; existing=true))
    existing_energy = HYDRO_EXISTING_MW * RESERVOIR_DURATION_HOURS.min

    turbine_limit = _hydro_constraint(o, PSIN.ActivePowerLimitsConstraint, RESERVOIR_META)
    balance = _hydro_constraint(o, PSIN.EnergyBalanceConstraint, RESERVOIR_META)
    level_ub =
        _hydro_constraint(o, PSIN.StateOfChargeLimitsConstraint, "$(RESERVOIR_META)_ub")
    level_lb =
        _hydro_constraint(o, PSIN.StateOfChargeLimitsConstraint, "$(RESERVOIR_META)_lb")
    min_outflow = _hydro_constraint(o, PSIN.HydroMinimumOutflowConstraint, RESERVOIR_META)
    ramp_up = _hydro_constraint(o, PSIN.RampRateConstraint, "$(RESERVOIR_META)_up")
    ramp_dn = _hydro_constraint(o, PSIN.RampRateConstraint, "$(RESERVOIR_META)_dn")
    for t in 1:48
        period = t <= 24 ? 1 : 2
        inflow = RESERVOIR_INFLOW[mod1(t, 24)]
        previous = t in (1, 25) ? t + 23 : t - 1

        @test JuMP.normalized_coefficient(
            turbine_limit["reservoir", t],
            o.build_power["reservoir", period],
        ) ≈ -HYDRO_AVAILABILITY
        @test JuMP.normalized_rhs(turbine_limit["reservoir", t]) ≈
              HYDRO_AVAILABILITY * HYDRO_EXISTING_MW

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

    duration_lb = _hydro_constraint(
        o,
        PSIN.StorageDurationLowerBoundConstraint,
        "ContinuousInvestment",
    )
    duration_ub = _hydro_constraint(
        o,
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
    cost = 1.0e6
    fixed = _reservoir_objects(
        _reservoir_model(;
            capital_costs=PSIP.HydroCapitalCost(;
                turbine_capital_cost=PSY.LinearCurve(0.0),
            ),
        ),
    )
    o = _reservoir_objects(
        _reservoir_model(;
            capital_costs=PSIP.HydroCapitalCost(;
                pump_capital_cost=PSY.LinearCurve(0.0),
                turbine_capital_cost=PSY.LinearCurve(cost),
                reservoir_capital_cost=PSY.LinearCurve(2.0e4),
                interconnection_cost=1000.0,
            ),
            pump_capacity_ratio=0.5,
        ),
    )
    factors = _cost_factors(o.container)
    @test _objective_coefficient(o, o.build_power["reservoir", 1]) -
          _objective_coefficient(fixed, fixed.build_power["reservoir", 1]) ≈
          factors.capital * (cost + 1000.0)
    @test _objective_coefficient(o, o.build_energy["reservoir", 1]) ≈
          factors.capital * 2.0e4
    @test _objective_coefficient(o, o.turbine["reservoir", 1]) ≈
          factors.variable * HYDRO_VARIABLE_COST
    @test _objective_coefficient(o, o.spill["reservoir", 1]) ≈
          factors.variable * RESERVOIR_SPILLAGE_COST
end

@testset "Reservoir hydro in requirements" begin
    o = _reservoir_objects(_reservoir_model(; existing=true, _hydro_requirements(10.0)...))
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
    @test JuMP.coefficient(generation["hydro_share", 1], o.turbine["reservoir", 3]) == 365.0
    for (requirement_type, name) in (
        (PSIP.MinimumCapacityRequirements, "minimum_capacity"),
        (PSIP.MaximumCapacityRequirements, "maximum_capacity"),
    )
        capacity = PSIN.get_constraint(
            o.container,
            CapacityRequirementConstraint(),
            requirement_type,
        )
        func = JuMP.constraint_object(capacity[name, 1]).func
        @test JuMP.coefficient(func, o.build_power["reservoir", 1]) == 1.0
        @test JuMP.coefficient(func, o.build_energy["reservoir", 1]) == 0.0
    end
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

@testset "Linked pumped hydro" begin
    meta = "LinkedStorageDispatch"
    m = _pumped_model(;
        operation_formulation=LinkedStorageDispatch,
        period_sequences=[fill(1, 365), fill(2, 365)],
    )
    o = _pumped_objects(m, meta)
    func =
        JuMP.constraint_object(
            _hydro_constraint(o, PSIN.EnergyBalanceConstraint, meta)["pumped", 25],
        ).func
    @test JuMP.coefficient(func, o.reservoir["pumped", 48]) == 0.0
    @test JuMP.coefficient(func, o.pump["pumped", 25]) ≈ -PUMPED_EFFICIENCY

    ub = _hydro_constraint(o, InterPeriodStateOfChargeConstraint, "$(meta)_ub")
    func = JuMP.constraint_object(ub["pumped", 2]).func
    @test JuMP.coefficient(func, o.build_energy["pumped", 1]) ≈ -PUMPED_LEVELS.max
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

function _dry_season_output(m, meta)
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    o = _reservoir_objects(m, meta)
    return sum(JuMP.value(o.turbine["reservoir", t]) for t in 25:48)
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
    sequences = [[fill(1, 182); fill(2, 183)], fill(3, 365)]
    linked = _dry_season_output(
        model(LinkedReservoirDispatch, sequences),
        "LinkedReservoirDispatch",
    )
    cyclic = _dry_season_output(model(ReservoirDispatch, Vector{Int}[]), RESERVOIR_META)
    @test cyclic <= 24 * dry_inflow * capacity + 1e-6
    @test linked > 24 * dry_inflow * capacity + 1.0
end
