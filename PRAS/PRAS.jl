# ----------------------------------------------
# Part - 1: Using PRAS
# ----------------------------------------------
import PRAS

# Introduction
# In this script, we will use the PRAS.jl package and explore,
# 1) PRAS SystemModel.
# 2) Performing RA analysis using PRAS.

# Step 1: Explore the components of SystemModel - using Julia help to explore PRAS documentation
?PRAS.SystemModel

# Collections
?PRAS.Regions
?PRAS.Interfaces

# Assets
?PRAS.Generators
?PRAS.Storages
?PRAS.GeneratorStorages
?PRAS.Lines


# Step 2 : Load PRAS SystemModel from PRASFiles
rts_gmlc = PRAS.rts_gmlc();

# Step 3: Explore PRAS SystemModel
rts_gmlc.regions

rts_gmlc.generators
rts_gmlc.region_gen_idxs

rts_gmlc.lines
rts_gmlc.interface_line_idxs
rts_gmlc.interfaces

# Step 4: Modify PRAS SystemModel - Immutable & Mutable structs
rts_gmlc_modified = deepcopy(rts_gmlc)
rts_gmlc_modified.generators.capacity[1,:] .*= 1.5  # Increase capacity of first generator by 50%

# This operation is not allowed.
rts_gmlc.generators = rts_gmlc_modified.generators

# Adding a new 500 MW Gas CC generator to Region 3
rts_gmlc_copy = deepcopy(rts_gmlc)

num_timesteps = size(rts_gmlc_copy.generators.capacity, 2)
new_gen_capacity = vcat(rts_gmlc_copy.generators.capacity, fill(500, 1, num_timesteps))
new_gen_cats = rts_gmlc_copy.generators.categories
append!(new_gen_cats, ["Gas CC"])
new_gen_names = rts_gmlc_copy.generators.names
append!(new_gen_names, ["New_CC_Generator"])
new_λ = vcat(rts_gmlc_copy.generators.λ, zeros(Float64, num_timesteps)')
new_μ = vcat(rts_gmlc_copy.generators.μ, ones(Float64, num_timesteps)')

new_generators = PRAS.Generators{num_timesteps, 1, PRAS.Hour, PRAS.MW}(new_gen_names, new_gen_cats, new_gen_capacity, new_λ, new_μ)
rts_gmlc.region_gen_idxs[3] = range(rts_gmlc.region_gen_idxs[3][1], length=length(rts_gmlc.region_gen_idxs[3])+1)


new_pras_system = PRAS.SystemModel(rts_gmlc.regions, rts_gmlc.interfaces, new_generators,rts_gmlc.region_gen_idxs, rts_gmlc.storages, rts_gmlc.region_stor_idxs,
                                   rts_gmlc.generatorstorages,rts_gmlc.region_genstor_idxs,rts_gmlc.lines,rts_gmlc.interface_line_idxs,rts_gmlc.timestamps);

# Step 5: Perform RA analysis using PRAS
# Define MonteCarlo specifications
monte_carlo_specs = PRAS.SequentialMonteCarlo(threaded = true, seed = 1, samples = 10)
shortfall, = PRAS.assess(
    rts_gmlc,
    monte_carlo_specs,
    PRAS.Shortfall(),
)

base_eue = PRAS.EUE(shortfall)
base_neue = PRAS.NEUE(shortfall)
base_lole = PRAS.LOLE(shortfall)

# Step 6: Change MonteCarlo specifications (samples) and perform RA analysis again
monte_carlo_specs = PRAS.SequentialMonteCarlo(threaded = true, seed = 1, samples = 10000)

shortfall, = PRAS.assess(
    rts_gmlc,
    monte_carlo_specs,
    PRAS.Shortfall(),
)

more_sample_eue = PRAS.EUE(shortfall)
more_sample_neue = PRAS.NEUE(shortfall)
more_sample_lole = PRAS.LOLE(shortfall)

# Step 7: Increase load in regions to see the impact on RA metrics
# Make load in all regions in rts_gmlc 2 times the original load for meaningful results
for i in 1:length(rts_gmlc.regions.names)
    rts_gmlc.regions.load[i, :] = 2 * rts_gmlc.regions.load[i, :]
end

monte_carlo_specs = PRAS.SequentialMonteCarlo(threaded = true, seed = 1, samples = 10)
shortfall,stor_SoC, = PRAS.assess(
    rts_gmlc,
    monte_carlo_specs,
    PRAS.Shortfall(),
    PRAS.StorageEnergy()
)

more_load_seed_1_eue = PRAS.EUE(shortfall)
more_load_seed_1_neue = PRAS.NEUE(shortfall)
more_load_seed_1_lole = PRAS.LOLE(shortfall)

# Step 8: Change seed and perform RA analysis again
monte_carlo_specs = PRAS.SequentialMonteCarlo(threaded = true, seed = 3, samples = 10)
shortfall, = PRAS.assess(
    rts_gmlc,
    monte_carlo_specs,
    PRAS.Shortfall(),
)

more_load_seed_3_eue = PRAS.EUE(shortfall)
more_load_seed_3_neue = PRAS.NEUE(shortfall)
more_load_seed_3_lole = PRAS.LOLE(shortfall)

# Step 9: Affect of seed when statistically significant samples are used
monte_carlo_specs = PRAS.SequentialMonteCarlo(threaded = true, seed = 3, samples = 100000);
shortfall, = PRAS.assess(
    rts_gmlc,
    monte_carlo_specs,
    PRAS.Shortfall(),
);
more_load_more_samples_seed_3_eue = PRAS.EUE(shortfall)
more_load_more_samples_seed_3_neue = PRAS.NEUE(shortfall)
more_load_more_samples_seed_3_lole = PRAS.LOLE(shortfall)

#=
julia> more_load_more_samples_seed_3_eue = PRAS.EUE(shortfall)
EUE = 4332800±400 MWh/8784h

julia> more_load_more_samples_seed_3_neue = PRAS.NEUE(shortfall)
NEUE = 57531±5 ppm

julia> more_load_more_samples_seed_3_lole = PRAS.LOLE(shortfall)
LOLE = 2262.3±0.1 event-h/8784h
=#

monte_carlo_specs = PRAS.SequentialMonteCarlo(threaded = true, seed = 1, samples = 100000);
@time shortfall, = PRAS.assess(
    rts_gmlc,
    monte_carlo_specs,
    PRAS.Shortfall(),
);
more_load_more_samples_seed_1_eue = PRAS.EUE(shortfall)
more_load_more_samples_seed_1_neue = PRAS.NEUE(shortfall)
more_load_more_samples_seed_1_lole = PRAS.LOLE(shortfall)

#=
julia> more_load_more_samples_seed_1_eue = PRAS.EUE(shortfall)
EUE = 4332800±400 MWh/8784h

julia> more_load_more_samples_seed_1_neue = PRAS.NEUE(shortfall)
NEUE = 57531±5 ppm

julia> more_load_more_samples_seed_1_lole = PRAS.LOLE(shortfall)
LOLE = 2262.3±0.1 event-h/8784h
=#

# Step 10: Explore ResultSpec available in PRAS & Save shortfall results
shortfall

test_timestamp = collect(shortfall.timestamps)[354]
# Mean and SD of USE in Region "1" at a timestamp can be accessed as follows
shortfall["1", test_timestamp]


# System-wide risk metrics
eue = PRAS.EUE(shortfall)
lole = PRAS.LOLE(shortfall)
neue = PRAS.NEUE(shortfall)

# Regional risk metrics
regional_eue = PRAS.EUE(shortfall, "1")
regional_lole = PRAS.LOLE(shortfall, "1")
regional_neue = PRAS.NEUE(shortfall, "1")

# Period-specific risk metrics
period_eue = PRAS.EUE(shortfall, test_timestamp)
period_lolp = PRAS.LOLE(shortfall, test_timestamp)

# Region- and period-specific risk metrics
period_eue = PRAS.EUE(shortfall, "1", test_timestamp)
period_lolp = PRAS.LOLE(shortfall, "1", test_timestamp)

# Save Shortfall Result
?PRAS.saveshortfall
PRAS.saveshortfall(shortfall, rts_gmlc, "rts_shortfall_results")

# Other ResultSpec can be found by exploring PRASCore documentation
?PRAS.Results
subtypes(PRAS.Results.ResultSpec)


# Serializing and Deserializing PRAS SystemModel
PRAS.savemodel(rts_gmlc, joinpath(@__DIR__, "rts_da.pras"), verbose = true, compression_level = 9)
pras_sys_from_disk = PRAS.SystemModel(joinpath(@__DIR__, "rts_da.pras"))

rts_gmlc == pras_sys_from_disk # true