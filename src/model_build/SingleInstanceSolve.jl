function build_impl!(model::DecisionModel{SingleInstanceSolve})
    build_single_instance!(model)
    return
end

function build_single_instance!(
    model::DecisionModel{<:AbstractInvestmentProblem};
    monitor_iteratively::Bool=false,
)
    build_pre_step!(model)

    build_model!(
        IOM.get_optimization_container(model),
        get_template(model),
        get_portfolio(model);
        monitor_iteratively=monitor_iteratively,
    )
    serialize_metadata!(IOM.get_optimization_container(model), get_output_dir(model))
    return
end
