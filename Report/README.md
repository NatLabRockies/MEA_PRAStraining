# MEA Resource Adequacy Study (2025/2030)

This repository contains the data processing and sequential Monte Carlo simulation pipeline for the MEA (Maryland, Pennsylvania, Virginia, West Virginia) Resource Adequacy (RA) study. 

The pipeline handles raw data ingestion from EIA and PJM, compiles self-describing DuckDB data catalogs, builds PRAS SystemModel using `PRAS.jl`, generates capacity scenarios, and evaluates system reliability (LOLE, EUE).

## 📁 Repository Structure

The project is divided into two distinct phases: **ETL (Data Cataloging)** and **Analysis (PRAS Modeling)**.

```text
Report/
├── ETL/
│   └── scripts/
│       ├── 01_build_eia860_catalog.jl    # Downloads & parses EIA-860/860M into DuckDB
│       ├── 02_build_pjm_catalog.jl       # Parses PJM CSVs & EIA API into DuckDB
│       └── 03_validate_catalogs.jl       # Pre-flight data quality & integrity checks
└── Analysis/
    ├── 00_illustrative_mmwg_parser.jl    # CEII/NDA illustrative script (Do NOT run)
    ├── 00_logging.jl                     # Logging configuration helper
    ├── 01_build_mea_pras_system.jl       # Builds the base MEA PRAS SystemModel
    ├── 02_build_scenario_pras.jl         # Injects scenario additions/retirements 
    └── 03_run_analysis.jl                # Runs Monte Carlo RA analysis & generates HTML reports
```

## ⚠️ Data Restrictions & CEII Notice

**MMWG Transmission Data:** The raw Multiregional Modeling Working Group (MMWG) load flow cases used to define grid topology fall under Critical Energy Infrastructure Information (CEII) and strict NDAs. 
*   **Do not publish or commit raw MMWG Parquet files.**
*   The script `Analysis/00_illustrative_mmwg_parser.jl` is provided for methodological transparency only. You are not expected to run it. 
*   The analysis scripts rely on a pre-processed, sanitized summary CSV (`MD_WV_VA_PA_InterState_Lines.csv`) which aggregates state-to-state transfer limits and strips all sensitive node-level impedances and bus IDs.

## 🛠️ Environment & Setup

This project uses specific customized branches of the `PRAS` ecosystem. 

**1. Initialize the Environment**
Ensure you have Julia installed. Navigate to the project root and instantiate the exact environment using the bundled `Project.toml` and `Manifest.toml`:
```bash
julia --project=. -e 'using Pkg; Pkg.instantiate()'
```
*(Note: Because this relies on custom Git trees, the `Manifest.toml` will automatically pull the correct commits from GitHub).*

**2. Required API Keys & Manual Data**
*   **EIA API Key:** You must have an EIA API v2 key. Export it to your environment before running the ETL scripts:
    ```bash
    export EIA_API_KEY="your_api_key_here"
    ```
*   **PJM DataMiner:** Place the required manual PJM DataMiner CSV downloads (Preliminary Load, Metered Load, Solar/Wind Generation, and EFORd) into the designated `Data/raw/pjm/` directory as specified in the script headers.

## 🚀 Execution Guide

Run the pipeline in the following sequence from the root directory:

### Phase 1: ETL & Data Validation
Compile the raw inputs into structured, self-documenting DuckDB files.

```bash
# 1. Build the EIA Generator, Storage, and VRE catalogs
julia --project=. ETL/scripts/01_build_eia860_catalog.jl

# 2. Build the PJM Load and Outage (EFORd) catalogs
julia --project=. ETL/scripts/02_build_pjm_catalog.jl

# 3. Validate data integrity (8760 hours, positive capacities, etc.)
julia --project=. ETL/scripts/03_validate_catalogs.jl
```

### Phase 2: PRAS System Generation & Analysis
Assemble the probabilistic models and run the simulations.

```bash
# 4. Construct the Base SystemModel (.pras) from the DuckDB catalogs
julia --project=. Analysis/01_build_mea_pras_system.jl

# 5. Inject manual capacity additions/retirements to generate scenario models
julia --project=. Analysis/02_build_scenario_pras.jl

# 6. Execute Sequential Monte Carlo and generate HTML reports
julia --project=. Analysis/03_run_analysis.jl
```

Outputs will be saved in the `Data/PRAS_Systems/` and `Data/Reports/` directories.