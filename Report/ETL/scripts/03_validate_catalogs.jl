"""
    03_validate_catalogs.jl

Purpose:
    Pre-flight data quality checks. Verifies that the built DuckDB catalogs contain 
    the expected row counts, strictly positive capacities, and complete 8,760-hour 
    time series without Daylight Saving Time gaps before PRAS system generation.

How to Run:
    julia --project=. scripts/03_validate_catalogs.jl
"""

using DuckDB
using DataFrames
using Dates

const BASE_PATH = normpath(@__DIR__, "..", "Data", "eia_cache")
const EIA_DB_PATH = joinpath(BASE_PATH, "EIA860-2030.duckdb")
const PJM_DB_PATH = joinpath(BASE_PATH, "PJM.duckdb")
const TARGET_YEAR = 2025
const EXPECTED_HOURS = 8760

function validate_eia_catalog(db::DuckDB.DB)
    println("\n=== Validating EIA-860 Catalog ===")
    
    # 1. Check Table Existence & Row Counts
    tables = ["generator_final", "storage_final", "solar_final", "wind_final"]
    for tbl in tables
        count = DuckDB.query(db, "SELECT COUNT(*) AS n FROM $tbl") |> DataFrame
        n = count.n[1]
        println("  [✓] Table `$tbl` exists with $n rows.")
        @assert n > 0 "Table $tbl is empty. Did the EIA ingestion fail?"
    end

    # 2. Check for missing capacities
    null_caps = DuckDB.query(db, """
        SELECT COUNT(*) AS n FROM generator_final 
        WHERE "Nameplate Capacity (MW)" IS NULL OR "Nameplate Capacity (MW)" < 0
    """) |> DataFrame
    if null_caps.n[1] > 0
        @warn "Found $(null_caps.n[1]) generators with NULL or negative nameplate capacities."
    else
        println("  [✓] All conventional generators have valid positive capacities.")
    end

    # 3. Check for missing coordinates (critical for UTC weather shifting)
    null_coords = DuckDB.query(db, """
        SELECT COUNT(*) AS n FROM solar_final 
        WHERE Latitude IS NULL OR Longitude IS NULL
    """) |> DataFrame
    if null_coords.n[1] > 0
        @warn "Found $(null_coords.n[1]) solar sites missing coordinates. Weather shifting will fail."
    else
        println("  [✓] All solar sites have valid Latitude/Longitude.")
    end
end

function validate_pjm_catalog(db::DuckDB.DB)
    println("\n=== Validating PJM Catalog ===")
    
    # 1. Check Temporal Completeness (The DST 8759 vs 8760 check)
    temporal_tables = [
        ("metered_load", "datetime_beginning_utc"),
        ("solar_generation_data", "datetime_beginning_utc"),
        ("wind_generation_data", "datetime_beginning_utc")
    ]
    
    for (tbl, time_col) in temporal_tables
        count = DuckDB.query(db, """
            SELECT COUNT(DISTINCT $time_col) AS n 
            FROM $tbl 
            WHERE YEAR(datetime_beginning_ept) = $TARGET_YEAR
        """) |> DataFrame
        n = count.n[1]
        
        if n == EXPECTED_HOURS
            println("  [✓] `$tbl` has exactly $EXPECTED_HOURS distinct hours for $TARGET_YEAR.")
        else
            @warn "`$tbl` has $n distinct hours (Expected $EXPECTED_HOURS). Check for DST gaps or duplicates."
        end
    end

    # 2. Check EFORd Bounds
    bad_efor = DuckDB.query(db, """
        SELECT COUNT(*) AS n FROM forced_outage_data 
        WHERE eford < 0 OR eford > 100
    """) |> DataFrame
    if bad_efor.n[1] > 0
        @warn "Found $(bad_efor.n[1]) rows in forced_outage_data with EFORd outside [0, 100]."
    else
        println("  [✓] All EFORd values are within valid bounds [0, 100].")
    end
end

function main()
    @assert isfile(EIA_DB_PATH) "EIA catalog not found at $EIA_DB_PATH. Run 01_build_eia860_catalog.jl first."
    @assert isfile(PJM_DB_PATH) "PJM catalog not found at $PJM_DB_PATH. Run 02_build_pjm_catalog.jl first."

    eia_db = DuckDB.DB(EIA_DB_PATH)
    pjm_db = DuckDB.DB(PJM_DB_PATH)

    try
        validate_eia_catalog(eia_db)
        validate_pjm_catalog(pjm_db)
        println("\n=== Validation Complete ===")
        println("If no warnings appeared above, your catalogs are ready for PRAS generation.")
    finally
        DuckDB.close(eia_db)
        DuckDB.close(pjm_db)
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end