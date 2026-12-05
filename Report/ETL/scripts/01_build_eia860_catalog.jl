"""
    01_build_eia860_catalog.jl

Purpose:
    Ingests EIA Form 860 (Annual) and Form 860M (Monthly) generator, storage, solar,
    and wind datasets, harmonizes column types, filters active and planned units through
    a target horizon year (default: 2030), and writes a self-documenting DuckDB catalog.

Data Sources (Auto-Downloaded):
    - EIA-860 Annual (Early Release): https://www.eia.gov/electricity/data/eia860/
    - EIA-860M Monthly: https://www.eia.gov/electricity/data/eia860m/

Outputs:
    - `data/catalog/eia860_2030_catalog.duckdb` (Persistent DuckDB catalog with embedded metadata)
    - `data/catalog/eia860_data_dictionary.md`  (Auto-generated schema reference)
    - `data/catalog/EIA860-2025-April2026-Integrated-List-2030.xlsx` (Optional workbook export)

How to Run:
    julia --project=. scripts/01_build_eia860_catalog.jl
"""

using HTTP
using ZipFile
using DataFrames
using DuckDB
using XLSX
using Parquet2
using Dates

# ==============================================================================
# 1. Configuration & Paths
# ==============================================================================
const PROJECT_ROOT = normpath(@__DIR__, "..")
const CACHE_DIR    = joinpath(PROJECT_ROOT, "data", "cache", "eia")
const STAGING_DIR  = joinpath(CACHE_DIR, "parquet_staging")
const CATALOG_DIR  = joinpath(PROJECT_ROOT, "data", "catalog")

mkpath(CACHE_DIR)
mkpath(STAGING_DIR)
mkpath(CATALOG_DIR)

const DB_PATH        = joinpath(CATALOG_DIR, "eia860_2030_catalog.duckdb")
const DICT_MD_PATH   = joinpath(CATALOG_DIR, "eia860_data_dictionary.md")
const EXCEL_OUT_PATH = joinpath(CATALOG_DIR, "EIA860-2025-April2026-Integrated-List-2030.xlsx")

const EIA_ANNUAL_URL = "https://www.eia.gov/electricity/data/eia860/xls/eia8602025ER.zip"
const EIA_MONTHLY_URL = "https://www.eia.gov/electricity/data/eia860m/xls/april_generator2026.xlsx"
const MAX_PLANNED_YEAR = 2030

# Active EIA status codes retained for resource adequacy modeling:
# OP = Operating, SB = Standby/Backup, OA = Out of service (expected return),
# U = Under construction (<= 50% complete), TS = Construction complete (not yet in commercial operation),
# V = Under construction (> 50% complete)
const ACTIVE_STATUS_PREFIXES = ("(OP", "(SB", "(OA", "(U", "(TS", "(V")

# ==============================================================================
# 2. Schema Type Harmonization Lists
# ==============================================================================
const MONTHLY_NUMERIC_COLS = [
    "Nameplate Capacity (MW)", "Net Summer Capacity (MW)", "Net Winter Capacity (MW)",
    "Planned Retirement Year", "Planned Retirement Month", "Nameplate Energy Capacity (MWh)",
    "DC Net Capacity (MW)", "Planned Derate Year", "Planned Derate Month",
    "Planned Derate of Summer Capacity (MW)", "Planned Uprate Year", "Planned Uprate Month",
    "Planned Uprate of Summer Capacity (MW)", "Planned Repower Year", "Planned Repower Month",
    "Other Modification Year", "Other Modification Month", "Latitude", "Longitude"
]

const MONTHLY_STRING_COLS = String[]

const ANNUAL_NUMERIC_COLS = [
    "Latitude", "Longitude", "Primary Purpose (NAICS Code)", "Sector",
    "Transmission or Distribution System Owner ID", "Grid Voltage (kV)",
    "Grid Voltage 2 (kV)", "Grid Voltage 3 (kV)", "Plant Code",
    "Nameplate Capacity (MW)", "Nameplate Power Factor", "Summer Capacity (MW)",
    "Winter Capacity (MW)", "Minimum Load (MW)", "Month Uprate or Derate Completed",
    "Year Uprate or Derate Completed", "Operating Month", "Operating Year",
    "Planned Retirement Month", "Planned Retirement Year",
    "Planned Net Summer Capacity Uprate (MW)", "Planned Net Winter Capacity Uprate (MW)",
    "Planned Net Summer Capacity Derate (MW)", "Planned Net Winter Capacity Derate (MW)",
    "Planned Uprate Month", "Planned Uprate Year", "Planned Derate Month",
    "Planned Derate Year", "Number of Turbines", "Design Wind Speed (mph)",
    "Turbine Hub Height (Feet)", "Wind Quality Class", "Azimuth Angle", "Tilt Angle",
    "DC Net Capacity (MW)", "Net Metering DC Capacity (MW)",
    "Virtual Net Metering DC Capacity (MW)", "Nameplate Energy Capacity (MWh)",
    "Maximum Charge Rate (MW)", "Maximum Discharge Rate (MW)",
    "Nameplate Reactive Power Rating", "Direct Support Plant ID 1",
    "Direct Support Gen ID 1", "Direct Support Plant ID 2", "Direct Support Gen ID 2",
    "Direct Support Plant ID 3", "Direct Support Gen ID 3",
    "Net Summer Capacity with Natural Gas (MW)", "Net Winter Capacity with Natural Gas (MW)",
    "Net Summer Capacity with Oil (MW)", "Net Winter Capacity with Oil (MW)",
    "Zip", "RTO/ISO LMP Node Designation",
    "RTO/ISO Location Designation for Reporting Wholesale Sales Data to FERC",
    "Turbines or Hydrokinetic Buoys", "Planned Repower Month", "Planned Repower Year",
    "Other Modifications Month", "Other Modifications Year",
    "Planned New Nameplate Capacity (MW)", "Utility ID"
]

const ANNUAL_STRING_COLS = [
    "Street Address", "Name of Water Source", "FERC Cogeneration Docket Number",
    "FERC Small Power Producer Docket Number",
    "FERC Exempt Wholesale Generator Docket Number", "Unit Code",
    "Predominant Turbine Model Number"
]

# ==============================================================================
# 3. Helper Functions
# ==============================================================================
function smart_parse_numeric(x)
    if ismissing(x) || x === nothing || x == "" || x == " "
        return missing
    elseif x isa Number
        return x
    end
    s = strip(string(x))
    i = tryparse(Int64, s)
    isnothing(i) || return i
    f = tryparse(Float64, s)
    isnothing(f) || return f
    return missing
end

function smart_parse_string(x)
    if ismissing(x) || x === nothing || x == "" || x == " "
        return missing
    elseif !(x isa String)
        return string(x)
    else
        return x
    end
end

"""
    excel_sheet_to_duckdb!(db, file_path, sheet_name, view_name; kwargs...)

Reads an EIA Excel worksheet, enforces consistent numeric/string column types so
Parquet and DuckDB schemas do not fail on mixed cells (e.g., `"."` or `"NM"`),
writes an intermediate Parquet file, and registers a temporary DuckDB view.
"""
function excel_sheet_to_duckdb!(
    db::DuckDB.DB,
    file_path::AbstractString,
    sheet_name::AbstractString,
    view_name::AbstractString;
    head_row::Int = 1,
    footer_skip::Int = 0,
    numeric_targets::Vector{String} = MONTHLY_NUMERIC_COLS,
    string_targets::Vector{String} = ANNUAL_STRING_COLS
)
    df = DataFrame(XLSX.readtable(file_path, sheet_name, infer_eltypes=true, first_row=head_row + 1))
    footer_skip > 0 && (df = df[1:end-footer_skip, :])

    for col in numeric_targets
        hasproperty(df, col) && (df[!, col] = identity.(smart_parse_numeric.(df[!, col])))
    end
    for col in string_targets
        hasproperty(df, col) && (df[!, col] = identity.(smart_parse_string.(df[!, col])))
    end

    df = identity.(df)
    any_cols = filter(r -> r.eltype == Any, describe(df))
    if nrow(any_cols) > 0
        @warn "Columns still typed as `Any` in $view_name: $(any_cols.variable)"
    end

    parquet_path = joinpath(STAGING_DIR, "$view_name.parquet")
    Parquet2.writefile(parquet_path, df)
    DuckDB.execute(db, "CREATE OR REPLACE TEMP VIEW $view_name AS SELECT * FROM read_parquet('$parquet_path')")
end

function status_filter_sql(alias::AbstractString)
    likes = join(["$alias.Status LIKE '$p%'" for p in ACTIVE_STATUS_PREFIXES], " OR ")
    return "($alias.Status IS NULL OR ($likes))"
end

# ==============================================================================
# 4. Ingestion & Transformation Pipeline
# ==============================================================================
function download_and_stage_eia!(db::DuckDB.DB)
    println("[1/5] Downloading and staging EIA-860M & EIA-860 files...")
    monthly_path = joinpath(CACHE_DIR, basename(EIA_MONTHLY_URL))
    !isfile(monthly_path) && HTTP.download(EIA_MONTHLY_URL, monthly_path)

    for (sheet, view) in [
        ("Operating",             "Monthly_Generator_Operating"),
        ("Planned",               "Monthly_Generator_Planned"),
        ("Retired",               "Monthly_Generator_Retired"),
        ("Canceled or Postponed", "Monthly_Generator_Canceled"),
    ]
        excel_sheet_to_duckdb!(db, monthly_path, sheet, view; head_row=2, string_targets=MONTHLY_STRING_COLS)
    end

    annual_zip_path = joinpath(CACHE_DIR, basename(EIA_ANNUAL_URL))
    !isfile(annual_zip_path) && HTTP.download(EIA_ANNUAL_URL, annual_zip_path)

    zarchive = ZipFile.Reader(annual_zip_path)
    try
        for f in zarchive.files
            first(f.name) in ('2', '3') || continue
            local_path = joinpath(CACHE_DIR, f.name)
            !isfile(local_path) && write(local_path, read(f))

            parts = split(f.name, "_")
            is_plant = first(f.name) == '2'
            sheet = is_plant ? "Plant" : "Operable"
            view_name = if is_plant
                "Annual_$(parts[4])_Operating"
            elseif length(parts) > 6
                "Annual_$(parts[3])_$(parts[4])_Operating"
            else
                "Annual_$(parts[3])_Operating"
            end
            footer_skip = occursin(r"Generator|Storage", f.name) ? 1 : 0
            excel_sheet_to_duckdb!(db, local_path, sheet, view_name;
                head_row=2, numeric_targets=ANNUAL_NUMERIC_COLS, footer_skip=footer_skip)
        end
    finally
        close(zarchive)
    end
end

function build_generators_table!(db::DuckDB.DB)
    println("[2/5] Building `generator_final` (Thermal, Hydro, Nuclear, Geothermal, Biomass)...")
    DuckDB.execute(db, """
    CREATE OR REPLACE TABLE generator_final AS
    SELECT
        w.*,
        a."Prime Mover", a."Ownership", a."Duct Burners",
        a."Can Bypass Heat Recovery Steam Generator?", a."RTO/ISO LMP Node Designation",
        a."RTO/ISO Location Designation for Reporting Wholesale Sales Data to FERC",
        a."Nameplate Power Factor", a."Minimum Load (MW)",
        a."Synchronized to Transmission Grid", a."Associated with Combined Heat and Power System",
        a."Energy Source 1", a."Energy Source 2", a."Startup Source 1", a."Startup Source 2",
        a."Time from Cold Shutdown to Full Load",
        a."Planned Net Summer Capacity Uprate (MW)", a."Planned Net Winter Capacity Uprate (MW)",
        a."Planned Net Summer Capacity Derate (MW)", a."Planned Net Winter Capacity Derate (MW)",
        a."Planned New Prime Mover", a."Planned Energy Source 1",
        a."Planned New Nameplate Capacity (MW)", a."Multiple Fuels?",
        a."Cofire Fuels?", a."Switch Between Oil and Natural Gas?"
    FROM (
        SELECT * FROM Monthly_Generator_Operating
        WHERE "Prime Mover Code" NOT IN ('BA', 'PV', 'CP', 'WT', 'WS', 'FW')
        UNION ALL BY NAME
        SELECT *, "Planned Operation Month" AS "Operating Month", "Planned Operation Year" AS "Operating Year"
        FROM Monthly_Generator_Planned
        WHERE "Prime Mover Code" NOT IN ('BA', 'PV', 'CP', 'WT', 'WS', 'FW')
          AND "Planned Operation Year" <= $MAX_PLANNED_YEAR
    ) w
    LEFT JOIN Annual_Generator_Operating a
        ON w."Plant ID" = a."Plant Code" AND w."Generator ID" = a."Generator ID"
    WHERE $(status_filter_sql("w"))
      AND NOT EXISTS (
          SELECT 1 FROM Monthly_Generator_Retired r
          WHERE r."Plant ID" = w."Plant ID" AND r."Generator ID" = w."Generator ID"
      )
    """)
end

function build_storages_table!(db::DuckDB.DB)
    println("[3/5] Building `storage_final` (Battery BA, Compressed Air CP, Flywheel FW)...")
    DuckDB.execute(db, """
    CREATE OR REPLACE TABLE storage_final AS
    SELECT
        w.*,
        a."Prime Mover", a."Nameplate Energy Capacity (MWh)",
        a."Maximum Charge Rate (MW)", a."Maximum Discharge Rate (MW)",
        a."Storage Technology 1", a."Storage Technology 2",
        a."Nameplate Reactive Power Rating", a."Arbitrage", a."Frequency Regulation",
        a."Load Following", a."Ramping / Spinning Reserve",
        a."Co-Located Renewable Firming", a."Transmission and Distribution Deferral",
        a."System Peak Shaving", a."Load Management",
        a."Voltage or Reactive Power Support", a."Backup Power",
        a."Excess Wind and Solar Generation", a."AC Coupled", a."DC Coupled",
        a."DC Tightly Coupled", a."Independent", a."Support T&D Asset"
    FROM (
        SELECT * FROM Monthly_Generator_Operating
        WHERE "Prime Mover Code" IN ('BA', 'CP', 'FW')
        UNION ALL BY NAME
        SELECT *, "Planned Operation Month" AS "Operating Month", "Planned Operation Year" AS "Operating Year"
        FROM Monthly_Generator_Planned
        WHERE "Prime Mover Code" IN ('BA', 'CP', 'FW')
          AND "Planned Operation Year" <= $MAX_PLANNED_YEAR
    ) w
    LEFT JOIN Annual_Energy_Storage_Operating a
        ON w."Plant ID" = a."Plant Code" AND w."Generator ID" = a."Generator ID"
    WHERE $(status_filter_sql("w"))
      AND NOT EXISTS (
          SELECT 1 FROM Monthly_Generator_Retired r
          WHERE r."Plant ID" = w."Plant ID" AND r."Generator ID" = w."Generator ID"
      )
    """)
end

function build_solar_table!(db::DuckDB.DB)
    println("[4/5] Building `solar_final` (Solar PV with tracking & tilt metadata)...")
    DuckDB.execute(db, """
    CREATE OR REPLACE TABLE solar_final AS
    WITH solar_base AS (
        SELECT * FROM Monthly_Generator_Operating WHERE "Prime Mover Code" = 'PV'
        UNION ALL BY NAME
        SELECT *, "Planned Operation Month" AS "Operating Month", "Planned Operation Year" AS "Operating Year"
        FROM Monthly_Generator_Planned
        WHERE "Prime Mover Code" = 'PV' AND "Planned Operation Year" <= $MAX_PLANNED_YEAR
    )
    SELECT
        s.*,
        CASE WHEN a."Single-Axis Tracking?" = 'Y' THEN 'Single-Axis Tracking'
             WHEN a."Dual-Axis Tracking?" = 'Y' THEN 'Dual-Axis Tracking'
             ELSE NULL END AS Tracking,
        CASE WHEN a."Fixed Tilt?" = 'Y' THEN 'Fixed Tilt'
             WHEN a."East West Fixed Tilt?" = 'Y' THEN 'East West Fixed Tilt'
             ELSE NULL END AS Tilt,
        CASE WHEN a."Crystalline Silicon?" = 'Y' THEN 'Crystalline Silicon'
             WHEN a."Thin-Film (CdTe)?" = 'Y' THEN 'Thin-Film (CdTe)'
             WHEN a."Thin-Film (A-Si)?" = 'Y' THEN 'Thin-Film (A-Si)'
             WHEN a."Thin-Film (CIGS)?" = 'Y' THEN 'Thin-Film (CIGS)'
             WHEN a."Thin-Film (Other)?" = 'Y' THEN 'Thin-Film (Other)'
             WHEN a."Other Materials?" = 'Y' THEN 'Other'
             ELSE NULL END AS "Module Technology",
        a."Azimuth Angle",
        a."Tilt Angle"
    FROM solar_base s
    LEFT JOIN Annual_Solar_Operating a
        ON s."Plant ID" = a."Plant Code" AND s."Generator ID" = a."Generator ID"
    WHERE $(status_filter_sql("s"))
      AND NOT EXISTS (
          SELECT 1 FROM Monthly_Generator_Retired r
          WHERE r."Plant ID" = s."Plant ID" AND r."Generator ID" = s."Generator ID"
      )
      AND NOT EXISTS (
          SELECT 1 FROM Monthly_Generator_Canceled c
          WHERE c."Plant ID" = s."Plant ID" AND c."Generator ID" = s."Generator ID"
      )
    """)
end

function build_wind_table!(db::DuckDB.DB)
    println("[5/5] Building `wind_final` (Onshore WT & Offshore WS wind turbines)...")
    DuckDB.execute(db, """
    CREATE OR REPLACE TABLE wind_final AS
    SELECT
        w.*,
        a."Number of Turbines",
        a."Predominant Turbine Manufacturer" AS "Turbine Manufacturer",
        a."Predominant Turbine Model Number" AS "Turbine Model Number",
        a."Design Wind Speed (mph)",
        a."Wind Quality Class",
        a."Turbine Hub Height (Feet)"
    FROM (
        SELECT * FROM Monthly_Generator_Operating WHERE "Prime Mover Code" IN ('WT', 'WS')
        UNION ALL BY NAME
        SELECT *, "Planned Operation Month" AS "Operating Month", "Planned Operation Year" AS "Operating Year"
        FROM Monthly_Generator_Planned
        WHERE "Prime Mover Code" IN ('WT', 'WS') AND "Planned Operation Year" <= $MAX_PLANNED_YEAR
    ) w
    LEFT JOIN Annual_Wind_Operating a
        ON w."Plant ID" = a."Plant Code" AND w."Generator ID" = a."Generator ID"
    WHERE $(status_filter_sql("w"))
      AND NOT EXISTS (
          SELECT 1 FROM Monthly_Generator_Retired r
          WHERE r."Plant ID" = w."Plant ID" AND r."Generator ID" = w."Generator ID"
      )
    """)
end

# ==============================================================================
# 5. Catalog Metadata & Data Dictionary Generation
# ==============================================================================
function attach_catalog_metadata!(db::DuckDB.DB)
    println("Attaching SQL catalog comments and generating Markdown data dictionary...")

    comments = [
        "COMMENT ON TABLE generator_final IS 'Operating and planned non-VRE/non-storage generators through $MAX_PLANNED_YEAR (Source: EIA-860 2025ER + EIA-860M April 2026).';",
        "COMMENT ON TABLE storage_final IS 'Operating and planned battery (BA), compressed air (CP), and flywheel (FW) storage units through $MAX_PLANNED_YEAR.';",
        "COMMENT ON TABLE solar_final IS 'Operating and planned utility-scale solar PV generators through $MAX_PLANNED_YEAR enriched with tracking, tilt, and module technology.';",
        "COMMENT ON TABLE wind_final IS 'Operating and planned onshore (WT) and offshore (WS) wind generators through $MAX_PLANNED_YEAR enriched with turbine specifications.';",
    ]
    for sql in comments
        DuckDB.execute(db, sql)
    end

    # Convenience summary view for data catalog users
    DuckDB.execute(db, """
    CREATE OR REPLACE VIEW vw_state_capacity_summary AS
    SELECT 'Generator' AS resource_class, "Plant State" AS state, COUNT(*) AS unit_count,
           SUM("Nameplate Capacity (MW)") AS nameplate_mw, SUM("Net Summer Capacity (MW)") AS summer_mw
    FROM generator_final GROUP BY ALL
    UNION ALL
    SELECT 'Storage', "Plant State", COUNT(*), SUM("Nameplate Capacity (MW)"), SUM("Net Summer Capacity (MW)")
    FROM storage_final GROUP BY ALL
    UNION ALL
    SELECT 'Solar PV', "Plant State", COUNT(*), SUM("Nameplate Capacity (MW)"), SUM("Net Summer Capacity (MW)")
    FROM solar_final GROUP BY ALL
    UNION ALL
    SELECT 'Wind', "Plant State", COUNT(*), SUM("Nameplate Capacity (MW)"), SUM("Net Summer Capacity (MW)")
    FROM wind_final GROUP BY ALL;
    """)

    # Auto-generate Markdown Data Dictionary from DuckDB system catalog
    tbl_meta = DuckDB.query(db, """
        SELECT table_name, table_type, comment
        FROM duckdb_tables()
        WHERE schema_name = 'main'
        ORDER BY table_name
    """) |> DataFrame

    col_meta = DuckDB.query(db, """
        SELECT table_name, column_name, data_type, is_nullable
        FROM duckdb_columns()
        WHERE schema_name = 'main'
        ORDER BY table_name, column_index
    """) |> DataFrame

    open(DICT_MD_PATH, "w") do io
        println(io, "# EIA-860 / 860M Integrated Data Catalog (`eia860_2030_catalog.duckdb`)")
        println(io, "\nGenerated on $(Dates.today()) | Horizon Year: `$MAX_PLANNED_YEAR`\n")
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
# 6. Main Entrypoint
# ==============================================================================
function main()
    isfile(DB_PATH) && rm(DB_PATH)
    db = DuckDB.DB(DB_PATH)
    try
        download_and_stage_eia!(db)
        build_generators_table!(db)
        build_storages_table!(db)
        build_solar_table!(db)
        build_wind_table!(db)
        attach_catalog_metadata!(db)

        XLSX.writetable(EXCEL_OUT_PATH,
            "Generators" => (DuckDB.query(db, "SELECT * FROM generator_final") |> DataFrame),
            "Storages"   => (DuckDB.query(db, "SELECT * FROM storage_final") |> DataFrame),
            "Solar PV"   => (DuckDB.query(db, "SELECT * FROM solar_final") |> DataFrame),
            "Wind"       => (DuckDB.query(db, "SELECT * FROM wind_final") |> DataFrame)
        )

        DuckDB.execute(db, "CHECKPOINT;")
        println("Build complete! Catalog saved to: $DB_PATH")
    finally
        DuckDB.close(db)
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end