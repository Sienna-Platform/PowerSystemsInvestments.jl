const LINKED_PERIODS = [(Date(Month(1), Year(2030)), Date(Month(12), Year(2034)))]
const LINKED_STORAGE_TYPE = PSIP.StorageTechnology{EnergyReservoirStorage}
const LINKED_META = "LinkedStorageDispatch"
const LINKED_SEQUENCE = [repeat([1, 2], 182); 1]
const LINKED_POWER_MW = 20.0

function _linked_storage_model(;
    formulation=LinkedStorageDispatch,
    period_sequences=[LINKED_SEQUENCE],
    feasibility=false,
    level_limits=(min=0.0, max=1.0),
    build_status=IOM.ModelBuildStatus.BUILT,
)
    days = [
        collect(DateTime(2030, 1, 1):Hour(1):DateTime(2030, 1, 1, 23)),
        collect(DateTime(2030, 1, 2):Hour(1):DateTime(2030, 1, 2, 23)),
    ]
    feasibility_days =
        feasibility ? [collect(DateTime(2030, 7, 1):Hour(1):DateTime(2030, 7, 1, 23))] :
        Vector{DateTime}[]
    zone = test_zone("Zone_1")
    financial_data() = TechnologyFinancialData(;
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
    thermal(name, cost, limit) = SupplyTechnology{ThermalStandard}(;
        name=name,
        available=true,
        region=[zone],
        power_systems_type="ThermalStandard",
        prime_mover_type=PrimeMovers.ST,
        fuel=[ThermalFuels.COAL],
        capital_costs=PSIP.CapitalCost(LinearCurve(1000.0), 0.0),
        operation_costs=ThermalGenerationCost(;
            variable_operation_cost=CostCurve(LinearCurve(cost)),
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
        capacity_limits=(min=0.0, max=limit),
        financial_data=financial_data(),
    )
    storage = LINKED_STORAGE_TYPE(;
        name="battery",
        available=true,
        region=[zone],
        power_systems_type="EnergyReservoirStorage",
        prime_mover_type=PrimeMovers.BT,
        storage_tech=StorageTech.LIB,
        capacity_limits_discharge=(min=LINKED_POWER_MW, max=LINKED_POWER_MW),
        capacity_limits_energy=(min=0.0, max=5000.0),
        efficiency=(in=0.9, out=0.9),
        storage_level_limits=level_limits,
        capital_costs=PSIP.StorageCapitalCost(;
            charge_capital_cost=LinearCurve(0.0),
            discharge_capital_cost=LinearCurve(1000.0),
            energy_capital_cost=LinearCurve(100.0),
            interconnection_cost=0.0,
        ),
        operation_costs=StorageCost(;
            charge_variable_cost=CostCurve(LinearCurve(0.0)),
            discharge_variable_cost=CostCurve(LinearCurve(0.0)),
            fixed=0.0,
        ),
        financial_data=financial_data(),
    )
    demand = ProjectedDemand{PowerLoad}(;
        financial_data=financial_data(),
        name="demand",
        available=true,
        region=[zone],
        power_systems_type="PowerLoad",
        peak_demand_mw=100.0,
        conformity=PSY.LoadConformity.NON_CONFORMING,
    )
    portfolio = Portfolio()
    PSIP.add_topology!(portfolio, zone)
    for technology in
        (thermal("cheap", 10.0, 60.0), thermal("peaker", 100.0, 100.0), storage, demand)
        PSIP.add_technology!(portfolio, technology)
    end
    for (rep_day, (day, level)) in enumerate(zip([days; feasibility_days], (0.3, 1.0, 1.0)))
        PSIP.add_time_series!(
            portfolio,
            demand,
            SingleTimeSeries(; name="ops_demand", data=TimeArray(day, fill(level, 24)));
            features=Dict("year" => "2030", "rep_day" => rep_day),
        )
    end

    template = InvestmentModelTemplate(
        DiscountedCashFlow(Year(2025), LINKED_PERIODS),
        OperationalRepresentativeDays(
            days,
            [183.0, 182.0];
            period_sequences=period_sequences,
        ),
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
    for name in ("cheap", "peaker")
        set_technology_model!(
            template,
            [name],
            PSIP.SupplyTechnology{ThermalStandard},
            ContinuousInvestment,
            BasicDispatch,
            BasicDispatchFeasibility,
        )
    end
    set_technology_model!(
        template,
        ["battery"],
        LINKED_STORAGE_TYPE,
        ContinuousInvestment,
        formulation,
        BasicDispatchFeasibility,
    )
    m = DecisionModel{SingleInstanceSolve}(
        template,
        portfolio;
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

function _linked_objects(m)
    container = PSIN.get_optimization_container(m)
    variable(variable_type) =
        PSIN.get_variable(container, variable_type, LINKED_STORAGE_TYPE, LINKED_META)
    constraint(meta) = PSIN.get_constraint(
        container,
        InterPeriodStateOfChargeConstraint(),
        LINKED_STORAGE_TYPE,
        "$(LINKED_META)_$(meta)",
    )
    return (
        container=container,
        level=variable(StateOfChargeVariable()),
        inter=variable(InterPeriodStateOfChargeVariable()),
        level_max=variable(IntraPeriodMaxStateOfChargeVariable()),
        level_min=variable(IntraPeriodMinStateOfChargeVariable()),
        charge=variable(ActiveInPowerVariable()),
        discharge=variable(ActiveOutPowerVariable()),
        build_energy=PSIN.get_variable(
            container,
            BuildEnergyCapacity(),
            LINKED_STORAGE_TYPE,
            "ContinuousInvestment",
        ),
        constraint=constraint,
    )
end

@testset "Linked storage constraints" begin
    o = _linked_objects(_linked_storage_model())
    balance = PSIN.get_constraint(
        o.container,
        PSIN.EnergyBalanceConstraint(),
        LINKED_STORAGE_TYPE,
        LINKED_META,
    )
    for t in (1, 25)
        func = JuMP.constraint_object(balance["battery", t]).func
        @test JuMP.coefficient(func, o.level["battery", t]) == 1.0
        @test JuMP.coefficient(func, o.level["battery", t + 23]) == 0.0
        @test JuMP.coefficient(func, o.charge["battery", t]) ≈ -0.9
    end
    func = JuMP.constraint_object(balance["battery", 2]).func
    @test JuMP.coefficient(func, o.level["battery", 1]) == -1.0

    @test axes(o.inter, 2) == 1:365
    link, lb, ub = o.constraint("link"), o.constraint("lb"), o.constraint("ub")
    for (n, op_ix) in enumerate(LINKED_SEQUENCE)
        func = JuMP.constraint_object(link["battery", n]).func
        next = mod1(n + 1, 365)
        @test JuMP.coefficient(func, o.inter["battery", next]) == 1.0
        @test JuMP.coefficient(func, o.inter["battery", n]) == -1.0
        @test JuMP.coefficient(func, o.level["battery", 24 * op_ix]) == -1.0

        func = JuMP.constraint_object(lb["battery", n]).func
        @test JuMP.coefficient(func, o.level_min["battery", op_ix]) == 1.0
        func = JuMP.constraint_object(ub["battery", n]).func
        @test JuMP.coefficient(func, o.level_max["battery", op_ix]) == 1.0
        @test JuMP.coefficient(func, o.build_energy["battery", 1]) == -1.0
    end
    @test JuMP.lower_bound(o.level_max["battery", 1]) == 0.0
    @test JuMP.upper_bound(o.level_min["battery", 1]) == 0.0
    @test !JuMP.has_lower_bound(o.level["battery", 1])
    @test isempty(axes(o.constraint("cycle"), 2))
end

@testset "Linked storage moves energy between days" begin
    m = _linked_storage_model()
    o = _linked_objects(m)
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    value(variable, steps) = [JuMP.value(variable["battery", t]) for t in steps]
    @test sum(value(o.charge, 1:24)) > 1.0
    @test sum(value(o.discharge, 25:48)) > 1.0
    @test JuMP.value(o.level["battery", 24]) > 1.0
    @test JuMP.value(o.level["battery", 48]) < -1.0
    energy = JuMP.value(o.build_energy["battery", 1])
    inter = value(o.inter, 1:365)
    for (n, op_ix) in enumerate(LINKED_SEQUENCE)
        levels = inter[n] .+ value(o.level, (24 * op_ix - 23):(24 * op_ix))
        @test all(-1e-6 .<= levels .<= energy + 1e-6)
    end

    results = InvestmentProblemResults(m)
    key =
        PSIN.VariableKey(InterPeriodStateOfChargeVariable, LINKED_STORAGE_TYPE, LINKED_META)
    inter_df = read_variable(results, key)
    @test size(inter_df, 1) == 365
    @test first(inter_df.DateTime) == DateTime(2030, 1, 1)
    @test inter_df.DateTime[2] == DateTime(2030, 1, 2)
end

@testset "Linked storage on a feasibility day" begin
    o = _linked_objects(_linked_storage_model(; feasibility=true))
    cycle, range = o.constraint("cycle"), o.constraint("range")
    @test axes(cycle, 2) == [3]
    func = JuMP.constraint_object(cycle["battery", 3]).func
    @test JuMP.coefficient(func, o.level["battery", 72]) == 1.0
    func = JuMP.constraint_object(range["battery", 3]).func
    @test JuMP.coefficient(func, o.level_max["battery", 3]) == 1.0
    @test JuMP.coefficient(func, o.level_min["battery", 3]) == -1.0
    @test JuMP.coefficient(func, o.build_energy["battery", 1]) == -1.0
end

@testset "Linked storage needs a period sequence" begin
    _linked_storage_model(;
        period_sequences=Vector{Int}[],
        build_status=IOM.ModelBuildStatus.FAILED,
    )
end

@testset "Storage level limits" begin
    limits = (min=0.1, max=0.8)
    o = _linked_objects(_linked_storage_model(; level_limits=limits))
    for (meta, fraction) in (("lb", limits.min), ("ub", limits.max))
        func = JuMP.constraint_object(o.constraint(meta)["battery", 1]).func
        @test JuMP.coefficient(func, o.build_energy["battery", 1]) ≈ -fraction
    end

    m = _linked_storage_model(; formulation=CyclicalStorageDispatch, level_limits=limits)
    container = PSIN.get_optimization_container(m)
    level = PSIN.get_variable(
        container,
        StateOfChargeVariable(),
        LINKED_STORAGE_TYPE,
        "CyclicalStorageDispatch",
    )
    build_energy = PSIN.get_variable(
        container,
        BuildEnergyCapacity(),
        LINKED_STORAGE_TYPE,
        "ContinuousInvestment",
    )
    for (meta, fraction) in (("lb", limits.min), ("ub", limits.max))
        constraint = PSIN.get_constraint(
            container,
            PSIN.StateOfChargeLimitsConstraint(),
            LINKED_STORAGE_TYPE,
            "CyclicalStorageDispatch_$(meta)",
        )
        func = JuMP.constraint_object(constraint["battery", 5]).func
        @test JuMP.coefficient(func, level["battery", 5]) == 1.0
        @test JuMP.coefficient(func, build_energy["battery", 1]) ≈ -fraction
    end
end

@testset "Linked storage with runs of the same day" begin
    m = _linked_storage_model(; period_sequences=[[fill(1, 183); fill(2, 182)]])
    o = _linked_objects(m)
    @test axes(o.inter, 2) == 1:2
    for (k, op_ix, count) in ((1, 1, 183), (2, 2, 182))
        last_step = 24 * op_ix
        func = JuMP.constraint_object(o.constraint("link")["battery", k]).func
        @test JuMP.coefficient(func, o.inter["battery", mod1(k + 1, 2)]) == 1.0
        @test JuMP.coefficient(func, o.inter["battery", k]) == -1.0
        @test JuMP.coefficient(func, o.level["battery", last_step]) == -count
        func = JuMP.constraint_object(o.constraint("lb")["battery", k]).func
        @test JuMP.coefficient(func, o.level["battery", last_step]) == 0.0
        for meta in ("lb_end", "ub_end")
            func = JuMP.constraint_object(o.constraint(meta)["battery", k]).func
            @test JuMP.coefficient(func, o.level["battery", last_step]) == count - 1
        end
    end

    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    energy = JuMP.value(o.build_energy["battery", 1])
    for (k, op_ix, count) in ((1, 1, 183), (2, 2, 182))
        start = JuMP.value(o.inter["battery", k])
        change = JuMP.value(o.level["battery", 24 * op_ix])
        within = [JuMP.value(o.level["battery", t]) for t in (24 * op_ix - 23):(24 * op_ix)]
        for day in 0:(count - 1)
            @test all(-1e-6 .<= start + day * change .+ within .<= energy + 1e-6)
        end
    end
    inter_df = read_variable(
        InvestmentProblemResults(m),
        PSIN.VariableKey(
            InterPeriodStateOfChargeVariable,
            LINKED_STORAGE_TYPE,
            LINKED_META,
        ),
    )
    @test inter_df.DateTime == [DateTime(2030, 1, 1), DateTime(2030, 1, 1) + Day(183)]
end
