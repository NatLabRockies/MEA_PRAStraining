# ----------------------------------------------
# Part - 1: Using PowerSystemCaseBuilder
# ----------------------------------------------
using PowerSystems
using PowerSystemCaseBuilder
using SiennaPRASInterface
import PRASCore
import PRASFiles
using TimeSeries
using Dates
const PSCB = PowerSystemCaseBuilder
const PSY = PowerSystems
const SPI = SiennaPRASInterface

include("conversion_utils.jl")

dates = range(DateTime("2019-01-01T00:00:00"), step=Hour(1), length=8760)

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

md_psy = System("Data/md_va_wv_system.json")

# Add an area to the system to represent the 3-state region
PSY.add_component!(md_psy,Area("3state_region"))
# Add the ACBus components to the area
set_area!(get_component(ACBus,md_psy,"new_bus"),get_component(Area,md_psy,"3state_region"))

# Step 5: Update time series data
set_units_base_system!(md_psy,"natural_units")
update_load_time_series!(md_psy, dates);
update_renewable_time_series!(md_psy, dates);

# Step 5: Explore the system to check if ForcedOuatge data is attached to the 
# component. 
th_gen = first(get_components(ThermalGen, md_psy))

th_transition_data = first(PSY.get_supplemental_attributes(GeometricDistributionForcedOutage, th_gen))
get_mean_time_to_recovery(th_transition_data)  # in hours
get_outage_transition_probability(th_transition_data)  # per unit

# ----------------------------------------------
# Part - 2: Using SiennaPRASInterface
# ----------------------------------------------
# Need to define this before PSCB changes are merged
function PSY.get_storage_capacity(res::PSY.HydroReservoir)
    return PSY.get_storage_level_limits(res).max
end

# Step 1: Create PRAS model from PowerSystems system
md_pras_sys = SPI.generate_pras_system(md_psy, Area) # Uses the default RATemplate

# Step 2: Explore default RATemplate
default_ra_template = SPI.DEFAULT_TEMPLATE
default_device_models = default_ra_template.device_models

# Step 3: Perform Resource Adequacy analysis using SPI wrapper to PRAS and PRAS System generated from PowerSystems system
monte_carlo_specs = SPI.SequentialMonteCarlo(threaded = false, seed = 1, samples = 10)

shortfall, = SPI.assess(
    pras_sys,
    monte_carlo_specs,
    SPI.Shortfall(),
)

# Step 4: Perform Resource Adequacy analysis using SPI wrapper to PRAS and PowerSystems system

shortfall, = SPI.assess(
    sys_da,
    Area,
    monte_carlo_specs,
    SPI.Shortfall(),
)

# Step 5: Export PRAS SystemModel (serialize), read from disk (deserialize) and perform RA analysis using PRASCore
PRASFiles.savemodel(pras_sys, joinpath(dirname(@__DIR__), "rts_da.pras"), verbose = true, compression_level = 9)

pras_sys_from_disk = PRASFiles.SystemModel(joinpath(dirname(@__DIR__), "rts_da.pras"))

monte_carlo_specs = PRASCore.SequentialMonteCarlo(threaded = false, seed = 1, samples = 10)
shortfall, = PRASCore.assess(
    pras_sys_from_disk,
    monte_carlo_specs,
    PRASCore.Shortfall(),
)



maximum(md_pras_sys.regions.load)
maximum(sum(stack(get_time_series_values.(SingleTimeSeries,get_components(StandardLoad,md_psy),"max_active_power")),dims=2))

# Compare PRAS vs PSY sys thermal generators
maximum(sum(md_pras_sys.generators[findall(md_pras_sys.generators.categories .∉ Ref(["Hydro","PVe","WT"]))].capacity,dims=1))
sum(get_max_active_power.(get_components(ThermalGen,md_psy)))

# Compare PRAS vs PSY sys Solar/Wind generators
maximum(sum(md_pras_sys.generators[findall(md_pras_sys.generators.categories .∈ Ref(["PVe","WT"]))].capacity,dims=1))
maximum(sum(stack(get_time_series_values.(SingleTimeSeries,get_components(RenewableGen,md_psy),"max_active_power")),dims=2))

sum(sum(md_pras_sys.generators[findall(md_pras_sys.generators.categories .∈ Ref(["PVe","WT"]))].capacity,dims=1))
sum(sum(stack(get_time_series_values.(SingleTimeSeries,get_components(RenewableGen,md_psy),"max_active_power")),dims=2))

# Compare PRAS vs PSY sys Hydro generators
maximum(sum(md_pras_sys.generators[findall(md_pras_sys.generators.categories .∈ Ref(["Hydro"]))].capacity,dims=1))
maximum(sum(stack(get_time_series_values.(SingleTimeSeries,get_components(HydroDispatch,md_psy),"max_active_power")),dims=2))