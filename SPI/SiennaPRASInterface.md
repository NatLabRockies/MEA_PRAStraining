# Session 3 : Welcome to SiennaPRASInterface.jl

## About

`SiennPRASInterface.jl` is part of the National Renewable Energy Laboratory's
[Sienna ecosystem](https://www.nrel.gov/analysis/sienna.html). It is an interface to [PRAS.jl](https://github.com/NREL/PRAS) 
an open source framework for probabilistic resource adequacy analysis.

`SiennPRASInterface.jl` provides tools to prepare and process data useful for electric energy systems modeling. This package serves two purposes:

1. It facilitates the development and open sharing of large data sets for power systems modeling
2. It provides a data model that imposes discipline on model specification, addressing the challenge of design and terminology choices when sharing code and data.
3. Robust time series and outage data management.
4. Efficient scenario/ weather year analysis
5. Efficient sensitivity analysis by defining a RA template (model specification).
6. Allow for easier environment management.
7. Allow for export of a time series of asset availability for other analyses.

c
# Load a `system` from `PowerSystemCaseBuilder`

## Introduction

[PowerSystemCaseBuilder.jl](https://github.com/NREL-Sienna/PowerSystemCaseBuilder.jl) provides a utility to manage a library of `System`s. The package has utilities to list the available system data and to create instances of each system. By keeping track of which systems have been constructed locally, it makes the re-instantiation of systems efficient by utilizing the serialization features and avoiding the parsing process for systems that have been previously constructed.

## Dependencies

```@repl psb
using PowerSystemCaseBuilder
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
sys = build_system(PSITestSystems, "c_sys5_uc")
```

