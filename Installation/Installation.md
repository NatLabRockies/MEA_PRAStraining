# Session 1 : Installation of PRAS.jl & SiennPRASInterface.jl

## About

[PRAS.jl](https://github.com/NREL/PRAS) an open source framework for probabilistic resource adequacy analysis. Documentation can be found [here](https://nrel.github.io/PRAS/stable/).

`SiennPRASInterface.jl` is part of the National Laboratory of Rockies
[Sienna ecosystem](https://www.nrel.gov/analysis/sienna.html).It is an interface to [PRAS.jl](https://github.com/NREL/PRAS). Documentation can be found [here](https://nrel-sienna.github.io/SiennaPRASInterface.jl/dev/). 

## Install PRAS.jl

PowerSystems.jl is a command line tool written in the Julia programming language. To install:

### Step 1: Install Julia

[Follow the instructions here](https://julialang.org/downloads/)

### Step 2: Open Julia

Start the [Julia REPL](https://docs.julialang.org/en/v1/stdlib/REPL/) from a command line:
```
$ julia
```

You should see the Julia REPL start up, which looks something like this:
```
               _
   _       _ _(_)_     |  Documentation: https://docs.julialang.org
  (_)     | (_) (_)    |
   _ _   _| |_  __ _   |  Type "?" for help, "]?" for Pkg help.
  | | | | | | |/ _` |  |
  | | |_| | | | (_| |  |  Version 1.11.5 (2025-04-14)
 _/ |\__'_|_|_|\__'_|  |  Official https://julialang.org/ release
|__/                   |

julia>
```
If not, go back to check the Julia installation steps.


### Step 3: Install `PRAS.jl`

Install the latest stable release of `PRAS.jl` using the
[Julia package manager](https://docs.julialang.org/en/v1/stdlib/Pkg/#Pkg) with:

```julia
] add PRAS
```
Once you type `]`, you will see the prompt change color as it activates the Julia package
manager. This command may take a few minutes to download the packages and compile them.

Press the delete or backspace key to return to the REPL. 

Install is complete!

!!! note "Alternate"
    To use the current development version instead, "checkout" the main branch of this package with:

    ```julia
    ] add PRAS#main
    ```

### Step 4 (Optional) : Install  constituent `PRAS.jl` packages
The step above installs all the PRAS packages part of the PRAS monorepo. Optionally, you can install individual packages based on your usecase

1. You need to serialize a system to disk/ deserialize a system from disk and want to perform resource adequacy analysis.
```julia
] add PRASCore, PRASFiles
```

2. You want to perform resource adequacy analysis and have all the system representation in memory
```julia
] add PRASCore
```

### Step 5: Install `SiennaPRASInterface.jl`

Install the latest stable release of `SiennaPRASInterface.jl` using the
[Julia package manager](https://docs.julialang.org/en/v1/stdlib/Pkg/#Pkg) with:

```julia
] add SiennaPRASInterface
```
Once you type `]`, you will see the prompt change color as it activates the Julia package
manager. This command may take a few minutes to download the packages and compile them.

Press the delete or backspace key to return to the REPL. 

Install is complete!

!!! note "Alternate"
    To use the current development version instead, "checkout" the main branch of this package with:

    ```julia
    ] add SiennaPRASInterface#main
    ```