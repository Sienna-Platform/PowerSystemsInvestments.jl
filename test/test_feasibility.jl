const FEASIBILITY_DAY = collect(DateTime(2030, 7, 15, 0):Hour(1):DateTime(2030, 7, 15, 23))
const FEASIBILITY_DEMAND = 100.0

# 2-zone portfolio with one feasibility day after the two operational days. The feasibility
# day needs the demand and wind time series of every representative period.
function _feasibility_portfolio()
    p, op_days = test_2_zone_portfolio()
    feasibility_rep_day = length(op_days) + 1
    for name in ["demand1", "demand2"]
        demand = PSIP.get_technology(PSIP.ProjectedDemand{PSY.PowerLoad}, p, name)
        PSIP.add_time_series!(
            p,
            demand,
            SingleTimeSeries(;
                name="ops_demand",
                # Demand series are normalized to the peak demand
                data=TimeArray(
                    FEASIBILITY_DAY,
                    fill(FEASIBILITY_DEMAND / PSIP.get_peak_demand_mw(p, demand), 24),
                ),
            );
            features=Dict("year" => "2030", "rep_day" => feasibility_rep_day),
        )
    end
    wind = PSIP.get_technology(PSIP.SupplyTechnology{PSY.RenewableDispatch}, p, "wind")
    PSIP.add_time_series!(
        p,
        wind,
        SingleTimeSeries(;
            name="ops_variable_cap_factor",
            data=TimeArray(FEASIBILITY_DAY, fill(0.3, 24)),
        );
        features=Dict("year" => "2030", "rep_day" => feasibility_rep_day),
    )
    return p, op_days
end

function _feasibility_model(
    p,
    op_days,
    transport_model,
    demand_names,
    branches;
    storage=false,
    thermal_formulation=BasicDispatch,
    demand_formulation=BasicDispatch,
)
    periods = [
        (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
        (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
    ]
    template = InvestmentModelTemplate(
        DiscountedCashFlow(Year(2025), periods),
        OperationalRepresentativeDays(op_days, [365, 365]),
        RepresentativePeriods([FEASIBILITY_DAY]),
        transport_model,
    )
    set_technology_model!(
        template,
        demand_names,
        PSIP.ProjectedDemand{PSY.PowerLoad},
        StaticLoadInvestment,
        demand_formulation,
        BasicDispatchFeasibility,
    )
    set_technology_model!(
        template,
        ["cheap_thermal", "expensive_thermal"],
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        ContinuousInvestment,
        thermal_formulation,
        BasicDispatchFeasibility,
    )
    set_technology_model!(
        template,
        ["wind"],
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    if storage
        set_technology_model!(
            template,
            ["test_storage"],
            PSIP.StorageTechnology{PSY.EnergyReservoirStorage},
            ContinuousInvestment,
            CyclicalStorageDispatch,
            BasicDispatchFeasibility,
        )
    end
    for (names, branch_type) in branches
        set_technology_model!(
            template,
            names,
            branch_type,
            ContinuousInvestment,
            BasicDispatch,
            BasicDispatchFeasibility,
        )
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

_first_feasibility_step(container) =
    first(PSIN.get_feasibility_time_steps(IOM.get_time_mapping(container)))

function _nodal_feasibility_model(transport)
    p, op_days = _feasibility_portfolio()
    nodes = [
        test_node(
            "Node_$i",
            100 + i;
            bus_type=i == 1 ? PSY.ACBusTypes.REF : PSY.ACBusTypes.PQ,
        ) for i in 1:2
    ]
    for node in nodes
        PSIP.add_topology!(p, node)
    end
    supply = [
        (PSIP.SupplyTechnology{PSY.ThermalStandard}, "cheap_thermal"),
        (PSIP.SupplyTechnology{PSY.ThermalStandard}, "expensive_thermal"),
        (PSIP.SupplyTechnology{PSY.RenewableDispatch}, "wind"),
    ]
    for (technology_type, name) in supply
        PSIP.set_region!(PSIP.get_technology(technology_type, p, name), [nodes[1]])
    end
    for (name, node) in zip(["demand1", "demand2"], nodes)
        demand = PSIP.get_technology(PSIP.ProjectedDemand{PSY.PowerLoad}, p, name)
        PSIP.set_region!(demand, [node])
    end
    branch_type = PSIP.NodalACTransportTechnology{PSY.ACBranch}
    line = branch_type(;
        name="line",
        start_node=nodes[1],
        end_node=nodes[2],
        reactance=0.1 * 230.0^2,
        voltage=230.0,
        capacity_limits=(min=0, max=5000),
        capital_costs=PSIP.CapitalCost(LinearCurve(5000.0), 0.0),
        available=true,
        power_systems_type="ACBranch",
        financial_data=PSIP.TechnologyFinancialData(;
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
    PSIP.add_technology!(p, line)
    m = _feasibility_model(
        p,
        op_days,
        TransportModel(transport),
        ["demand1", "demand2"],
        [(["line"], branch_type)],
    )
    return m, branch_type
end

@testset "Feasibility periods in a single region" begin
    p, op_days = _feasibility_portfolio()
    m = _feasibility_model(
        p,
        op_days,
        TransportModel(SingleRegionBalanceModel),
        ["demand1"],
        [(["test_branch"], PSIP.AggregateTransportTechnology{PSY.ACBranch})],
    )
    container = PSIN.get_optimization_container(m)
    t = _first_feasibility_step(container)
    thermal_type = PSIP.SupplyTechnology{PSY.ThermalStandard}
    wind_type = PSIP.SupplyTechnology{PSY.RenewableDispatch}
    balance =
        PSIN.get_constraint(container, PSIN.SingleRegionBalanceConstraint(), PSIP.Portfolio)
    dispatch = PSIN.get_variable(
        container,
        PSIN.ActivePowerVariable(),
        thermal_type,
        "BasicDispatch",
    )
    @test JuMP.normalized_rhs(balance[t]) ≈ FEASIBILITY_DEMAND
    @test JuMP.normalized_coefficient(balance[t], dispatch["cheap_thermal", t]) == 1.0
    wind_build = PSIN.get_variable(
        container,
        PSIN.BuildCapacity(),
        wind_type,
        "ContinuousInvestment",
    )
    wind_limit = PSIN.get_constraint(
        container,
        PSIN.ActivePowerLimitsConstraint(),
        wind_type,
        "BasicDispatch",
    )
    # Wind is limited by the feasibility day's capacity factor and its availability
    wind = PSIP.get_technology(wind_type, p, "wind")
    @test JuMP.normalized_coefficient(wind_limit["wind", t], wind_build["wind", 1]) ≈
          -0.3 * PSIN.get_availability(wind)
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

@testset "Feasibility periods with thermal commitment" begin
    p, op_days = _feasibility_portfolio()
    m = _feasibility_model(
        p,
        op_days,
        TransportModel(SingleRegionBalanceModel),
        ["demand1"],
        [];
        thermal_formulation=ContinuousThermalCommitment,
    )
    container = PSIN.get_optimization_container(m)
    t = _first_feasibility_step(container)
    thermal_type = PSIP.SupplyTechnology{PSY.ThermalStandard}
    meta = string(ContinuousThermalCommitment)
    committed =
        PSIN.get_variable(container, PSIN.CommittedCapacityVariable(), thermal_type, meta)
    build = PSIN.get_variable(
        container,
        PSIN.BuildCapacity(),
        thermal_type,
        "ContinuousInvestment",
    )
    min_down =
        PSIN.get_constraint(container, PSIN.MinimumDownTimeConstraint(), thermal_type, meta)
    @test JuMP.normalized_coefficient(
        min_down["cheap_thermal", t],
        build["cheap_thermal", 1],
    ) < 0.0
    tracking = PSIN.get_constraint(
        container,
        PSIN.CommittedCapacityTrackingConstraint(),
        thermal_type,
        meta,
    )
    # The feasibility day is cyclic like the operational days
    @test JuMP.normalized_coefficient(
        tracking["cheap_thermal", t],
        committed["cheap_thermal", t + length(FEASIBILITY_DAY) - 1],
    ) == -1.0
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

@testset "Feasibility periods in zones with transmission" begin
    p, op_days = _feasibility_portfolio()
    branch_type = PSIP.AggregateTransportTechnology{PSY.ACBranch}
    storage_type = PSIP.StorageTechnology{PSY.EnergyReservoirStorage}
    m = _feasibility_model(
        p,
        op_days,
        TransportModel(MultiRegionBalanceModel),
        ["demand1", "demand2"],
        [(["test_branch"], branch_type)];
        storage=true,
    )
    container = PSIN.get_optimization_container(m)
    t = _first_feasibility_step(container)
    zones = PSY.get_name.(PSIP.get_topologies(PSY.Area, p))
    balance =
        PSIN.get_constraint(container, PSIN.MultiRegionBalanceConstraint(), PSIP.Portfolio)
    flow = PSIN.get_variable(
        container,
        PSIN.FlowActivePowerVariable(),
        branch_type,
        "BasicDispatch",
    )
    for zone in zones
        @test JuMP.normalized_rhs(balance[zone, t]) ≈ FEASIBILITY_DEMAND
    end
    @test all(
        !iszero(JuMP.normalized_coefficient(balance[zone, t], flow["test_branch", t])) for
        zone in zones
    )
    branch_build = PSIN.get_variable(
        container,
        PSIN.BuildCapacity(),
        branch_type,
        "ContinuousInvestment",
    )
    flow_limit = PSIN.get_constraint(
        container,
        PSIN.ActivePowerLimitsConstraint(),
        branch_type,
        "BasicDispatch",
    )
    @test JuMP.normalized_coefficient(
        flow_limit["test_branch", t],
        branch_build["test_branch", 1],
    ) == -1.0
    for (constraint_type, meta) in (
        (PSIN.OutputActivePowerVariableLimitsConstraint(), "CyclicalStorageDispatch"),
        (PSIN.InputActivePowerVariableLimitsConstraint(), "CyclicalStorageDispatch"),
        (PSIN.StateOfChargeLimitsConstraint(), "CyclicalStorageDispatch_ub"),
        (PSIN.StateOfChargeLimitsConstraint(), "CyclicalStorageDispatch_lb"),
    )
        limits = PSIN.get_constraint(container, constraint_type, storage_type, meta)
        @test isassigned(limits, "test_storage", t)
    end
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

@testset "Feasibility periods in nodes with transmission" begin
    # All the supply is at Node_1, so Node_2 can only serve its demand over the line
    m, branch_type = _nodal_feasibility_model(NodalBalanceModel)
    container = PSIN.get_optimization_container(m)
    t = _first_feasibility_step(container)
    balance = PSIN.get_constraint(container, PSIN.NodalBalanceConstraint(), PSIP.Portfolio)
    flow = PSIN.get_variable(
        container,
        PSIN.FlowActivePowerVariable(),
        branch_type,
        "BasicDispatch",
    )
    @test JuMP.normalized_rhs(balance["Node_2", t]) ≈ FEASIBILITY_DEMAND
    @test JuMP.normalized_coefficient(balance["Node_2", t], flow["line", t]) == 1.0
    line_build = PSIN.get_variable(
        container,
        PSIN.BuildCapacity(),
        branch_type,
        "ContinuousInvestment",
    )[
        "line",
        1,
    ]
    for (constraint_type, coefficient) in (
        (PSIN.FlowActivePowerLowerBoundConstraint(), 1.0),
        (PSIN.FlowActivePowerUpperBoundConstraint(), -1.0),
    )
        limit =
            PSIN.get_constraint(container, constraint_type, branch_type, "BasicDispatch")
        @test JuMP.normalized_coefficient(limit["line", t], line_build) == coefficient
    end
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    line_capacity = filter(
        r -> r.name == "line" && r.time_index == 1,
        read_expression(
            m,
            PSIN.ExpressionKey(CumulativeCapacity, branch_type, "ContinuousInvestment"),
        ),
    )
    @test only(line_capacity.value) >= FEASIBILITY_DEMAND - 1e-6
end

@testset "Feasibility periods in nodes with PTDF flows" begin
    m, branch_type = _nodal_feasibility_model(NodalPTDFModel)
    container = PSIN.get_optimization_container(m)
    t = _first_feasibility_step(container)
    line_build = PSIN.get_variable(
        container,
        PSIN.BuildCapacity(),
        branch_type,
        "ContinuousInvestment",
    )[
        "line",
        1,
    ]
    for meta in ("ub", "lb")
        limit = PSIN.get_constraint(container, FlowRateConstraint(), PSIP.Portfolio, meta)
        @test abs(JuMP.normalized_coefficient(limit["line", t], line_build)) == 1.0
    end
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    line_capacity = filter(
        r -> r.name == "line" && r.time_index == 1,
        read_expression(
            m,
            PSIN.ExpressionKey(CumulativeCapacity, branch_type, "ContinuousInvestment"),
        ),
    )
    @test only(line_capacity.value) >= FEASIBILITY_DEMAND - 1e-6
end

@testset "Feasibility periods have no unserved demand" begin
    p, op_days = _feasibility_portfolio()
    m = _feasibility_model(
        p,
        op_days,
        TransportModel(SingleRegionBalanceModel),
        ["demand1"],
        [];
        demand_formulation=UnservedDemandDispatch,
    )
    container = PSIN.get_optimization_container(m)
    unserved = PSIN.get_variable(
        container,
        PSIN.UnservedDemandVariable(),
        PSIP.ProjectedDemand{PSY.PowerLoad},
        "UnservedDemandDispatch",
    )
    @test axes(unserved, 2) ==
          PSIN.get_operational_time_steps(IOM.get_time_mapping(container))
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

@testset "Feasibility periods shift flexible demand" begin
    p, op_days = _feasibility_portfolio()
    demand = PSIP.get_technology(PSIP.ProjectedDemand{PSY.PowerLoad}, p, "demand1")
    PSIP.set_flexible_fraction!(demand, 0.2)
    PSIP.set_max_demand_delay!(demand, 2.0u"hr")
    m = _feasibility_model(
        p,
        op_days,
        TransportModel(SingleRegionBalanceModel),
        ["demand1"],
        [];
        demand_formulation=FlexibleDemandDispatch,
    )
    container = PSIN.get_optimization_container(m)
    time_mapping = IOM.get_time_mapping(container)
    t = _first_feasibility_step(container)
    demand_type = PSIP.ProjectedDemand{PSY.PowerLoad}
    deferred = PSIN.get_variable(
        container,
        PSIN.DemandDeferredVariable(),
        demand_type,
        "FlexibleDemandDispatch",
    )
    @test JuMP.upper_bound(deferred["demand1", t]) ≈ 0.2 * FEASIBILITY_DEMAND
    for constraint_type in (
        PSIN.DemandBacklogConstraint,
        PSIN.DemandDelayConstraint,
        PSIN.DemandAdvanceConstraint,
    )
        constraint = PSIN.get_constraint(
            container,
            constraint_type(),
            demand_type,
            "FlexibleDemandDispatch",
        )
        @test axes(constraint, 2) == IOM.get_time_steps(time_mapping)
    end
    balance =
        PSIN.get_constraint(container, PSIN.SingleRegionBalanceConstraint(), PSIP.Portfolio)
    @test JuMP.normalized_coefficient(balance[t], deferred["demand1", t]) == 1.0
    unserved = PSIN.get_variable(
        container,
        PSIN.UnservedDemandVariable(),
        demand_type,
        "FlexibleDemandDispatch",
    )
    @test axes(unserved, 2) == PSIN.get_operational_time_steps(time_mapping)
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end
