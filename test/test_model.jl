@testset "Build and solve 2 Zone Portfolio" begin
    p_5bus, op_days = test_2_zone_portfolio()
    # 2 representative days (24 hours each), one per period, with per-year weights
    weights = [365, 365]
    periods = [
        (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
        (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
    ]
    capital = DiscountedCashFlow(
        Year(2025), # base year
        periods,
    )
    operations = OperationalRepresentativeDays(op_days, weights)
    feasibility = RepresentativePeriods(Vector{Vector{Dates}}())

    template = InvestmentModelTemplate(
        capital,
        operations,
        feasibility,
        TransportModel(MultiRegionBalanceModel),
    )

    set_technology_model!(
        template,
        ["demand1", "demand2"],
        PSIP.ProjectedDemand{PSY.PowerLoad},
        StaticLoadInvestment,
        BasicDispatch,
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

    set_technology_model!(
        template,
        ["cheap_thermal", "expensive_thermal"],
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )

    set_technology_model!(
        template,
        ["test_branch"],
        PSIP.AggregateTransportTechnology{PSY.ACBranch},
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )

    set_technology_model!(
        template,
        ["test_storage"],
        PSIP.StorageTechnology{EnergyReservoirStorage},
        ContinuousInvestment,
        CyclicalStorageDispatch,
        BasicDispatchFeasibility,
    )

    set_technology_model!(
        template,
        ["colocated_test"],
        ColocatedSupplyStorageTechnology{RenewableDispatch},
        ContinuousInvestment,
        CyclicalColocatedDispatch,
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

    # Storage charge and discharge must appear in the balance of the region it is in.
    container = PSIN.get_optimization_container(m)
    balance = PSIN.get_expression(container, PSIN.EnergyBalance(), PSIP.Portfolio)
    storage_type = PSIP.StorageTechnology{EnergyReservoirStorage}
    storage = PSIP.get_technology(storage_type, p_5bus, "test_storage")
    storage_region = PSY.get_name(only(PSIP.get_region(storage)))
    for (var_type, coefficient) in
        ((PSIN.ActiveOutPowerVariable, 1.0), (PSIN.ActiveInPowerVariable, -1.0))
        variable = PSIN.get_variable(
            container,
            var_type(),
            storage_type,
            "CyclicalStorageDispatch",
        )
        for t in IOM.get_time_steps(IOM.get_time_mapping(container))
            @test JuMP.coefficient(
                balance[storage_region, t],
                variable["test_storage", t],
            ) == coefficient
        end
    end

    # Callers going through IOM's generic function get the investment store params:
    # natural units and one horizon step per time-mapping time step.
    IOM.init_model_store_params!(m)
    params = IOM.get_store_params(m)
    @test IOM.get_global_normalization_constant(params) == 1.0
    @test IOM.get_horizon_count(params) == 48

    # Keyed by the time mapping's base date, one row per entry of the container's last axis:
    # time steps (2 days x 24 h) for dispatch, investment periods (2) for builds.
    IOM.initialize_storage!(m)
    store = IOM.get_store(m)
    container = IOM.get_optimization_container(m)
    tm = IOM.get_time_mapping(container)
    base_ts = DateTime(IOM.get_base_date(tm))
    @test base_ts == DateTime(2030, 1, 1)
    @test !isempty(store.variables)
    row_counts = Set{Int}()
    for (store_field, container_field) in (
            (store.variables, IOM.get_variables(container)),
            (store.expressions, IOM.get_expressions(container)),
        ),
        (key, data) in store_field

        @test collect(keys(data)) == [base_ts]
        rows = size(data[base_ts])[end]
        @test rows == length(last(axes(container_field[key])))
        push!(row_counts, rows)
    end
    @test 48 in row_counts
    @test 2 in row_counts

    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED

    res = OptimizationProblemOutputs(m)
    @test length(IOM.list_variable_names(res)) == 21
    @test length(IOM.list_dual_names(res)) == 0
    @test length(PSIN.get_timestamps(res)) == 48
    @test get_global_normalization_constant(res) == 1.0
    @test isapprox(get_objective_value(res), JuMP.objective_value(PSIN.get_jump_model(m)))
    @test size(get_optimizer_stats(res), 1) == 1

    for (values_getter, keys_getter, names_getter) in (
        (get_variable_values, list_variable_keys, list_variable_names),
        (get_expression_values, list_expression_keys, list_expression_names),
        (get_aux_variable_values, list_aux_variable_keys, list_aux_variable_names),
        (get_dual_values, list_dual_keys, list_dual_names),
    )
        expected_keys = Set(keys_getter(m))
        @test Set(keys_getter(res)) == expected_keys
        @test Set(keys(values_getter(res))) == expected_keys
        @test Set(names_getter(res)) == Set(names_getter(m))
    end
    for expression_type in
        (PSIN.CapitalCostExpression, PSIN.FixedOperationModelCost, PSIN.VariableOMCost)
        @test any(k -> PSIN.get_entry_type(k) == expression_type, list_expression_keys(res))
    end
    @test isempty(get_parameter_values(res))
    @test isempty(list_parameter_keys(res))
    @test isempty(list_parameter_names(res))

    export_outputs(res)
    output_dir = PSIN.get_output_dir(m)
    variable_name = first(list_variable_names(res))
    @test isfile(joinpath(output_dir, "variables", variable_name * ".csv"))
    @test isfile(joinpath(output_dir, "optimizer_stats.csv"))

    @test get_portfolio(m) === p_5bus
    @test get_portfolio(res) === p_5bus

    result_dir = mktempdir(; cleanup=true)
    serialize_outputs(res, result_dir)
    reloaded = OptimizationProblemOutputs(result_dir)
    @test isnothing(get_portfolio(reloaded))

    @test_throws ArgumentError set_portfolio!(reloaded, PSIP.Portfolio())
    @test isnothing(get_portfolio(reloaded))
    @test isnothing(set_portfolio!(reloaded, p_5bus))
    @test get_portfolio(reloaded) === p_5bus

    investment_results = InvestmentProblemResults(m)
    @test investment_results isa IS.Outputs
    @test get_investment_time_stamps(investment_results) == periods
    @test get_timestamps(investment_results) == get_timestamps(res)
    @test get_timestamps(investment_results) !== get_timestamps(res)
    @test get_portfolio(investment_results) === p_5bus
    @test get_objective_value(investment_results) == get_objective_value(res)
    @test get_global_normalization_constant(investment_results) ==
          get_global_normalization_constant(res)
    @test isequal(get_optimizer_stats(investment_results), get_optimizer_stats(res))
    time_mapping = IOM.get_time_mapping(container)
    saved_mapping = PSIN.get_time_mapping(investment_results)
    @test PSIN.get_consecutive_slices(saved_mapping) ==
          PSIN.get_consecutive_slices(time_mapping)
    @test PSIN.get_consecutive_slices(saved_mapping) !==
          PSIN.get_consecutive_slices(time_mapping)
    for (values_getter, keys_getter, names_getter) in (
        (get_variable_values, list_variable_keys, list_variable_names),
        (get_expression_values, list_expression_keys, list_expression_names),
        (get_aux_variable_values, list_aux_variable_keys, list_aux_variable_names),
        (get_parameter_values, list_parameter_keys, list_parameter_names),
        (get_dual_values, list_dual_keys, list_dual_names),
    )
        @test values_getter(investment_results) == values_getter(res)
        @test Set(keys_getter(investment_results)) == Set(keys_getter(res))
        @test Set(names_getter(investment_results)) == Set(names_getter(res))
    end
    @testset "text/plain InvestmentProblemResults" begin
        buf = IOBuffer()
        show(buf, MIME("text/plain"), investment_results)
        out = String(take!(buf))

        @test occursin("Investment Periods", out)
        @test occursin("Operational Slices", out)
    end

    @testset "text/html InvestmentProblemResults" begin
        buf = IOBuffer()
        show(buf, MIME("text/html"), investment_results)
        out = String(take!(buf))

        @test occursin("Investment Periods", out)
        @test occursin("Operational Slices", out)
    end
    dispatch_key = PSIN.VariableKey(
        ActivePowerVariable,
        PSIP.SupplyTechnology{ThermalStandard},
        string(BasicDispatch),
    )
    thermal_type = PSIP.SupplyTechnology{ThermalStandard}
    build_key = PSIN.VariableKey(BuildCapacity, thermal_type, string(ContinuousInvestment))
    @testset "Test investment result readers" begin
        @test read_variable(investment_results, dispatch_key) ==
              read_variable(res, dispatch_key)

        capacity_key = PSIN.ExpressionKey(
            CumulativeCapacity,
            thermal_type,
            string(ContinuousInvestment),
        )
        for (reader, bulk_reader, key) in (
            (read_variable, IOM.read_variables, build_key),
            (read_expression, IOM.read_expressions, capacity_key),
        )
            full = reader(investment_results, key; table_format=IS.TableFormat.WIDE)
            raw = IOM.get_output_values(res, key)[key]
            @test full.DateTime == DateTime.(first.(periods))
            @test full.expensive_thermal == raw[raw.name .== "expensive_thermal", :value]
            @test reader(investment_results, key; len=2) == reader(investment_results, key)
            @test reader(
                investment_results,
                key;
                start_time=DateTime(2035, 1, 1),
                len=1,
                table_format=IS.TableFormat.WIDE,
            ) == full[2:2, :]
            name = PSIN.encode_key_as_string(key)
            entry = PSIN.get_entry_type(key)
            @test reader(
                investment_results,
                name;
                len=1,
                table_format=IS.TableFormat.WIDE,
            ) == full[1:1, :]
            @test reader(
                investment_results,
                entry,
                thermal_type,
                key.meta;
                len=1,
                table_format=IS.TableFormat.WIDE,
            ) == full[1:1, :]
            for entries in ([key], [name], [(entry, thermal_type, key.meta)])
                @test bulk_reader(
                    investment_results,
                    entries;
                    len=1,
                    table_format=IS.TableFormat.WIDE,
                )[name] == full[1:1, :]
            end
            @test bulk_reader(
                investment_results;
                len=1,
                table_format=IS.TableFormat.WIDE,
            )[name] == full[1:1, :]
        end
        mixed = IOM.read_outputs_with_keys(
            investment_results,
            PSIN.OptimizationContainerKey[build_key, dispatch_key, capacity_key];
            len=2,
            table_format=IS.TableFormat.WIDE,
        )
        @test mixed[build_key].DateTime ==
              mixed[capacity_key].DateTime ==
              DateTime.(first.(periods))
        @test mixed[dispatch_key].DateTime == get_timestamps(res)[1:2]
        weighted_key = PSIN.ExpressionKey(WeightedEnergyDemand, PSIP.Portfolio)
        weighted = read_expression(
            investment_results,
            weighted_key;
            len=2,
            table_format=IS.TableFormat.WIDE,
        )
        @test weighted.DateTime == first.(op_days)
        @test read_expression(
            investment_results,
            weighted_key;
            start_time=DateTime(2035, 1, 1),
            len=1,
            table_format=IS.TableFormat.WIDE,
        ) == weighted[2:2, :]
        @test_throws ArgumentError read_variable(investment_results, build_key; len=0)
        @test_throws ArgumentError read_variable(investment_results, build_key; len=3)
        @test_throws ArgumentError read_variable(
            investment_results,
            build_key;
            start_time=DateTime(2030, 1, 1, 1),
        )
        malformed = InvestmentProblemResults(m)
        malformed_builds = get_variable_values(malformed)[build_key]
        rows = findall(==("expensive_thermal"), malformed_builds.name)
        malformed_builds[rows[2], :time_index] = 1
        @test_throws ArgumentError read_variable(
            malformed,
            build_key;
            cols=["expensive_thermal"],
            len=1,
        )
    end

    @testset "Test investment result column selection" begin
        capacity_key = PSIN.ExpressionKey(
            CumulativeCapacity,
            thermal_type,
            string(ContinuousInvestment),
        )
        for (reader, key) in
            ((read_variable, dispatch_key), (read_expression, capacity_key))
            full = reader(investment_results, key)
            @test reader(investment_results, key; cols=["expensive_thermal"]) ==
                  full[full.name .== "expensive_thermal", :]
            full_wide = reader(investment_results, key; table_format=IS.TableFormat.WIDE)
            @test reader(
                investment_results,
                key;
                cols=["expensive_thermal", "cheap_thermal"],
                table_format=IS.TableFormat.WIDE,
            ) == full_wide[!, ["DateTime", "expensive_thermal", "cheap_thermal"]]
            @test reader(
                investment_results,
                key;
                cols=["expensive_thermal"],
                start_time=DateTime(2035, 1, 1),
                len=1,
                table_format=IS.TableFormat.WIDE,
            ) == full_wide[
                full_wide.DateTime .== DateTime(2035, 1, 1),
                ["DateTime", "expensive_thermal"],
            ]
            @test reader(investment_results, key) == full
        end
        @test_throws ArgumentError read_variable(
            investment_results,
            build_key;
            cols=String[],
        )
        @test_throws KeyError read_variable(
            investment_results,
            build_key;
            cols=["missing_technology"],
        )
    end

    saved_results = InvestmentProblemResults(output_dir)
    @test isnothing(get_portfolio(saved_results))
    @test get_investment_time_stamps(saved_results) == periods
    @test get_variable_values(saved_results) == get_variable_values(res)
    @test get_expression_values(saved_results) == get_expression_values(res)
    for (variable_type, expression_type, technology_type) in (
        (BuildCapacity, CapacityAdditions, thermal_type),
        (BuildPowerCapacity, PowerCapacityAdditions, storage_type),
        (BuildEnergyCapacity, EnergyCapacityAdditions, storage_type),
    )
        @test read_expression(
            saved_results,
            PSIN.ExpressionKey(
                expression_type,
                technology_type,
                string(ContinuousInvestment),
            ),
        ) == read_variable(
            investment_results,
            PSIN.VariableKey(variable_type, technology_type, string(ContinuousInvestment)),
        )
    end
    @test read_variable(
        saved_results,
        build_key;
        cols=["expensive_thermal"],
        start_time=DateTime(2035, 1, 1),
        len=1,
        table_format=IS.TableFormat.WIDE,
    ) == read_variable(
        investment_results,
        build_key;
        cols=["expensive_thermal"],
        start_time=DateTime(2035, 1, 1),
        len=1,
        table_format=IS.TableFormat.WIDE,
    )
    @test isnothing(set_portfolio!(saved_results, p_5bus))
    @test get_portfolio(saved_results) === p_5bus
    empty!(get_investment_time_stamps(saved_results))
    @test get_investment_time_stamps(saved_results) == periods
    @test_throws ArgumentError InvestmentProblemResults(result_dir)
    serialize_outputs(investment_results, result_dir)
    @test get_investment_time_stamps(InvestmentProblemResults(result_dir)) == periods
    @test get_variable_values(OptimizationProblemOutputs(result_dir)) ==
          get_variable_values(res)
    mismatched = OptimizationProblemOutputs(m)
    get_variable_values(mismatched)[dispatch_key][1, :value] += 1.0
    serialize_outputs(mismatched, result_dir)
    @test_throws ArgumentError InvestmentProblemResults(result_dir)

    template = InvestmentModelTemplate(
        capital,
        operations,
        feasibility,
        TransportModel(MultiRegionBalanceModel),
    )

    set_technology_model!(
        template,
        ["demand1", "demand2"],
        PSIP.ProjectedDemand{PSY.PowerLoad},
        StaticLoadInvestment,
        BasicDispatch,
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

    set_technology_model!(
        template,
        ["cheap_thermal", "expensive_thermal"],
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )

    set_technology_model!(
        template,
        ["test_branch"],
        PSIP.AggregateTransportTechnology{PSY.ACBranch},
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )

    set_technology_model!(
        template,
        ["test_storage"],
        PSIP.StorageTechnology{EnergyReservoirStorage},
        ContinuousInvestment,
        ChronologicalStorageDispatch,
        BasicDispatchFeasibility,
    )

    set_technology_model!(
        template,
        ["colocated_test"],
        ColocatedSupplyStorageTechnology{RenewableDispatch},
        ContinuousInvestment,
        ChronologicalColocatedDispatch,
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
    @test solve!(m; export_optimization_problem=false) ==
          PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    @test !isfile(joinpath(PSIN.get_output_dir(m), "model.bin"))
    @test get_investment_time_stamps(InvestmentProblemResults(PSIN.get_output_dir(m))) ==
          periods

    res = OptimizationProblemOutputs(m)
    @test length(IOM.list_variable_names(res)) == 21
    @test length(IOM.list_dual_names(res)) == 0
    @test length(PSIN.get_timestamps(res)) == 48

    # Weighted-energy expressions are always created, even with no requirements.
    container = IOM.get_optimization_container(m)
    expr_keys = PSIN.get_expression_keys(container)
    @test IOM.ExpressionKey(WeightedEnergyDemand, PSIP.Portfolio) in expr_keys
    @test IOM.ExpressionKey(
        WeightedEnergyGeneration,
        PSIP.SupplyTechnology{PSY.RenewableDispatch},
        "BasicDispatch",
    ) in expr_keys
    @test IOM.ExpressionKey(
        WeightedEnergyGeneration,
        PSIP.StorageTechnology{EnergyReservoirStorage},
        "ChronologicalStorageDispatch",
    ) in expr_keys
    @test IOM.ExpressionKey(
        WeightedEnergyGeneration,
        ColocatedSupplyStorageTechnology{RenewableDispatch},
        "ChronologicalColocatedDispatch",
    ) in expr_keys
    # The aggregation expressions are policy-specific, so they must NOT exist here.
    @test !any(
        PSIN.get_entry_type(k) in
        (WeightedEnergyShareGeneration, WeightedEnergyShareDemand) for k in expr_keys
    )
end

@testset "check_conflict_status — DenseAxisArray" begin
    m = JuMP.Model(HiGHS.Optimizer)
    JuMP.set_silent(m)
    @variable(m, x)
    c1 = @constraint(m, x >= 1.0)
    c2 = @constraint(m, x <= 0.0)
    JuMP.optimize!(m)
    @test JuMP.primal_status(m) != MathOptInterface.FEASIBLE_POINT

    JuMP.compute_conflict!(m)
    @test MathOptInterface.get(m, MathOptInterface.ConflictStatus()) ==
          MathOptInterface.CONFLICT_FOUND

    dim = ["c1", "c2"]
    cc = JuMP.Containers.DenseAxisArray{JuMP.ConstraintRef}(undef, dim)
    cc["c1"] = c1
    cc["c2"] = c2
    indices = PSIN.check_conflict_status(m, cc)
    @test !isempty(indices)
end

@testset "check_conflict_status — SparseAxisArray" begin
    m = JuMP.Model(HiGHS.Optimizer)
    JuMP.set_silent(m)
    @variable(m, x)
    c1 = @constraint(m, x >= 1.0)
    c2 = @constraint(m, x <= 0.0)
    JuMP.optimize!(m)
    @test JuMP.primal_status(m) != MathOptInterface.FEASIBLE_POINT

    JuMP.compute_conflict!(m)
    @test MathOptInterface.get(m, MathOptInterface.ConflictStatus()) ==
          MathOptInterface.CONFLICT_FOUND

    sparse_cc = JuMP.Containers.SparseAxisArray(Dict(("c1",) => c1, ("c2",) => c2))
    indices = PSIN.check_conflict_status(m, sparse_cc)
    @test !isempty(indices)
end

@testset "Investment model calculate_conflict=true detects infeasibility" begin
    p_5bus, op_days = test_2_zone_portfolio()
    weights = [365, 365]
    periods = [
        (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
        (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
    ]
    capital = DiscountedCashFlow(Year(2025), periods)
    operations = OperationalRepresentativeDays(op_days, weights)
    feasibility = RepresentativePeriods(Vector{Vector{Dates}}())

    template = InvestmentModelTemplate(
        capital,
        operations,
        feasibility,
        TransportModel(MultiRegionBalanceModel),
    )
    set_technology_model!(
        template,
        ["demand1", "demand2"],
        PSIP.ProjectedDemand{PSY.PowerLoad},
        StaticLoadInvestment,
        BasicDispatch,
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
    set_technology_model!(
        template,
        ["cheap_thermal", "expensive_thermal"],
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )

    m = DecisionModel{SingleInstanceSolve}(
        template,
        p_5bus;
        optimizer=HiGHS.Optimizer,
        calculate_conflict=true,
        system_to_file=false,
        store_variable_names=true,
    )

    @test build!(m; output_dir=mktempdir(; cleanup=true)) == IOM.ModelBuildStatus.BUILT

    # Force infeasibility by setting the RHS of a registered balance constraint to an
    # impossibly large demand value, so the constraint is captured in the IIS conflict dict.
    container = IOM.get_optimization_container(m)
    jump_model = PSIN.get_jump_model(container)
    balance_key = first(
        k for k in keys(IOM.get_constraints(container)) if
        PSIN.get_entry_type(k) == PSIN.MultiRegionBalanceConstraint
    )
    balance_con = IOM.get_constraints(container)[balance_key]
    JuMP.set_normalized_rhs(first(balance_con), 1e18)

    # Silences the logs and conflict search of the expected failure
    status = redirect_stdout(devnull) do
        solve!(m; export_optimization_problem=false, console_level=Logging.AboveMaxLevel)
    end
    @test status == PSIN.RunStatus.FAILED
    conflict = IOM.get_infeasibility_conflict(container)
    @test !isempty(conflict)
    # The conflict search leaves the optimizer silent again.
    @test MOI.get(jump_model, MOI.Silent())

    # The conflict table must print with the installed PrettyTables version.
    key, indices = first(conflict)
    table = sprint(PSIN._print_conflict_table, key, indices)
    @test occursin(string(key), table)
end

@testset "Results of a technology named time_index" begin
    p_5bus, op_days = test_2_zone_portfolio()
    thermal_type = PSIP.SupplyTechnology{ThermalStandard}
    expensive = PSIP.get_technology(thermal_type, p_5bus, "expensive_thermal")
    PSIP.add_technology!(
        p_5bus,
        thermal_type(;
            prime_mover_type=PrimeMovers.ST,
            capital_costs=PSIP.CapitalCost(
                IS.build_static_curve(
                    PSIP.get_capital_cost(PSIP.get_capital_costs(expensive), u"NU"),
                    expensive,
                    DateTime(2030),
                ),
                0.0,
            ),
            available=true,
            name="time_index",
            fuel=[ThermalFuels.COAL],
            power_systems_type="ThermalStandard",
            operation_costs=PSIP.get_operation_costs(expensive, u"NU"),
            capacity_limits=(min=0.0, max=1e8),
            outage_factor=(planned=0.0, forced=0.05),
            region=PSIP.get_region(expensive),
            unit_size=75.0,
            financial_data=PSIP.get_financial_data(expensive),
        ),
    )
    periods = [
        (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
        (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
    ]
    template = InvestmentModelTemplate(
        DiscountedCashFlow(Year(2025), periods),
        OperationalRepresentativeDays(op_days, [365, 365]),
        RepresentativePeriods(Vector{Vector{Dates}}()),
        TransportModel(MultiRegionBalanceModel),
    )
    set_technology_model!(
        template,
        ["demand1", "demand2"],
        PSIP.ProjectedDemand{PSY.PowerLoad},
        StaticLoadInvestment,
        BasicDispatch,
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
    set_technology_model!(
        template,
        ["cheap_thermal", "expensive_thermal", "time_index"],
        thermal_type,
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    m = DecisionModel{SingleInstanceSolve}(
        template,
        p_5bus;
        optimizer=HiGHS.Optimizer,
        system_to_file=false,
    )
    @test build!(m; output_dir=mktempdir(; cleanup=true)) == IOM.ModelBuildStatus.BUILT
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED

    dispatch = read_variable(
        m,
        PSIN.VariableKey(ActivePowerVariable, thermal_type, string(BasicDispatch)),
    )
    @test names(dispatch) == ["time_index", "name", "value"]
    rows = filter(r -> r.name == "time_index", dispatch)
    @test rows.time_index == 1:48
    @test sort(unique(dispatch.name)) ==
          ["cheap_thermal", "expensive_thermal", "time_index"]
end

@testset "Build and solve hydro portfolio with BasicDispatchWithBudget" begin
    p_hydro, op_days = test_hydro_portfolio()
    weights = [365, 365]
    periods = [
        (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
        (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
    ]
    capital = DiscountedCashFlow(Year(2025), periods)
    operations = OperationalRepresentativeDays(op_days, weights)
    feasibility = RepresentativePeriods(Vector{Vector{Dates}}())

    template = InvestmentModelTemplate(
        capital,
        operations,
        feasibility,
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
        PSIP.HydroTechnology{PSY.HydroDispatch},
        ContinuousInvestment,
        BasicDispatchWithBudget,
        BasicDispatchFeasibility,
    )

    model = DecisionModel{SingleInstanceSolve}(
        template,
        p_hydro,
        nothing;
        optimizer=HiGHS.Optimizer,
        system_to_file=false,
        store_variable_names=true,
    )

    mktempdir() do path
        status = build!(model; output_dir=path)
        @test status == IOM.ModelBuildStatus.BUILT

        container = IOM.get_optimization_container(model)

        @test haskey(
            IOM.get_constraints(container),
            PSIN.ConstraintKey(
                PSIN.ActivePowerLimitsConstraint,
                PSIP.HydroTechnology{PSY.HydroDispatch},
                "BasicDispatchWithBudget",
            ),
        )

        @test haskey(
            IOM.get_constraints(container),
            PSIN.ConstraintKey(
                HydroEnergyBudgetConstraint,
                PSIP.HydroTechnology{PSY.HydroDispatch},
                "BasicDispatchWithBudget",
            ),
        )

        run_status = solve!(model; output_dir=path)
        @test run_status == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
        @test !isfile(joinpath(path, "jump_model.json"))
        @test solve!(model; output_dir=path, export_optimization_problem=true) ==
              PSIN.RunStatus.SUCCESSFULLY_FINALIZED
        @test isfile(joinpath(path, "jump_model.json"))

        # Hydro's daily budget of 0.5 × 24 h covers 2400 MWh (2030) and 2880 MWh (2035)
        capacity = read_expression(
            model,
            PSIN.ExpressionKey(
                CumulativeCapacity,
                PSIP.HydroTechnology{PSY.HydroDispatch},
                "ContinuousInvestment",
            ),
        )
        @test sort(capacity, :time_index).value ≈ [200.0, 240.0]
        dispatch = read_variable(
            model,
            PSIN.VariableKey(
                ActivePowerVariable,
                PSIP.HydroTechnology{PSY.HydroDispatch},
                "BasicDispatchWithBudget",
            ),
        )
        @test sum(dispatch[dispatch.time_index .<= 24, :value]) ≈ 2400.0
        @test sum(dispatch[dispatch.time_index .> 24, :value]) ≈ 2880.0
    end
end

@testset "Hydro budget constraint satisfied with 0.05 factor" begin
    p_tight, op_days = test_constrained_hydro_portfolio()
    hydro = PSIP.get_technology(PSIP.HydroTechnology{PSY.HydroDispatch}, p_tight, "hydro")
    PSIP.set_capital_costs!(hydro, PSIP.CapitalCost(LinearCurve(0.0), 0.0))
    weights = [365, 365]
    periods = [
        (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
        (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
    ]
    capital = DiscountedCashFlow(Year(2025), periods)
    operations = OperationalRepresentativeDays(op_days, weights)
    feasibility = RepresentativePeriods(Vector{Vector{Dates}}())

    template = InvestmentModelTemplate(
        capital,
        operations,
        feasibility,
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
        PSIP.HydroTechnology{PSY.HydroDispatch},
        ContinuousInvestment,
        BasicDispatchWithBudget,
        BasicDispatchFeasibility,
    )

    set_technology_model!(
        template,
        ["backup_thermal"],
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )

    model = DecisionModel{SingleInstanceSolve}(
        template,
        p_tight,
        nothing;
        optimizer=HiGHS.Optimizer,
        system_to_file=false,
        store_variable_names=true,
    )

    mktempdir() do path
        build!(model; output_dir=path)
        run_status = solve!(model; output_dir=path)
        @test run_status == PSIN.RunStatus.SUCCESSFULLY_FINALIZED

        hydro_df = read_variable(
            model,
            PSIN.VariableKey(
                ActivePowerVariable,
                PSIP.HydroTechnology{PSY.HydroDispatch},
                "BasicDispatchWithBudget",
            ),
        )

        cap_df = read_expression(
            model,
            IOM.ExpressionKey(
                CumulativeCapacity,
                PSIP.HydroTechnology{PSY.HydroDispatch},
                "ContinuousInvestment",
            ),
        )

        hydro_rows = filter(r -> r.name == "hydro", hydro_df)
        cap_rows = filter(r -> r.name == "hydro", cap_df)

        budget_factor = 0.05
        hours_per_period = 24
        tol = 1e-4

        dispatch_p1 = sum(filter(r -> r.time_index in 1:24, hydro_rows).value)
        cap_p1 = only(filter(r -> r.time_index == 1, cap_rows)).value
        @test cap_p1 ≈ 500.0
        @test dispatch_p1 ≈ cap_p1 * budget_factor * hours_per_period atol = tol

        dispatch_p2 = sum(filter(r -> r.time_index in 25:48, hydro_rows).value)
        cap_p2 = only(filter(r -> r.time_index == 2, cap_rows)).value
        @test cap_p2 ≈ 500.0
        @test dispatch_p2 ≈ cap_p2 * budget_factor * hours_per_period atol = tol
    end
end

@testset "Build and solve hydro portfolio with BasicDispatch" begin
    p_hydro, op_days = test_hydro_basic_dispatch_portfolio()
    weights = [365, 365]
    periods = [
        (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
        (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
    ]
    capital = DiscountedCashFlow(Year(2025), periods)
    operations = OperationalRepresentativeDays(op_days, weights)
    feasibility = RepresentativePeriods(Vector{Vector{Dates}}())

    template = InvestmentModelTemplate(
        capital,
        operations,
        feasibility,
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
        PSIP.HydroTechnology{PSY.HydroDispatch},
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )

    model = DecisionModel{SingleInstanceSolve}(
        template,
        p_hydro,
        nothing;
        optimizer=HiGHS.Optimizer,
        system_to_file=false,
        store_variable_names=true,
    )

    mktempdir() do path
        status = build!(model; output_dir=path)
        @test status == IOM.ModelBuildStatus.BUILT

        container = IOM.get_optimization_container(model)

        @test haskey(
            IOM.get_constraints(container),
            PSIN.ConstraintKey(
                PSIN.ActivePowerLimitsConstraint,
                PSIP.HydroTechnology{PSY.HydroDispatch},
                "BasicDispatch",
            ),
        )

        run_status = solve!(model; output_dir=path)
        @test run_status == PSIN.RunStatus.SUCCESSFULLY_FINALIZED

        # 0.8 capacity factor times 0.95 availability
        cap_factor = 0.8 * 0.95
        hydro_df = read_variable(
            model,
            PSIN.VariableKey(
                PSIN.ActivePowerVariable,
                PSIP.HydroTechnology{PSY.HydroDispatch},
                "BasicDispatch",
            ),
        )
        cap_df = read_expression(
            model,
            IOM.ExpressionKey(
                PSIN.CumulativeCapacity,
                PSIP.HydroTechnology{PSY.HydroDispatch},
                "ContinuousInvestment",
            ),
        )
        hydro_rows = filter(r -> r.name == "hydro", hydro_df)
        cap_rows = filter(r -> r.name == "hydro", cap_df)
        tol = 1e-4

        cap_p1 = only(filter(r -> r.time_index == 1, cap_rows)).value
        dispatch_p1_max = maximum(filter(r -> r.time_index in 1:24, hydro_rows).value)
        @test cap_p1 ≈ 100.0 / cap_factor
        @test dispatch_p1_max ≈ cap_factor * cap_p1 atol = tol

        cap_p2 = only(filter(r -> r.time_index == 2, cap_rows)).value
        dispatch_p2_max = maximum(filter(r -> r.time_index in 25:48, hydro_rows).value)
        @test cap_p2 ≈ 120.0 / cap_factor
        @test dispatch_p2_max ≈ cap_factor * cap_p2 atol = tol
    end
end

@testset "Build and solve 2 Zone Portfolio with EnergyShareRequirement" begin
    p_5bus, op_days = test_2_zone_portfolio()

    # Wind must supply at least 150% (2030) and 160% (2035) of demand2. Policies are
    # attached to wind and demand2 through their `requirements` field.
    wind = PSIP.get_technology(PSIP.SupplyTechnology{PSY.RenewableDispatch}, p_5bus, "wind")
    demand2 = PSIP.get_technology(PSIP.ProjectedDemand{PSY.PowerLoad}, p_5bus, "demand2")

    fraction = 1.5
    fraction_2035 = 1.6
    esr = PSIP.EnergyShareRequirements(;
        name="wind_share",
        available=true,
        target_year=2030,
        generation_fraction_requirement=fraction,
    )
    # A second policy of the same type, registered through its own
    # `set_requirement_model!` call below.
    esr_2035 = PSIP.EnergyShareRequirements(;
        name="wind_share_2035",
        available=true,
        target_year=2035,
        generation_fraction_requirement=fraction_2035,
    )
    PSIP.add_requirement!(p_5bus, esr)
    PSIP.add_requirement!(p_5bus, esr_2035)
    PSIP.set_requirements!(wind, [esr, esr_2035])
    PSIP.set_requirements!(demand2, [esr, esr_2035])

    weights = [365, 365]
    periods = [
        (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
        (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
    ]
    capital = DiscountedCashFlow(Year(2025), periods)
    operations = OperationalRepresentativeDays(op_days, weights)
    feasibility = RepresentativePeriods(Vector{Vector{Dates}}())

    template = InvestmentModelTemplate(
        capital,
        operations,
        feasibility,
        TransportModel(MultiRegionBalanceModel),
    )

    set_technology_model!(
        template,
        ["demand1", "demand2"],
        PSIP.ProjectedDemand{PSY.PowerLoad},
        StaticLoadInvestment,
        BasicDispatch,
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
    set_technology_model!(
        template,
        ["cheap_thermal", "expensive_thermal"],
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    set_technology_model!(
        template,
        ["test_branch"],
        PSIP.AggregateTransportTechnology{PSY.ACBranch},
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )

    # Models of the same type and formulation are merged at build time.
    set_requirement_model!(
        template,
        ["wind_share"],
        PSIP.EnergyShareRequirements,
        RequirementEnergyShare,
    )
    set_requirement_model!(
        template,
        ["wind_share_2035"],
        PSIP.EnergyShareRequirements,
        RequirementEnergyShare,
    )
    requirement_map = PSIN.get_requirement_formulation_to_names_map(
        PSIN.get_requirement_models(template),
        p_5bus,
    )
    @test sort(requirement_map[(PSIP.EnergyShareRequirements, RequirementEnergyShare)]) ==
          ["wind_share", "wind_share_2035"]

    # A requirement can only belong to one requirement model.
    duplicated_template = deepcopy(template)
    set_requirement_model!(
        duplicated_template,
        ["wind_share"],
        PSIP.EnergyShareRequirements,
        RequirementEnergyShare,
    )
    @test_throws ErrorException PSIN.names_to_requirement_model_map(
        PSIN.get_requirement_models(duplicated_template),
    )

    # Each requirement keeps the model it was registered with.
    requirement_models =
        PSIN.names_to_requirement_model_map(PSIN.get_requirement_models(template))
    model_vector = PSIN.names_to_requirement_model_vector(
        requirement_models,
        ["wind_share", "wind_share_2035"],
    )
    @test model_vector[1] !== model_vector[2]
    @test model_vector ==
          [requirement_models["wind_share"], requirement_models["wind_share_2035"]]

    m = DecisionModel{SingleInstanceSolve}(
        template,
        p_5bus;
        optimizer=HiGHS.Optimizer,
        system_to_file=false,
        store_variable_names=true,
    )

    @test build!(m; output_dir=mktempdir(; cleanup=true)) == IOM.ModelBuildStatus.BUILT
    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED

    container = IOM.get_optimization_container(m)
    @test haskey(
        IOM.get_constraints(container),
        PSIN.ConstraintKey(
            PSIN.EnergyShareRequirementConstraint,
            PSIP.EnergyShareRequirements,
        ),
    )

    # target_year 2030 is op_ix=1 (time steps 1:24); both sides carry the same weight, so
    # 2030 wind generation is compared with the 2030 Zone_2 demand.
    wind_df = read_variable(
        m,
        PSIN.VariableKey(
            ActivePowerVariable,
            PSIP.SupplyTechnology{PSY.RenewableDispatch},
            "BasicDispatch",
        ),
    )
    wind_rows = filter(r -> r.name == "wind", wind_df)
    total_wind_2030 = sum(filter(r -> r.time_index in 1:24, wind_rows).value)

    d_2030 = IS.get_time_series(
        IS.SingleTimeSeries,
        demand2,
        "ops_demand";
        features=Dict("year" => "2030", "rep_day" => 1),
    )
    # The demand series is normalized to the peak demand
    total_demand_2030 =
        sum(TimeSeries.values(d_2030.data)) * PSIP.get_peak_demand_mw(demand2, u"NU")

    @test total_wind_2030 ≈ fraction * total_demand_2030 rtol = 1e-6

    total_wind_2035 = sum(filter(r -> r.time_index in 25:48, wind_rows).value)
    d_2035 = IS.get_time_series(
        IS.SingleTimeSeries,
        demand2,
        "ops_demand";
        features=Dict("year" => "2035", "rep_day" => 2),
    )
    @test total_wind_2035 ≈
          fraction_2035 *
          sum(TimeSeries.values(d_2035.data)) *
          PSIP.get_peak_demand_mw(demand2, u"NU") rtol = 1e-6

    # op_ix=1 (2030 representative day) carries the per-year weight 365.
    weight_1 = 365

    # WeightedEnergyGeneration[wind, op_ix=1] == weight * Σ_t P[wind, t in 1:24].
    weg_df = read_expression(
        m,
        IOM.ExpressionKey(
            WeightedEnergyGeneration,
            PSIP.SupplyTechnology{PSY.RenewableDispatch},
            "BasicDispatch",
        ),
    )
    weg_wind_1 = only(filter(r -> r.name == "wind" && r.time_index == 1, weg_df)).value
    @test isapprox(weg_wind_1, weight_1 * total_wind_2030; atol=1e-2)

    # WeightedEnergyDemand[Zone_2, op_ix=1] == weight * Σ ops_demand (demand2 is Zone_2).
    wed_df = read_expression(m, IOM.ExpressionKey(WeightedEnergyDemand, PSIP.Portfolio))
    wed_zone2_1 = only(filter(r -> r.name == "Zone_2" && r.time_index == 1, wed_df)).value
    @test isapprox(wed_zone2_1, weight_1 * total_demand_2030; atol=1e-2)

    # WeightedEnergyShareGeneration["wind_share", op_ix=1] == WEG[wind, op_ix=1]
    # (single eligible resource).
    wesg_df = read_expression(
        m,
        IOM.ExpressionKey(WeightedEnergyShareGeneration, PSIP.EnergyShareRequirements),
    )
    wesg_1 = only(filter(r -> r.name == "wind_share" && r.time_index == 1, wesg_df)).value
    @test isapprox(wesg_1, weg_wind_1; atol=1e-2)

    # WeightedEnergyShareDemand["wind_share", op_ix=1] == weight * total_demand_2030
    # (single contributing load, demand2).
    wesd_df = read_expression(
        m,
        IOM.ExpressionKey(WeightedEnergyShareDemand, PSIP.EnergyShareRequirements),
    )
    wesd_1 = only(filter(r -> r.name == "wind_share" && r.time_index == 1, wesd_df)).value
    @test isapprox(wesd_1, weight_1 * total_demand_2030; atol=1e-2)
end

function _build_thermal_investment_model(investment_formulation; min_capacity=nothing)
    p_5bus, op_days = test_2_zone_portfolio()
    if !isnothing(min_capacity)
        thermal = PSIP.get_technology(
            PSIP.SupplyTechnology{PSY.ThermalStandard},
            p_5bus,
            "expensive_thermal",
        )
        max_capacity = PSIP.get_capacity_limits(thermal, u"NU").max
        PSIP.set_capacity_limits!(
            thermal,
            (min=min_capacity * u"MW", max=max_capacity * u"MW"),
        )
    end
    periods = [
        (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
        (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
    ]
    template = InvestmentModelTemplate(
        DiscountedCashFlow(Year(2025), periods),
        OperationalRepresentativeDays(op_days, [365, 365]),
        RepresentativePeriods(Vector{Vector{Dates}}()),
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
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    set_technology_model!(
        template,
        ["expensive_thermal"],
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        investment_formulation,
        BasicDispatch,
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
    return m, p_5bus
end

@testset "Supply technology with discrete investment" begin
    thermal_type = PSIP.SupplyTechnology{PSY.ThermalStandard}
    m_continuous, _ = _build_thermal_investment_model(ContinuousInvestment)
    continuous_container = PSIN.get_optimization_container(m_continuous)
    continuous_build = PSIN.get_variable(
        continuous_container,
        PSIN.BuildCapacity(),
        thermal_type,
        "ContinuousInvestment",
    )
    mw_cost = JuMP.coefficient(
        JuMP.objective_function(PSIN.get_jump_model(continuous_container)),
        continuous_build["expensive_thermal", 1],
    )

    for (formulation, is_discrete) in
        ((BinaryInvestment, JuMP.is_binary), (IntegerInvestment, JuMP.is_integer))
        m, p_5bus = _build_thermal_investment_model(formulation)
        container = PSIN.get_optimization_container(m)
        unit_size = PSIP.get_unit_size(
            PSIP.get_technology(thermal_type, p_5bus, "expensive_thermal"),
            u"NU",
        )
        meta = string(formulation)

        build = PSIN.get_variable(container, PSIN.BuildCapacity(), thermal_type, meta)
        capacity =
            PSIN.get_expression(container, PSIN.CumulativeCapacity(), thermal_type, meta)
        additions =
            PSIN.get_expression(container, PSIN.CapacityAdditions(), thermal_type, meta)
        time_steps = PSIN.get_investment_time_steps(IOM.get_time_mapping(container))
        for t in time_steps
            @test is_discrete(build["expensive_thermal", t])
            # Each unit built adds unit_size MW of capacity.
            for build_t in time_steps
                @test JuMP.coefficient(
                    capacity["expensive_thermal", t],
                    build["expensive_thermal", build_t],
                ) == (build_t <= t ? unit_size : 0.0)
                @test JuMP.coefficient(
                    additions["expensive_thermal", t],
                    build["expensive_thermal", build_t],
                ) == (t == build_t ? unit_size : 0.0)
            end
        end

        # The cost of building one unit is the per-MW cost of the continuous formulation
        # times the unit size.
        unit_cost = JuMP.coefficient(
            JuMP.objective_function(PSIN.get_jump_model(container)),
            build["expensive_thermal", 1],
        )
        @test unit_cost ≈ unit_size * mw_cost

        @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
        if formulation == BinaryInvestment
            @test sum(JuMP.value.(build["expensive_thermal", :])) <= 1.0 + 1e-6
        end
        results = InvestmentProblemResults(m)
        saved_results = InvestmentProblemResults(PSIN.get_output_dir(m))
        build_key = PSIN.VariableKey(BuildCapacity, thermal_type, meta)
        additions_key = PSIN.ExpressionKey(CapacityAdditions, thermal_type, meta)
        raw_builds = read_variable(results, build_key)
        @test read_variable(saved_results, build_key) == raw_builds
        @test read_expression(saved_results, additions_key).value ≈
              unit_size .* raw_builds.value
    end

    # A discrete investment needs a positive unit size.
    thermal = PSIP.get_technology(thermal_type, test_2_zone_portfolio()[1], "cheap_thermal")
    PSIP.set_unit_size!(thermal, 0.0u"MW")
    @test_throws ErrorException PSIN.get_unit_size(
        PSIN.BuildCapacity(),
        thermal,
        IntegerInvestment(),
    )
end

@testset "Minimum cumulative capacity" begin
    # "expensive_thermal" has no existing capacity and 75 MW units; its minimum exceeds the
    # system's needs and applies to its cumulative capacity in every period.
    thermal_type = PSIP.SupplyTechnology{PSY.ThermalStandard}
    min_capacity = 3000.0
    for (formulation, mw_per_unit) in
        ((ContinuousInvestment, 1.0), (IntegerInvestment, 75.0))
        m, _ = _build_thermal_investment_model(formulation; min_capacity=min_capacity)
        container = PSIN.get_optimization_container(m)
        meta = string(formulation)
        build = PSIN.get_variable(container, PSIN.BuildCapacity(), thermal_type, meta)
        min_cap = PSIN.get_constraint(
            container,
            PSIN.MinimumCumulativeCapacity(),
            thermal_type,
            meta,
        )
        @test axes(min_cap)[1] == ["expensive_thermal"]
        for t in PSIN.get_investment_time_steps(IOM.get_time_mapping(container))
            @test JuMP.lower_bound(build["expensive_thermal", t]) == 0.0
            @test JuMP.normalized_rhs(min_cap["expensive_thermal", t]) == min_capacity
            @test JuMP.normalized_coefficient(
                min_cap["expensive_thermal", t],
                build["expensive_thermal", 1],
            ) == mw_per_unit
        end

        @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
        capacity = filter(
            r -> r.name == "expensive_thermal",
            read_expression(m, PSIN.ExpressionKey(CumulativeCapacity, thermal_type, meta)),
        )
        @test all(capacity.value .>= min_capacity - 1e-6)
        builds =
            sort!(
                filter(
                    r -> r.name == "expensive_thermal",
                    read_variable(m, PSIN.VariableKey(BuildCapacity, thermal_type, meta)),
                ),
                :time_index,
            ).value
        # The capacity built in the first period also counts in the second, so nothing else
        # has to be built.
        @test builds[2] ≈ 0.0 atol = 1e-6
        @test builds[1] * mw_per_unit >= min_capacity - 1e-6
    end
end

@testset "Storage technology with IntegerInvestment" begin
    p_5bus, op_days = test_2_zone_portfolio()
    periods = [
        (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
        (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
    ]
    template = InvestmentModelTemplate(
        DiscountedCashFlow(Year(2025), periods),
        OperationalRepresentativeDays(op_days, [365, 365]),
        RepresentativePeriods(Vector{Vector{Dates}}()),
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
        PSIP.SupplyTechnology{PSY.ThermalStandard},
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    storage_type = PSIP.StorageTechnology{EnergyReservoirStorage}
    set_technology_model!(
        template,
        ["test_storage"],
        storage_type,
        IntegerInvestment,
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

    @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    results = InvestmentProblemResults(m)
    saved_results = InvestmentProblemResults(PSIN.get_output_dir(m))
    container = PSIN.get_optimization_container(m)
    storage = PSIP.get_technology(storage_type, p_5bus, "test_storage")
    # Power capacity is built in units of the discharge size and energy capacity in units of
    # the energy size.
    for (variable_type, expression_type, additions_type, unit_size) in (
        (
            PSIN.BuildPowerCapacity,
            PSIN.CumulativePowerCapacity,
            PSIN.PowerCapacityAdditions,
            PSIP.get_unit_size_discharge(storage, u"NU"),
        ),
        (
            PSIN.BuildEnergyCapacity,
            PSIN.CumulativeEnergyCapacity,
            PSIN.EnergyCapacityAdditions,
            PSIP.get_unit_size_energy(storage, u"NU"),
        ),
    )
        build =
            PSIN.get_variable(container, variable_type(), storage_type, "IntegerInvestment")
        capacity = PSIN.get_expression(
            container,
            expression_type(),
            storage_type,
            "IntegerInvestment",
        )
        @test JuMP.is_integer(build["test_storage", 1])
        additions = PSIN.get_expression(
            container,
            additions_type(),
            storage_type,
            "IntegerInvestment",
        )
        time_steps = PSIN.get_investment_time_steps(IOM.get_time_mapping(container))
        for t in time_steps, build_t in time_steps
            @test JuMP.coefficient(
                capacity["test_storage", t],
                build["test_storage", build_t],
            ) == (build_t <= t ? unit_size : 0.0)
            @test JuMP.coefficient(
                additions["test_storage", t],
                build["test_storage", build_t],
            ) == (t == build_t ? unit_size : 0.0)
        end
        build_key = PSIN.VariableKey(variable_type, storage_type, "IntegerInvestment")
        additions_key =
            PSIN.ExpressionKey(additions_type, storage_type, "IntegerInvestment")
        raw_builds = read_variable(results, build_key)
        @test read_variable(saved_results, build_key) == raw_builds
        @test read_expression(saved_results, additions_key).value ≈
              unit_size .* raw_builds.value
    end
end

@testset "Storage technology with asymmetric investment" begin
    storage_type = PSIP.StorageTechnology{EnergyReservoirStorage}
    charge_cost = 50_000.0
    for (formulation, charge_unit, energy_unit) in (
        (ContinuousAsymmetricInvestment, 1.0, 1.0),
        (IntegerAsymmetricInvestment, 5.0, 10.0),
    )
        p_5bus, op_days = test_2_zone_portfolio()
        storage = PSIP.get_technology(storage_type, p_5bus, "test_storage")
        costs = PSIP.get_capital_costs(storage)
        PSIP.set_capital_costs!(
            storage,
            PSIP.StorageCapitalCost(;
                charge_capital_cost=LinearCurve(charge_cost),
                discharge_capital_cost=PSIP.get_discharge_capital_cost(costs, u"NU"),
                energy_capital_cost=PSIP.get_energy_capital_cost(costs, u"NU"),
                interconnection_cost=0.0,
            ),
        )
        PSIP.set_capacity_limits_charge!(storage, (min=0.0u"MW", max=150.0u"MW"))
        PSIP.set_unit_size_charge!(storage, 5.0u"MW")
        template = InvestmentModelTemplate(
            DiscountedCashFlow(
                Year(2025),
                [
                    (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
                    (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
                ],
            ),
            OperationalRepresentativeDays(op_days, [365, 365]),
            RepresentativePeriods(Vector{Vector{Dates}}()),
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
            PSIP.SupplyTechnology{PSY.ThermalStandard},
            ContinuousInvestment,
            BasicDispatch,
            BasicDispatchFeasibility,
        )
        set_technology_model!(
            template,
            ["test_storage"],
            storage_type,
            formulation,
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
        meta = string(formulation)
        variable(variable_type, variable_meta=meta) =
            PSIN.get_variable(container, variable_type, storage_type, variable_meta)
        build_charge = variable(BuildChargeCapacity())
        build_power = variable(BuildPowerCapacity())
        build_energy = variable(BuildEnergyCapacity())
        @test JuMP.is_integer(build_charge["test_storage", 1]) ==
              (formulation == IntegerAsymmetricInvestment)
        charge_capacity =
            PSIN.get_expression(container, CumulativeChargeCapacity(), storage_type, meta)
        @test JuMP.coefficient(
            charge_capacity["test_storage", 2],
            build_charge["test_storage", 1],
        ) == charge_unit
        @test JuMP.coefficient(
            charge_capacity["test_storage", 2],
            build_power["test_storage", 1],
        ) == 0.0

        constraint(constraint_type, constraint_meta) =
            PSIN.get_constraint(container, constraint_type(), storage_type, constraint_meta)
        charge_limit = constraint(
            PSIN.InputActivePowerVariableLimitsConstraint,
            "CyclicalStorageDispatch",
        )
        discharge_limit = constraint(
            PSIN.OutputActivePowerVariableLimitsConstraint,
            "CyclicalStorageDispatch",
        )
        @test JuMP.normalized_coefficient(
            charge_limit["test_storage", 1],
            build_charge["test_storage", 1],
        ) == -charge_unit
        @test JuMP.normalized_coefficient(
            charge_limit["test_storage", 1],
            build_power["test_storage", 1],
        ) == 0.0
        @test JuMP.normalized_coefficient(
            discharge_limit["test_storage", 1],
            build_charge["test_storage", 1],
        ) == 0.0
        charge_capacity_limit = constraint(PSIN.CumulativeChargeCapacityLimit, meta)
        @test JuMP.constraint_object(charge_capacity_limit["test_storage", 1]).set ==
              MOI.Interval(0.0, 150.0)

        # Charge capacity is priced like energy capacity, with its own capital cost
        capital_terms = PSIN.get_capital_terms(container.objective_function)
        energy_cost = PSY.get_proportional_term(
            PSY.get_function_data(PSIP.get_energy_capital_cost(costs, u"NU")),
        )
        for t in 1:2
            @test JuMP.coefficient(capital_terms, build_charge["test_storage", t]) /
                  JuMP.coefficient(capital_terms, build_energy["test_storage", t]) ≈
                  (charge_cost * charge_unit) / (energy_cost * energy_unit)
        end
        @test solve!(m) == PSIN.RunStatus.SUCCESSFULLY_FINALIZED
    end
end

@testset "Operation costs are discounted from the start of the investment period" begin
    # The first investment period starts in 2028, but its representative day is in 2030.
    # Its annual operation costs are valued at the start of 2028 and discounted from there.
    p_5bus, op_days = test_2_zone_portfolio()
    thermal_type = PSIP.SupplyTechnology{PSY.ThermalStandard}
    wind_type = PSIP.SupplyTechnology{PSY.RenewableDispatch}
    wind = PSIP.get_technology(wind_type, p_5bus, "wind")
    curtailment_price = 11.0
    PSIP.set_operation_costs!(
        wind,
        RenewableGenerationCost(;
            variable_operation_cost=CostCurve(LinearCurve(0.0)),
            curtailment_cost=CostCurve(LinearCurve(curtailment_price)),
        ),
    )
    # The capital cost time series have no value for 2028
    for technology in (
        wind,
        PSIP.get_technology(thermal_type, p_5bus, "cheap_thermal"),
        PSIP.get_technology(thermal_type, p_5bus, "expensive_thermal"),
    )
        curve = PSIP.get_capital_cost(PSIP.get_capital_costs(technology), u"NU")
        PSIP.set_capital_costs!(
            technology,
            PSIP.CapitalCost(IS.build_static_curve(curve, technology, DateTime(2030)), 0.0),
        )
    end
    periods = [
        (Date(Month(1), Year(2028)), Date(Month(12), Year(2034))),
        (Date(Month(1), Year(2035)), Date(Month(12), Year(2039))),
    ]
    template = InvestmentModelTemplate(
        DiscountedCashFlow(Year(2025), periods),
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
        ["cheap_thermal", "expensive_thermal"],
        thermal_type,
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    set_technology_model!(
        template,
        ["wind"],
        wind_type,
        ContinuousInvestment,
        BasicDispatch,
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
    thermal = PSIP.get_technology(thermal_type, p_5bus, "cheap_thermal")
    financials = PSIP.get_financial_data(thermal)
    r = PSIP.get_discount_rate(financials)
    base_year = PSIN.get_base_year(IOM.get_time_mapping(container))
    cost_per_mwh = PSY.get_proportional_term(
        PSY.get_value_curve(
            PSY.get_variable_operation_cost(PSIP.get_operation_costs(thermal, u"NU")),
        ),
    )
    tech_base_year = PSIP.get_technology_base_year(financials)
    dollars_to_base_year =
        (1.0 + PSIP.get_inflation_rate(financials))^(-(tech_base_year - base_year))
    # Seven annual payments, 2028 to 2034, valued at the start of 2028
    annuity = sum((1.0 + r)^(-k) for k in 0:6)
    period_weight = 365 * annuity / (1.0 + r)^(2028 - base_year)
    expected = cost_per_mwh * dollars_to_base_year * period_weight

    dispatch = PSIN.get_variable(
        container,
        PSIN.ActivePowerVariable(),
        thermal_type,
        "BasicDispatch",
    )
    objective = JuMP.objective_function(PSIN.get_jump_model(container))
    for t in (1, 12, 24)
        @test JuMP.coefficient(objective, dispatch["cheap_thermal", t]) ≈ expected
    end

    wind_dispatch =
        PSIN.get_variable(container, PSIN.ActivePowerVariable(), wind_type, "BasicDispatch")
    curtailment =
        PSIN.get_expression(container, PSIN.CurtailmentCost(), wind_type, "BasicDispatch")
    @test JuMP.coefficient(curtailment["wind", 1], wind_dispatch["wind", 1]) ≈
          -curtailment_price * period_weight
end

@testset "Technology and line models need unique names" begin
    m = thermal_test_model(BasicDispatch)
    set_technology_model!(
        PSIN.get_template(m),
        ["cheap_thermal"],
        PSIP.AggregateTransportTechnology{PSY.ACBranch},
        ContinuousInvestment,
        BasicDispatch,
        BasicDispatchFeasibility,
    )
    build_log = build_expecting_failure(m)
    @test occursin(
        "Names used by more than one technology or line model: cheap_thermal",
        build_log,
    )
end
