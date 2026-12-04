_check_retrofit_source(::PSIP.SupplyTechnology) = nothing
function _check_retrofit_source(source::PSIP.Technology)
    throw(
        IS.DataFormatError(
            "Only supply technologies can be retrofitted, but $(PSIP.get_name(source)) " *
            "is a $(nameof(typeof(source)))",
        ),
    )
end

function _retrofit_source(
    portfolio::PSIP.Portfolio,
    names_to_model_map::Dict{String, TechnologyModel},
    name::String,
    option::PSIP.Technology,
)
    attributes = PSIP.get_supplemental_attributes(PSIP.RetrofitPotential, option)
    if length(attributes) != 1
        throw(
            IS.DataFormatError(
                "Retrofit option $name needs one RetrofitPotential, shared with the " *
                "technologies it retrofits, but it has $(length(attributes))",
            ),
        )
    end
    retrofit = only(attributes)
    others = [
        t for t in PSIP.get_attached_components(portfolio, retrofit) if
        PSIP.get_name(t) != name
    ]
    if length(others) != 1
        throw(
            IS.DataFormatError(
                "The RetrofitPotential of retrofit option $name must be attached to it and " *
                "to one source technology, but it is attached to $(length(others)) others",
            ),
        )
    end
    source = only(others)
    source_name = PSIP.get_name(source)
    _check_retrofit_source(source)
    PSIP.get_available(source) || throw(
        IS.DataFormatError("Source $source_name of retrofit option $name is unavailable"),
    )
    if !haskey(names_to_model_map, source_name)
        throw(
            IS.ConflictingInputsError(
                "Source $source_name of retrofit option $name has no technology model",
            ),
        )
    end
    if get_investment_formulation(names_to_model_map[source_name]) == RetrofitInvestment
        throw(
            IS.ConflictingInputsError(
                "Retrofit option $name retrofits $source_name, which is a retrofit option",
            ),
        )
    end
    # A supply technology in several regions has a build variable per region
    length(PSIP.get_region(option)) == 1 ||
        throw(IS.DataFormatError("Retrofit option $name must be in one region"))
    if PSIP.get_capacity_limits(source).min > 0.0
        throw(
            IS.DataFormatError(
                "Source $source_name of retrofit option $name has a minimum capacity, " *
                "which retrofits don't support",
            ),
        )
    end
    efficiency = PSIP.get_retrofit_efficiency(retrofit)
    if !isfinite(efficiency) || efficiency <= 0.0
        throw(
            IS.DataFormatError(
                "retrofit_efficiency of retrofit option $name must be positive and finite",
            ),
        )
    end
    existing_devices = PSIP.get_supplemental_attributes(PSIP.ExistingDevices, source)
    if length(existing_devices) != 1
        throw(
            IS.DataFormatError(
                "Source $source_name of retrofit option $name needs one ExistingDevices, " *
                "but it has $(length(existing_devices))",
            ),
        )
    end
    eligible = PSIP.get_eligible_generators(retrofit)
    not_existing = setdiff(eligible, PSIP.get_existing_devices(only(existing_devices)))
    if !isempty(not_existing)
        throw(
            IS.DataFormatError(
                "Retrofit units $(join(not_existing, ", ")) of $source_name are not among " *
                "its ExistingDevices",
            ),
        )
    end
    allunique(eligible) || throw(
        IS.DataFormatError("RetrofitPotential of retrofit option $name repeats a unit"),
    )
    return source, retrofit
end

# Keep the first "__" as the separator between the technology and generator in result names.
function _generator_result_name(technology::String, unit::String)
    prefix = replace(technology, "%" => "%25", r"_(?=_|$)" => "%5F")
    return "$(prefix)__$unit"
end

# Runs after the capital model's argument stage, before anything copies the sources'
# CumulativeCapacity, which it reduces in place.
# Returns source MW converted from each generator in each investment period.
function link_retrofits!(
    container::SingleOptimizationContainer,
    portfolio::PSIP.Portfolio,
    names_to_model_map::Dict{String, TechnologyModel},
)
    options = sort!(
        [
            (name, PSIP.get_technology(get_technology_type(model), portfolio, name)) for
            (name, model) in names_to_model_map if
            get_investment_formulation(model) == RetrofitInvestment
        ];
        by=first,
    )
    filter!(x -> PSIP.get_available(last(x)), options)
    unit_allocations = Dict{Tuple{String, String}, Vector{JuMP.AffExpr}}()
    isempty(options) && return unit_allocations
    time_mapping = get_time_mapping(container)
    time_steps = get_investment_time_steps(time_mapping)
    investment_periods = get_investment_time_stamps(time_mapping)
    jump_model = get_jump_model(container)
    store_names = get_store_variable_names(get_settings(container))

    links = Tuple{String, PSIP.Technology, PSIP.Technology, PSIP.RetrofitPotential}[]
    unit_capacity = Dict{Tuple{String, String}, Float64}()
    for (name, option) in options
        source, retrofit = _retrofit_source(portfolio, names_to_model_map, name, option)
        push!(links, (name, option, source, retrofit))
        for unit in PSIP.get_eligible_generators(retrofit)
            get!(unit_capacity, (PSIP.get_name(source), unit)) do
                _existing_generator_capacity_mw(portfolio, source, unit)
            end
        end
    end

    retrofit_capacity = add_expression_container!(
        container,
        RetrofitCapacity(),
        PSIP.Portfolio,
        sort(unique(PSIP.get_name(source) for (_, _, source, _) in links)),
        time_steps,
    )
    # Source capacity (MW) each option converts from each eligible unit in each period
    allocation = add_variable_container!(
        container,
        RetrofitAllocationVariable(),
        PSIP.Portfolio,
        [
            _generator_result_name(name, unit) for (name, _, _, retrofit) in links for
            unit in PSIP.get_eligible_generators(retrofit)
        ],
        time_steps,
    )
    con_option = add_constraints_container!(
        container,
        RetrofitPotentialConstraint(),
        PSIP.Portfolio,
        first.(links),
        time_steps;
        meta="option",
    )
    source_units = sort(collect(keys(unit_capacity)))
    for unit in source_units
        unit_allocations[unit] = [JuMP.AffExpr(0.0) for _ in time_steps]
    end
    for (name, option, source, retrofit) in links
        source_name = PSIP.get_name(source)
        build = get_variable(
            container,
            BuildCapacity(),
            typeof(option),
            string(RetrofitInvestment),
        )
        source_meta = string(get_investment_formulation(names_to_model_map[source_name]))
        capacity =
            get_expression(container, CumulativeCapacity(), typeof(source), source_meta)
        retirement_years = _planned_retirement_years(source)
        efficiency = PSIP.get_retrofit_efficiency(retrofit)
        for p in time_steps, q in first(time_steps):p
            JuMP.add_to_expression!(
                retrofit_capacity[source_name, p],
                1.0 / efficiency,
                build[name, q],
            )
            JuMP.add_to_expression!(
                capacity[source_name, p],
                -1.0 / efficiency,
                build[name, q],
            )
        end
        for t in time_steps
            allocated = JuMP.AffExpr(0.0)
            build_year = Dates.year(first(investment_periods[t]))
            for unit in PSIP.get_eligible_generators(retrofit)
                key = _generator_result_name(name, unit)
                base_name = store_names ? "RetrofitAllocationVariable_{$key, $t}" : ""
                x =
                    allocation[key, t] =
                        JuMP.@variable(jump_model, base_name = base_name, lower_bound = 0.0)
                JuMP.add_to_expression!(allocated, x)
                JuMP.add_to_expression!(unit_allocations[(source_name, unit)][t], x)
                if haskey(retirement_years, unit) && build_year >= retirement_years[unit]
                    JuMP.fix(x, 0.0; force=true)
                end
            end
            con_option[name, t] =
                JuMP.@constraint(jump_model, build[name, t] / efficiency == allocated)
        end
    end

    unit_names = [_generator_result_name(source, unit) for (source, unit) in source_units]
    con_unit = add_constraints_container!(
        container,
        RetrofitPotentialConstraint(),
        PSIP.Portfolio,
        unit_names;
        meta="unit",
    )
    for (name, unit) in zip(unit_names, source_units)
        con_unit[name] =
            JuMP.@constraint(jump_model, sum(unit_allocations[unit]) <= unit_capacity[unit])
    end
    return unit_allocations
end
