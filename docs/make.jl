using Documenter, PowerSystemsInvestments

pages = [
    "Welcome Page" => "index.md",
    "Quick Start Guide" => "quick_start_guide.md",
    "Tutorials" => "tutorials/intro_page.md",
    "Scheduled Retirements" => "scheduled_retirements.md",
    "Public API Reference" => "api/public.md",
    "Internal API Reference" => "api/internal.md",
]

makedocs(
    modules=[PowerSystemsInvestments],
    format=Documenter.HTML(prettyurls=haskey(ENV, "GITHUB_ACTIONS")),
    sitename="PowerSystemsInvestments.jl",
    authors="Jose Daniel Lara",
    pages=pages,
)

deploydocs(
    repo="github.com/Sienna-Platform/PowerSystemsInvestments.jl.git",
    target="build",
    branch="gh-pages",
    devbranch="main",
    devurl="dev",
    push_preview=true,
    versions=["stable" => "v^", "v#.#"],
)
