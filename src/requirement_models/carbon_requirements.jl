_supported_requirement_formulations(::Type{<:PSIP.CarbonCaps}) = (
    RequirementCarbonCapMass,
    RequirementCarbonCapDemandRate,
    RequirementCarbonCapGenerationRate,
)
_supported_requirement_formulations(::Type{<:PSIP.CarbonTax}) = (RequirementCarbonTax,)

_supports_slacks(::Type{RequirementCarbonTax}) = false

get_default_attributes(::Type{<:PSIP.CarbonCaps}, ::Type{<:CarbonCapFormulation}) =
    Dict{String, Any}("slack_penalty" => REQUIREMENT_SLACK_PENALTY)

# Only technologies whose fuel consumption is modeled emit
_has_fuel_consumption(::PSIP.Technology) = false
_has_fuel_consumption(d::PSIP.SupplyTechnology) = has_fuel_curve(d)

_emitters(p::PSIP.Portfolio, requirement::PSIP.Requirement) =
    filter(_has_fuel_consumption, _contributing_resources(p, requirement))

# Tonnes per unit of an EmissionsData mass unit
const _TONNES_PER_MASS_UNIT = Dict(
    PSY.MassUnit.KG => 1e-3,
    PSY.MassUnit.LB => 0.00045359237,
    PSY.MassUnit.SHORT_TON => 0.90718474,
    PSY.MassUnit.METRIC_TON => 1.0,
)

# Carbon intensity (tCO2/MMBtu) of a technology, from its CO2 EmissionsData attribute: a
# constant rate per MMBtu of fuel input
function _carbon_intensity(technology::PSIP.SupplyTechnology)
    emissions = [
        e for e in IS.get_supplemental_attributes(PSY.EmissionsData, technology) if
        PSY.get_available(e) && PSY.get_pollutant(e) == PSY.PollutantType.CO2
    ]
    isempty(emissions) && return 0.0
    name = PSIP.get_name(technology)
    length(emissions) > 1 && error("Technology $name has more than one CO2 EmissionsData.")
    data = only(emissions)
    if PSY.get_basis(data) != PSY.EmissionBasis.FUEL_INPUT ||
       PSY.get_energy_unit(data) != PSY.EnergyUnit.MMBTU
        error(
            "The CO2 emissions of technology $name must be given per MMBtu of fuel input.",
        )
    end
    return _constant_emission_rate(PSY.get_emission_rate(data), name) *
           _TONNES_PER_MASS_UNIT[PSY.get_mass_unit(data)]
end

function _constant_emission_rate(curve::IS.IncrementalCurve{IS.LinearFunctionData}, name)
    function_data = IS.get_function_data(curve)
    iszero(IS.get_proportional_term(function_data)) ||
        error("The CO2 emission rate of technology $name must be constant.")
    return IS.get_constant_term(function_data)
end

_constant_emission_rate(::IS.ValueCurve, name) =
    error("The CO2 emission rate of technology $name must be constant.")

_uses_demands(::Type{<:CarbonCapFormulation}) = false
_uses_demands(::Type{RequirementCarbonCapDemandRate}) = true

function construct_requirement!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ArgumentConstructStage,
    ::Type{T},
    ::Type{B},
    ::TransportModel{<:AbstractTransportAggregation},
    names_to_model_map::Dict{String, TechnologyModel},
    ::Vector{X},
) where {T <: PSIP.CarbonCaps, B <: CarbonCapFormulation, X <: RequirementModel}
    requirements = [PSIP.get_requirement(T, p, n) for n in names]
    for req in requirements
        _check_contributors(
            p,
            req,
            names_to_model_map;
            demands=_uses_demands(B),
            end_use_demand=true,
        )
    end
    add_expression!(
        container,
        WeightedCarbonEmissions(),
        p,
        requirements,
        B(),
        names_to_model_map,
    )
    return
end

function construct_requirement!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ArgumentConstructStage,
    ::Type{T},
    ::Type{B},
    ::TransportModel{<:AbstractTransportAggregation},
    names_to_model_map::Dict{String, TechnologyModel},
    ::Vector{X},
) where {T <: PSIP.CarbonTax, B <: RequirementCarbonTax, X <: RequirementModel}
    requirements = [PSIP.get_requirement(T, p, n) for n in names]
    for req in requirements
        _check_contributors(p, req, names_to_model_map; demands=false)
    end
    add_expression!(
        container,
        WeightedCarbonEmissions(),
        p,
        requirements,
        B(),
        names_to_model_map,
    )
    return
end

function construct_requirement!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ModelConstructStage,
    ::Type{T},
    ::Type{B},
    ::TransportModel{<:AbstractTransportAggregation},
    names_to_model_map::Dict{String, TechnologyModel},
    requirement_model_vector::Vector{X},
) where {T <: PSIP.CarbonCaps, B <: CarbonCapFormulation, X <: RequirementModel}
    requirements = [PSIP.get_requirement(T, p, n) for n in names]
    add_constraints!(
        container,
        CarbonCapConstraint(),
        p,
        requirements,
        B(),
        names_to_model_map,
        requirement_model_vector,
    )
    return
end

function construct_requirement!(
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    names::Vector{String},
    ::ModelConstructStage,
    ::Type{T},
    ::Type{B},
    ::TransportModel{<:AbstractTransportAggregation},
    names_to_model_map::Dict{String, TechnologyModel},
    requirement_model_vector::Vector{X},
) where {T <: PSIP.CarbonTax, B <: RequirementCarbonTax, X <: RequirementModel}
    time_mapping = IOM.get_time_mapping(container)
    map_to_op = get_investment_map_to_operational_slices(time_mapping)
    for name in names
        req = PSIP.get_requirement(T, p, name)
        period = _target_investment_period(time_mapping, req)
        op_indexes = map_to_op[period]
        tax = PSIP.get_tax_dollars_per_ton(req, u"NU")
        cost = JuMP.AffExpr(0.0)
        _add_technology_emissions!(
            container,
            p,
            req,
            names_to_model_map,
            op_indexes,
        ) do d, _, coefficient, fuel
            factor = tax * _period_cost_factor(container, d, period)
            JuMP.add_to_expression!(cost, factor * coefficient, fuel)
        end
        add_to_objective_operations_expression!(container, cost)
    end
    return
end

# Yearly emissions of each policy per representative period: intensity times fuel use
function add_expression!(
    container::OptimizationContainer,
    ::WeightedCarbonEmissions,
    p::PSIP.Portfolio,
    requirements::Vector{T},
    ::B,
    names_to_model_map::Dict{String, TechnologyModel},
) where {
    T <: Union{PSIP.CarbonCaps, PSIP.CarbonTax},
    B <: Union{CarbonCapFormulation, RequirementCarbonTax},
}
    for req in requirements
        if isempty(_emitters(p, req))
            throw(
                IS.DataFormatError(
                    "Requirement '$(PSIP.get_name(req))' has no available contributing " *
                    "technology with a fuel curve, so it has no emissions.",
                ),
            )
        end
    end
    operational_indexes = get_operational_indexes(IOM.get_time_mapping(container))
    expression = add_expression_container!(
        container,
        WeightedCarbonEmissions(),
        T,
        PSIP.get_name.(requirements),
        operational_indexes;
        meta=string(B),
    )
    for req in requirements
        req_name = PSIP.get_name(req)
        for op_ix in operational_indexes
            expression[req_name, op_ix] = JuMP.AffExpr(0.0)
        end
        _add_technology_emissions!(
            container,
            p,
            req,
            names_to_model_map,
            operational_indexes,
        ) do _, op_ix, coefficient, fuel
            JuMP.add_to_expression!(expression[req_name, op_ix], coefficient, fuel)
        end
    end
    return
end

# Calls `add!(technology, op_ix, coefficient, fuel)` for each yearly emission term of the
# technologies of a policy: carbon intensity times weighted fuel consumption
function _add_technology_emissions!(
    add!::Function,
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    requirement::PSIP.Requirement,
    names_to_model_map::Dict{String, TechnologyModel},
    op_indexes::Vector{Int},
)
    consecutive_slices = get_consecutive_slices(IOM.get_time_mapping(container))
    weights = get_operational_weights(container)
    req_name = PSIP.get_name(requirement)
    for d in _emitters(p, requirement)
        intensity = _carbon_intensity(d)
        iszero(intensity) && continue
        tech_model = _contributor_model(names_to_model_map, req_name, d)
        fuel = get_expression(
            container,
            FuelConsumptionExpression(),
            get_technology_type(tech_model),
            string(get_operations_formulation(tech_model)),
        )
        for op_ix in op_indexes,
            name in get_variable_names(d),
            t in consecutive_slices[op_ix]

            add!(d, op_ix, intensity * weights[op_ix], fuel[name, t])
        end
    end
    return
end

function _add_carbon_limit!(
    limit::JuMP.AffExpr,
    ::OptimizationContainer,
    ::PSIP.Portfolio,
    requirement::PSIP.CarbonCaps,
    ::RequirementCarbonCapMass,
    ::Dict{String, TechnologyModel},
    ::Vector{Int},
)
    JuMP.add_to_expression!(limit, 1e6 * PSIP.get_max_mtons(requirement, u"NU"))
    return
end

function _add_carbon_limit!(
    limit::JuMP.AffExpr,
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    requirement::PSIP.CarbonCaps,
    ::RequirementCarbonCapDemandRate,
    names_to_model_map::Dict{String, TechnologyModel},
    op_indexes::Vector{Int},
)
    demand = JuMP.AffExpr(0.0)
    for op_ix in op_indexes
        _add_demand_and_storage_losses!(
            demand,
            container,
            p,
            requirement,
            names_to_model_map,
            op_ix;
            served=true,
        )
    end
    JuMP.add_to_expression!(limit, 1e6 * PSIP.get_max_tons_mwh(requirement, u"NU"), demand)
    return
end

function _add_carbon_limit!(
    limit::JuMP.AffExpr,
    container::OptimizationContainer,
    p::PSIP.Portfolio,
    requirement::PSIP.CarbonCaps,
    ::RequirementCarbonCapGenerationRate,
    names_to_model_map::Dict{String, TechnologyModel},
    op_indexes::Vector{Int},
)
    generation = JuMP.AffExpr(0.0)
    for op_ix in op_indexes
        _add_eligible_generation!(
            generation,
            container,
            p,
            requirement,
            names_to_model_map,
            op_ix,
        )
    end
    JuMP.add_to_expression!(
        limit,
        1e6 * PSIP.get_max_tons_mwh(requirement, u"NU"),
        generation,
    )
    return
end

# Over the target period: emissions <= limit (see `CarbonCapFormulation`) + slack
function add_constraints!(
    container::OptimizationContainer,
    ::CarbonCapConstraint,
    p::PSIP.Portfolio,
    requirements::Vector{T},
    formulation::B,
    names_to_model_map::Dict{String, TechnologyModel},
    requirement_model_vector::Vector{X},
) where {T <: PSIP.CarbonCaps, B <: CarbonCapFormulation, X <: RequirementModel}
    time_mapping = IOM.get_time_mapping(container)
    jump_model = get_jump_model(container)
    map_to_op = get_investment_map_to_operational_slices(time_mapping)
    meta = string(B)
    emissions = get_expression(container, WeightedCarbonEmissions(), T, meta)
    slacks = _add_slack_container!(
        container,
        requirements,
        requirement_model_vector,
        get_investment_time_steps(time_mapping);
        meta=meta,
    )
    con = add_constraints_container!(
        container,
        CarbonCapConstraint(),
        T,
        PSIP.get_name.(requirements),
        get_investment_time_steps(time_mapping);
        meta=meta,
    )
    for (req, model) in zip(requirements, requirement_model_vector)
        req_name = PSIP.get_name(req)
        period = _target_investment_period(time_mapping, req)
        op_indexes = map_to_op[period]
        limit = JuMP.AffExpr(0.0)
        _add_carbon_limit!(
            limit,
            container,
            p,
            req,
            formulation,
            names_to_model_map,
            op_indexes,
        )
        if get_use_slacks(model)
            cost =
                get_attributes(model)["slack_penalty"] *
                _period_cost_factor(container, _slack_discount_rate(p, req), period)
            _add_requirement_slack!(limit, container, slacks, cost, req_name, period)
            _fix_unused_slacks!(container, slacks, req_name, [period])
        end
        con[req_name, period] = JuMP.@constraint(
            jump_model,
            sum(emissions[req_name, op_ix] for op_ix in op_indexes) <= limit
        )
    end
    return
end
