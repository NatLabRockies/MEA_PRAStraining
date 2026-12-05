"""
    04_build_scenario_pras.jl

Purpose:
    Generates scenario-specific PRAS SystemModels by injecting manually compiled 
    CSV additions (937Gen, Generation) and Retirements into the base DuckDB data 
    BEFORE assembling the PRAS matrices. This avoids brittle matrix index mutations.

How to Run:
    julia --project=. scripts/04_build_scenario_pras.jl
"""

using CSV
using DataFrames
using Dates
using DuckDB
using OrderedCollections
using PRAS
using TimeZones
import Logging

include("00_logging.jl")
include("01_build_mea_pras_system.jl") # Inherits base parameters, math helpers, and un-mutated component builders

const SCENARIO_DIR = normpath(@__DIR__, "..", "Data", "Scenario_Inputs_Jun2026")
const SCENARIOS = ["CoreScen1", "CoreScen2"]

# ==============================================================================
# 1. Scenario-Specific Helpers
# ==============================================================================
function clean_ascii(s::AbstractString)
    s = replace(s, r"[–—]" => "-")
    s = replace(s, r"[“”]" => "\"")
    return replace(s, r"[‘’]" => "'")
end

function get_scenario_pv_ts(con::DuckDB.DB, county::String, weather_model::String, weather_year::Int)
    cleaned_county = replace(uppercase(string(county)), "'" => "")
    path = normpath(@__DIR__, "..", "Data", "GCM_PV_Wind_Profiles", "cf_out", "cf_upv_$(weather_model)_w$(weather_year)_MD_County_Mean.parquet")
    data = DuckDB.query(con, "SELECT county_mean FROM '$path' WHERE county = '$(cleaned_county)'") |> DataFrame
    return nrow(data) == 0 ? zeros(Float64, N_HOURS) : circshift(data.county_mean, -5) # Hardcoded -5 shift per original script
end

function get_scenario_wind_ts(con::DuckDB.DB, county::String, weather_model::String, weather_year::Int)
    weather_model = weather_model == "hrrr" ? "wtk" : weather_model
    cleaned_county = replace(uppercase(string(county)), "'" => "")
    path = normpath(@__DIR__, "..", "Data", "GCM_PV_Wind_Profiles", "cf_out", "cf_wind-ons_$(weather_model)_w$(weather_year)_MD_County_Mean.parquet")
    data = DuckDB.query(con, "SELECT county_mean FROM '$path' WHERE county = '$(cleaned_county)'") |> DataFrame
    return nrow(data) == 0 ? zeros(Float64, N_HOURS) : circshift(data.county_mean, -5)
end

# ==============================================================================
# 2. Scenario Component Builders (Overrides Base Builders)
# ==============================================================================
function build_scenario_generators!(eia_db::DuckDB.DB, pjm_db::DuckDB.DB, scen_name::String)
    @info "Building Scenario Generators for $scen_name..."
    
    # 1. Load Base Data
    base_gen = DuckDB.query(eia_db, """
        SELECT "Plant ID"::VARCHAR AS Plant_ID, "Generator ID"::VARCHAR AS Gen_ID, 
               "Plant State" AS State, "Energy Source Code" AS ES_Code, 
               "Prime Mover Code" AS PM_Code, "Nameplate Capacity (MW)" AS Capacity,
               Latitude, Longitude 
        FROM generator_final 
        WHERE "Plant State" IN $TARGET_STATES_SQL AND "Operating Year" <= $EIA_YEAR 
          AND "Prime Mover Code" NOT IN ('PS', 'FW')
    """) |> DataFrame

    base_pv = DuckDB.query(eia_db, """
        SELECT "Plant ID"::VARCHAR AS Plant_ID, "Generator ID"::VARCHAR AS Gen_ID, 
               "Plant State" AS State, "Energy Source Code" AS ES_Code, 
               "Prime Mover Code" AS PM_Code, "Nameplate Capacity (MW)" AS Capacity,
               Latitude, Longitude 
        FROM solar_final WHERE "Plant State" IN $TARGET_STATES_SQL AND "Operating Year" <= $EIA_YEAR
    """) |> DataFrame

    base_wind = DuckDB.query(eia_db, """
        SELECT "Plant ID"::VARCHAR AS Plant_ID, "Generator ID"::VARCHAR AS Gen_ID, 
               "Plant State" AS State, "Energy Source Code" AS ES_Code, 
               "Prime Mover Code" AS PM_Code, "Nameplate Capacity (MW)" AS Capacity,
               Latitude, Longitude 
        FROM wind_final WHERE "Plant State" IN $TARGET_STATES_SQL AND "Operating Year" <= $EIA_YEAR
    """) |> DataFrame

    base_df = vcat(base_gen, base_pv, base_wind, cols=:union)
    base_df[!, "County"] .= "None" # Default for base units

    # 2. Apply Retirements (Filter them out before building arrays)
    ret_df = CSV.read(joinpath(SCENARIO_DIR, "$(scen_name)_Retirements.csv"), DataFrame)
    retired_ids = string.(ret_df.EIA_Identifier)
    filter!(r -> r.Plant_ID ∉ retired_ids, base_df)

    # 3. Process Additions
    gen937 = CSV.read(joinpath(SCENARIO_DIR, "$(scen_name)_937Gen.csv"), DataFrame)
    gen_add = CSV.read(joinpath(SCENARIO_DIR, "$(scen_name)_Generation.csv"), DataFrame)
    
    gen937[!, "County"] .= "None"
    scen_gens = vcat(
        filter(r -> r.PRAS_Type == "Generator", gen937),
        filter(r -> r.PRAS_Type == "Generator" && r["Source Category"] ∉ ("EIA 860M Planned - Feb 2026", "Offshore wind targets"), gen_add),
        cols=:union
    )

    mapped_additions = DataFrame(
        Plant_ID = "SCEN_" .* clean_ascii.(coalesce.(scen_gens[!, "Project / Plant Name"], scen_gens[!, "Internal Category / Status"])),
        Gen_ID = string.(1:nrow(scen_gens)),
        State = fill("MD", nrow(scen_gens)), # Forcing MD per original script scenario logic
        ES_Code = scen_gens[!, "Fuel / Technology Type"],
        PM_Code = scen_gens[!, "PJM_UnitType"],
        Capacity = scen_gens[!, "Modeled Capacity (MW)"],
        Latitude = fill(missing, nrow(scen_gens)),
        Longitude = fill(missing, nrow(scen_gens)),
        County = scen_gens[!, "County"]
    )

    # 4. Combine into Final DataFrame and Sort by Region
    final_df = vcat(base_df, mapped_additions, cols=:union)
    for_df = DuckDB.query(pjm_db, "SELECT * FROM forced_outage_data WHERE YEAR(date) = $FOR_YEAR ORDER BY date ASC") |> DataFrame
    
    gens = OrderedDict{String, DataFrame}()
    start_id = zeros(Int, length(TARGET_STATES))
    region_gen_idxs = Array{UnitRange{Int64}, 1}(undef, length(TARGET_STATES))
    
    total_gens = 0
    for (idx, state) in enumerate(TARGET_STATES)
        state_gens = filter(r -> r.State == state, final_df)
        gens[state] = state_gens
        n_state_gens = nrow(state_gens)
        
        idx == 1 ? (start_id[idx] = 1) : (start_id[idx] = start_id[idx-1] + nrow(gens[TARGET_STATES[idx-1]]))
        region_gen_idxs[idx] = range(start_id[idx], length=n_state_gens)
        total_gens += n_state_gens
    end

    all_rows = reduce(vcat, values(gens))
    
    gen_names = string.(all_rows[!, "Plant_ID"]) .* "_" .* string.(all_rows[!, "Gen_ID"])
    gen_cats = string.(all_rows[!, "ES_Code"]) .* "_" .* string.(all_rows[!, "PM_Code"])
    
    cap_arr = Matrix{Int64}(undef, total_gens, N_HOURS)
    λ_arr = zeros(Float64, total_gens, N_HOURS)
    μ_arr = ones(Float64, total_gens, N_HOURS)

    weather_yr = FOR_YEAR == 2025 ? EIA_YEAR : FOR_YEAR
    weather_mod = FOR_YEAR == 2022 ? "hrrr" : WEATHER_DATA_SOURCE

    for (i, row) in enumerate(eachrow(all_rows))
        es = row.ES_Code
        pm = row.PM_Code
        np = Float64(row.Capacity)
        county = row.County
        is_scenario = startswith(row.Plant_ID, "SCEN_")

        if is_scenario && (occursin("Solar", es) || occursin("Wind", es))
            if ismissing(county) || county == "Unknown" || np == 0.0
                cap_arr[i, :] .= 0
            else
                cf_ts = occursin("Solar", es) ? get_scenario_pv_ts(eia_db, county, weather_mod, weather_yr) : get_scenario_wind_ts(eia_db, county, weather_mod, weather_yr)
                cap_arr[i, :] = round.(Int, np .* cf_ts)
            end
        elseif es == "SUN" && !is_scenario
            # Base PV logic
            ts = DuckDB.query(eia_db, "SELECT value FROM '$(normpath(@__DIR__, "..", "Data", "GCM_PV_Wind_Profiles", "cf_out", "cf_upv_$(weather_mod)_w$(weather_yr).parquet"))' WHERE plant_id = '$(row.Plant_ID)'") |> DataFrame
            cap_arr[i, :] = nrow(ts) == 0 ? zeros(Int, N_HOURS) : round.(Int, circshift(ts.value, get_utc_offset(row.Latitude, row.Longitude)) .* np)
        elseif es == "WND" && !is_scenario
            # Base Wind logic
            src = weather_mod == "hrrr" ? "wtk" : weather_mod
            ts = DuckDB.query(eia_db, "SELECT value FROM '$(normpath(@__DIR__, "..", "Data", "GCM_PV_Wind_Profiles", "cf_out", "cf_wind-ons_$(src)_w$(weather_yr).parquet"))' WHERE plant_id = '$(row.Plant_ID)'") |> DataFrame
            cap_arr[i, :] = nrow(ts) == 0 ? zeros(Int, N_HOURS) : round.(Int, circshift(ts.value, get_utc_offset(row.Latitude, row.Longitude)) .* np)
        else
            # Thermal / Hydro Logic
            cap_arr[i, :] .= es == "WAT" ? round(Int, 0.7 * np) : round(Int, np)
            pjm_cat = is_scenario ? pm : pjm_category(es, pm)
            
            if !ismissing(pjm_cat)
                λ, μ = process_for_data(for_df, pjm_cat, np)
                λ_arr[i, :] = λ
                μ_arr[i, :] = μ
            end
        end
    end

    validate_pras_component("Scenario Generators ($scen_name)", cap_arr, λ_arr, μ_arr)
    return PRAS.Generators{N_HOURS, 1, PRAS.Hour, PRAS.MW}(gen_names, gen_cats, cap_arr, λ_arr, μ_arr), region_gen_idxs
end

function build_scenario_storages!(eia_db::DuckDB.DB, scen_name::String)
    @info "Building Scenario BESS Storages for $scen_name..."
    
    base_df = DuckDB.query(eia_db, """
        SELECT "Plant ID"::VARCHAR AS Plant_ID, "Generator ID"::VARCHAR AS Gen_ID, 
               "Plant State" AS State, "Storage Technology 1" AS Tech_1, "Technology" AS Tech_2,
               "Maximum Charge Rate (MW)" AS Charge_MW, "Maximum Discharge Rate (MW)" AS Discharge_MW,
               "Nameplate Energy Capacity (MWh)" AS Energy_MWh
        FROM storage_final 
        WHERE "Plant State" IN $TARGET_STATES_SQL AND "Operating Year" <= $EIA_YEAR AND "Prime Mover Code" != 'FW'
    """) |> DataFrame
    
    gen937 = CSV.read(joinpath(SCENARIO_DIR, "$(scen_name)_937Gen.csv"), DataFrame)
    gen_add = CSV.read(joinpath(SCENARIO_DIR, "$(scen_name)_Generation.csv"), DataFrame)
    
    scen_stors = vcat(
        filter(r -> r.PRAS_Type == "Storage", gen937),
        filter(r -> r.PRAS_Type == "Storage", gen_add),
        cols=:union
    )

    mapped_stors = DataFrame(
        Plant_ID = "SCEN_" .* clean_ascii.(coalesce.(scen_stors[!, "Project / Plant Name"], scen_stors[!, "Internal Category / Status"])),
        Gen_ID = string.(1:nrow(scen_stors)),
        State = fill("MD", nrow(scen_stors)),
        Tech_1 = scen_stors[!, "Fuel / Technology Type"],
        Tech_2 = fill("BESS", nrow(scen_stors)),
        Charge_MW = coalesce.(scen_stors[!, "Modeled Capacity (MW)"], 0.0),
        Discharge_MW = coalesce.(scen_stors[!, "Modeled Capacity (MW)"], 0.0),
        Energy_MWh = coalesce.(scen_stors[!, "Modeled Energy (MW) "], 0.0)
    )

    final_df = vcat(base_df, mapped_stors, cols=:union)
    
    stors = OrderedDict{String, DataFrame}()
    start_id = zeros(Int, length(TARGET_STATES))
    region_stor_idxs = Array{UnitRange{Int64}, 1}(undef, length(TARGET_STATES))
    
    for (idx, state) in enumerate(TARGET_STATES)
        state_stors = filter(r -> r.State == state, final_df)
        stors[state] = state_stors
        idx == 1 ? (start_id[idx] = 1) : (start_id[idx] = start_id[idx-1] + nrow(stors[TARGET_STATES[idx-1]]))
        region_stor_idxs[idx] = range(start_id[idx], length=nrow(state_stors))
    end
    
    all_rows = reduce(vcat, values(stors))
    n_stor = nrow(all_rows)

    stor_names = string.(all_rows.Plant_ID) .* "_" .* string.(all_rows.Gen_ID)
    stor_cats = string.(all_rows.Tech_1) .* "_" .* string.(all_rows.Tech_2)
    
    all_rows.Energy_MWh = coalesce.(all_rows.Energy_MWh, 10.1)

    charge_cap = reduce(vcat, fill.(round.(Int, all_rows.Charge_MW), 1, N_HOURS))
    discharge_cap = reduce(vcat, fill.(round.(Int, all_rows.Discharge_MW), 1, N_HOURS))
    energy_cap = reduce(vcat, fill.(round.(Int, all_rows.Energy_MWh), 1, N_HOURS))
    
    chrg_eff = ones(Float64, n_stor, N_HOURS)
    dischrg_eff = fill(0.85, n_stor, N_HOURS)
    cryovr_eff = ones(Float64, n_stor, N_HOURS)
    λ_stor = zeros(Float64, n_stor, N_HOURS)
    μ_stor = ones(Float64, n_stor, N_HOURS)

    validate_pras_component("Scenario Storages ($scen_name)", charge_cap, λ_stor, μ_stor)
    
    return PRAS.Storages{N_HOURS, 1, PRAS.Hour, PRAS.MW, PRAS.MWh}(
        stor_names, stor_cats, charge_cap, discharge_cap, energy_cap, chrg_eff, dischrg_eff, cryovr_eff, λ_stor, μ_stor
    ), region_stor_idxs
end

# ==============================================================================
# 3. Main Scenario Execution Loop
# ==============================================================================
function main()
    eia_db = DuckDB.DB(joinpath(BASE_PATH, "EIA860-2030.duckdb"))
    pjm_db = DuckDB.DB(joinpath(BASE_PATH, "PJM.duckdb"))
    
    try
        for scen_name in SCENARIOS
            log_path = joinpath(PRAS_OUT_DIR, "Core_Scen", "$(scen_name)_System.log")
            mkpath(dirname(log_path))
            configure_logging(console=true, console_level=Logging.Info, file=true, filename=log_path, file_level=Logging.Debug, file_mode="w", set_global=true)
            
            @info "=== Generating Scenario System: $scen_name ==="
            
            # Rebuild base components alongside overridden scenario components
            regions = build_regions!(eia_db, pjm_db)
            gens, gen_idxs = build_scenario_generators!(eia_db, pjm_db, scen_name)
            stors, stor_idxs = build_scenario_storages!(eia_db, scen_name)
            genstors, genstor_idxs = build_pumped_hydro!(eia_db)
            lines, ifaces, iface_idxs = build_interfaces_and_lines!()
            
            tz_ny = TimeZone("America/New_York")
            start_ts = ZonedDateTime(FOR_YEAR, 1, 1, 0, 0, tz_ny)
            stop_ts = ZonedDateTime(FOR_YEAR, 12, 31, 23, 0, tz_ny)
            my_timestamps = StepRange(start_ts, Dates.Hour(1), stop_ts)
            
            attrs = Dict(
                "load_source" => LOAD_SOURCE, 
                "pv_wind_data_source" => PV_WIND_SOURCE, 
                "for_year" => string(FOR_YEAR), 
                "eia_year" => string(EIA_YEAR), 
                "scenario" => scen_name
            )
            
            @info "Assembling Scenario PRAS SystemModel..."
            pras_system = PRAS.SystemModel(
                regions, ifaces, gens, gen_idxs, stors, stor_idxs, 
                genstors, genstor_idxs, lines, iface_idxs, my_timestamps, attrs
            )
            
            out_file = joinpath(PRAS_OUT_DIR, "Core_Scen", "$(scen_name)_MDVAPAWV_EIA$(EIA_YEAR)_FOR$(FOR_YEAR)_Weather$(WEATHER_DATA_SOURCE).pras")
            PRAS.savemodel(pras_system, out_file, verbose=true, compression_level=9)
            @info "Successfully saved $scen_name model to $out_file"
        end
    finally
        DuckDB.close(eia_db)
        DuckDB.close(pjm_db)
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end