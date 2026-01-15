# ----------------------------------------------
# Part - 1: Using PowerSystemCaseBuilder
# ----------------------------------------------
using PowerSystems
using SiennaPRASInterface
import PRASCore
import PRASFiles
using TimeSeries
using Dates
const PSY = PowerSystems
const SPI = SiennaPRASInterface

include("conversion_utils.jl")

dates = range(DateTime("2019-01-01T00:00:00"), step=Hour(1), length=8760)

# Load PowerSystems generated previously
md_psy = System("Data/md_va_wv_system.json")

# Add an area to the system to represent the 3-state region
PSY.add_component!(md_psy,Area("3state_region"))
# Add the ACBus components to the area
set_area!(get_component(ACBus,md_psy,"new_bus"),get_component(Area,md_psy,"3state_region"))

# Step 5: Update time series data
set_units_base_system!(md_psy,"natural_units")
update_load_time_series!(md_psy, dates);
update_renewable_time_series!(md_psy, dates);

# ----------------------------------------------
# Part - 2: Using SiennaPRASInterface
# ----------------------------------------------
# Need to define this before PSCB changes are merged
function PSY.get_storage_capacity(res::PSY.HydroReservoir)
    return PSY.get_storage_level_limits(res).max
end

# Step 1: Create PRAS model from PowerSystems system
md_pras_sys = SPI.generate_pras_system(md_psy, Area) # Uses the default RATemplate

# Compare PRAS vs PSY sys load
maximum(md_pras_sys.regions.load)
maximum(sum(stack(get_time_series_values.(SingleTimeSeries,get_components(StaticLoad,md_psy),"max_active_power")),dims=2))

# Compare PRAS vs PSY sys thermal generators
maximum(sum(md_pras_sys.generators[findall(md_pras_sys.generators.categories .∉ Ref(["Hydro","PVe","WT"]))].capacity,dims=1))
sum(get_max_active_power.(get_components(ThermalGen,md_psy)))

# Compare PRAS vs PSY sys Solar/Wind generators
maximum(sum(md_pras_sys.generators[findall(
    md_pras_sys.generators.categories .∈ Ref(["PVe"]))].capacity,dims=1))
maximum(sum(md_pras_sys.generators[findall(
    md_pras_sys.generators.categories .∈ Ref(["WT"]))].capacity,dims=1))
maximum(sum(stack(get_time_series_values.(SingleTimeSeries,get_components(RenewableNonDispatch,md_psy),"max_active_power")),dims=2))
maximum(sum(stack(get_time_series_values.(SingleTimeSeries,get_components(RenewableDispatch,md_psy),"max_active_power")),dims=2))

# Compare PRAS vs PSY sys Hydro generators
maximum(sum(md_pras_sys.generators[findall(md_pras_sys.generators.categories .∈ Ref(["Hydro"]))].capacity,dims=1))
maximum(sum(stack(get_time_series_values.(SingleTimeSeries,get_components(HydroDispatch,md_psy),"max_active_power")),dims=2))

# Step 2: Explore default RATemplate
default_ra_template = SPI.DEFAULT_TEMPLATE
default_device_models = default_ra_template.device_models

# Step 3: Perform Resource Adequacy analysis using SPI wrapper to PRAS and PRAS System generated from PowerSystems system
monte_carlo_specs = SPI.SequentialMonteCarlo(threaded = false, seed = 1, samples = 10)

shortfall, = SPI.assess(
    md_pras_sys,
    monte_carlo_specs,
    SPI.Shortfall(),
)

# Step 4: Perform Resource Adequacy analysis using SPI wrapper to PRAS and PowerSystems system

shortfall, = SPI.assess(
    md_psy,
    Area,
    monte_carlo_specs,
    SPI.Shortfall(),
)

# Step 5: Export PRAS SystemModel (serialize), read from disk (deserialize) and perform RA analysis using PRASCore
PRASFiles.savemodel(md_pras_sys, joinpath(dirname(@__DIR__), "rts_da.pras"), verbose = true, compression_level = 9)

md_pras_sys_from_disk = PRASFiles.SystemModel(joinpath(dirname(@__DIR__), "rts_da.pras"))

monte_carlo_specs = PRASCore.SequentialMonteCarlo(threaded = false, seed = 1, samples = 10)
shortfall, = PRASCore.assess(
    md_pras_sys_from_disk,
    monte_carlo_specs,
    PRASCore.Shortfall(),
)