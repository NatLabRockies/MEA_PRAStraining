"""
    02_build_pjm_catalog.jl

Purpose:
    Builds a self-contained, publishable DuckDB catalog (`pjm_catalog.duckdb`) containing
    PJM preliminary/metered hourly load, state-allocated load estimates (MD, PA, VA, WV),
    monthly Equivalent Forced Outage Rates on Demand (EFORd), and state-allocated solar/wind
    generation profiles.

Manual Input Prerequisites (Place in `data/raw/pjm/` before running):
    1. `hrl_load_prelim.csv`    <- https://dataminer2.pjm.com/feed/hrl_load_prelim
    2. `hrl_load_metered.csv`   <- https://dataminer2.pjm.com/feed/hrl_load_metered
    3. `mnt_efor_2022.csv`, `mnt_efor_2024.csv`, `mnt_efor_2025.csv`
                                <- https://dataminer2.pjm.com/feed/mnt_efor
    4. `solar_gen_2024.csv`, `solar_gen_2025.csv`
                                <- https://dataminer2.pjm.com/feed/solar_gen
    5. `wind_gen_2024.csv`, `wind_gen_2025.csv`
                                <- https://dataminer2.pjm.com/feed/wind_gen

Environment Variables:
    - `EIA_API_KEY`: Required for fetching EIA Form 861 monthly retail sales via EIA API v2.
      Register free at: https://www.eia.gov/opendata/register.php

Outputs:
    - `data/catalog/pjm_catalog.duckdb`      (Self-contained persistent DuckDB database)
    - `data/catalog/pjm_data_dictionary.md`  (Auto-generated schema & methodology reference)

How to Run:
    export EIA_API_KEY="your_key_here"
    julia --project=. scripts/02_build_pjm_catalog.jl
"""

using CSV
using DataFrames
using Dates
using Distributions
using DuckDB
using HTTP
using JSON3
using Random
using Statistics
using Tables

# ==============================================================================
# 1. Configuration & Preflight Checks
# ==============================================================================
const PROJECT_ROOT = normpath(@__DIR__, "..")
const RAW_PJM_DIR  = joinpath(PROJECT_ROOT, "data", "raw", "pjm")
const CATALOG_DIR  = joinpath(PROJECT_ROOT, "data", "catalog")

mkpath(RAW_PJM_DIR)
mkpath(CATALOG_DIR)

const PJM_DB_PATH      = joinpath(CATALOG_DIR, "pjm_catalog.duckdb")
const PJM_DICT_MD_PATH = joinpath(CATALOG_DIR, "pjm_data_dictionary.md")

const PJM_DATETIME_FMT = dateformat"mm/dd/yyyy II:MM:SS p"
const EFOR_DATE_FMT    = DateFormat("m/d/yyyy HH:MM:SS p")
const TARGET_STATES    = ["MD", "PA", "VA", "WV"]

const REQUIRED_CSV_FILES = [
    "hrl_load_prelim.csv",
    "hrl_load_metered.csv",
    "mnt_efor_2022.csv",
    "mnt_efor_2024.csv",
    "mnt_efor_2025.csv",
    "solar_gen_2024.csv",
    "solar_gen_2025.csv",
    "wind_gen_2024.csv",
    "wind_gen_2025.csv",
]

function verify_prerequisites()
    missing_files = filter(f -> !isfile(joinpath(RAW_PJM_DIR, f)), REQUIRED_CSV_FILES)
    if !isempty(missing_files)
        error("Missing required PJM DataMiner2 CSV files in `$RAW_PJM_DIR`:\n  - " *
              join(missing_files, "\n  - ") *
              "\nSee script header docstring for DataMiner2 feed URLs.")
    end
    if !haskey(ENV, "EIA_API_KEY") || isempty(strip(ENV["EIA_API_KEY"]))
        error("Environment variable `EIA_API_KEY` is not set. Export it before running.")
    end
end

"""
    write_df_to_duckdb!(db, df, table_name)

Registers an in-memory DataFrame and materializes it as a permanent DuckDB table.
"""
function write_df_to_duckdb!(db::DuckDB.DB, df::DataFrame, table_name::AbstractString)
    temp_view = "_tmp_" * table_name
    DuckDB.register_data_frame(db, df, temp_view)
    DuckDB.execute(db, "CREATE OR REPLACE TABLE $table_name AS SELECT * FROM $temp_view")
    DuckDB.execute(db, "DROP VIEW $temp_view")
end

# ==============================================================================
# 2. Domain Allocation Tables (Documented Modeling Assumptions)
# ==============================================================================
# Estimated fraction of statewide retail electricity sales served within the PJM footprint
const PJM_STATE_COVERAGE = Dict(
    "PA" => (mean=1.00, sd=0.00), "NJ" => (mean=1.00, sd=0.00),
    "MD" => (mean=1.00, sd=0.00), "DE" => (mean=1.00, sd=0.00),
    "DC" => (mean=1.00, sd=0.00), "WV" => (mean=1.00, sd=0.00),
    "OH" => (mean=0.95, sd=0.03), "VA" => (mean=0.90, sd=0.05),
    "IN" => (mean=0.60, sd=0.10), "KY" => (mean=0.25, sd=0.08),
    "IL" => (mean=0.15, sd=0.05), "MI" => (mean=0.08, sd=0.04),
    "NC" => (mean=0.05, sd=0.03), "TN" => (mean=0.02, sd=0.01),
)

# Deterministic PJM transmission-zone-to-state load allocation shares for MEA study states
const ZONAL_LOAD_ALLOCATIONS = Dict(
    "MD" => Dict("BC" => 1.00, "PEP" => 0.58, "DPL" => 0.65, "AP" => 0.18),
    "PA" => Dict("PE" => 1.00, "PL"  => 1.00, "ME"  => 1.00, "PN" => 1.00, "DUQ" => 1.00, "AP" => 0.35),
    "VA" => Dict("DOM" => 0.90, "AEP" => 0.30, "AP" => 0.02),
    "WV" => Dict("AP" => 0.45, "AEP" => 0.25),
)

# PJM reporting area -> state weights for Solar PV generation (each area sums to 1.0)
const SOLAR_AREA_WEIGHTS = DataFrame([
    ("MIDATL", "PA", 0.40), ("MIDATL", "NJ", 0.30), ("MIDATL", "MD", 0.20),
    ("MIDATL", "DE", 0.05), ("MIDATL", "DC", 0.05),
    ("SOUTH",  "VA", 0.80), ("SOUTH",  "NC", 0.20),
    ("WEST",   "IL", 0.45), ("WEST",   "OH", 0.35), ("WEST",   "IN", 0.20),
    ("RFC",    "OH", 0.40), ("RFC",    "PA", 0.30), ("RFC",    "WV", 0.15), ("RFC", "MI", 0.15),
    ("RTO",    "ALL_PJM", 1.0),
    ("OTHER",  "OUTSIDE", 1.0),
], [:area, :state, :weight])

# PJM reporting area -> state weights for Wind generation (each area sums to 1.0)
const WIND_AREA_WEIGHTS = DataFrame([
    ("MIDATL", "PA", 0.65), ("MIDATL", "MD", 0.20), ("MIDATL", "NJ", 0.15),
    ("SOUTH",  "VA", 0.90), ("SOUTH",  "NC", 0.10),
    ("WEST",   "IL", 0.55), ("WEST",   "IN", 0.35), ("WEST",   "OH", 0.10),
    ("RFC",    "MI", 0.35), ("RFC",    "PA", 0.30), ("RFC",    "WV", 0.20), ("RFC", "OH", 0.15),
    ("RTO",    "ALL_PJM", 1.0),
    ("OTHER",  "OUTSIDE", 1.0),
], [:area, :state, :weight])

# ==============================================================================
# 3. Pipeline Stages
# ==============================================================================
function ingest_prelim_load!(db::DuckDB.DB)
    println("[1/6] Ingesting PJM preliminary hourly load...")
    df = CSV.read(joinpath(RAW_PJM_DIR, "hrl_load_prelim.csv"), DataFrame)
    for col in (:datetime_beginning_utc, :datetime_beginning_ept, :datetime_ending_utc, :datetime_ending_ept)
        df[!, col] = DateTime.(df[!, col], PJM_DATETIME_FMT)
    end
    df.year = Dates.year.(df.datetime_beginning_ept)
    write_df_to_duckdb!(db, df, "load")
end

function ingest_eia861_state_sales!(db::DuckDB.DB; sample_uncertainty::Bool = false, seed::Int = 42)
    println("[2/6] Fetching EIA-861 monthly retail sales and computing PJM state proportions...")
    Random.seed!(seed)

    url = "https://api.eia.gov/v2/electricity/retail-sales/data/"
    params = Dict(
        "api_key" => ENV["EIA_API_KEY"],
        "frequency" => "monthly",
        "data[0]" => "sales",
        "facets[sectorid][]" => "ALL",
        "start" => "2025-01",
        "end" => "2025-12",
        "length" => "5000",
    )

    resp = HTTP.get(url, query=params)
    raw_df = DataFrame(JSON3.read(resp.body).response.data)
    filter!(row -> row.stateid in keys(PJM_STATE_COVERAGE), raw_df)

    raw_df.month  = Dates.lastdayofmonth.(Date.(raw_df.period, "yyyy-mm"))
    raw_df.period = DateTime.(raw_df.period, "yyyy-mm")
    raw_df.sales  = parse.(Float64, string.(raw_df.sales))

    coverage_df = DataFrame(
        stateid  = collect(keys(PJM_STATE_COVERAGE)),
        coverage = [
            let c = PJM_STATE_COVERAGE[s]
                (sample_uncertainty && c.sd > 0) ? clamp(rand(Normal(c.mean, c.sd)), 0.0, 1.0) : c.mean
            end for s in keys(PJM_STATE_COVERAGE)
        ]
    )
    write_df_to_duckdb!(db, coverage_df, "state_load_proportion")

    pjm_monthly = combine(
        groupby(transform(leftjoin(raw_df, coverage_df, on=:stateid),
            [:sales, :coverage] => ByRow(*) => :pjm_sales), :month),
        :pjm_sales => sum => :pjm_total_mwh
    )

    sales_df = leftjoin(raw_df, pjm_monthly, on=:month)
    sales_df.proportion = sales_df.sales ./ sales_df.pjm_total_mwh
    write_df_to_duckdb!(db, sales_df, "state_sales")
end

function ingest_metered_and_state_load!(db::DuckDB.DB)
    println("[3/6] Ingesting PJM metered load and computing deterministic state load profiles...")
    df = CSV.read(joinpath(RAW_PJM_DIR, "hrl_load_metered.csv"), DataFrame)
    df.datetime_beginning_utc = DateTime.(df.datetime_beginning_utc, PJM_DATETIME_FMT)
    df.datetime_beginning_ept = DateTime.(df.datetime_beginning_ept, PJM_DATETIME_FMT)
    df.year = Dates.year.(df.datetime_beginning_ept)
    write_df_to_duckdb!(db, df, "metered_load")

    # Group by UTC first to prevent Daylight Saving Time (EPT) duplicate/missing hour artifacts
    zonal_df = DuckDB.query(db, """
        SELECT
            datetime_beginning_utc,
            ANY_VALUE(datetime_beginning_ept) AS datetime_beginning_ept,
            SUM(CASE WHEN zone = 'BC'  THEN mw ELSE 0 END) AS BC,
            SUM(CASE WHEN zone = 'PEP' THEN mw ELSE 0 END) AS PEP,
            SUM(CASE WHEN zone = 'DPL' THEN mw ELSE 0 END) AS DPL,
            SUM(CASE WHEN zone = 'AP'  THEN mw ELSE 0 END) AS AP,
            SUM(CASE WHEN zone = 'PE'  THEN mw ELSE 0 END) AS PE,
            SUM(CASE WHEN zone = 'PL'  THEN mw ELSE 0 END) AS PL,
            SUM(CASE WHEN zone = 'ME'  THEN mw ELSE 0 END) AS ME,
            SUM(CASE WHEN zone = 'PN'  THEN mw ELSE 0 END) AS PN,
            SUM(CASE WHEN zone = 'DUQ' THEN mw ELSE 0 END) AS DUQ,
            SUM(CASE WHEN zone = 'DOM' THEN mw ELSE 0 END) AS DOM,
            SUM(CASE WHEN zone = 'AEP' THEN mw ELSE 0 END) AS AEP
        FROM metered_load
        WHERE year = 2025
          AND zone IN ('BC', 'PEP', 'DPL', 'AP', 'PE', 'PL', 'ME', 'PN', 'DUQ', 'DOM', 'AEP')
        GROUP BY datetime_beginning_utc
        ORDER BY datetime_beginning_utc ASC
    """) |> DataFrame

    export_df = DataFrame(
        datetime_beginning_utc = zonal_df.datetime_beginning_utc,
        datetime_beginning_ept = zonal_df.datetime_beginning_ept,
    )

    for state in TARGET_STATES
        state_mw = zeros(Float64, nrow(zonal_df))
        for (zone_key, share) in ZONAL_LOAD_ALLOCATIONS[state]
            state_mw .+= Float64.(zonal_df[!, zone_key]) .* share
        end
        export_df[!, Symbol(state * "_load")] = state_mw
        println("    -> $state 2025 Peak Estimated Load: $(round(maximum(state_mw), digits=1)) MW")
    end

    write_df_to_duckdb!(db, export_df, "state_metered_load")
end

function parse_capacity_bin(str::AbstractString)
    s = strip(str)
    s == "All" && return (min=0.0, max=9999.0)
    if occursin("-", s)
        parts = split(s, "-")
        return (min=parse(Float64, strip(parts[1])), max=parse(Float64, strip(parts[2])))
    end
    parts = split(s, " ")
    return (min=parse(Float64, strip(parts[1])), max=9999.0)
end

function ingest_forced_outage_rates!(db::DuckDB.DB)
    println("[4/6] Ingesting PJM monthly EFORd tables (2022, 2024, 2025)...")
    efor_25 = CSV.read(joinpath(RAW_PJM_DIR, "mnt_efor_2025.csv"), DataFrame)
    efor_24 = CSV.read(joinpath(RAW_PJM_DIR, "mnt_efor_2024.csv"), DataFrame)
    efor_22 = CSV.read(joinpath(RAW_PJM_DIR, "mnt_efor_2022.csv"), DataFrame)

    # Harmonize 2022 reporting where 'Oil' was reported separately from 'Other'
    for dt in unique(efor_22.eford_date_beginning)
        oil_idx   = findfirst((efor_22.eford_date_beginning .== dt) .& (efor_22.unit_type .== "Oil"))
        other_idx = findfirst((efor_22.eford_date_beginning .== dt) .& (efor_22.unit_type .== "Other"))
        if !isnothing(oil_idx) && !isnothing(other_idx)
            efor_22.eford[other_idx] = mean([efor_22.eford[oil_idx], efor_22.eford[other_idx]])
        end
    end
    filter!(row -> row.unit_type != "Oil", efor_22)

    combined = vcat(efor_25, efor_24, efor_22)
    # Exclude aggregate 'All' bin for Coal so capacity-bin-specific EFORd curves are used
    filter!(row -> !(row.unit_type == "Coal" && row.rating == "All"), combined)

    bins = parse_capacity_bin.(combined.rating)
    combined.minmw = getfield.(bins, :min)
    combined.maxmw = getfield.(bins, :max)
    combined.date  = DateTime.(combined.eford_date_beginning, EFOR_DATE_FMT)

    write_df_to_duckdb!(db, combined, "forced_outage_data")
end

function ingest_renewable_generation!(db::DuckDB.DB, kind::Symbol)
    label, prefix, mw_col, weights_df, out_table = if kind == :solar
        ("Solar PV", "solar_gen", :solar_generation_mw, SOLAR_AREA_WEIGHTS, "solar_generation_data")
    else
        ("Wind", "wind_gen", :wind_generation_mw, WIND_AREA_WEIGHTS, "wind_generation_data")
    end

    println("[$(kind == :solar ? "5/6" : "6/6")] Ingesting PJM $label generation and applying state splits...")
    df_25 = CSV.read(joinpath(RAW_PJM_DIR, "$(prefix)_2025.csv"), DataFrame)
    df_24 = CSV.read(joinpath(RAW_PJM_DIR, "$(prefix)_2024.csv"), DataFrame)
    df = vcat(df_25, df_24)

    df.datetime_beginning_utc = DateTime.(df.datetime_beginning_utc, PJM_DATETIME_FMT)
    df.datetime_beginning_ept = DateTime.(df.datetime_beginning_ept, PJM_DATETIME_FMT)
    df.area = strip.(uppercase.(df.area))

    allocated = leftjoin(df, weights_df, on=:area)
    allocated.state_generation_mw = allocated[!, mw_col] .* allocated.weight
    write_df_to_duckdb!(db, allocated, out_table)
end

# ==============================================================================
# 4. Catalog Metadata & Data Dictionary Generation
# ==============================================================================
function attach_pjm_metadata!(db::DuckDB.DB)
    println("Attaching SQL catalog comments and writing Markdown data dictionary...")

    table_comments = [
        ("load",                  "PJM preliminary hourly load by transmission zone (Source: PJM DataMiner2 hrl_load_prelim)."),
        ("state_load_proportion", "Assumed fraction of statewide retail load within the PJM footprint."),
        ("state_sales",           "EIA-861 monthly retail electricity sales (MWh) and PJM footprint share by state."),
        ("metered_load",          "PJM verified hourly metered load by transmission zone (Source: PJM DataMiner2 hrl_load_metered)."),
        ("state_metered_load",    "Deterministic 2025 hourly load estimates (MW) for MD, PA, VA, and WV derived from zonal allocation weights."),
        ("forced_outage_data",    "PJM monthly Equivalent Forced Outage Rate on Demand (EFORd) by unit type and MW capacity bin (2022, 2024, 2025)."),
        ("solar_generation_data", "PJM hourly metered solar PV generation allocated to states via area-to-state weights (2024–2025)."),
        ("wind_generation_data",  "PJM hourly metered wind generation allocated to states via area-to-state weights (2024–2025)."),
    ]
    for (tbl, desc) in table_comments
        DuckDB.execute(db, "COMMENT ON TABLE $tbl IS '$desc';")
    end

    tbl_meta = DuckDB.query(db, """
        SELECT table_name, comment FROM duckdb_tables()
        WHERE schema_name = 'main' ORDER BY table_name
    """) |> DataFrame

    col_meta = DuckDB.query(db, """
        SELECT table_name, column_name, data_type, is_nullable FROM duckdb_columns()
        WHERE schema_name = 'main' ORDER BY table_name, column_index
    """) |> DataFrame

    open(PJM_DICT_MD_PATH, "w") do io
        println(io, "# PJM & EIA-861 Data Catalog (`pjm_catalog.duckdb`)")
        println(io, "\nGenerated on $(Dates.today()) | Target Study States: `$(join(TARGET_STATES, ", "))`\n")
        for row in eachrow(tbl_meta)
            println(io, "## Table: `$(row.table_name)`")
            !ismissing(row.comment) && println(io, "\n> $(row.comment)\n")
            println(io, "| Column | Data Type | Nullable |")
            println(io, "|---|---|---|")
            sub = filter(r -> r.table_name == row.table_name, col_meta)
            for c in eachrow(sub)
                println(io, "| `$(c.column_name)` | `$(c.data_type)` | $(c.is_nullable) |")
            end
            println(io)
        end
    end
end

# ==============================================================================
# 5. Main Entrypoint
# ==============================================================================
function main()
    verify_prerequisites()
    isfile(PJM_DB_PATH) && rm(PJM_DB_PATH)

    db = DuckDB.DB(PJM_DB_PATH)
    try
        ingest_prelim_load!(db)
        ingest_eia861_state_sales!(db; sample_uncertainty=false)
        ingest_metered_and_state_load!(db)
        ingest_forced_outage_rates!(db)
        ingest_renewable_generation!(db, :solar)
        ingest_renewable_generation!(db, :wind)
        attach_pjm_metadata!(db)

        DuckDB.execute(db, "CHECKPOINT;")
        println("Build complete! Self-contained PJM catalog saved to: $PJM_DB_PATH")
    finally
        DuckDB.close(db)
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end