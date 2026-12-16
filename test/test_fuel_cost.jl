const FUEL_TEST_THERMAL_TYPE = PSIP.SupplyTechnology{PSY.ThermalStandard}

function _make_fuel_cost_model(variable_cost=nothing)
    operation_cost = nothing
    if !isnothing(variable_cost)
        operation_cost = ThermalGenerationCost(;
            variable_operation_cost=variable_cost,
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        )
    end
    return thermal_test_model(BasicDispatch; operation_cost=operation_cost)
end

function _build_fuel_cost_model(variable_cost=nothing)
    m = _make_fuel_cost_model(variable_cost)
    @test build!(m; output_dir=mktempdir(; cleanup=true)) == IOM.ModelBuildStatus.BUILT
    return m
end

function _dispatch_cost_coefficient(m::DecisionModel, name::String, t::Int)
    container = PSIN.get_optimization_container(m)
    dispatch = PSIN.get_variable(
        container,
        PSIN.ActivePowerVariable(),
        FUEL_TEST_THERMAL_TYPE,
        "BasicDispatch",
    )
    return JuMP.coefficient(
        JuMP.objective_function(PSIN.get_jump_model(container)),
        dispatch[name, t],
    )
end

function _thermal_variable_cost(name::String)
    p_5bus, _ = test_2_zone_portfolio()
    thermal = PSIP.get_technology(FUEL_TEST_THERMAL_TYPE, p_5bus, name)
    return PSY.get_proportional_term(
        PSY.get_value_curve(
            PSY.get_variable_operation_cost(PSIP.get_operation_costs(thermal, u"NU")),
        ),
    )
end

@testset "Fuel curve data" begin
    fuel_curve =
        FuelCurve(; fuel_units=PSIP.MMBtu, value_curve=LinearCurve(9.5), fuel_cost=4.0)
    @test PSIN.get_heat_rate(fuel_curve) == 9.5
    @test PSIN.get_fuel_price(fuel_curve) == 4.0

    quadratic_fuel_curve = FuelCurve(;
        fuel_units=PSIP.MMBtu,
        value_curve=QuadraticCurve(0.01, 9.5, 0.0),
        fuel_cost=4.0,
    )
    @test_throws ErrorException PSIN.get_heat_rate(quadratic_fuel_curve)

    p_5bus, _ = test_2_zone_portfolio()
    thermal = PSIP.get_technology(FUEL_TEST_THERMAL_TYPE, p_5bus, "expensive_thermal")
    @test !PSIN.has_fuel_curve(thermal)
    PSIP.set_operation_costs!(
        thermal,
        ThermalGenerationCost(;
            variable_operation_cost=fuel_curve,
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
    )
    @test PSIN.has_fuel_curve(thermal)
end

@testset "Fuel curves in GJ are read in MMBtu" begin
    gj_per_mmbtu = ustrip(uconvert(u"GJ", 1.0 * PSIP.MMBtu))
    m_mmbtu = _build_fuel_cost_model(
        FuelCurve(; fuel_units=PSIP.MMBtu, value_curve=LinearCurve(10.0), fuel_cost=3.0),
    )
    m_gj = _build_fuel_cost_model(
        FuelCurve(;
            fuel_units=u"GJ",
            value_curve=LinearCurve(10.0 * gj_per_mmbtu),
            fuel_cost=3.0 / gj_per_mmbtu,
        ),
    )
    # The same heat rate and fuel price, stated in GJ, give the same fuel use in MMBtu
    for m in (m_mmbtu, m_gj)
        container = PSIN.get_optimization_container(m)
        consumption = PSIN.get_expression(
            container,
            FuelConsumptionExpression(),
            FUEL_TEST_THERMAL_TYPE,
            "BasicDispatch",
        )
        dispatch = PSIN.get_variable(
            container,
            PSIN.ActivePowerVariable(),
            FUEL_TEST_THERMAL_TYPE,
            "BasicDispatch",
        )
        @test JuMP.coefficient(
            consumption["expensive_thermal", 1],
            dispatch["expensive_thermal", 1],
        ) ≈ 10.0
    end
    @test _dispatch_cost_coefficient(m_gj, "expensive_thermal", 1) ≈
          _dispatch_cost_coefficient(m_mmbtu, "expensive_thermal", 1)
end

@testset "Fuel cost in the objective function" begin
    cost_per_mwh = _thermal_variable_cost("expensive_thermal")
    heat_rate = 10.0
    fuel_price = cost_per_mwh / heat_rate
    time_steps = (1, 30)

    m_cost = _build_fuel_cost_model()
    m_fuel = _build_fuel_cost_model(
        FuelCurve(;
            fuel_units=PSIP.MMBtu,
            value_curve=LinearCurve(heat_rate),
            fuel_cost=fuel_price,
        ),
    )

    for t in time_steps
        @test _dispatch_cost_coefficient(m_fuel, "expensive_thermal", t) ≈
              _dispatch_cost_coefficient(m_cost, "expensive_thermal", t)
        @test _dispatch_cost_coefficient(m_fuel, "cheap_thermal", t) ≈
              _dispatch_cost_coefficient(m_cost, "cheap_thermal", t)
    end

    cost_container = PSIN.get_optimization_container(m_cost)
    fuel_container = PSIN.get_optimization_container(m_fuel)
    consumption_key = PSIN.ExpressionKey(
        FuelConsumptionExpression,
        FUEL_TEST_THERMAL_TYPE,
        "BasicDispatch",
    )
    fuel_cost_key = PSIN.ExpressionKey(FuelCost, FUEL_TEST_THERMAL_TYPE, "BasicDispatch")
    @test !haskey(PSIN.get_expressions(cost_container), consumption_key)
    @test !haskey(PSIN.get_expressions(cost_container), fuel_cost_key)
    consumption = PSIN.get_expressions(fuel_container)[consumption_key]
    @test axes(consumption)[1] == ["expensive_thermal"]
    @test axes(PSIN.get_expressions(fuel_container)[fuel_cost_key])[1] ==
          ["expensive_thermal"]

    dispatch = PSIN.get_variable(
        fuel_container,
        PSIN.ActivePowerVariable(),
        FUEL_TEST_THERMAL_TYPE,
        "BasicDispatch",
    )
    for t in time_steps
        @test JuMP.coefficient(
            consumption["expensive_thermal", t],
            dispatch["expensive_thermal", t],
        ) == heat_rate
    end

    @test solve!(m_cost) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    @test solve!(m_fuel) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    @test JuMP.objective_value(PSIN.get_jump_model(fuel_container)) ≈
          JuMP.objective_value(PSIN.get_jump_model(cost_container))

    dispatch_df = filter(
        r -> r.name == "expensive_thermal",
        read_variable(
            m_fuel,
            PSIN.VariableKey(ActivePowerVariable, FUEL_TEST_THERMAL_TYPE, "BasicDispatch"),
        ),
    )
    consumption_df = read_expression(m_fuel, consumption_key)
    fuel_cost_df = read_expression(m_fuel, fuel_cost_key)
    @test unique(consumption_df.name) == ["expensive_thermal"]
    @test sum(dispatch_df.value) > 0.0
    sort!(dispatch_df, :time_index)
    sort!(consumption_df, :time_index)
    sort!(fuel_cost_df, :time_index)
    @test consumption_df.value ≈ heat_rate .* dispatch_df.value
    expected_fuel_cost = [
        _dispatch_cost_coefficient(m_fuel, "expensive_thermal", r.time_index) * r.value
        for r in eachrow(dispatch_df)
    ]
    @test fuel_cost_df.value ≈ expected_fuel_cost
end

@testset "Variable OM cost of fuel and cost curves" begin
    cost_per_mwh = _thermal_variable_cost("expensive_thermal")
    heat_rate = 10.0
    fuel_price = cost_per_mwh / heat_rate
    vom = 2.0
    t = 1

    base_coefficient =
        _dispatch_cost_coefficient(_build_fuel_cost_model(), "expensive_thermal", t)
    expected_coefficient = base_coefficient * (cost_per_mwh + vom) / cost_per_mwh

    m_fuel = _build_fuel_cost_model(
        FuelCurve(;
            fuel_units=PSIP.MMBtu,
            value_curve=LinearCurve(heat_rate),
            fuel_cost=fuel_price,
            vom_cost=LinearCurve(vom),
        ),
    )
    @test _dispatch_cost_coefficient(m_fuel, "expensive_thermal", t) ≈ expected_coefficient

    m_cost = _build_fuel_cost_model(
        CostCurve(; value_curve=LinearCurve(cost_per_mwh), vom_cost=LinearCurve(vom)),
    )
    @test _dispatch_cost_coefficient(m_cost, "expensive_thermal", t) ≈ expected_coefficient

    function cost_coefficient(m, expression_type, name)
        container = PSIN.get_optimization_container(m)
        expression = PSIN.get_expression(
            container,
            expression_type(),
            FUEL_TEST_THERMAL_TYPE,
            "BasicDispatch",
        )
        dispatch = PSIN.get_variable(
            container,
            PSIN.ActivePowerVariable(),
            FUEL_TEST_THERMAL_TYPE,
            "BasicDispatch",
        )
        return JuMP.coefficient(expression[name, t], dispatch[name, t])
    end
    @test cost_coefficient(m_fuel, FuelCost, "expensive_thermal") ≈ base_coefficient
    @test cost_coefficient(m_fuel, VariableOMCost, "expensive_thermal") ≈
          expected_coefficient - base_coefficient
    @test cost_coefficient(m_cost, VariableOMCost, "expensive_thermal") ≈
          expected_coefficient
    @test cost_coefficient(m_cost, VariableOMCost, "cheap_thermal") ≈
          _dispatch_cost_coefficient(m_cost, "cheap_thermal", t)
end

@testset "Unsupported fuel curves fail at build" begin
    m = _make_fuel_cost_model(
        FuelCurve(;
            fuel_units=PSIP.MMBtu,
            value_curve=QuadraticCurve(0.01, 10.0, 0.0),
            fuel_cost=3.0,
        ),
    )
    @test occursin("Variable cost curves of type", build_expecting_failure(m))
end

@testset "Unsupported cost curves fail at build" begin
    quadratic_cost_curve = CostCurve(QuadraticCurve(0.01, 30.0, 0.0))
    @test_throws ErrorException PSIN.throw_unsupported_curve(quadratic_cost_curve)

    m = _make_fuel_cost_model(quadratic_cost_curve)
    @test occursin("Variable cost curves of type", build_expecting_failure(m))
end

@testset "Cost curves must be in natural units" begin
    for curve in (
        CostCurve(; value_curve=LinearCurve(30.0), power_units=IS.SU),
        FuelCurve(;
            fuel_units=PSIP.MMBtu,
            value_curve=LinearCurve(700.0),
            power_units=IS.SU,
            fuel_cost=3.0,
        ),
    )
        @test_throws IS.InvalidValue _make_fuel_cost_model(curve)
    end
end

# Expensive thermal with the operating cost `variable_cost(series)`, where `series(name, data)`
# adds a series with one value per year in `years` and returns its key
function _projected_cost_model(variable_cost; formulation=BasicDispatch, years=(2030, 2035))
    m = thermal_test_model(formulation)
    portfolio = PSIN.get_portfolio(m)
    thermal = PSIP.get_technology(FUEL_TEST_THERMAL_TYPE, portfolio, "expensive_thermal")
    series(name, data) = PSIP.add_time_series!(
        portfolio,
        thermal,
        SingleTimeSeries(;
            name=name,
            data=TimeArray(DateTime.(collect(years)), data),
            resolution=Year(last(years) - first(years)),
        ),
    )
    PSIP.set_operation_costs!(
        thermal,
        ThermalGenerationCost(;
            variable_operation_cost=variable_cost(series),
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
    )
    return m
end

function _objective_coefficients(m, variable_type, meta, name; time_steps=(1, 30))
    container = PSIN.get_optimization_container(m)
    variable = PSIN.get_variable(container, variable_type, FUEL_TEST_THERMAL_TYPE, meta)
    objective = JuMP.objective_function(PSIN.get_jump_model(container))
    return [JuMP.coefficient(objective, variable[name, t]) for t in time_steps]
end

@testset "Operating costs projected by investment period" begin
    fuel(heat_rate, price) = FuelCurve(heat_rate, PSIP.MMBtu, price)
    dispatch_cost(m) = _objective_coefficients(
        m,
        ActivePowerVariable(),
        "BasicDispatch",
        "expensive_thermal",
    )
    build(m) =
        @test build!(m; output_dir=mktempdir(; cleanup=true)) == IOM.ModelBuildStatus.BUILT

    # Time steps 1 and 30 are in the 2030 and 2035 periods; each projected cost is compared with
    # the static cost of 2030
    for (static, projected, ratio) in (
        (
            _ -> fuel(LinearCurve(10.0), 3.0),
            series -> fuel(LinearCurve(10.0), series("fuel_price", [3.0, 4.0])),
            4.0 / 3.0,
        ),
        (
            _ -> fuel(LinearCurve(10.0), 3.0),
            series -> fuel(
                IS.TimeSeriesLinearCurve(
                    series("heat_rate", IS.LinearFunctionData.([10.0, 8.0])),
                ),
                3.0,
            ),
            0.8,
        ),
        (
            _ -> CostCurve(LinearCurve(30.0)),
            series -> CostCurve(
                IS.TimeSeriesLinearCurve(
                    series("variable_cost", IS.LinearFunctionData.([30.0, 20.0])),
                ),
            ),
            2.0 / 3.0,
        ),
    )
        m_static = _projected_cost_model(static)
        m_projected = _projected_cost_model(projected)
        build(m_static)
        build(m_projected)
        @test dispatch_cost(m_projected) ≈ dispatch_cost(m_static) .* [1.0, ratio]
    end

    m = _projected_cost_model(
        series -> fuel(
            IS.TimeSeriesLinearCurve(
                series("heat_rate", IS.LinearFunctionData.([10.0, 8.0])),
            ),
            3.0,
        ),
    )
    build(m)
    container = PSIN.get_optimization_container(m)
    consumption = PSIN.get_expression(
        container,
        FuelConsumptionExpression(),
        FUEL_TEST_THERMAL_TYPE,
        "BasicDispatch",
    )
    dispatch = PSIN.get_variable(
        container,
        ActivePowerVariable(),
        FUEL_TEST_THERMAL_TYPE,
        "BasicDispatch",
    )
    @test [
        JuMP.coefficient(
            consumption["expensive_thermal", t],
            dispatch["expensive_thermal", t],
        ) for t in (1, 30)
    ] == [10.0, 8.0]

    # Start-up fuel and no-load fuel under commitment
    meta = string(ContinuousThermalCommitment)
    m_static = _projected_cost_model(
        _ -> FuelCurve(
            LinearCurve(10.0, 50.0),
            PSIP.MMBtu,
            3.0,
            LinearCurve(20.0),
            LinearCurve(0.0),
        );
        formulation=ContinuousThermalCommitment,
    )
    m_projected = _projected_cost_model(
        series -> FuelCurve(
            LinearCurve(10.0, 50.0),
            PSIP.MMBtu,
            series("fuel_price", [3.0, 4.0]),
            LinearCurve(20.0),
            LinearCurve(0.0),
        );
        formulation=ContinuousThermalCommitment,
    )
    build(m_static)
    build(m_projected)
    for variable_type in (PSIN.CommittedCapacityVariable(), PSIN.StartUpCapacityVariable())
        static_costs =
            _objective_coefficients(m_static, variable_type, meta, "expensive_thermal")
        @test all(>(0), static_costs)
        @test _objective_coefficients(
            m_projected,
            variable_type,
            meta,
            "expensive_thermal",
        ) ≈ static_costs .* [1.0, 4.0 / 3.0]
    end
end

@testset "Operating cost series may only miss periods without capacity" begin
    price(series) = FuelCurve(;
        fuel_units=PSIP.MMBtu,
        value_curve=LinearCurve(10.0),
        fuel_cost_time_series=series("fuel_price", [3.0, 4.0]),
    )
    # Its capital cost series covers both periods, so it can run in 2035
    m = _projected_cost_model(price; years=(2030, 2031))
    @test occursin(
        "expensive_thermal has no value for the investment period starting in 2035",
        build_expecting_failure(m),
    )

    # A new technology that can't be built before 2035 has no capacity in 2030
    m = _projected_cost_model(price; years=(2035, 2040))
    thermal = PSIP.get_technology(
        FUEL_TEST_THERMAL_TYPE,
        PSIN.get_portfolio(m),
        "expensive_thermal",
    )
    curve = PSIP.get_capital_cost(PSIP.get_capital_costs(thermal), u"NU")
    key = PSIP.add_time_series!(
        PSIN.get_portfolio(m),
        thermal,
        SingleTimeSeries(;
            name="late_capital_cost",
            data=TimeArray(
                [DateTime(2035), DateTime(2040)],
                [
                    IS.get_function_data(
                        IS.build_static_curve(curve, thermal, DateTime(2035)),
                    ) for _ in 1:2
                ],
            ),
            resolution=Year(5),
        ),
    )
    PSIP.set_capital_costs!(thermal, PSIP.CapitalCost(IS.TimeSeriesLinearCurve(key), 0.0))
    @test build!(m; output_dir=mktempdir(; cleanup=true)) == IOM.ModelBuildStatus.BUILT
    build_var = PSIN.get_variable(
        PSIN.get_optimization_container(m),
        BuildCapacity(),
        FUEL_TEST_THERMAL_TYPE,
        "ContinuousInvestment",
    )
    @test JuMP.is_fixed(build_var["expensive_thermal", 1])
end
