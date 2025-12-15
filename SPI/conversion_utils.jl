"""
    update_load_time_series!(system::System, dates)

Update the time series for all StandardLoad components in the system.
Converts normalized time series to actual values by multiplying with the constant active power.

# Arguments
- `system::System`: The PowerSystems System object containing the loads
- `dates`: Range of DateTime values for the time series
"""
function update_load_time_series!(system::System, dates)
    begin_time_series_update(system) do
        for component in get_components(StandardLoad, system)
            # Get normalized values and scale by constant active power
            norm_values = get_time_series_values(SingleTimeSeries, component, "max_active_power")
            scaling_factor = get_max_constant_active_power(component)
            actual_values = norm_values .* scaling_factor
            
            # Create new time series with actual values
            reqd_ts = TimeArray(dates, actual_values)
            
            # Remove old time series and add updated one
            remove_time_series!(system, SingleTimeSeries, component, "max_active_power")
            add_time_series!(
                system,
                component,
                SingleTimeSeries("max_active_power", reqd_ts)
            )
        end
    end
    return system
end

"""
    update_renewable_time_series!(system::System, dates)

Update the time series for all RenewableGen components in the system.
Converts normalized time series to actual values by multiplying with the device rating.

# Arguments
- `system::System`: The PowerSystems System object containing the renewable generators
- `dates`: Range of DateTime values for the time series
"""
function update_renewable_time_series!(system::System, dates)
    for device in get_components(RenewableGen, system)
        # Get normalized time series values
        norm_vals = get_time_series_array(SingleTimeSeries, device, "max_active_power")
        
        # Scale by device rating to get actual values
        actual_vals = values(norm_vals) .* get_rating(device)
        
        # Create new time series with actual values
        new_array = TimeSeries.TimeArray(dates, actual_vals)
        new_ts = SingleTimeSeries("max_active_power", new_array)
        
        # Remove old time series and add updated one
        remove_time_series!(system, SingleTimeSeries, device, "max_active_power")
        add_time_series!(system, device, new_ts)
    end
    return system
end