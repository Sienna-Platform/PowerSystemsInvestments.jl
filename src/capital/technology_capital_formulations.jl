### Capital Formulations ###
struct StaticLoadInvestment <: InvestmentTechnologyFormulation end
struct ContinuousInvestment <: InvestmentTechnologyFormulation end
struct IntegerInvestment <: InvestmentTechnologyFormulation end
struct BinaryInvestment <: InvestmentTechnologyFormulation end
# Storage whose charge capacity is built and priced separately from its discharge capacity
struct ContinuousAsymmetricInvestment <: InvestmentTechnologyFormulation end
struct IntegerAsymmetricInvestment <: InvestmentTechnologyFormulation end
# Capacity built only by retrofitting existing capacity of another technology (RetrofitPotential)
struct RetrofitInvestment <: InvestmentTechnologyFormulation end
