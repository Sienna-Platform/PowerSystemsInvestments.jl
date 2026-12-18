using PowerSystems
using PowerSystemsInvestmentsPortfolios
using PowerSystemCaseBuilder
using Statistics
using InfrastructureSystems
using TimeSeries
using Dates
using Unitful
const PSIP = PowerSystemsInvestmentsPortfolios
const IS = InfrastructureSystems
const PSY = PowerSystems

# Adds a series with one value per year (on January 1) to `technology` and returns its key
add_yearly_series!(portfolio, technology, name, data; years=(2030, 2035)) =
    PSIP.add_time_series!(
        portfolio,
        technology,
        SingleTimeSeries(;
            name=name,
            data=TimeArray(DateTime.(collect(years)), data),
            resolution=Year(years[2] - years[1]),
        ),
    )

# Zones and nodes are PowerSystems topology in the portfolio's base system
test_zone(name) = PSY.Area(; input_basis=u"CU", name=name, base_power=100.0)

test_node(name, number; bus_type=PSY.ACBusTypes.PQ) = PSY.ACBus(;
    input_basis=u"CU",
    number=number,
    name=name,
    available=true,
    bustype=bus_type,
    angle=0.0,
    magnitude=1.0,
    voltage_limits=(min=0.9, max=1.1),
    base_voltage=230.0,
)

const TEST_THERMAL_CAPITAL_COST = 1000.0

function test_financial_data()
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

function test_thermal_technology(name, zone, variable_cost, max_capacity)
    return PSIP.SupplyTechnology{PSY.ThermalStandard}(;
        name=name,
        available=true,
        region=[zone],
        power_systems_type="ThermalStandard",
        prime_mover_type=PSY.PrimeMovers.ST,
        fuel=[PSY.ThermalFuels.COAL],
        capital_costs=PSIP.CapitalCost(PSY.LinearCurve(TEST_THERMAL_CAPITAL_COST), 0.0),
        operation_costs=PSY.ThermalGenerationCost(;
            variable_operation_cost=PSY.CostCurve(PSY.LinearCurve(variable_cost)),
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
        capacity_limits=(min=0.0, max=max_capacity),
        financial_data=test_financial_data(),
    )
end

function thermal_test_model(
    operation_formulation;
    operation_cost=nothing,
    time_limits=nothing,
    ramp_limits=nothing,
    min_generation_fraction=nothing,
)
    p_5bus, op_days = test_2_zone_portfolio()
    thermal_type = PSIP.SupplyTechnology{PSY.ThermalStandard}
    thermal = PSIP.get_technology(thermal_type, p_5bus, "expensive_thermal")
    !isnothing(operation_cost) && PSIP.set_operation_costs!(thermal, operation_cost)
    !isnothing(time_limits) && PSIP.set_time_limits!(thermal, time_limits)
    !isnothing(ramp_limits) && PSIP.set_ramp_limits!(thermal, ramp_limits)
    !isnothing(min_generation_fraction) &&
        PSIP.set_min_generation_fraction!(thermal, min_generation_fraction)

    periods = [
        (Date(Month(1), Year(2030)), Date(Month(12), Year(2034))),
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
        operation_formulation,
        BasicDispatchFeasibility,
    )
    return DecisionModel{SingleInstanceSolve}(
        template,
        p_5bus;
        optimizer=HiGHS.Optimizer,
        system_to_file=false,
        store_variable_names=true,
    )
end

function test_2_zone_portfolio()
    ########################
    #### Financial Data ####
    ########################

    discount_rate = 0.07
    inflation_rate = 0.05
    interest_rate = 0.04
    base_year = 2025
    capital_recovery_period = 20 # years

    sys = build_system(PSITestSystems, "c_sys5_re")

    ###################
    ###### Zones ######
    ###################

    z1 = test_zone("Zone_1")

    z2 = test_zone("Zone_2")

    ###################
    ### Time Series ###
    ###################

    tstamp_2030_ops = collect(
        DateTime("1/1/2030  0:00:00", "d/m/y  H:M:S"):Hour(1):DateTime(
            "1/1/2030  23:00:00",
            "d/m/y  H:M:S",
        ),
    )
    tstamp_2035_ops = collect(
        DateTime("1/1/2035  0:00:00", "d/m/y  H:M:S"):Hour(1):DateTime(
            "1/1/2035  23:00:00",
            "d/m/y  H:M:S",
        ),
    )

    tstamp_ops = vcat(tstamp_2030_ops, tstamp_2035_ops)

    ####################
    ##### Thermals #####
    ####################

    tech_financials() = TechnologyFinancialData(;
        capital_recovery_period=30,
        technology_base_year=2025,
        debt_fraction=0.6,
        debt_rate=0.04,
        return_on_equity=0.10,
        tax_rate=0.21,
        discount_rate=discount_rate,
        inflation_rate=inflation_rate,
        interest_rate=interest_rate,
    )

    thermals = collect(get_components(ThermalStandard, sys))
    var_cost = PSY.get_variable_operation_cost.((get_operation_cost.((thermals))))
    op_cost = PSY.get_proportional_term.(get_value_curve.(var_cost))

    cheap_th_ixs = 2:4
    exp_th_ixs = [1, 5]
    cheap_th_var_cost = mean(op_cost[cheap_th_ixs])
    exp_th_var_cost = mean(op_cost[exp_th_ixs])

    initial_cap_cheap = sum(get_max_active_power.(thermals[cheap_th_ixs], Ref(u"MW")))
    initial_cap_exp = sum(get_max_active_power.(thermals[exp_th_ixs], Ref(u"MW")))

    # From Conservative 2024-ABT CAPEX: year 2030
    coal_igcc_capex = 6937.377 # $/kW
    coal_new_capex = 3823.56 # $/kW

    coal_igcc_capex_2035 = 6869.263 # $/kW
    coal_new_capex_2035 = 3664.307 # $/kW

    t_th = SupplyTechnology{ThermalStandard}(;
        prime_mover_type=PrimeMovers.ST,
        capital_costs=PSIP.CapitalCost(LinearCurve(coal_igcc_capex * 1000.0), 0.0),
        available=true,
        name="cheap_thermal",
        fuel=[ThermalFuels.COAL],
        power_systems_type="ThermalStandard",
        operation_costs=ThermalGenerationCost(
            variable_operation_cost=CostCurve(LinearCurve(cheap_th_var_cost)),
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
        capacity_limits=(min=0.0, max=1e8),
        outage_factor=(planned=0.0, forced=0.08),
        region=[z1],
        unit_size=250.0,
        financial_data=tech_financials(),
    )

    t_th_mid = SupplyTechnology{ThermalStandard}(;
        prime_mover_type=PrimeMovers.ST,
        capital_costs=PSIP.CapitalCost(LinearCurve(coal_igcc_capex * 1000.0), 0.0),
        available=true,
        name="mid_thermal",
        fuel=[ThermalFuels.COAL],
        power_systems_type="ThermalStandard",
        operation_costs=ThermalGenerationCost(
            variable_operation_cost=CostCurve(LinearCurve(cheap_th_var_cost)),
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
        capacity_limits=(min=0.0, max=1e8),
        outage_factor=(planned=0.0, forced=0.08),
        region=[z2],
        unit_size=250.0,
        financial_data=tech_financials(),
    )

    t_th_exp = SupplyTechnology{ThermalStandard}(;
        prime_mover_type=PrimeMovers.ST,
        capital_costs=PSIP.CapitalCost(LinearCurve(coal_new_capex * 1000.0), 0.0),
        available=true,
        name="expensive_thermal",
        fuel=[ThermalFuels.COAL],
        power_systems_type="ThermalStandard",
        operation_costs=ThermalGenerationCost(
            variable_operation_cost=CostCurve(LinearCurve(exp_th_var_cost)),
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
        capacity_limits=(min=0.0, max=1e8),
        outage_factor=(planned=0.0, forced=0.05),
        region=[z1],
        unit_size=75.0,
        financial_data=tech_financials(),
    )

    #####################
    ##### Renewable #####
    #####################

    renewables = collect(get_components(RenewableDispatch, sys))
    wind_op_costs =
        get_proportional_term.(
            get_value_curve.(
                PSY.get_variable_operation_cost.((get_operation_cost.((renewables))))
            )
        )
    wind_op_cost = mean(wind_op_costs)
    initial_cap_wind = sum(get_max_active_power.(renewables, Ref(u"MW")))

    # From Conservative 2024-ABT CAPEX: year 2030 for Wind Class 4 Technology 1
    wind_capex = 1577.392 # $/kW
    wind_capex_2035 = 1522.152

    ts_wind_2030 = zeros(length(tstamp_2030_ops))
    ts_wind_2035 = zeros(length(tstamp_2030_ops))
    for gen in renewables
        ts = get_time_series(Deterministic, gen, "max_active_power")
        for (date, data) in ts.data
            for (ix, val) in enumerate(data)
                if date == DateTime("2024-01-01T00:00:00")
                    ts_wind_2030[ix] += val * get_max_active_power(gen, u"MW")
                else
                    ts_wind_2035[ix] += val * get_max_active_power(gen, u"MW")
                end
            end
        end
    end
    ts_wind_2030_data = ts_wind_2030 / initial_cap_wind
    ts_wind_2035_data = ts_wind_2035 / initial_cap_wind

    ts_wind_2030 = SingleTimeSeries(;
        data=TimeArray(tstamp_2030_ops, ts_wind_2030_data),
        name="ops_variable_cap_factor",
    )
    ts_wind_2035 = SingleTimeSeries(;
        data=TimeArray(tstamp_2035_ops, ts_wind_2035_data),
        name="ops_variable_cap_factor",
    )

    t_re = SupplyTechnology{RenewableDispatch}(;
        prime_mover_type=PrimeMovers.WT,
        capital_costs=PSIP.CapitalCost(LinearCurve(wind_capex * 1000.0), 0.0), # to $/MW
        available=true,
        name="wind",
        fuel=[ThermalFuels.OTHER],
        power_systems_type="RenewableDispatch",
        operation_costs=ThermalGenerationCost(
            variable_operation_cost=CostCurve(LinearCurve(0.0)),
            fixed=wind_op_cost,
            start_up=0.0,
            shut_down=0.0,
        ),
        capacity_limits=(min=0.0, max=1e8),
        outage_factor=(planned=0.0, forced=0.08),
        region=[z2],
        financial_data=tech_financials(),
    )

    ########################
    ######## Storage #######
    ########################

    stor_kw_capex = 1343.15 #$/kW
    stor_kwh_capex = 745.25 # $/kWh
    t_stor = StorageTechnology{EnergyReservoirStorage}(;
        name="test_storage",
        region=[z1],
        storage_tech=StorageTech.LIB,
        capacity_limits_discharge=(min=0.0, max=300.0),
        capacity_limits_energy=(min=0.0, max=1000.0),
        power_systems_type="EnergyReservoirStorage",
        prime_mover_type=PrimeMovers.BA,
        available=true,
        capital_costs=PSIP.StorageCapitalCost(
            charge_capital_cost=LinearCurve(0.0),
            discharge_capital_cost=LinearCurve(stor_kw_capex * 1000),
            energy_capital_cost=LinearCurve(stor_kwh_capex * 1000),
            interconnection_cost=0.0,
        ),
        operation_costs=StorageCost(
            charge_variable_cost=CostCurve(LinearCurve(0.0)),
            discharge_variable_cost=CostCurve(LinearCurve(0.0)),
            fixed=0.0,
        ),
        unit_size_discharge=10.0,
        unit_size_energy=10.0,
        financial_data=tech_financials(),
    )

    #####################
    ######## Load #######
    #####################

    loads = collect(get_components(PowerLoad, sys))
    peak_load = sum(get_active_power.(loads, Ref(u"MW")))

    ts_load_2030 = zeros(length(tstamp_2030_ops))
    ts_load_2035 = zeros(length(tstamp_2030_ops))
    for load in loads
        ts = get_time_series(Deterministic, load, "max_active_power")
        for (date, data) in ts.data
            for (ix, val) in enumerate(data)
                if date == DateTime("2024-01-01T00:00:00")
                    ts_load_2030[ix] += val * get_max_active_power(load, u"MW")
                else
                    ts_load_2035[ix] += val * get_max_active_power(load, u"MW") * 1.5
                end
            end
        end
    end

    # Demand is normalized to its peak (MW)
    peak_load = max(maximum(ts_load_2030), maximum(ts_load_2035))
    ts_demand_2030 = SingleTimeSeries(
        "ops_demand",
        TimeArray(tstamp_2030_ops, ts_load_2030 ./ peak_load),
    )
    ts_demand_2035 = SingleTimeSeries(
        "ops_demand",
        TimeArray(tstamp_2035_ops, ts_load_2035 ./ peak_load),
    )

    t_demand1 = ProjectedDemand{PowerLoad}(
        financial_data=tech_financials(),
        name="demand1",
        available=true,
        power_systems_type="PowerLoad",
        region=[z1],
        peak_demand_mw=peak_load,
        conformity=PSY.LoadConformity.NON_CONFORMING,
    )

    t_demand2 = ProjectedDemand{PowerLoad}(
        financial_data=tech_financials(),
        name="demand2",
        available=true,
        power_systems_type="PowerLoad",
        region=[z2],
        peak_demand_mw=peak_load,
        conformity=PSY.LoadConformity.NON_CONFORMING,
    )

    ###################################
    ##### Colocated Storage Supply ####
    ###################################

    # From Conservative 2024-ABT CAPEX: year 2024 for Utility PV Class 4 
    pv_capex = 1575.766 # $/kW
    pv_capex_2035 = 1189.247
    ts_solar = zeros(24)
    ts_solar[9] = 0.1
    ts_solar[10] = 0.4
    ts_solar[11] = 0.45
    ts_solar[12] = 0.8
    ts_solar[13] = 0.95
    ts_solar[14] = 1.0
    ts_solar[15] = 0.95
    ts_solar[16] = 0.8
    ts_solar[17] = 0.45
    ts_solar[18] = 0.4
    ts_solar[19] = 0.1

    ts_col_solar_2030 = SingleTimeSeries(;
        data=TimeArray(tstamp_2030_ops, ts_solar),
        name="ops_variable_cap_factor",
    )
    ts_col_solar_2035 = SingleTimeSeries(;
        data=TimeArray(tstamp_2035_ops, ts_solar),
        name="ops_variable_cap_factor",
    )

    inverter_capex = 1e4 # No data for now. Cheap to install inverter.

    col_solar = SupplyTechnology{RenewableDispatch}(;
        prime_mover_type=PrimeMovers.PVe,
        capital_costs=PSIP.CapitalCost(; capital_cost=LinearCurve(pv_capex * 1000.0)), # to $/MW
        available=true,
        name="colocated_test_solar",
        fuel=[ThermalFuels.OTHER],
        power_systems_type="RenewableDispatch",
        operation_costs=RenewableGenerationCost(CostCurve(LinearCurve(0.0))),
        capacity_limits=(min=0.0, max=1e8),
        region=[z1],
        financial_data=tech_financials(),
    )

    col_storage = StorageTechnology{EnergyReservoirStorage}(;
        name="colocated_test_storage",
        region=[z1],
        storage_tech=StorageTech.LIB,
        capacity_limits_discharge=(min=0.0, max=1e8),
        capacity_limits_energy=(min=0.0, max=1e8),
        power_systems_type="EnergyReservoirStorage",
        prime_mover_type=PrimeMovers.BT,
        available=true,
        efficiency=(in=0.93, out=0.93),
        capital_costs=StorageCapitalCost(;
            discharge_capital_cost=LinearCurve(stor_kw_capex * 1000 / 50.0), # cheaper
            energy_capital_cost=LinearCurve(stor_kwh_capex * 1000 / 50.0), # cheaper
        ),
        operation_costs=StorageCost(
            charge_variable_cost=CostCurve(LinearCurve(0.0)),
            discharge_variable_cost=CostCurve(LinearCurve(0.0)),
            fixed=0.0,
        ),
        unit_size_discharge=10.0,
        unit_size_energy=10.0,
        financial_data=tech_financials(),
    )

    colocated_unit = ColocatedSupplyStorageTechnology{RenewableDispatch}(;
        name="colocated_test",
        available=true,
        power_systems_type="EnergyReservoirStorage",
        region=[z1],
        financial_data=tech_financials(),
        supply_technology=col_solar,
        storage_technology=col_storage,
        inverter_capacity_limits=(min=0.0, max=1e8),
        inverter_supply_ratio=1.0,
        operation_costs_inverter=CostCurve(LinearCurve(0.0)),
        capital_costs_inverter=PSIP.CapitalCost(; capital_cost=LinearCurve(inverter_capex)),
        inverter_efficiency=1.0,
    )

    ####################
    ##### Transmission #####
    #####################

    line = AggregateTransportTechnology{ACBranch}(;
        name="test_branch",
        start_region=z1,
        end_region=z2,
        capacity_limits=(min=0, max=1000),
        line_loss=0.05,
        capital_costs=PSIP.CapitalCost(LinearCurve(5000.0), 0.0),
        available=true,
        power_systems_type="TransportTechnology",
        financial_data=tech_financials(),
    )

    ####################
    ##### Portfolio #####
    #####################
    p_5bus = Portfolio()
    PSIP.set_name!(p_5bus, "test")

    add_topology!(p_5bus, z1)
    add_topology!(p_5bus, z2)
    add_technology!(p_5bus, t_th)
    add_technology!(p_5bus, t_re)
    add_technology!(p_5bus, t_th_exp)
    add_technology!(p_5bus, t_demand1)
    add_technology!(p_5bus, t_demand2)
    add_technology!(p_5bus, t_stor)
    add_technology!(p_5bus, t_th_mid)
    add_technology!(p_5bus, colocated_unit)
    add_technology!(p_5bus, line)

    for (technology, capex) in (
        (t_th, [coal_igcc_capex, coal_igcc_capex_2035]),
        (t_th_exp, [coal_new_capex, coal_new_capex_2035]),
        (t_re, [wind_capex, wind_capex_2035]),
    )
        # Capital cost curves of 2030 and 2035, from $/kW to $/MW
        key = add_yearly_series!(
            p_5bus,
            technology,
            "capital_cost",
            IS.LinearFunctionData.(capex .* 1000.0),
        )
        PSIP.set_capital_costs!(
            technology,
            PSIP.CapitalCost(IS.TimeSeriesLinearCurve(key), 0.0),
        )
    end

    PSIP.add_time_series!(
        p_5bus,
        t_re,
        ts_wind_2030;
        features=Dict("year" => "2030", "rep_day" => 1),
    )
    PSIP.add_time_series!(
        p_5bus,
        t_re,
        ts_wind_2035;
        features=Dict("year" => "2035", "rep_day" => 2),
    )

    PSIP.add_time_series!(
        p_5bus,
        colocated_unit,
        ts_col_solar_2030;
        features=Dict("year" => "2030", "rep_day" => 1),
    )
    PSIP.add_time_series!(
        p_5bus,
        colocated_unit,
        ts_col_solar_2035;
        features=Dict("year" => "2035", "rep_day" => 2),
    )

    PSIP.add_time_series!(
        p_5bus,
        t_demand1,
        ts_demand_2030;
        features=Dict("year" => "2030", "rep_day" => 1),
    )
    PSIP.add_time_series!(
        p_5bus,
        t_demand1,
        ts_demand_2035;
        features=Dict("year" => "2035", "rep_day" => 2),
    )
    PSIP.add_time_series!(
        p_5bus,
        t_demand2,
        ts_demand_2030;
        features=Dict("year" => "2030", "rep_day" => 1),
    )
    PSIP.add_time_series!(
        p_5bus,
        t_demand2,
        ts_demand_2035;
        features=Dict("year" => "2035", "rep_day" => 2),
    )
    return p_5bus, [tstamp_2030_ops, tstamp_2035_ops]
end

function test_hydro_portfolio()
    discount_rate = 0.07
    inflation_rate = 0.05
    interest_rate = 0.04

    tech_financials() = TechnologyFinancialData(;
        capital_recovery_period=30,
        technology_base_year=2025,
        debt_fraction=0.6,
        debt_rate=0.04,
        return_on_equity=0.10,
        tax_rate=0.21,
        discount_rate=discount_rate,
        inflation_rate=inflation_rate,
        interest_rate=interest_rate,
    )

    tstamp_2030_ops = collect(
        DateTime("1/1/2030  0:00:00", "d/m/y  H:M:S"):Hour(1):DateTime(
            "1/1/2030  23:00:00",
            "d/m/y  H:M:S",
        ),
    )
    tstamp_2035_ops = collect(
        DateTime("1/1/2035  0:00:00", "d/m/y  H:M:S"):Hour(1):DateTime(
            "1/1/2035  23:00:00",
            "d/m/y  H:M:S",
        ),
    )

    z1 = test_zone("Zone_1")

    hydro_budget_vals = fill(0.5, 24)
    ts_hydro_budget_2030 = SingleTimeSeries(;
        data=TimeArray(tstamp_2030_ops, hydro_budget_vals),
        name="ops_hydro_budget",
    )
    ts_hydro_budget_2035 = SingleTimeSeries(;
        data=TimeArray(tstamp_2035_ops, hydro_budget_vals),
        name="ops_hydro_budget",
    )

    t_hydro = PSIP.HydroTechnology{HydroDispatch}(;
        prime_mover_type=PrimeMovers.HY,
        capital_costs=PSIP.CapitalCost(LinearCurve(2000.0 * 1000.0), 0.0),
        available=true,
        name="hydro",
        power_systems_type="HydroDispatch",
        operation_costs=HydroGenerationCost(
            variable_operation_cost=CostCurve(LinearCurve(0.0)),
            fixed=0.0,
        ),
        capacity_limits=(min=0.0, max=500.0),
        outage_factor=(planned=0.0, forced=0.05),
        region=[z1],
        financial_data=tech_financials(),
    )

    # Demand is normalized to its peak (MW)
    ts_demand_2030 =
        SingleTimeSeries("ops_demand", TimeArray(tstamp_2030_ops, fill(100.0 / 120.0, 24)))
    ts_demand_2035 =
        SingleTimeSeries("ops_demand", TimeArray(tstamp_2035_ops, fill(1.0, 24)))

    t_demand = ProjectedDemand{PowerLoad}(
        financial_data=tech_financials(),
        name="demand",
        available=true,
        power_systems_type="PowerLoad",
        region=[z1],
        peak_demand_mw=120.0,
        conformity=PSY.LoadConformity.NON_CONFORMING,
    )

    p = Portfolio()
    PSIP.set_name!(p, "hydro_test")
    add_topology!(p, z1)
    add_technology!(p, t_hydro)
    add_technology!(p, t_demand)

    PSIP.add_time_series!(
        p,
        t_hydro,
        ts_hydro_budget_2030;
        features=Dict("year" => "2030", "rep_day" => 1),
    )
    PSIP.add_time_series!(
        p,
        t_hydro,
        ts_hydro_budget_2035;
        features=Dict("year" => "2035", "rep_day" => 2),
    )
    PSIP.add_time_series!(
        p,
        t_demand,
        ts_demand_2030;
        features=Dict("year" => "2030", "rep_day" => 1),
    )
    PSIP.add_time_series!(
        p,
        t_demand,
        ts_demand_2035;
        features=Dict("year" => "2035", "rep_day" => 2),
    )

    return p, [tstamp_2030_ops, tstamp_2035_ops]
end

function test_hydro_basic_dispatch_portfolio()
    discount_rate = 0.07
    inflation_rate = 0.05
    interest_rate = 0.04

    tech_financials() = TechnologyFinancialData(;
        capital_recovery_period=30,
        technology_base_year=2025,
        debt_fraction=0.6,
        debt_rate=0.04,
        return_on_equity=0.10,
        tax_rate=0.21,
        discount_rate=discount_rate,
        inflation_rate=inflation_rate,
        interest_rate=interest_rate,
    )

    tstamp_2030_ops = collect(
        DateTime("1/1/2030  0:00:00", "d/m/y  H:M:S"):Hour(1):DateTime(
            "1/1/2030  23:00:00",
            "d/m/y  H:M:S",
        ),
    )
    tstamp_2035_ops = collect(
        DateTime("1/1/2035  0:00:00", "d/m/y  H:M:S"):Hour(1):DateTime(
            "1/1/2035  23:00:00",
            "d/m/y  H:M:S",
        ),
    )

    z1 = test_zone("Zone_1")

    # Flat 80% cap factor — well within capacity limits so model is always feasible
    cap_factor_vals = fill(0.8, 24)
    ts_cap_factor_2030 = SingleTimeSeries(;
        data=TimeArray(tstamp_2030_ops, cap_factor_vals),
        name="ops_variable_cap_factor",
    )
    ts_cap_factor_2035 = SingleTimeSeries(;
        data=TimeArray(tstamp_2035_ops, cap_factor_vals),
        name="ops_variable_cap_factor",
    )

    t_hydro = PSIP.HydroTechnology{HydroDispatch}(;
        prime_mover_type=PrimeMovers.HY,
        capital_costs=PSIP.CapitalCost(LinearCurve(2000.0 * 1000.0), 0.0),
        available=true,
        name="hydro",
        power_systems_type="HydroDispatch",
        operation_costs=HydroGenerationCost(
            variable_operation_cost=CostCurve(LinearCurve(0.0)),
            fixed=0.0,
        ),
        capacity_limits=(min=0.0, max=500.0),
        outage_factor=(planned=0.0, forced=0.05),
        region=[z1],
        financial_data=tech_financials(),
    )

    # Demand is normalized to its peak (MW)
    ts_demand_2030 =
        SingleTimeSeries("ops_demand", TimeArray(tstamp_2030_ops, fill(100.0 / 120.0, 24)))
    ts_demand_2035 =
        SingleTimeSeries("ops_demand", TimeArray(tstamp_2035_ops, fill(1.0, 24)))

    t_demand = ProjectedDemand{PowerLoad}(
        financial_data=tech_financials(),
        name="demand",
        available=true,
        power_systems_type="PowerLoad",
        region=[z1],
        peak_demand_mw=120.0,
        conformity=PSY.LoadConformity.NON_CONFORMING,
    )

    p = Portfolio()
    PSIP.set_name!(p, "hydro_basic_dispatch_test")
    add_topology!(p, z1)
    add_technology!(p, t_hydro)
    add_technology!(p, t_demand)

    PSIP.add_time_series!(
        p,
        t_hydro,
        ts_cap_factor_2030;
        features=Dict("year" => "2030", "rep_day" => 1),
    )
    PSIP.add_time_series!(
        p,
        t_hydro,
        ts_cap_factor_2035;
        features=Dict("year" => "2035", "rep_day" => 2),
    )
    PSIP.add_time_series!(
        p,
        t_demand,
        ts_demand_2030;
        features=Dict("year" => "2030", "rep_day" => 1),
    )
    PSIP.add_time_series!(
        p,
        t_demand,
        ts_demand_2035;
        features=Dict("year" => "2035", "rep_day" => 2),
    )

    return p, [tstamp_2030_ops, tstamp_2035_ops]
end

function test_constrained_hydro_portfolio()
    discount_rate = 0.07
    inflation_rate = 0.05
    interest_rate = 0.04

    tech_financials() = TechnologyFinancialData(;
        capital_recovery_period=30,
        technology_base_year=2025,
        debt_fraction=0.6,
        debt_rate=0.04,
        return_on_equity=0.10,
        tax_rate=0.21,
        discount_rate=discount_rate,
        inflation_rate=inflation_rate,
        interest_rate=interest_rate,
    )

    tstamp_2030_ops = collect(
        DateTime("1/1/2030  0:00:00", "d/m/y  H:M:S"):Hour(1):DateTime(
            "1/1/2030  23:00:00",
            "d/m/y  H:M:S",
        ),
    )
    tstamp_2035_ops = collect(
        DateTime("1/1/2035  0:00:00", "d/m/y  H:M:S"):Hour(1):DateTime(
            "1/1/2035  23:00:00",
            "d/m/y  H:M:S",
        ),
    )

    z1 = test_zone("Zone_1")

    hydro_budget_vals = fill(0.05, 24)
    ts_hydro_budget_2030 = SingleTimeSeries(;
        data=TimeArray(tstamp_2030_ops, hydro_budget_vals),
        name="ops_hydro_budget",
    )
    ts_hydro_budget_2035 = SingleTimeSeries(;
        data=TimeArray(tstamp_2035_ops, hydro_budget_vals),
        name="ops_hydro_budget",
    )

    t_hydro = PSIP.HydroTechnology{HydroDispatch}(;
        prime_mover_type=PrimeMovers.HY,
        capital_costs=PSIP.CapitalCost(LinearCurve(2000.0 * 1000.0), 0.0),
        available=true,
        name="hydro",
        power_systems_type="HydroDispatch",
        operation_costs=HydroGenerationCost(
            variable_operation_cost=CostCurve(LinearCurve(0.0)),
            fixed=0.0,
        ),
        capacity_limits=(min=0.0, max=500.0),
        outage_factor=(planned=0.0, forced=0.05),
        region=[z1],
        financial_data=tech_financials(),
    )

    t_thermal = SupplyTechnology{ThermalStandard}(;
        prime_mover_type=PrimeMovers.ST,
        capital_costs=PSIP.CapitalCost(LinearCurve(3000.0 * 1000.0), 0.0),
        available=true,
        name="backup_thermal",
        fuel=[ThermalFuels.COAL],
        power_systems_type="ThermalStandard",
        operation_costs=ThermalGenerationCost(
            variable_operation_cost=CostCurve(LinearCurve(50.0)),
            fixed=0.0,
            start_up=0.0,
            shut_down=0.0,
        ),
        capacity_limits=(min=0.0, max=1e8),
        outage_factor=(planned=0.0, forced=0.05),
        region=[z1],
        unit_size=100.0,
        financial_data=tech_financials(),
    )

    # Demand is normalized to its peak (MW)
    ts_demand_2030 =
        SingleTimeSeries("ops_demand", TimeArray(tstamp_2030_ops, fill(1.0, 24)))
    ts_demand_2035 =
        SingleTimeSeries("ops_demand", TimeArray(tstamp_2035_ops, fill(1.0, 24)))

    t_demand = ProjectedDemand{PowerLoad}(
        financial_data=tech_financials(),
        name="demand",
        available=true,
        power_systems_type="PowerLoad",
        region=[z1],
        peak_demand_mw=100.0,
        conformity=PSY.LoadConformity.NON_CONFORMING,
    )

    p = Portfolio()
    PSIP.set_name!(p, "hydro_constrained_test")
    add_topology!(p, z1)
    add_technology!(p, t_hydro)
    add_technology!(p, t_thermal)
    add_technology!(p, t_demand)

    PSIP.add_time_series!(
        p,
        t_hydro,
        ts_hydro_budget_2030;
        features=Dict("year" => "2030", "rep_day" => 1),
    )
    PSIP.add_time_series!(
        p,
        t_hydro,
        ts_hydro_budget_2035;
        features=Dict("year" => "2035", "rep_day" => 2),
    )
    PSIP.add_time_series!(
        p,
        t_demand,
        ts_demand_2030;
        features=Dict("year" => "2030", "rep_day" => 1),
    )
    PSIP.add_time_series!(
        p,
        t_demand,
        ts_demand_2035;
        features=Dict("year" => "2035", "rep_day" => 2),
    )

    return p, [tstamp_2030_ops, tstamp_2035_ops]
end
