using Logging
using LoggingExtras
using Dates

"""
    configure_logging(; console=true, console_level=Logging.Info, 
                        file=false, filename="execution.log", file_level=Logging.Debug,
                        file_mode="w", set_global=true)

Creates and configures a multi-destination logger.
"""
function configure_logging(;
    console::Bool = true,
    console_level::LogLevel = Logging.Info,
    file::Bool = false,
    filename::String = "execution.log",
    file_level::LogLevel = Logging.Debug,
    file_mode::String = "w",
    set_global::Bool = true
)
    # Array to hold our active loggers
    loggers = AbstractLogger[]

    # 1. Setup Console Logger
    if console
        # Standard console logger with color and formatting
        console_logger = ConsoleLogger(stderr, console_level)
        push!(loggers, console_logger)
    end

    # 2. Setup File Logger with Timestamps
    if file
        io = open(filename, file_mode)
        
        # Create a custom formatter for the file to include timestamps
        file_formatter = FormatLogger(io) do io, args
            timestamp = Dates.format(now(), "yyyy-mm-dd HH:MM:SS")
            level = string(args.level)
            msg = args.message
            
            # Print the formatted log line
            println(io, "[$timestamp] $level: $msg")
            
            # If there are kwargs (like exception traces), print them too
            if !isempty(args.kwargs)
                for (k, v) in args.kwargs
                    println(io, "    $k = $v")
                end
            end
        end
        
        # Wrap the file logger to only capture the requested level and above
        file_logger = MinLevelLogger(file_formatter, file_level)
        push!(loggers, file_logger)
    end

    # 3. Combine Loggers
    if isempty(loggers)
        # If both are false, use a NullLogger to silence everything
        combined_logger = NullLogger()
    elseif length(loggers) == 1
        combined_logger = loggers[1]
    else
        # TeeLogger duplicates the logs to all provided loggers
        combined_logger = TeeLogger(loggers...)
    end
    
    # 4. Apply globally if requested
    if set_global
        global_logger(combined_logger)
    end
    
    return combined_logger
end