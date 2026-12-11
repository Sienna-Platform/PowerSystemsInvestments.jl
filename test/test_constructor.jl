@testset "Objective Function" begin
    m = JuMP.Model()
    container = PSIN.OptimizationContainer(IOM.Settings(nothing), m)
    test_obj = IOM.get_objective_expression(container)
    @test PSIN.get_capital_terms(test_obj) == zero(AffExpr)
    @test PSIN.get_operation_terms(test_obj) == zero(AffExpr)
    @test IOM.get_objective_expression(test_obj) == zero(AffExpr)
    @test PSIN.get_sense(test_obj) == JuMP.MOI.MIN_SENSE

    test_obj = PSIN.ObjectiveFunction()
    PSIN.add_to_objective_investment_expression!(container, 10.0)
    x = JuMP.@variable(m)
    PSIN.add_to_objective_investment_expression!(container, 5.0 * x)
    @test PSIN.get_capital_terms(test_obj) == 5.0 * x + 10.0

    PSIN.add_to_objective_operations_expression!(container, 50.0)
    y = JuMP.@variable(m)
    PSIN.add_to_objective_operations_expression!(container, 10.0 * x^2)
    @test PSIN.get_operation_terms(test_obj) == 10.0 * x^2 + 50.0

    @test IOM.get_objective_expression(test_obj) == 10.0 * x^2 + 5.0 * x + 60.0
end

@testset "Investment Formulation Validation" begin
    @test_throws ArgumentError PSIN.TechnologyModel(
        PSIP.StorageTechnology{PSY.EnergyReservoirStorage},
        PSIN.BinaryInvestment,
        PSIN.CyclicalStorageDispatch,
        PSIN.BasicDispatchFeasibility,
    )
end

@testset "Operation Formulation Validation" begin
    @test_throws ArgumentError PSIN.TechnologyModel(
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        PSIN.ContinuousInvestment,
        PSIN.ContinuousThermalCommitment,
        PSIN.BasicDispatchFeasibility,
    )
    @test PSIN.TechnologyModel(
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        PSIN.ContinuousInvestment,
        PSIN.ContinuousThermalCommitment,
        PSIN.BasicDispatchFeasibility,
    ) isa PSIN.TechnologyModel
    @test_throws ArgumentError PSIN.TechnologyModel(
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        PSIN.ContinuousInvestment,
        PSIN.BasicDispatchWithBudget,
        PSIN.BasicDispatchFeasibility,
    )
    @test PSIN.TechnologyModel(
        PSIP.SupplyTechnology{PSY.HydroDispatch},
        PSIN.ContinuousInvestment,
        PSIN.BasicDispatchWithBudget,
        PSIN.BasicDispatchFeasibility,
    ) isa PSIN.TechnologyModel
end

@testset "Operational weights check" begin
    _, op_days = test_2_zone_portfolio()
    periods = [
        (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
        (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
    ]
    _weights_mapping(weights) = PSIN.InvestmentTimeMapping(
        periods,
        op_days,
        Vector{Vector{DateTime}}();
        base_year=2025,
        operational_weights=weights,
    )

    @test_logs min_level = Logging.Warn PSIN.check_operational_weights(
        _weights_mapping([365.0, 365.0]),
    )
    # Weights that include the length of the period are flagged, one warning per period.
    @test_logs(
        (:warn, r"represent 5.0 years"),
        (:warn, r"represent 5.0 years"),
        min_level = Logging.Warn,
        PSIN.check_operational_weights(_weights_mapping([365.0 * 5, 365.0 * 5])),
    )
    @test_logs(
        (:warn, r"represent 0.5 years"),
        min_level = Logging.Warn,
        PSIN.check_operational_weights(_weights_mapping([365.0, 182.5])),
    )
end

@testset "Time series checks" begin
    # Every operational time series, including the hydro budget, must have the time stamps of
    # its representative period.
    p, op_days = test_hydro_portfolio()
    hydro = PSIP.get_technology(PSIP.SupplyTechnology{PSY.HydroDispatch}, p, "hydro")
    demand = PSIP.get_technology(PSIP.ProjectedDemand{PSY.PowerLoad}, p, "demand")
    periods = [
        (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
        (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
    ]
    no_feasibility = Vector{Vector{DateTime}}()
    time_mapping =
        PSIN.InvestmentTimeMapping(periods, op_days, no_feasibility; base_year=2025)
    budget = PSIN.retrieve_ops_time_series(hydro, 1, time_mapping, "ops_hydro_budget")
    @test length(budget.data) == length(op_days[1])
    @test length(PSIN.retrieve_ops_time_series(demand, 2, time_mapping).data) ==
          length(op_days[2])

    later_day = PSIN.InvestmentTimeMapping(
        periods,
        [op_days[1] .+ Hour(1), op_days[2]],
        no_feasibility;
        base_year=2025,
    )
    shorter_day = PSIN.InvestmentTimeMapping(
        periods,
        [op_days[1][1:12], op_days[2]],
        no_feasibility;
        base_year=2025,
    )
    half_hourly_day = PSIN.InvestmentTimeMapping(
        periods,
        [collect(range(first(op_days[1]); step=Minute(30), length=24)), op_days[2]],
        no_feasibility;
        base_year=2025,
    )
    for time_mapping in (later_day, shorter_day, half_hourly_day)
        @test_throws IS.DataFormatError PSIN.retrieve_ops_time_series(
            hydro,
            1,
            time_mapping,
            "ops_hydro_budget",
        )
    end
end

@testset "Constructor" begin
    p_5bus, op_days = test_2_zone_portfolio()

    capital = DiscountedCashFlow(
        Year(2025), # Base Year to Discount Cost
        [
            (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
            (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
        ], # Vector of Period Duration
    )

    weights = [365, 365] # Per-year weights: each period is represented by one day
    operations = PSIN.OperationalRepresentativeDays(op_days, weights)
    feasibility = RepresentativePeriods(Vector{Vector{Dates}}()) # Empty Feasibility

    template = InvestmentModelTemplate(
        capital,
        operations,
        RepresentativePeriods(Vector{Vector{Dates}}()),
        TransportModel(SingleRegionBalanceModel),
    )

    settings = IOM.Settings(p_5bus)
    model = JuMP.Model(HiGHS.Optimizer)
    container = PSIN.OptimizationContainer(settings, model)

    IOM.init_optimization_container!(container, template, p_5bus)
    IOM.set_time_mapping!(container, PSIN.InvestmentTimeMapping(template))

    transport_model = PSIN.get_transport_model(template)
    PSIN.initialize_system_expressions!(container, transport_model, p_5bus)
    PSIN.initialize_demands!(container, p_5bus)

    #Define technology models
    demand_model = PSIN.TechnologyModel(
        PSIP.ProjectedDemand{PSY.PowerLoad},
        PSIN.StaticLoadInvestment,
        PSIN.BasicDispatch,
        PSIN.BasicDispatchFeasibility,
    )
    vre_model = PSIN.TechnologyModel(
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        PSIN.ContinuousInvestment,
        PSIN.BasicDispatch,
        PSIN.BasicDispatchFeasibility,
    )
    wind_type = PSIP.SupplyTechnology{PSY.RenewableDispatch}
    wind = PSIP.get_technology(wind_type, p_5bus, "wind")
    wind_cost = PSIP.get_operation_costs(wind, u"NU")
    PSIP.set_operation_costs!(
        wind,
        RenewableGenerationCost(;
            variable_operation_cost=PSY.get_variable_operation_cost(wind_cost),
            fixed=PSY.get_fixed(wind_cost),
            curtailment_cost=CostCurve(;
                value_curve=LinearCurve(0.0),
                vom_cost=LinearCurve(15.0),
            ),
        ),
    )
    thermal_model = PSIN.TechnologyModel(
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        PSIN.ContinuousInvestment,
        PSIN.BasicDispatch,
        PSIN.BasicDispatchFeasibility,
    )
    storage_type = PSIP.StorageTechnology{PSY.EnergyReservoirStorage}
    storage_model = PSIN.TechnologyModel(
        storage_type,
        PSIN.ContinuousInvestment,
        PSIN.CyclicalStorageDispatch,
        PSIN.BasicDispatchFeasibility,
    )
    storage = PSIP.get_technology(storage_type, p_5bus, "test_storage")
    PSIP.set_duration_limits!(storage, (min=2.0u"hr", max=4.0u"hr"))

    # Argument Stage

    #ProjectedDemands
    PSIN.construct_technologies!(
        container,
        p_5bus,
        ["demand1"],
        PSIN.ArgumentConstructStage(),
        capital,
        PSIP.ProjectedDemand{PSY.PowerLoad},
        PSIN.StaticLoadInvestment,
        transport_model,
        [demand_model],
    )
    PSIN.construct_technologies!(
        container,
        p_5bus,
        ["demand1"],
        PSIN.ArgumentConstructStage(),
        operations,
        PSIP.ProjectedDemand{PSY.PowerLoad},
        PSIN.BasicDispatch,
        transport_model,
        [demand_model],
    )

    # System expressions: EnergyBalance, WeightedEnergyDemand, and
    # DemandExpression from initialize_demands!.
    # The demand argument stage only populates these existing containers.
    @test length(container.expressions) == 3
    @test length(container.variables) == 0

    #SupplyTechnology{RenewableDispatch}
    PSIN.construct_technologies!(
        container,
        p_5bus,
        ["wind"],
        PSIN.ArgumentConstructStage(),
        capital,
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        PSIN.ContinuousInvestment,
        transport_model,
        [vre_model],
    )
    PSIN.construct_technologies!(
        container,
        p_5bus,
        ["wind"],
        PSIN.ArgumentConstructStage(),
        operations,
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        PSIN.BasicDispatch,
        transport_model,
        [vre_model],
    )

    # + build, cost and generation expressions for wind, which has no fuel curve.
    @test length(container.expressions) == 9
    @test length(container.variables) == 2

    v = PSIN.get_variable(
        container,
        PSIN.BuildCapacity(),
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        "ContinuousInvestment",
    )
    @test length(v) == 2

    v = PSIN.get_variable(
        container,
        PSIN.ActivePowerVariable(),
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        "BasicDispatch",
    )
    @test length(v["wind", :]) == length(PSIN.get_time_steps(container.time_mapping))

    e = PSIN.get_expression(
        container,
        PSIN.CumulativeCapacity(),
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        "ContinuousInvestment",
    )
    @test length(e["wind", :]) ==
          length(PSIN.get_investment_time_steps(container.time_mapping))

    #SupplyTechnology{ThermalStandard}
    PSIN.construct_technologies!(
        container,
        p_5bus,
        ["cheap_thermal", "expensive_thermal"],
        PSIN.ArgumentConstructStage(),
        capital,
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        PSIN.ContinuousInvestment,
        transport_model,
        [thermal_model, thermal_model],
    )
    PSIN.construct_technologies!(
        container,
        p_5bus,
        ["cheap_thermal", "expensive_thermal"],
        PSIN.ArgumentConstructStage(),
        operations,
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        PSIN.BasicDispatch,
        transport_model,
        [thermal_model, thermal_model],
    )

    # + build and generation expressions for thermal.
    @test length(container.expressions) == 15
    @test length(container.variables) == 4

    v = PSIN.get_variable(
        container,
        PSIN.BuildCapacity(),
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        "ContinuousInvestment",
    )
    @test length(v) == 4

    v = PSIN.get_variable(
        container,
        PSIN.ActivePowerVariable(),
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        "BasicDispatch",
    )
    @test length(v["expensive_thermal", :]) ==
          length(PSIN.get_time_steps(container.time_mapping))
    @test length(v["cheap_thermal", :]) ==
          length(PSIN.get_time_steps(container.time_mapping))

    e = PSIN.get_expression(
        container,
        PSIN.CumulativeCapacity(),
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        "ContinuousInvestment",
    )
    @test length(e["expensive_thermal", :]) ==
          length(PSIN.get_investment_time_steps(container.time_mapping))
    @test length(e["cheap_thermal", :]) ==
          length(PSIN.get_investment_time_steps(container.time_mapping))

    # StorageTechnology{EnergyReservoirStorage}
    PSIN.construct_technologies!(
        container,
        p_5bus,
        ["test_storage"],
        PSIN.ArgumentConstructStage(),
        capital,
        storage_type,
        PSIN.ContinuousInvestment,
        transport_model,
        [storage_model],
    )

    # Model Stage

    #ProjectedDemand{PowerLoad}
    PSIN.construct_technologies!(
        container,
        p_5bus,
        ["demand1"],
        PSIN.ModelConstructStage(),
        capital,
        PSIP.ProjectedDemand{PSY.PowerLoad},
        PSIN.StaticLoadInvestment,
        transport_model,
        [demand_model],
    )
    PSIN.construct_technologies!(
        container,
        p_5bus,
        ["demand1"],
        PSIN.ModelConstructStage(),
        operations,
        PSIP.ProjectedDemand{PSY.PowerLoad},
        PSIN.BasicDispatch,
        transport_model,
        [demand_model],
    )

    @test length(container.constraints) == 0

    #SupplyTechnology{RenewableDispatch}
    PSIN.construct_technologies!(
        container,
        p_5bus,
        ["wind"],
        PSIN.ModelConstructStage(),
        capital,
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        PSIN.ContinuousInvestment,
        transport_model,
        [vre_model],
    )
    PSIN.construct_technologies!(
        container,
        p_5bus,
        ["wind"],
        PSIN.ModelConstructStage(),
        operations,
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        PSIN.BasicDispatch,
        transport_model,
        [vre_model],
    )

    @test length(container.constraints) == 2

    c = PSIN.get_constraint(
        container,
        PSIN.ActivePowerLimitsConstraint(),
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        "BasicDispatch",
    )
    @test length(c) == length(PSIN.get_time_steps(container.time_mapping))

    c = PSIN.get_constraint(
        container,
        PSIN.CumulativeCapacityLimit(),
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        "ContinuousInvestment",
    )
    @test length(c) == length(PSIN.get_investment_time_steps(container.time_mapping))

    # Curtailment cost
    wind_dispatch =
        PSIN.get_variable(container, PSIN.ActivePowerVariable(), wind_type, "BasicDispatch")
    wind_build = PSIN.get_variable(
        container,
        PSIN.BuildCapacity(),
        wind_type,
        "ContinuousInvestment",
    )
    curtailment_cost =
        PSIN.get_expression(container, PSIN.CurtailmentCost(), wind_type, "BasicDispatch")
    wind_profile = IS.get_time_series(
        IS.SingleTimeSeries,
        wind,
        "ops_variable_cap_factor";
        features=Dict("year" => "2030", "rep_day" => 1),
    )
    expected_cost = 15.0 * 365 * sum(1.07^-i for i in 0:4) / 1.07^5
    @test JuMP.coefficient(curtailment_cost["wind", 1], wind_dispatch["wind", 1]) ≈
          -expected_cost
    @test JuMP.coefficient(curtailment_cost["wind", 1], wind_build["wind", 1]) ≈
          expected_cost * 0.92 * first(TimeSeries.values(IS.get_data(wind_profile)))
    operation_terms = PSIN.get_operation_terms(container.objective_function)
    @test JuMP.coefficient(operation_terms, wind_dispatch["wind", 1]) ≈ -expected_cost
    @test JuMP.coefficient(operation_terms, wind_build["wind", 1]) ≈
          sum(JuMP.coefficient(cost, wind_build["wind", 1]) for cost in curtailment_cost)

    #SupplyTechnology{ThermalStandard}
    PSIN.construct_technologies!(
        container,
        p_5bus,
        ["cheap_thermal", "expensive_thermal"],
        PSIN.ModelConstructStage(),
        capital,
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        PSIN.ContinuousInvestment,
        transport_model,
        [thermal_model, thermal_model],
    )
    PSIN.construct_technologies!(
        container,
        p_5bus,
        ["cheap_thermal", "expensive_thermal"],
        PSIN.ModelConstructStage(),
        operations,
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        PSIN.BasicDispatch,
        transport_model,
        [thermal_model, thermal_model],
    )

    @test length(container.constraints) == 4

    c = PSIN.get_constraint(
        container,
        PSIN.CumulativeCapacityLimit(),
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        "ContinuousInvestment",
    )
    @test length(c["expensive_thermal", :]) ==
          length(PSIN.get_investment_time_steps(container.time_mapping))
    @test length(c["cheap_thermal", :]) ==
          length(PSIN.get_investment_time_steps(container.time_mapping))

    # 8% forced outage
    limit = PSIN.get_constraint(
        container,
        PSIN.ActivePowerLimitsConstraint(),
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        "BasicDispatch",
    )
    thermal_build = PSIN.get_variable(
        container,
        PSIN.BuildCapacity(),
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        "ContinuousInvestment",
    )
    @test PSIP.get_outage_factor(
        PSIP.get_technology(
            PSIP.SupplyTechnology{PSY.ThermalStandard},
            p_5bus,
            "cheap_thermal",
        ),
    ) == (planned=0.0, forced=0.08)
    @test JuMP.normalized_coefficient(
        limit["cheap_thermal", 30],
        thermal_build["cheap_thermal", 2],
    ) ≈ -0.92
    thermal = PSIP.get_technology(
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        p_5bus,
        "expensive_thermal",
    )
    PSIP.set_outage_factor!(thermal, (planned=0.0, forced=1.1))
    @test_throws IS.InvalidValue PSIN.get_availability(thermal)

    # StorageTechnology{EnergyReservoirStorage}
    PSIN.construct_technologies!(
        container,
        p_5bus,
        ["test_storage"],
        PSIN.ModelConstructStage(),
        capital,
        storage_type,
        PSIN.ContinuousInvestment,
        transport_model,
        [storage_model],
    )

    lower_duration = PSIN.get_constraint(
        container,
        PSIN.StorageDurationLowerBoundConstraint(),
        storage_type,
        "ContinuousInvestment",
    )
    upper_duration = PSIN.get_constraint(
        container,
        PSIN.StorageDurationUpperBoundConstraint(),
        storage_type,
        "ContinuousInvestment",
    )
    build_power = PSIN.get_variable(
        container,
        PSIN.BuildPowerCapacity(),
        storage_type,
        "ContinuousInvestment",
    )
    build_energy = PSIN.get_variable(
        container,
        PSIN.BuildEnergyCapacity(),
        storage_type,
        "ContinuousInvestment",
    )
    investment_time_steps = PSIN.get_investment_time_steps(container.time_mapping)

    @test length(lower_duration["test_storage", :]) == length(investment_time_steps)
    @test length(upper_duration["test_storage", :]) == length(investment_time_steps)

    final_time_step = last(investment_time_steps)
    lower_constraint = lower_duration["test_storage", final_time_step]
    upper_constraint = upper_duration["test_storage", final_time_step]
    @test JuMP.constraint_object(lower_constraint).set isa
          MathOptInterface.GreaterThan{Float64}
    @test JuMP.constraint_object(upper_constraint).set isa
          MathOptInterface.LessThan{Float64}
    for t in investment_time_steps
        @test JuMP.normalized_coefficient(
            lower_constraint,
            build_energy["test_storage", t],
        ) == 1.0
        @test JuMP.normalized_coefficient(
            lower_constraint,
            build_power["test_storage", t],
        ) == -2.0
        @test JuMP.normalized_coefficient(
            upper_constraint,
            build_energy["test_storage", t],
        ) == 1.0
        @test JuMP.normalized_coefficient(
            upper_constraint,
            build_power["test_storage", t],
        ) == -4.0
    end
end
