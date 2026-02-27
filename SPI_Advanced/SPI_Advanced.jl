using PowerSystems
using PowerSystemCaseBuilder
using SiennaPRASInterface

const PSCB = PowerSystemCaseBuilder
const PSY = PowerSystems
const SPI = SiennaPRASInterface

# ----------------------------------------------
# Part - 1: Using PowerSystemCaseBuilder to load test systems without Forced Outage data
# ----------------------------------------------
# Need to define this before PSCB changes are merged
function PSY.get_storage_capacity(res::PSY.HydroReservoir)
    return PSY.get_storage_level_limits(res).max
end

show_systems(SPISystems)

sys_da = PSCB.build_system(PSISystems, "RTS_GMLC_DA_sys");

# Explore the system to check if ForcedOuatge data is attached to the 
# component. 
th_gen = first(get_components(ThermalGen, sys_da))

th_transition_data = PSY.get_supplemental_attributes(GeometricDistributionForcedOutage, th_gen)
PSY.get_supplemental_attributes(PSY.GeometricDistributionForcedOutage, sys_da)

# Generate PRAS System using SiennaPRASInterface with default outage data with Area as the aggregation level
pras_sys = SPI.generate_pras_system(sys_da, PSY.Area)

# Generate PRAS System using SiennaPRASInterface with default outage dataLoadZone as the aggregation level
pras_sys_lz = SPI.generate_pras_system(sys_da, PSY.LoadZone)

# ----------------------------------------------
# Part - 2: Explore SiennaPRASInterface Capabilities
# ----------------------------------------------
# Step 1: Load RTS_GMLC DA system with static outage data
sys_da = PSCB.build_system(SPISystems, "RTS_GMLC_Hourly with Static Outage Data");

# Step 2: Explore default RATemplate
default_ra_template = SPI.DEFAULT_TEMPLATE
default_device_models = default_ra_template.device_models

# Step 3: Define a RATemplate with device model defined for Thermal and RenewableGens
device_models = [
    SPI.DeviceRAModel(PSY.Line, LinePRAS),
    SPI.DeviceRAModel(PSY.MonitoredLine, LinePRAS),
    SPI.DeviceRAModel(PSY.TwoTerminalGenericHVDCLine, LinePRAS),
    SPI.DeviceRAModel(PSY.StaticLoad, StaticLoadPRAS),
    SPI.DeviceRAModel(PSY.ThermalGen, GeneratorPRAS),
    SPI.DeviceRAModel(PSY.RenewableGen, GeneratorPRAS),
]

template = SPI.RATemplate(PSY.Area, device_models)

pras_sys_with_only_thermal_renewable_gens = SPI.generate_pras_system(sys_da, template)

# Step 4: Define a RATemplate with device model defined for Thermal and lumping all RenewableGens in an AggregationTopology
device_models = [
    SPI.DeviceRAModel(PSY.Line, LinePRAS),
    SPI.DeviceRAModel(PSY.MonitoredLine, LinePRAS),
    SPI.DeviceRAModel(PSY.TwoTerminalGenericHVDCLine, LinePRAS),
    SPI.DeviceRAModel(PSY.StaticLoad, StaticLoadPRAS),
    SPI.DeviceRAModel(PSY.ThermalGen, GeneratorPRAS),
    SPI.DeviceRAModel(PSY.RenewableGen, GeneratorPRAS(lump_renewable_generation = true)),
]

template = SPI.RATemplate(PSY.Area, device_models)

pras_sys_with_only_thermal_lumped_renewable_gens = SPI.generate_pras_system(sys_da, template)

# Step 5: Define a RATemplate with device model defined for all types in RTS_GMLC and add default outage data to BESS.
device_models = [
    DeviceRAModel(PSY.Line, LinePRAS),
    DeviceRAModel(PSY.MonitoredLine, LinePRAS),
    DeviceRAModel(PSY.TwoTerminalGenericHVDCLine, LinePRAS),
    DeviceRAModel(PSY.StaticLoad, StaticLoadPRAS),
    DeviceRAModel(PSY.ThermalGen, GeneratorPRAS),
    DeviceRAModel(PSY.RenewableGen, GeneratorPRAS),
    DeviceRAModel(PSY.HydroDispatch, GeneratorPRAS),
    DeviceRAModel(PSY.EnergyReservoirStorage, EnergyReservoirSoC(add_default_transition_probabilities = true)),
    DeviceRAModel(PSY.HybridSystem, HybridSystemPRAS),
    DeviceRAModel(PSY.HydroTurbine, HydroEnergyReservoirPRAS),
    DeviceRAModel(PSY.HydroPumpTurbine, HydroEnergyReservoirPRAS),
]

template = SPI.RATemplate(PSY.Area, device_models)

pras_sys_with_stor_default_transition_probabilities = SPI.generate_pras_system(sys_da, template)

# You can also define time series names of outage and recovery probability for all component types.
# max_active_power for ThermalGen and RenewableGen
# Besides max_active_power for HydroTurbine you can also define inflow and storage_capacity for HydroReservoir

