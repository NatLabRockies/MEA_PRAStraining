# SiennaPRASInterface.jl Advanced Tutorial

## SPISystems in PowerSystemCaseBuilder

```@repl psb
using PowerSystemCaseBuilder
const PSCB = PowerSystemCaseBuilder

show_systems(SPISystems)
```

## Build RTS-GMLC DA System without forced outage data to demonstrate addition of default outage data

Here, we are building the RTS-GMLC DA system without outage data and checking to ensure the availability of `GeometricDistributionForcedOutage` SupplmentalAttributes. When a `System` without any `GeometricDistributionForcedOutage` SupplementalAttributes is passed to `generate_pras_system`, [default forced outage data](https://github.com/NREL-Sienna/SiennaPRASInterface.jl/blob/main/src/util/descriptors/outage-rates-ERCOT-modified.csv) is used to populate the transition probaility time series of components
```@repl psb
using PowerSystems
using SiennaPRASInterface
const PSY = PowerSystems
const SPI = SiennaPRASInterface

sys_da = PSCB.build_system(PSISystems, "RTS_GMLC_DA_sys");
th_gen = first(get_components(ThermalGen, sys_da))
th_transition_data = PSY.get_supplemental_attributes(GeometricDistributionForcedOutage, th_gen)
PSY.get_supplemental_attributes(PSY.GeometricDistributionForcedOutage, sys_da)
```

## Generate PRAS System using an AggregationTopology of choice
```@repl psb
pras_sys = SPI.generate_pras_system(sys_da, PSY.Area)
pras_sys_lz = SPI.generate_pras_system(sys_da, PSY.LoadZone)
```

## Generate PRAS System using an RATemplate
`RATemplate` imposes discipline on model specification, addressing the challenge of design and terminology choices, i.e it is used to map component type in Sienna to the appropriate model in PRAS. It can also be used to specify metadata about outage data and time series that should be associated with corresponding PRAS component.

```@repl psb
sys_da = PSCB.build_system(SPISystems, "RTS_GMLC_Hourly with Static Outage Data");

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
```

## Lumping of renewable generation
Usually, forced outage data isn't available for PV and Wind generators. To facilitate quicker runs, you can lump renewable generators in a region to one generator in PRAS.

```@repl psb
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
```

## Add default outage data to certain component types
If you have outage data for some components and would like to add default data for components for which this data isn't avaiable, you can use `add_default_transition_probabilities` when specifying a `DeviceRAModel`.

```@repl psb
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
```

All other parameters that can be specified for each `DeviceRAModel` is available in the `SiennaPRASInterface.jl` [documentation](https://nrel-sienna.github.io/SiennaPRASInterface.jl/dev/api/public/)

