const PIECEWISE_THERMAL_TYPE = PSIP.SupplyTechnology{PSY.ThermalStandard}
const PIECEWISE_NAME = "expensive_thermal"

function _piecewise_model(variable_cost, formulation=BasicDispatch; kwargs...)
    return thermal_test_model(
        formulation;
        operation_cost=ThermalGenerationCost(;
            variable_operation_cost=variable_cost,
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
        kwargs...,
    )
end

function _build_piecewise_model(args...; kwargs...)
    m = _piecewise_model(args...; kwargs...)
    @test build!(m; output_dir=mktempdir(; cleanup=true)) == IOM.ModelBuildStatus.BUILT
    return m
end

function _piecewise_objects(m, formulation)
    container = PSIN.get_optimization_container(m)
    meta = string(formulation)
    variable(variable_type, variable_meta=meta) =
        PSIN.get_variable(container, variable_type, PIECEWISE_THERMAL_TYPE, variable_meta)
    constraint(constraint_type) = PSIN.get_constraint(
        container,
        constraint_type(),
        PIECEWISE_THERMAL_TYPE,
        "$(meta)_ActivePowerVariable",
    )
    return (
        container=container,
        objective=JuMP.objective_function(PSIN.get_jump_model(container)),
        dispatch=variable(ActivePowerVariable()),
        segments=variable(PiecewiseCostSegmentVariable(), "$(meta)_ActivePowerVariable"),
        build=variable(BuildCapacity(), "ContinuousInvestment"),
        output=constraint(PSIN.PiecewiseCostOutputConstraint),
        limit=constraint(PSIN.PiecewiseCostSegmentLimitConstraint),
    )
end

_segment(k) = "$(PIECEWISE_NAME)__segment$(k)"

function _objective_coefficient(m, variable_type, formulation)
    container = PSIN.get_optimization_container(m)
    variable = PSIN.get_variable(
        container,
        variable_type,
        PIECEWISE_THERMAL_TYPE,
        string(formulation),
    )
    return JuMP.coefficient(
        JuMP.objective_function(PSIN.get_jump_model(container)),
        variable[PIECEWISE_NAME, 1],
    )
end

@testset "Piecewise variable costs" begin
    dollar =
        _objective_coefficient(
            _build_piecewise_model(CostCurve(LinearCurve(20.0))),
            ActivePowerVariable(),
            BasicDispatch,
        ) / 20.0
    for curve in (
        PiecewisePointCurve([(0.0, 0.0), (100.0, 2000.0), (200.0, 4500.0)]),
        PiecewiseIncrementalCurve(0.0, [0.0, 100.0, 200.0], [20.0, 25.0]),
        PiecewiseAverageCurve(0.0, [0.0, 100.0, 200.0], [20.0, 22.5]),
    )
        m = _build_piecewise_model(CostCurve(curve))
        o = _piecewise_objects(m, BasicDispatch)
        thermal = PSIP.get_technology(
            PIECEWISE_THERMAL_TYPE,
            PSIN.get_portfolio(m),
            PIECEWISE_NAME,
        )
        availability = PSIN.get_availability(thermal)
        for t in (1, 30)
            period = t <= 24 ? 1 : 2
            @test JuMP.normalized_coefficient(
                o.output[PIECEWISE_NAME, t],
                o.dispatch[PIECEWISE_NAME, t],
            ) == 1.0
            for k in 1:2
                @test JuMP.normalized_coefficient(
                    o.output[PIECEWISE_NAME, t],
                    o.segments[_segment(k), t],
                ) == -1.0
                @test JuMP.normalized_coefficient(
                    o.limit[_segment(k), t],
                    o.build[PIECEWISE_NAME, period],
                ) ≈ -0.5 * availability
            end
        end
        @test JuMP.coefficient(o.objective, o.dispatch[PIECEWISE_NAME, 1]) == 0.0
        @test JuMP.coefficient(o.objective, o.segments[_segment(1), 1]) ≈ 20.0 * dollar
        @test JuMP.coefficient(o.objective, o.segments[_segment(2), 1]) ≈ 25.0 * dollar
        variable_om = PSIN.get_expression(
            o.container,
            VariableOMCost(),
            PIECEWISE_THERMAL_TYPE,
            "BasicDispatch",
        )
        @test JuMP.coefficient(variable_om[PIECEWISE_NAME, 1], o.segments[_segment(2), 1]) ≈
              25.0 * dollar
        @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    end
end

@testset "Piecewise fuel curves" begin
    fuel_price = 3.0
    linear = _build_piecewise_model(
        FuelCurve(;
            fuel_units=PSIP.MMBtu,
            value_curve=LinearCurve(8.0),
            fuel_cost=fuel_price,
        ),
    )
    per_mmbtu =
        _objective_coefficient(linear, ActivePowerVariable(), BasicDispatch) /
        (8.0 * fuel_price)
    m = _build_piecewise_model(
        FuelCurve(;
            fuel_units=PSIP.MMBtu,
            value_curve=PiecewiseIncrementalCurve(0.0, [0.0, 50.0, 200.0], [8.0, 11.0]),
            fuel_cost=fuel_price,
        ),
    )
    o = _piecewise_objects(m, BasicDispatch)
    consumption = PSIN.get_expression(
        o.container,
        FuelConsumptionExpression(),
        PIECEWISE_THERMAL_TYPE,
        "BasicDispatch",
    )
    for (k, heat_rate) in enumerate((8.0, 11.0))
        @test JuMP.coefficient(
            consumption[PIECEWISE_NAME, 1],
            o.segments[_segment(k), 1],
        ) == heat_rate
        @test JuMP.coefficient(o.objective, o.segments[_segment(k), 1]) ≈
              heat_rate * fuel_price * per_mmbtu
    end
    @test JuMP.coefficient(consumption[PIECEWISE_NAME, 1], o.dispatch[PIECEWISE_NAME, 1]) ==
          0.0
    @test JuMP.normalized_coefficient(o.limit[_segment(2), 1], o.build[PIECEWISE_NAME, 1]) ≈
          -0.75 * PSIN.get_availability(
        PSIP.get_technology(PIECEWISE_THERMAL_TYPE, PSIN.get_portfolio(m), PIECEWISE_NAME),
    )
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

@testset "Piecewise variable costs under unit commitment" begin
    formulation = ContinuousThermalCommitment
    build(curve) = _build_piecewise_model(curve, formulation; min_generation_fraction=0.35)
    # 700 USD/h at 35 MW of a 100 MW unit is 7 USD/h per MW committed
    m = build(
        CostCurve(PiecewisePointCurve([(35.0, 700.0), (70.0, 1400.0), (100.0, 2150.0)])),
    )
    o = _piecewise_objects(m, formulation)
    @test _objective_coefficient(m, PSIN.CommittedCapacityVariable(), formulation) ≈
          _objective_coefficient(
        build(CostCurve(LinearCurve(20.0, 7.0))),
        PSIN.CommittedCapacityVariable(),
        formulation,
    )
    committed = PSIN.get_variable(
        o.container,
        PSIN.CommittedCapacityVariable(),
        PIECEWISE_THERMAL_TYPE,
        string(formulation),
    )
    @test JuMP.normalized_coefficient(
        o.output[PIECEWISE_NAME, 5],
        committed[PIECEWISE_NAME, 5],
    ) ≈ -0.35
    for (k, width) in enumerate((0.35, 0.3))
        @test JuMP.normalized_coefficient(
            o.limit[_segment(k), 5],
            committed[PIECEWISE_NAME, 5],
        ) ≈ -width
    end
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

@testset "Piecewise storage costs" begin
    storage_type = PSIP.StorageTechnology{EnergyReservoirStorage}
    p_5bus, op_days = test_2_zone_portfolio()
    storage = PSIP.get_technology(storage_type, p_5bus, "test_storage")
    PSIP.set_operation_costs!(
        storage,
        PSY.StorageCost(;
            charge_variable_cost=CostCurve(LinearCurve(0.0)),
            discharge_variable_cost=CostCurve(
                PiecewiseIncrementalCurve(0.0, [0.0, 25.0, 100.0], [1.0, 3.0]),
            ),
            fixed=0.0,
        ),
    )
    template = InvestmentModelTemplate(
        DiscountedCashFlow(
            Year(2025),
            [
                (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
                (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
            ],
        ),
        OperationalRepresentativeDays(op_days, [365, 365]),
        RepresentativePeriods(Vector{Vector{DateTime}}()),
        TransportModel(SingleRegionBalanceModel),
    )
    set_technology_model!(
        template,
        ["demand1"],
        PSIP.ProjectedDemand{PSY.PowerLoad},
        StaticLoadInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    set_technology_model!(
        template,
        ["cheap_thermal"],
        PIECEWISE_THERMAL_TYPE,
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    set_technology_model!(
        template,
        ["test_storage"],
        storage_type,
        ContinuousInvestment,
        CyclicalStorageDispatch,
        BasicDispatchFeasibility,
    )
    m = DecisionModel{SingleInstanceSolve}(
        template,
        p_5bus;
        optimizer=HiGHS.Optimizer,
        system_to_file=false,
        store_variable_names=true,
    )
    @test build!(m; output_dir=mktempdir(; cleanup=true)) == IOM.ModelBuildStatus.BUILT
    container = PSIN.get_optimization_container(m)
    meta = "CyclicalStorageDispatch_ActiveOutPowerVariable"
    segments =
        PSIN.get_variable(container, PiecewiseCostSegmentVariable(), storage_type, meta)
    @test axes(segments, 1) == ["test_storage__segment1", "test_storage__segment2"]
    @test !PSIN.has_container_key(
        container,
        PiecewiseCostSegmentVariable,
        storage_type,
        "CyclicalStorageDispatch_ActiveInPowerVariable",
    )
    limit = PSIN.get_constraint(
        container,
        PSIN.PiecewiseCostSegmentLimitConstraint(),
        storage_type,
        meta,
    )
    build_power = PSIN.get_variable(
        container,
        BuildPowerCapacity(),
        storage_type,
        "ContinuousInvestment",
    )
    @test JuMP.normalized_coefficient(
        limit["test_storage__segment2", 1],
        build_power["test_storage", 1],
    ) ≈ -0.75
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

@testset "Piecewise costs must be convex" begin
    m = _piecewise_model(
        CostCurve(PiecewiseIncrementalCurve(0.0, [0.0, 100.0, 200.0], [25.0, 20.0])),
    )
    @test occursin("has decreasing slopes", build_expecting_failure(m))
end

function _time_series_operation_cost_model(curves)
    m = _piecewise_model(CostCurve(LinearCurve(0.0)))
    portfolio = PSIN.get_portfolio(m)
    thermal = PSIP.get_technology(PIECEWISE_THERMAL_TYPE, portfolio, PIECEWISE_NAME)
    key = PSIP.add_time_series!(
        portfolio,
        thermal,
        SingleTimeSeries(;
            name="variable_cost",
            data=TimeArray([DateTime(2030), DateTime(2035)], curves),
            resolution=Year(5),
        ),
    )
    PSIP.set_operation_costs!(
        thermal,
        ThermalGenerationCost(;
            variable_operation_cost=CostCurve(
                IS.TimeSeriesPiecewiseIncrementalCurve(key, nothing),
            ),
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
    )
    return m
end

@testset "Piecewise operating costs from a time series" begin
    breakpoints = [0.0, 100.0, 200.0]
    slopes = [[20.0, 25.0], [16.0, 30.0]]
    function segment_costs(m)
        o = _piecewise_objects(m, BasicDispatch)
        return [
            JuMP.coefficient(o.objective, o.segments[_segment(k), t]) for t in (1, 30) for
            k in 1:2
        ]
    end
    static = _build_piecewise_model(
        CostCurve(PiecewiseIncrementalCurve(0.0, breakpoints, first(slopes))),
    )
    m = _time_series_operation_cost_model([
        IS.PiecewiseStepData(breakpoints, s) for s in slopes
    ],)
    @test build!(m; output_dir=mktempdir(; cleanup=true)) == IOM.ModelBuildStatus.BUILT
    @test segment_costs(m) ≈
          segment_costs(static) .* [1.0, 1.0, (last(slopes) ./ first(slopes))...]

    different = _time_series_operation_cost_model([
        IS.PiecewiseStepData(breakpoints, first(slopes)),
        IS.PiecewiseStepData([0.0, 50.0, 200.0], last(slopes)),
    ])
    @test occursin(
        "must have the same breakpoints in every investment period",
        build_expecting_failure(different),
    )
end

function _capital_cost_model(capital_costs)
    m = _piecewise_model(CostCurve(LinearCurve(20.0)))
    PSIP.set_capital_costs!(
        PSIP.get_technology(PIECEWISE_THERMAL_TYPE, PSIN.get_portfolio(m), PIECEWISE_NAME),
        capital_costs,
    )
    return m
end

function _capital_cost_terms(m)
    container = PSIN.get_optimization_container(m)
    return (
        container=container,
        expression=PSIN.get_expression(
            container,
            CapitalCostExpression(),
            PIECEWISE_THERMAL_TYPE,
            "ContinuousInvestment",
        ),
        build=PSIN.get_variable(
            container,
            BuildCapacity(),
            PIECEWISE_THERMAL_TYPE,
            "ContinuousInvestment",
        ),
    )
end

@testset "Piecewise capital costs" begin
    interconnection = 1000.0
    linear = _capital_cost_model(PSIP.CapitalCost(LinearCurve(4.0e5), interconnection))
    @test build!(linear; output_dir=mktempdir(; cleanup=true)) == IOM.ModelBuildStatus.BUILT
    reference = _capital_cost_terms(linear)
    per_dollar = [
        JuMP.coefficient(
            reference.expression[PIECEWISE_NAME, t],
            reference.build[PIECEWISE_NAME, t],
        ) / (4.0e5 + interconnection) for t in 1:2
    ]

    m = _capital_cost_model(
        PSIP.CapitalCost(
            PiecewiseIncrementalCurve(0.0, [0.0, 100.0, 300.0], [4.0e5, 9.0e5]),
            interconnection,
        ),
    )
    @test build!(m; output_dir=mktempdir(; cleanup=true)) == IOM.ModelBuildStatus.BUILT
    o = _capital_cost_terms(m)
    meta = "ContinuousInvestment_BuildCapacity"
    blocks = PSIN.get_variable(
        o.container,
        CapitalCostBlockVariable(),
        PIECEWISE_THERMAL_TYPE,
        meta,
    )
    build_link = PSIN.get_constraint(
        o.container,
        PSIN.CapitalCostBlockBuildConstraint(),
        PIECEWISE_THERMAL_TYPE,
        meta,
    )
    limit = PSIN.get_constraint(
        o.container,
        PSIN.CapitalCostBlockLimitConstraint(),
        PIECEWISE_THERMAL_TYPE,
        meta,
    )
    for t in 1:2
        @test JuMP.coefficient(
            o.expression[PIECEWISE_NAME, t],
            o.build[PIECEWISE_NAME, t],
        ) == 0.0
        @test JuMP.normalized_coefficient(
            build_link[PIECEWISE_NAME, t],
            o.build[PIECEWISE_NAME, t],
        ) == 1.0
        for (k, slope) in enumerate((4.0e5, 9.0e5))
            @test JuMP.normalized_coefficient(
                build_link[PIECEWISE_NAME, t],
                blocks["$(PIECEWISE_NAME)__block$(k)", t],
            ) == -1.0
            @test JuMP.coefficient(
                o.expression[PIECEWISE_NAME, t],
                blocks["$(PIECEWISE_NAME)__block$(k)", t],
            ) ≈ per_dollar[t] * (slope + interconnection)
        end
    end
    for (k, width) in enumerate((100.0, 200.0))
        @test JuMP.normalized_rhs(limit["$(PIECEWISE_NAME)__block$(k)"]) == width
        for t in 1:2
            @test JuMP.normalized_coefficient(
                limit["$(PIECEWISE_NAME)__block$(k)"],
                blocks["$(PIECEWISE_NAME)__block$(k)", t],
            ) == 1.0
        end
    end
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
end

# A piecewise capital cost read from a time series with the 2030 and 2035 curves
function _time_series_capital_cost_model(curves, interconnection)
    m = _piecewise_model(CostCurve(LinearCurve(20.0)))
    portfolio = PSIN.get_portfolio(m)
    technology = PSIP.get_technology(PIECEWISE_THERMAL_TYPE, portfolio, PIECEWISE_NAME)
    key = PSIP.add_time_series!(
        portfolio,
        technology,
        SingleTimeSeries(;
            name="piecewise_capital_cost",
            data=TimeArray([DateTime(2030), DateTime(2035)], curves),
            resolution=Year(5),
        ),
    )
    PSIP.set_capital_costs!(
        technology,
        PSIP.CapitalCost(
            IS.TimeSeriesPiecewiseIncrementalCurve(key, nothing),
            interconnection,
        ),
    )
    return m
end

@testset "Piecewise capital costs from a time series" begin
    interconnection = 1000.0
    linear = _capital_cost_model(PSIP.CapitalCost(LinearCurve(4.0e5), interconnection))
    @test build!(linear; output_dir=mktempdir(; cleanup=true)) == IOM.ModelBuildStatus.BUILT
    reference = _capital_cost_terms(linear)
    per_dollar = [
        JuMP.coefficient(
            reference.expression[PIECEWISE_NAME, t],
            reference.build[PIECEWISE_NAME, t],
        ) / (4.0e5 + interconnection) for t in 1:2
    ]

    slopes = [[4.0e5, 9.0e5], [3.0e5, 8.0e5]]
    m = _time_series_capital_cost_model(
        [IS.PiecewiseStepData([0.0, 100.0, 300.0], s) for s in slopes],
        interconnection,
    )
    @test build!(m; output_dir=mktempdir(; cleanup=true)) == IOM.ModelBuildStatus.BUILT
    o = _capital_cost_terms(m)
    meta = "ContinuousInvestment_BuildCapacity"
    blocks = PSIN.get_variable(
        o.container,
        CapitalCostBlockVariable(),
        PIECEWISE_THERMAL_TYPE,
        meta,
    )
    limit = PSIN.get_constraint(
        o.container,
        PSIN.CapitalCostBlockLimitConstraint(),
        PIECEWISE_THERMAL_TYPE,
        meta,
    )
    for t in 1:2, k in 1:2
        @test JuMP.coefficient(
            o.expression[PIECEWISE_NAME, t],
            blocks["$(PIECEWISE_NAME)__block$(k)", t],
        ) ≈ per_dollar[t] * (slopes[t][k] + interconnection)
    end
    @test [JuMP.normalized_rhs(limit["$(PIECEWISE_NAME)__block$(k)"]) for k in 1:2] == [100.0, 200.0]

    different = _time_series_capital_cost_model(
        [
            IS.PiecewiseStepData([0.0, 100.0, 300.0], [4.0e5, 9.0e5]),
            IS.PiecewiseStepData([0.0, 150.0, 300.0], [3.0e5, 8.0e5]),
        ],
        0.0,
    )
    @test occursin(
        "must have the same breakpoints in every investment period",
        build_expecting_failure(different),
    )
end

@testset "Unsupported capital costs fail at build" begin
    for (capital_costs, message) in (
        (PSIP.CapitalCost(LinearCurve(4.0e5, 100.0), 0.0), "has a constant term"),
        (
            PSIP.CapitalCost(
                PiecewiseIncrementalCurve(0.0, [0.0, 100.0, 300.0], [9.0e5, 4.0e5]),
                0.0,
            ),
            "has decreasing slopes",
        ),
        (
            PSIP.CapitalCost(QuadraticCurve(1.0, 4.0e5, 0.0), 0.0),
            "Capital cost curves of type",
        ),
    )
        @test occursin(message, build_expecting_failure(_capital_cost_model(capital_costs)))
    end
end
