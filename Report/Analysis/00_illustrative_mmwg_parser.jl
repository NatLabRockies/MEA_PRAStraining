"""
    00_illustrative_mmwg_parser.jl

================================================================================
NOTE: ILLUSTRATIVE ONLY - REQUIRES NDA CEII DATA
This script is provided for transparency to document how the 
`MD_WV_VA_PA_InterState_Lines.csv` file was originally generated. 

You are NOT expected to run this script. It requires authorized access to the 
raw MMWG (Multiregional Modeling Working Group) load flow Parquet files.

To comply with NDAs, the output of this script strictly excludes all node-level 
topology (bus IDs) and electrical characteristics (resistance, reactance), 
exporting only the publicly safe state-to-state thermal capacities (`rate_a`).
================================================================================
"""

using ArchGDAL
using CSV
using DataFrames
using Parquet2

const TARGET_STATES = ["MD", "WV", "VA", "PA"]

function map_buses_to_states(df_lines::DataFrame, df_states::DataFrame)
    from_st = Union{Missing,String}[]
    to_st = Union{Missing,String}[]
    
    for row in eachrow(df_lines)
        # From Bus
        if ismissing(row.from_bus_latitude) || ismissing(row.from_bus_longitude)
            push!(from_st, missing)
        else
            pt = ArchGDAL.createpoint(row.from_bus_longitude, row.from_bus_latitude)
            idx = findfirst(r -> ArchGDAL.within(pt, r.polygon_shape), eachrow(df_states))
            push!(from_st, isnothing(idx) ? missing : df_states[idx, "STUSPS"])
        end
        
        # To Bus
        if ismissing(row.to_bus_latitude) || ismissing(row.to_bus_longitude)
            push!(to_st, missing)
        else
            pt = ArchGDAL.createpoint(row.to_bus_longitude, row.to_bus_latitude)
            idx = findfirst(r -> ArchGDAL.within(pt, r.polygon_shape), eachrow(df_states))
            push!(to_st, isnothing(idx) ? missing : df_states[idx, "STUSPS"])
        end
    end
    df_lines[!, "From_State"] = from_st
    df_lines[!, "To_State"] = to_st
    return filter(x -> !ismissing(x.From_State) && !ismissing(x.To_State), df_lines)
end

function main()
    shape_path = joinpath(dirname(@__DIR__), "Data", "cb_2018_us_state_20m", "cb_2018_us_state_20m.shp")
    ds = ArchGDAL.read(shape_path)
    df_states = DataFrame(ArchGDAL.getlayer(ds, 0))
    rename!(df_states, Symbol("") => Symbol("polygon_shape"))

    ac_ds = Parquet2.Dataset(joinpath(dirname(@__DIR__), "Data", "MMWG", "AC_Lines_Export.parquet"))
    ac_lines = DataFrame(ac_ds; copycols=true)
    
    mapped_ac = map_buses_to_states(ac_lines, df_states)
    inter_state = filter(r -> (r.From_State in TARGET_STATES) && 
                              (r.To_State in TARGET_STATES) && 
                              (r.From_State != r.To_State) && 
                              r.available && 
                              !ismissing(r.rate_b), mapped_ac)
    
    # Exporting ONLY non-sensitive, state-level capacity summaries
    out_cols = ["From_State", "To_State", "available", "rate_a", "rate_b"]
    sanitized_export = inter_state[:, out_cols]
    
    out_path = joinpath(dirname(@__DIR__), "Data", "eia_cache", "MD_WV_VA_PA_InterState_Lines.csv")
    CSV.write(out_path, sanitized_export)
    println("Sanitized tie lines exported to: $out_path")
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end