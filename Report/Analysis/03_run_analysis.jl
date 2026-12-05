"""
    05_run_ra_analysis.jl

Purpose:
    Executes sequential Monte Carlo resource adequacy assessments on all compiled 
    `.pras` SystemModels in the target directory and generates HTML reports.

Environment Note:
    This script relies on specific Git trees of PRAS and PRASReport. 
    Before running, you must instantiate the exact environment:
    ```julia
    using Pkg; Pkg.instantiate()
    ```
"""

import PRAS
import PRASReport
import Logging
using Dates

const PRAS_SYS_DIR = normpath(@__DIR__, "..", "Data", "PRAS_Systems")
const REPORT_DIR   = normpath(@__DIR__, "..", "Data", "Reports")

# Monte Carlo Parameters
const SAMPLES  = 100_000
const SEED     = 1234
const THREADED = true

function setup_logger()
    mkpath(REPORT_DIR)
    logger = Logging.ConsoleLogger(stderr, Logging.Info)
    Logging.global_logger(logger)
end

function extract_metadata(filename::String)
    # Extract metadata from the filename using regex, defaulting to "Unknown" if missing
    for_match = match(r"FOR(\d{4})", filename)
    for_year = isnothing(for_match) ? "Unknown" : for_match[1]

    weather_match = match(r"Weather([a-zA-Z0-9]+)\.pras", filename)
    weather_model = isnothing(weather_match) ? "Unknown" : weather_match[1]

    scen_match = match(r"^[^_]+_([^_]+)_", filename)
    scenario = isnothing(scen_match) ? "Unknown" : scen_match[1]

    load_match = match(r"Load([a-zA-Z0-9]+)_", filename)
    load_scenario = isnothing(load_match) ? "Unknown" : load_match[1]

    return scenario, load_scenario, weather_model, for_year
end

function main()
    setup_logger()
    @info "Initializing PRAS Sequential Monte Carlo Analysis" Samples=SAMPLES Seed=SEED
    
    mc_config = PRAS.SequentialMonteCarlo(samples=SAMPLES, seed=SEED, threaded=THREADED)
    
    # Locate all .pras files excluding the base system template
    root, _, files = first(walkdir(PRAS_SYS_DIR))
    target_files = filter(x -> endswith(x, ".pras") && x != "MEA_Base.pras", files)
    
    @info "Found $(length(target_files)) PRAS systems to evaluate."

    for file in target_files
        @info "=================================================="
        @info "Processing: $file"
        
        scenario, load_scenario, weather_model, for_year = extract_metadata(file)
        filepath = joinpath(root, file)
        report_name = replace(file, ".pras" => "")
        report_title = "$scenario | Load: $load_scenario | Weather: $weather_model | FOR: $for_year"

        # 1. Load System
        @info "  -> Loading SystemModel..."
        pras_sys = PRAS.SystemModel(filepath)
        
        # 2. Run Monte Carlo Simulation
        @info "  -> Running Monte Carlo Assessment..."
        sf, flow, util, sf_events = PRAS.assess(
            pras_sys, 
            mc_config, 
            PRAS.Shortfall(), 
            PRAS.Flow(), 
            PRAS.Utilization(), 
            PRAS.ShortfallEvents()
        )
        
        # 3. Generate HTML Report
        @info "  -> Generating PRASReport..."
        PRASReport.create_pras_report(
            sf, flow, util, sf_events, 
            report_name = report_name, 
            report_path = REPORT_DIR, 
            title = report_title
        )
        
        @info "  -> Finished: $(report_name).html"
    end
    
    @info "All analyses complete. Reports saved to $REPORT_DIR"
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end