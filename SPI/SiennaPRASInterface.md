# Session 3 : Welcome to SiennaPRASInterface.jl

## About

`SiennaPRASInterface.jl` is part of the National Laboratory of the Rockies
[Sienna ecosystem](https://www.nrel.gov/analysis/sienna.html). It is an interface to [PRAS.jl](https://github.com/NREL/PRAS) 
an open source framework for probabilistic resource adequacy analysis.

`SiennaPRASInterface.jl` provides tools to prepare and process data useful for electric energy systems modeling. This package serves two purposes:

1. It facilitates the development and open sharing of large data sets for power systems modeling
2. It provides a data model that imposes discipline on model specification, addressing the challenge of design and terminology choices when sharing code and data.
3. Robust time series and outage data management.
4. Efficient scenario/ weather year analysis
5. Efficient sensitivity analysis by defining a RA template (model specification).
6. Allow for easier environment management.
7. Allow for export of a time series of asset availability for other analyses.

# Load a `system` from `PowerSystemCaseBuilder`

## Introduction

[PowerSystemCaseBuilder.jl](https://github.com/NREL-Sienna/PowerSystemCaseBuilder.jl) provides a utility to manage a library of `System`s. The package has utilities to list the available system data and to create instances of each system. By keeping track of which systems have been constructed locally, it makes the re-instantiation of systems efficient by utilizing the serialization features and avoiding the parsing process for systems that have been previously constructed.

## Dependencies

```@repl psb
using PowerSystemCaseBuilder
const PSCB = PowerSystemCaseBuilder
```

## List all systems in library

```@repl psb
show_systems()
```

## Systems can be listed by category

The available categories can be displayed with:

```@repl psb
show_categories()
```

## Create a `System`

The first time this is run, it will parse csv data. Subsequent executions will rely on serialized data and will execute much faster since the employ deserialization

```@repl psb
sys_da = PSCB.build_system(SPISystems, "RTS_GMLC_Hourly with Static Outage Data")
```

## Explore the `System` and check for `GeometricDistributionForcedOutage SupplmentalAttribute` associated with a component/s.

`PowerSystems.jl` manages forced outage data associated with components by using `GeometricDistributionForcedOutage` SupplmentalAttributes. A `SupplementalAttribute` can be associated with multiple components. Time series data can also be added to the Attribute associated with the component/s if transition probability time series data is available.

```@repl psb
th_gen = first(get_components(ThermalGen, sys_da))
th_transition_data = first(PSY.get_supplemental_attributes(GeometricDistributionForcedOutage, th_gen))
get_mean_time_to_recovery(th_transition_data)  # in hours
get_outage_transition_probability(th_transition_data)  # per unit
```

# Using `SiennaPRASInterface.jl` to perform Resource Adequacy Analysis

## Create PRAS `SystemModel` from a `System`
When you create a `PRAS` SystemModel using a `System` by passing just the `AggregationTopology` to be used as the region in `PRAS`, `SPI` uses the DEFAULT_TEMPLATE to generate PRAS SystemModel
```@repl psb
using PowerSystems
using SiennaPRASInterface

const PSY = PowerSystems
const SPI = SiennaPRASInterface

pras_sys = SPI.generate_pras_system(sys_da, Area) 
```

## Explore default RATemplate
A default `RATemplate` is defined in `SiennaPRASInterface.jl` and is used when the user doesn't pass a template. It should be suitable for most of your cases, but defining your own `RATemplate()` is recommended to ensure technologies are modeled in a manner you intend to.

```@repl psb
default_ra_template = SPI.DEFAULT_TEMPLATE
default_device_models = default_ra_template.device_models
```


## Perform Resource Adequacy analysis using SPI wrapper to PRAS and PRAS System generated from PowerSystems system
`SiennaPRASInterface.jl` provides a convenience wrapper to `PRASCore.assess()` to enable the capability to perform resource adequacy analysis. You can either pass a PRAS SystemModel or pass a `System` and `AggregationTopology` or `RATemplate` to `SPI.assess()`

```@repl psb
monte_carlo_specs = SPI.SequentialMonteCarlo(threaded = false, seed = 1, samples = 10)

shortfall, = SPI.assess(
    pras_sys,
    monte_carlo_specs,
    SPI.Shortfall(),
)
```

```@repl psb
shortfall, = SPI.assess(
    sys_da,
    Area,
    monte_carlo_specs,
    SPI.Shortfall(),
)
```

## Export PRAS SystemModel (serialize), read from disk (deserialize) and perform RA analysis using PRASCore
`PRASFiles.jl` has the capability to serialize (write to disk) and deserailize (read from disk) PRAS SystemModel. Under the hood '.pras' 
file is a `HDF5` file. You can use `compression_level` to compress the SystemModel. 

```@repl psb
import PRASCore
import PRASFiles

PRASFiles.savemodel(pras_sys, joinpath(dirname(@__DIR__), "rts_da.pras"), verbose = true, compression_level = 9)

pras_sys_from_disk = PRASFiles.SystemModel(joinpath(dirname(@__DIR__), "rts_da.pras"))

monte_carlo_specs = PRASCore.SequentialMonteCarlo(threaded = false, seed = 1, samples = 10)
shortfall, = PRASCore.assess(
    pras_sys_from_disk,
    monte_carlo_specs,
    PRASCore.Shortfall(),
)
```
