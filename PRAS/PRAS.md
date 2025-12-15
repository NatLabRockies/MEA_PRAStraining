# Welcome to PRAS.jl

## About

[PRAS.jl](https://github.com/NREL/PRAS) is an open-source research-oriented collection of tools for analysing the resource adequacy of a bulk power system. It allows the user to simulate power system operations under a wide range of operating conditions in order to study the risk of failing to meet demand (due to a lack of supply or deliverability), and identify the time periods and regions in which that risk occurs. It offers high-performance sequential Monte Carlo methods supporting multi-region composite reliability assessment, including simulation of energy-limited resources such as storage. PRAS is developed and maintained at the US National Laboratory of the Rockies (NLR).

# Using PRAS.jl

## Introduction

In this tutorial, we will use the PRAS.jl package and explore:
1. PRAS SystemModel components
2. Performing Resource Adequacy (RA) analysis using PRAS
3. Understanding the impact of Monte Carlo simulation parameters
4. Analyzing RA metrics and results

## Dependencies

```@repl pras
import PRAS
```

# Exploring PRAS SystemModel

**Note:** Throughout this tutorial, you'll see code lines starting with `?` (e.g., `?PRAS.SystemModel`). In the Julia REPL, when you type `?` you can access help documentation. When you type `?` followed by a function, type, or module name in the Julia REPL (interactive environment), it displays the built-in documentation for that object. This is a useful way to learn more about each component before using it.

## Step 1: Explore the components of SystemModel

PRAS uses a `SystemModel` to represent the power system. Let's explore its components using Julia's help system.

### SystemModel Structure
```julia
?PRAS.SystemModel
```

### Collections
The SystemModel contains several collections that define the system structure:

**Regions**: PRAS regions represent a collection of electrical buses grouped together for resource adequacy assessment. Power transfer within a region is assumed to occur on a "copper sheet" with no intraregional transfer limits. Each region has a descriptive name and an aggregate load time series representing total real power demand for every simulation period.

**Interfaces**: Interfaces define the potential capability to directly exchange power between two regions. Each interface has time-varying "forward" and "backward" maximum transfer capabilities, representing the largest amount of power that can be transferred from one region to another at any given time.

```julia
?PRAS.Regions
?PRAS.Interfaces
```

### Assets
The system includes various types of assets:

**Generators**: Supply resources with no energy constraints (e.g., thermal generators). Each generator has a time-varying maximum capacity and can be in available or unavailable states. When available, it can inject power up to its maximum capacity; when unavailable (forced outage), it cannot inject any power. State transitions occur randomly based on unit-specific probabilities.

**Storages**: Resources that shift power forward in time without net energy addition (e.g., batteries). They have charge/discharge capacity, maximum energy capacity, and efficiency parameters (charge, discharge, and carryover efficiency). The state of charge must remain between zero and maximum capacity. Like generators, they can be available or unavailable.

**GeneratorStorages**: Hybrid resources that add net new energy while also storing it (e.g., solar+storage, hydro). They combine generator and storage characteristics with an inflow capacity (new energy), storage capabilities, and separate grid injection/withdrawal capacities. They can charge storage, discharge storage, or send inflow directly to the grid.

**Lines**: Individual transmission assets assigned to interfaces that enable power transfer between regions. Each line has forward and backward transfer capabilities and transitions between available/unavailable states. The total interface transfer capacity is the lower of either the sum of available line capacities or the interface-level limit.

```julia
?PRAS.Generators
?PRAS.Storages
?PRAS.GeneratorStorages
?PRAS.Lines
```
You can find out more about each of these components in the PRAS.jl [SystemModel documentation](https://nrel.github.io/PRAS/stable/PRAS/sysmodelspec/).

## Step 2: Load PRAS SystemModel

PRAS includes the RTS-GMLC test system as an example. Let's load it:

```@repl pras
rts_gmlc = PRAS.rts_gmlc();
```

## Step 3: Explore PRAS SystemModel Components

Now let's examine the different components of the loaded system.

### Regions
```@repl pras
rts_gmlc.regions
```

### Generators
```@repl pras
rts_gmlc.generators
rts_gmlc.region_gen_idxs
```

### Lines and Interfaces
```@repl pras
rts_gmlc.lines
rts_gmlc.interface_line_idxs
rts_gmlc.interfaces
```

## Step 4: Modify PRAS SystemModel

PRAS uses both immutable and mutable structs. Let's see how to modify the system:

```@repl pras
rts_gmlc_modified = deepcopy(rts_gmlc)
rts_gmlc_modified.generators.capacity[1,:] .*= 1.5  # Increase capacity of first generator by 50%
```

Note: Direct assignment of immutable components is not allowed:
```julia
# This operation will fail:
rts_gmlc.generators = rts_gmlc_modified.generators
```

# Performing Resource Adequacy Analysis

## Step 5: Basic RA Analysis with PRAS

Let's perform a resource adequacy analysis using a Sequential Monte Carlo simulation. A Sequential Monte Carlo method simulates the chronological evolution of the system, tracking individual unit-level outage states and the state of charge of energy-limited resources. While the level of operational detail represented here is simplified compared to production cost models, it captures many key dynamics necessary for accurate resource adequacy assessment, and runs much faster than a full production cost simulation. Hence we can run a large number of samples analyze many system scenarios. More information on the Sequential Monte Carlo method used in PRAS can be found in the [PRAS Simulation documentation](https://nrel.github.io/PRAS/stable/PRAS/simulations/).

```@repl pras
# Define Monte Carlo specifications
monte_carlo_specs = PRAS.SequentialMonteCarlo(threaded = true, seed = 1, samples = 10)

shortfall, = PRAS.assess(
    rts_gmlc,
    monte_carlo_specs,
    PRAS.Shortfall(),
)
```

### Extract RA Metrics

```@repl pras
base_eue = PRAS.EUE(shortfall)
base_neue = PRAS.NEUE(shortfall)
base_lole = PRAS.LOLE(shortfall)
```

Key metrics:
- **EUE** (Expected Unserved Energy): Total energy not served
- **NEUE** (Normalized Expected Unserved Energy): EUE normalized by total load
- **LOLE** (Loss of Load Expectation): Expected hours with unserved energy

You can find more details about these metrics in the [PRAS RA documentation](https://nrel.github.io/PRAS/stable/resourceadequacy/) and this [EPRI report](https://www.epri.com/research/products/000000003002023230).

## Step 6: Impact of Sample Size

Let's see how increasing the number of Monte Carlo samples affects the results:

```@repl pras
monte_carlo_specs = PRAS.SequentialMonteCarlo(threaded = true, seed = 1, samples = 10000)

shortfall, = PRAS.assess(
    rts_gmlc,
    monte_carlo_specs,
    PRAS.Shortfall(),
)

more_sample_eue = PRAS.EUE(shortfall)
more_sample_neue = PRAS.NEUE(shortfall)
more_sample_lole = PRAS.LOLE(shortfall)
```

## Step 7: Stress Testing - Increasing Load

Let's increase the load to see the impact on RA metrics. Here we double the load in all regions for more meaningful results

```@repl pras
for i in 1:length(rts_gmlc.regions.names)
    rts_gmlc.regions.load[i, :] = 2 * rts_gmlc.regions.load[i, :]
end

monte_carlo_specs = PRAS.SequentialMonteCarlo(threaded = true, seed = 1, samples = 10)
shortfall, = PRAS.assess(
    rts_gmlc,
    monte_carlo_specs,
    PRAS.Shortfall(),
)

more_load_seed_1_eue = PRAS.EUE(shortfall)
more_load_seed_1_neue = PRAS.NEUE(shortfall)
more_load_seed_1_lole = PRAS.LOLE(shortfall)
```

## Step 8: Impact of Random Seed

Let's see how changing the random seed affects results with a small sample size:

```@repl pras
monte_carlo_specs = PRAS.SequentialMonteCarlo(threaded = true, seed = 3, samples = 10)
shortfall, = PRAS.assess(
    rts_gmlc,
    monte_carlo_specs,
    PRAS.Shortfall(),
)

more_load_seed_3_eue = PRAS.EUE(shortfall)
more_load_seed_3_neue = PRAS.NEUE(shortfall)
more_load_seed_3_lole = PRAS.LOLE(shortfall)
```

## Step 9: Convergence with Sufficient Samples

When using a statistically significant number of samples, the seed should have minimal impact:

```@repl pras
monte_carlo_specs = PRAS.SequentialMonteCarlo(threaded = true, seed = 3, samples = 100000)
shortfall, = PRAS.assess(
    rts_gmlc,
    monte_carlo_specs,
    PRAS.Shortfall(),
)
more_load_seed_3_eue = PRAS.EUE(shortfall)
more_load_seed_3_neue = PRAS.NEUE(shortfall)
more_load_seed_3_lole = PRAS.LOLE(shortfall)
```

Expected output:
```julia
# EUE = 4332800±400 MWh/8784h
# NEUE = 57531±5 ppm
# LOLE = 2262.3±0.1 event-h/8784h
```

Compare with seed = 1:
```@repl pras
monte_carlo_specs = PRAS.SequentialMonteCarlo(threaded = true, seed = 1, samples = 100000)
shortfall, = PRAS.assess(
    rts_gmlc,
    monte_carlo_specs,
    PRAS.Shortfall(),
)
more_load_seed_1_eue = PRAS.EUE(shortfall)
more_load_seed_1_neue = PRAS.NEUE(shortfall)
more_load_seed_1_lole = PRAS.LOLE(shortfall)
```

We see that with sufficient samples, the results converge to similar values regardless of the seed:
```bash
EUE = 4332800±400 MWh/8784h
NEUE = 57531±5 ppm
LOLE = 2262.3±0.1 event-h/8784h
```

# Working with Results

## Step 10: Explore ResultSpec and Save Results

PRAS provides various result specifications and saving capabilities:

```@repl pras
# Examine the shortfall results
shortfall
```

### Save Shortfall Results

```julia
?PRAS.saveshortfall
```

```@repl pras
PRAS.saveshortfall(shortfall, rts_gmlc, "rts_shortfall_results")
```

### Other Available Result Specifications

To explore other result types available in PRAS:

```julia
?PRAS.Results
subtypes(PRAS.Results.ResultSpec)
```

## Summary

This tutorial covered:
1. **SystemModel Structure**: Understanding regions, generators, lines, and interfaces
2. **Monte Carlo Simulation**: Configuring and running sequential Monte Carlo assessments
3. **RA Metrics**: Computing EUE, NEUE, and LOLE
4. **Sensitivity Analysis**: Testing the impact of sample size, random seed, and load levels
5. **Results Management**: Exploring and saving simulation results

For more advanced usage, including integration with PowerSystems.jl, see the SiennaPRASInterface.jl tutorial.
