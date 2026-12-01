# ----------------------------------------------
# Part - 1: Using PowerSystemCaseBuilder
# ----------------------------------------------
using PowerSystems
using PowerSystemCaseBuilder
using SiennaPRASInterface
import PRASCore
import PRASFiles
const PSCB = PowerSystemCaseBuilder
const PSY = PowerSystems
const SPI = SiennaPRASInterface

# Introduction
# In this script, we will use the PowerSystemsCaseBuilder.jl package,
# which hosts a curated set of test systems. These test systems serve two
# main purposes: 1) They help the Sienna development team test new features.
# 2) They provide users access to these test systems to begin their journey
# of learning and exploring Sienna.

# Step 1: Show all categories
# Let's see what categories are available for these test systems.
show_categories()

# Step 2: Show all systems for all categories
# We can start by listing all the available test systems.
show_systems()

# Step 3: Show all systems for one category
# Now, let's explore the systems within a specific category, e.g., PSYTestSystems.
show_systems(SPISystems)

# Step 4: Build a system
# Let's build a specific system from the available test systems.
# Two key arguments that users need to be aware of are:
# 1) `time_series_directory`: It isn't required when running on a local
# machine but is necessary when running on NREL's HPC systems (Eagle or
# Kestrel). Users should pass `time_series_directory="/tmp/scratch"`.
# 2) `time_series_read_only`: This option loads the system in read-only
# mode, which helps when loading large datasets. Don't use this if you want
# to edit time series information.
# The first system is the RTS Day-ahead system that contains hourly time
# series data and static outage.

sys_da = PSCB.build_system(SPISystems, "RTS_GMLC_Hourly with Static Outage Data");


# Step 5: Explore the system to check if ForcedOuatge data is attached to the 
# component. 
th_gen = first(get_components(ThermalGen, sys_da))

th_transition_data = first(PSY.get_supplemental_attributes(GeometricDistributionForcedOutage, th_gen))
MTTR = get_mean_time_to_recovery(th_transition_data)  # in hours
λ = get_outage_transition_probability(th_transition_data)  # per unit
μ = 1/MTTR  # per hour
# λ=(μ * for_gen) / (1 - for_gen)
# FOR = λ / (λ + μ)
FOR = λ / (λ + μ)

# ----------------------------------------------
# Part - 2: Using SiennaPRASInterface
# ----------------------------------------------
# Need to define this before PSCB changes are merged
function PSY.get_storage_capacity(res::PSY.HydroReservoir)
    return PSY.get_storage_level_limits(res).max
end

# Step 1: Create PRAS model from PowerSystems system
pras_sys = SPI.generate_pras_system(sys_da, Area) # Uses the default RATemplate

# Step 2: Perform Resource Adequacy analysis using SPI wrapper to PRAS and PRAS System generated from PowerSystems system
monte_carlo_specs = SPI.SequentialMonteCarlo(threaded = false, seed = 1, samples = 10)

shortfall, = SPI.assess(
    pras_sys,
    monte_carlo_specs,
    SPI.Shortfall(),
)

# Step 3: Perform Resource Adequacy analysis using SPI wrapper to PRAS and PowerSystems system

shortfall, = SPI.assess(
    sys_da,
    Area,
    monte_carlo_specs,
    SPI.Shortfall(),
)

# Step 4: Export PRAS SystemModel (serialize), read from disk (deserialize) and perform RA analysis using PRASCore
PRASFiles.savemodel(pras_sys, joinpath(dirname(@__DIR__), "rts_da.pras"), verbose = true, compression_level = 9)

pras_sys_from_disk = PRASFiles.SystemModel(joinpath(dirname(@__DIR__), "rts_da.pras"))

monte_carlo_specs = PRASCore.SequentialMonteCarlo(threaded = false, seed = 1, samples = 10)
shortfall, = PRASCore.assess(
    pras_sys_from_disk,
    monte_carlo_specs,
    PRASCore.Shortfall(),
)


# Adding a new generator using SiennaPRASInterface
function clone_gen(gen::ThermalStandard, new_name::String, bus_num::Int, sys::System)
    return ThermalStandard(
        name              = new_name,
        available         = get_available(gen),
        status            = get_status(gen),
        bus               = get_bus(sys, bus_num),
        active_power      = get_active_power(gen),
        reactive_power    = get_reactive_power(gen),
        rating            = get_rating(gen),
        active_power_limits = get_active_power_limits(gen),
        reactive_power_limits = get_reactive_power_limits(gen),
        ramp_limits       = get_ramp_limits(gen),
        operation_cost    = deepcopy(get_operation_cost(gen)), 
        base_power        = get_base_power(gen),
        time_limits       = get_time_limits(gen), 
        prime_mover_type  = get_prime_mover_type(gen),
        fuel              = get_fuel(gen),
        time_at_status    = get_time_at_status(gen)
    )
end

new_gen = clone_gen(th_gen, "NewGen", 322, sys_da)
add_component!(sys_da, new_gen)

pras_sys_new = SPI.generate_pras_system(sys_da, Area); # Uses the default RATemplate

# Remove outage data and demonstrate how SiennaPRASInterface adds default outage data
# Not recommended
PSY.remove_supplemental_attributes!(PSY.GeometricDistributionForcedOutage, sys_da);
outage_gens = PSY.get_components(
    x -> PSY.has_supplemental_attributes(x, PSY.GeometricDistributionForcedOutage),
    PSY.Generator,
    sys_da,
)

for gen in collect(outage_gens)
    supp_attr= first(PSY.get_supplemental_attributes(PSY.GeometricDistributionForcedOutage,gen))
    PSY.remove_supplemental_attribute!(sys_da,gen, supp_attr)
end

PSY.get_supplemental_attributes(PSY.GeometricDistributionForcedOutage, sys_da)

pras_sys = SPI.generate_pras_system(sys_da, Area) # Uses the default RATemplate