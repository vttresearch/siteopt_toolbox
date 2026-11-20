using JSON

"""
    loadgrouping(db)

Loads the group parameters of units, nodes and connections and
turns makes group member lists.

# Arguments
- `db`: Database URL, filename or dictionary.

# Returns
Description of the return value and its type or structure.
"""
function loadgrouping(db::String; entityclass = "unit",
                        parameter = "unit_investment")
    b = get_parameter_values(db, entityclass, "group")
    b = subset(b, :alternative => ByRow(in(["Base"])))
    
    # grouping for unit investments
    g = Dict()
    for df in groupby(b, :value)
        if !ismissing(df[1, :value])
            g[df[1, :value]] = [Dict("type" => parameter, entityclass => u) for u in df[:, :entity]]
        end
    end

    return g
end

function loadgrouping_2dim(db::String; entityclass = "unit__to_node",
                        parameter = "unit_flow", resultdims = ["unit", "node"])
    b = get_parameter_values(db, entityclass, "group")
    b = subset(b, :alternative => ByRow(in(["Base"])))

    # grouping for 2-dim entities
    g = Dict()
    for df in groupby(b, :value)
        if !ismissing(df[1, :value])
            g[df[1, :value]] = [Dict("type" => parameter, 
                                resultdims[1] => u[1],
                                resultdims[2] => u[2]) for u in df[:, :entity]]
        end
    end
    return g
end

"""
    summarizeresults(url_in, url_out, recipe_file, scenario)

Makes a result summary guided by the recipe file as well as internal entity groupings.

# Arguments
- `url_in`: Database URL or filename of input data in SpineOpt format
- `url_out`: Database URL or filename of results data in SpineOpt format
- `recipe_file`: recipe_file file path of JSON file which shows which summaries are produced
- `scenario`: Database URL or filename of results data in SpineOpt format

# Returns
DataFrame with result summaries, each summary contains items with values per scenario.
"""
function summarizeresults(url_in::Union{String, Nothing}, 
                        url_out::String, 
                        recipe_file::String, 
                        scenario::Union{Vector{String}, Nothing})
  
    # which stochastic_scenario is used to extract results?
    a = get_entities(url_out, "stochastic_scenario") 
    if length(a) == 0
        error("stochastic_scenario not found!")
    else
        stoch_scen = a[1]
    end

    # load results recipe
    recipe = JSON.parsefile(recipe_file)

    # built-in grouping for unit will be added to the recipe
    g = loadgrouping(url_in)
    # built-in grouping for connections will be added to the recipe
    merge_vecdicts!(g, loadgrouping(url_in, entityclass = "connection", parameter = "connection_investment"))
    recipe = merge(recipe, Dict("default_investment_grouping" => g))
    # grouping for emission flows
    recipe["totals"] = merge(recipe["totals"], loadgrouping_2dim(url_in))

    weight = prepare_tb_weight(url_in)

    #load output DB to memory
    db_out = export_data(url_out)

    if isnothing(scenario) scenario = get_alternatives(db_out) end

    df = DataFrame(summary = [], item = [], scenario = [], entity = [], value = [])

    # build results
    for (key0, val0) in recipe
        for (key1, val1) in val0
            for val2 in val1
                if val2["type"] == "unit_flow_cost"
                    a = result_unit_flow_costs(url_in, url_out, val2["unit"], val2["node"], scenario)
                elseif val2["type"] == "unit_flow"
                    a = result_unit_flow(db_out, weight, val2["unit"], val2["node"], get(val2, "direction", "to_node"), stoch_scen, scenario)
                elseif val2["type"] == "unit_flow_ts"
                    a = result_unit_flow(url_out, val2["unit"], val2["node"], get(val2, "direction", "to_node"), stoch_scen, scenario, _sum=false)
                elseif val2["type"] == "connection_flow"
                    a = result_connection_flow(db_out, weight, val2["connection"], val2["node"], stoch_scen, scenario)
                elseif val2["type"] == "connection_flow_cost"
                    a = result_connection_flow_costs(url_in, url_out, weight, val2["connection"], val2["node"], get(val2, "direction", "to_node"), stoch_scen, scenario)
                elseif val2["type"] == "unit_investment_cost"
                    a = result_entity_investment_costs(url_in, db_out, "unit", val2["unit"], stoch_scen, scenario)
                elseif val2["type"] == "connection_investment_cost"
                    a = result_entity_investment_costs(url_in, db_out, "connection", val2["connection"], stoch_scen, scenario)
                elseif val2["type"] == "node_investment_cost"
                    #a = result_node_investment_costs(url_in, db_out, val2["node"], stoch_scen, scenario)
                    a = result_entity_investment_costs(url_in, db_out, "node", val2["node"], stoch_scen, scenario)
                elseif val2["type"] == "unit_investment"
                    a = result_unit_investment(db_out, val2["unit"], stoch_scen, scenario)
                elseif val2["type"] == "node_investment"
                    a = result_node_investment(db_out, val2["node"], stoch_scen, scenario)
                elseif val2["type"] == "connection_investment"
                    a = result_connection_investment(db_out, val2["connection"], stoch_scen, scenario)
                elseif val2["type"] == "total_costs"
                    a = result_total_cost(db_out, scenario)
                elseif val2["type"] == "variable_costs"
                    a = result_variable_cost(db_out, scenario)
                else
                    println("Unknown value type $(val2["type"])")
                end
                scaler = get(val2, "scaling", 1)
                transform!(a, :value => (x -> x .* scaler) => :value)
                if get(val2, "aggregation", true) == true
                    insertcols!(a, :item => key1)
                else
                    a.item = a.showentity
                end
                insertcols!(a, :summary => key0)
                df = vcat(df, a, cols = :union)
            end
        end
    end

    if nrow(df) > 0
        #combine different entities
        df = combine(groupby(df, [:summary, :item, :scenario]), :value => sum => :value)
    end

    return df
end

"""
    function result_connection_flow_costs(url_in::String, url_out::String, 
    con::String, node::String, scenario::String)

    Calculate the total connection flow cost of a certain connection__to_node relationship
    using model results and parameters for certain scenario. 
"""
function result_connection_flow_costs(url_in::String, url_out::String, 
    con::String, node::String, scenario::String)
    a = get_parameter_values_scenario(url_in, "connection__to_node", 
        [con, node], "connection_flow_cost", scenario)
    b = get_parameter_values(url_out, "report__connection__node__direction__stochastic_scenario", 
        ["report1", con, node, "to_node", "realization"], "connection_flow")
    b = subset(b, :alternative => ByRow(==(scenario)))
    
   
    return tssum(a.value[1] * b.value[1])
end


function result_connection_flow(url_out::Union{String, Dict},
    weight::Union{TimeSeries,Nothing}, 
    u::String, node::String, stoch_scen::String, 
    scenario::Union{Vector{String}, Nothing}; _sum=true)

    b = get_parameter_values(url_out, "report__connection__node__direction__stochastic_scenario", 
        ["report1", u, node, "to_node", stoch_scen], "connection_flow")
    
    if !isnothing(scenario)
        b = subset(b, :alternative => ByRow(in(scenario)))
    end
  
    rename!(b, :alternative => :scenario)
    if _sum
        if !isnothing(weight)
            transform!(b, :value => ByRow((a) -> tssum(a * weight)) => :value)
        else
            transform!(b, :value => ByRow((a) -> tssum(a)) => :value)
        end
    end

    return select(b, :scenario, :entity, :value)
end


function result_connection_flow_costs(url_in::String, url_out::String, 
    con::String, node::String, scenario::Vector{String})

    a = DataFrame(scenario = [], value= [])

    for s in scenario
        v = get_parameter_values_scenario(url_in, "connection__to_node", 
            [con, node], "connection_flow_cost", bare_scenario(s))
        select!(v, :value)
        insertcols!(v, :scenario => s)
        a = vcat(a,v)
    end
        
    rename!(a, :value => :value_a)

    b = get_parameter_values(url_out, "report__connection__node__direction__stochastic_scenario", 
        ["report1", con, node, "to_node", "realization"], "connection_flow")
    
    ab = innerjoin(a,b, on = :scenario => :alternative)
    transform!(ab, [:value_a, :value] => ByRow((a, b) -> tssum(a * b)) => :value)
    
    return select(ab, :scenario, :entity, :value)
end

function result_connection_flow_costs(url_in::String, url_out::String, weight::Union{TimeSeries,Nothing},
    con::String, node::String,  direction::String, stoch_scen::String, scenario::Vector{String})

    a = DataFrame(scenario = [], value= [])

    weight = something(weight, 1.0)

    for s in scenario
        v = get_parameter_values_scenario(url_in, "connection__" * direction, 
            [con, node], "connection_flow_cost", bare_scenario(s))
        select!(v, :value)
        insertcols!(v, :scenario => s)
        a = vcat(a,v)
    end
        
    rename!(a, :value => :value_a)

    b = get_parameter_values(url_out, "report__connection__node__direction__stochastic_scenario", 
        ["report1", con, node, direction, stoch_scen], "connection_flow")
    
    ab = innerjoin(a,b, on = :scenario => :alternative)
    # The product should be corrected for discontinuous time series
    transform!(ab, [:value_a, :value] => ByRow((a, b) -> tssum(a * b * weight)) => :value)
    
    return select(ab, :scenario, :entity, :value)
end

function result_unit_flow_costs(url_in::String, url_out::String, 
    u::String, node::String, scenario::String)
    a = get_parameter_values_scenario(url_in, "unit__to_node", 
        [u, node], "vom_cost", scenario)
    b = get_parameter_values(url_out, "report__unit__node__direction__stochastic_scenario", 
        ["report1", u, node, "to_node", "realization"], "unit_flow")
    b = subset(b, :alternative => ByRow(==(scenario)))
    

    return tssum(a.value[1] * b.value[1])
end

function result_unit_flow_costs(url_in::String, url_out::String, 
    u::String, node::String, scenario::Vector{String})

    a = DataFrame(scenario = [], value= [])

    for s in scenario
        v = get_parameter_values_scenario(url_in, "unit__to_node", 
            [u, node], "vom_cost", s)
        select!(v, :value)
        insertcols!(v, :scenario => s)
        a = vcat(a,v)
    end
        
    rename!(a, :value => :value_a)

    b = get_parameter_values(url_out, "report__unit__node__direction__stochastic_scenario", 
        ["report1", u, node, "to_node", "realization"], "unit_flow")
    
    ab = innerjoin(a,b, on = :scenario => :alternative)
    transform!(ab, [:value_a, :value] => ByRow((a, b) -> tssum(a * b)) => :value)
    
    return select(ab, :scenario, :entity, :value)
end

"""
    Calculates the summed unit flow or just returns a unit flow from output DB
"""
function result_unit_flow(url_out::Union{String, Dict},
    weight::Union{TimeSeries,Nothing}, 
    u::String, node::String, direction::String, stoch_scen::String, 
    scenario::Union{Vector{String}, Nothing}; _sum=true)

    b = get_parameter_values(url_out, "report__unit__node__direction__stochastic_scenario", 
        ["report1", u, node, direction, stoch_scen], "unit_flow")
    
    if !isnothing(scenario)
        b = subset(b, :alternative => ByRow(in(scenario)))
    end
  
    rename!(b, :alternative => :scenario)
    if _sum
        if !isnothing(weight)
            transform!(b, :value => ByRow((a) -> tssum(a * weight)) => :value)
        else
            transform!(b, :value => ByRow((a) -> tssum(a)) => :value)
        end
    end

    return select(b, :scenario, :entity, :value)
end

function result_entity_investment_costs(url_in::String, db_out::Union{String, Dict}, 
    class::String, entity::String, stoch_scen::String, scenario::Vector{String})

    if class ∉ ["node", "unit", "connection"]
        throw(ArgumentError("Invalid entityclass input for investment costs: $class"))
    end

    if endswith(entity, "*")
        return result_entity_investment_costs_namematched(url_in, db_out, class, String(chop(entity)), stoch_scen, scenario)
    end

    a = DataFrame(scenario = [], value= [])
    pname = ifelse(class == "node", "storage_investment_cost", class * "_investment_cost")

    for s in scenario
        v = get_parameter_values_scenario(url_in, class, entity, pname, bare_scenario(s))
        select!(v, :value)
        insertcols!(v, :scenario => s)
        a = vcat(a,v)
    end
    rename!(a, :value => :value_a)

    pname = ifelse(class == "node", "storages_invested", class * "s_invested")
    b = get_parameter_values(db_out, "report__" * class * "__stochastic_scenario", 
        ["report1", entity, stoch_scen], pname)
    
    ab = innerjoin(a,b, on = :scenario => :alternative)
    transform!(ab, [:value_a, :value] => ByRow((a, b) -> tssum(b) * a) => :value)
    return select(ab, :scenario, :entity, :value)
end

function result_entity_investment_costs_namematched(url_in::String, db_out::Union{String, Dict}, 
    class::String, entity::String, stoch_scen::String, scenario::Vector{String})
    a = DataFrame(scenario = [], entity = [], value= [])
    pname = ifelse(class == "node", "storage_investment_cost", class * "_investment_cost")

    for s in scenario
        v = get_parameter_values_scenario(url_in, class, pname, bare_scenario(s))
        select!(v, :entity, :value)
        insertcols!(v, :scenario => s)
        a = vcat(a,v)
    end
    rename!(a, :value => :value_a)

    existing_entities = get_entities(db_out, class)
    matched_entities = filter(x -> occursin(entity, x), existing_entities)
    entityelementsvec = [["report1", u, stoch_scen] for u in matched_entities]
    
    pname = ifelse(class == "node", "storages_invested", class * "s_invested")
    b = get_parameter_values(db_out, "report__" * class * "__stochastic_scenario", pname)
    b = subset(b, :entity => ByRow(x->in(x, entityelementsvec) ))
    if !isnothing(scenario)
        b = subset(b, :alternative => ByRow(in(scenario)))
    end
    transform!(b, :entity => ByRow(x -> x[2] ) => :showentity)
    select!(b, Not(:entity))

    ab = innerjoin(a,b, on = [:entity => :showentity, :scenario => :alternative])
    transform!(ab, [:value_a, :value] => ByRow((a, b) -> tssum(b) * a) => :value)
    return select(ab, :scenario, :entity => :showentity, :value)
end

"""
    function result_unit_investment_costs()

    Calculates unit invesment cost for given units. Calls another function if search string for unit is given.

    `url_in` Input DB
     `db_out` Results DB URL or in-memory dictionary
    `unit` The unit name or partial string which will be matched with existing units
    `stoch_scen` Stochastic scenario name
    `scenario` output scenario name. if nothing, considers all scenarios.

    Returns: DataFrame with cols entity, scenario, value

"""
function result_unit_investment_costs(url_in::String, db_out::Union{String, Dict}, 
    unit::String, stoch_scen::String, scenario::Vector{String})

    if endswith(unit, "*")
        return result_unit_investment_costs_namematched(url_in, db_out, String(chop(unit)), stoch_scen, scenario)
    end

    a = DataFrame(scenario = [], value= [])

    for s in scenario
        v = get_parameter_values_scenario(url_in, "unit", 
            unit, "unit_investment_cost", bare_scenario(s))
        select!(v, :value)
        insertcols!(v, :scenario => s)
        a = vcat(a,v)
    end
    rename!(a, :value => :value_a)

    b = get_parameter_values(db_out, "report__unit__stochastic_scenario", 
        ["report1", unit, stoch_scen], "units_invested")
    
    ab = innerjoin(a,b, on = :scenario => :alternative)
    transform!(ab, [:value_a, :value] => ByRow((a, b) -> tssum(b) * a) => :value)
    return select(ab, :scenario, :entity, :value)
end

function result_unit_investment_costs_namematched(url_in::String, db_out::Union{String, Dict}, 
    unit::String, stoch_scen::String, scenario::Vector{String})
    a = DataFrame(scenario = [], entity = [], value= [])

    for s in scenario
        v = get_parameter_values_scenario(url_in, "unit", "unit_investment_cost", bare_scenario(s))
        select!(v, :entity, :value)
        insertcols!(v, :scenario => s)
        a = vcat(a,v)
    end
    rename!(a, :value => :value_a)

    units = get_entities(db_out, "unit")
    units = filter(x -> occursin(unit, x), units)
    entityelementsvec = [["report1", u, stoch_scen] for u in units]
    
    b = get_parameter_values(db_out, "report__unit__stochastic_scenario", "units_invested")
    b = subset(b, :entity => ByRow(x->in(x, entityelementsvec) ))
    if !isnothing(scenario)
        b = subset(b, :alternative => ByRow(in(scenario)))
    end
    transform!(b, :entity => ByRow(x -> x[2] ) => :showentity)
    select!(b, Not(:entity))

    ab = innerjoin(a,b, on = [:entity => :showentity, :scenario => :alternative])
    transform!(ab, [:value_a, :value] => ByRow((a, b) -> tssum(b) * a) => :value)
    return select(ab, :scenario, :entity => :showentity, :value)
end

function result_connection_investment_costs(url_in::String, url_out::String, 
    con::String, stoch_scen::String, scenario::Vector{String})

    a = DataFrame(scenario = [], value= [])

    for s in scenario
        v = get_parameter_values_scenario(url_in, "connection", 
            con, "connection_investment_cost", bare_scenario(s))
        select!(v, :value)
        insertcols!(v, :scenario => s)
        a = vcat(a,v)
    end
        
    rename!(a, :value => :value_a)

    b = get_parameter_values(url_out, "report__connection__stochastic_scenario", 
        ["report1", con, stoch_scen], "connections_invested")
    
    ab = innerjoin(a,b, on = :scenario => :alternative)
    transform!(ab, [:value_a, :value] => ByRow((a, b) -> tssum(b) * a) => :value)
    
    return select(ab, :scenario, :entity, :value)
end

function result_node_investment_costs(url_in::String, db_out::Union{String, Dict}, 
    node::String, stoch_scen::String, scenario::Vector{String})
    a = DataFrame(scenario = [], value= [])

    for s in scenario
        v = get_parameter_values_scenario(url_in, "node", 
            node, "storage_investment_cost", bare_scenario(s))
        select!(v, :value)
        insertcols!(v, :scenario => s)
        a = vcat(a,v)
    end
    rename!(a, :value => :value_a)

    b = get_parameter_values(db_out, "report__node__stochastic_scenario", 
        ["report1", node, stoch_scen], "storages_invested")
    ab = innerjoin(a,b, on = :scenario => :alternative)
    transform!(ab, [:value_a, :value] => ByRow((a, b) -> tssum(b) * a) => :value)
    
    return select(ab, :scenario, :entity, :value)
end

"""
    result_unit_investment(db::Union{String, Dict}, 
        unit::String, stoch_scen::String, scenario::Union{Vector{String}, Nothing})

    `db` Results DB URL or in-memory dictionary
    `unit` The unit name or partial string which will be matched with existing units
    `stoch_scen` Stochastic scenario name
    `scenario` output scenario name. if nothing, considers all scenarios.

    Returns: DataFrame with cols entity, alternative, value
"""
function result_unit_investment(db::Union{String, Dict}, 
    unit::String, stoch_scen::String, scenario::Union{Vector{String}, Nothing})

    units = get_entities(db, "unit")
    units = filter(x -> occursin(unit, x), units)
    entityelementsvec = [["report1", u, stoch_scen] for u in units]
    
    b = get_parameter_values(db, "report__unit__stochastic_scenario", "units_invested")
    b = subset(b, :entity => ByRow(x->in(x, entityelementsvec) ))

    if !isnothing(scenario)
        b = subset(b, :alternative => ByRow(in(scenario)))
    end
    transform!(b, :value => ByRow(x -> tssum(x) ) => :value)
    transform!(b, :entity => ByRow(x -> x[2] ) => :showentity)
    return select(b, :alternative => :scenario, :entity, :showentity, :value)
end

function result_node_investment(db::Union{String, Dict}, 
    node::String, stoch_scen::String, scenario::Union{Vector{String}, Nothing})

    nodes = get_entities(db, "node")
    nodes = filter(x -> occursin(node, x), nodes)
    entityelementsvec = [["report1", n, stoch_scen] for n in nodes]

    b = get_parameter_values(db, "report__node__stochastic_scenario", "storages_invested")
    b = subset(b, :entity => ByRow(x->in(x, entityelementsvec) ))

    if !isnothing(scenario)
        b = subset(b, :alternative => ByRow(in(scenario)))
    end
    
    transform!(b, :value => ByRow(x -> tssum(x) ) => :value)
    transform!(b, :entity => ByRow(x -> x[2] ) => :showentity)
    return select(b, :alternative => :scenario, :entity, :showentity, :value)
end

function result_connection_investment(db::Union{String, Dict}, 
    con::String, stoch_scen::String, scenario::Union{Vector{String}, Nothing})

    entities = get_entities(db, "connection")
    entities = filter(x -> occursin(con, x), entities)
    entityelementsvec = [["report1", n, stoch_scen] for n in entities]

    b = get_parameter_values(db, "report__connection__stochastic_scenario", "connections_invested")
    b = subset(b, :entity => ByRow(x->in(x, entityelementsvec) ))

    if !isnothing(scenario)
        b = subset(b, :alternative => ByRow(in(scenario)))
    end

    transform!(b, :value => ByRow(x -> tssum(x) ) => :value)
    transform!(b, :entity => ByRow(x -> x[2] ) => :showentity)
    return select(b, :alternative => :scenario, :entity, :showentity, :value)
end

function result_total_cost(db::Union{String, Dict}, 
    scenario::Union{Vector{String}, Nothing})

    b = get_parameter_values(db, "report__model", "total_costs")
    if !isnothing(scenario)
        b = subset(b, :alternative => ByRow(in(scenario)))
    end
    transform!(b, :value => ByRow(x -> tssum(x) ) => :value)
    return select(b, :alternative => :scenario, :entity, :value)
end

function result_variable_cost(db::Union{String, Dict}, scenario::Union{Vector{String}, Nothing})

    b = get_parameter_values(db, "report__model", "objective_variable_om_costs")
    c = get_parameter_values(db, "report__model", "objective_connection_flow_costs")
    select!(b, Not(:value2))
    select!(c, Not(:value2))
    rename!(c, :value => :value_c)
    b = innerjoin(b, c, on = [:entity, :alternative])
    transform!(b, [:value, :value_c] => ByRow(+) => :value)

    if !isnothing(scenario)
        b = subset(b, :alternative => ByRow(in(scenario)))
    end

    transform!(b, :value => ByRow(x -> tssum(x) ) => :value)
    return select(b, :alternative => :scenario, :entity, :value)
end

function prepare_tb_weight(url_in::String)

    a = get_entities(url_in, "model__default_temporal_block")
    tbs = [r[2] for r in a]

    a = get_parameter_values_scenario(url_in, "temporal_block", 
        ["block_start", "block_end", "weight", "resolution"],"Base")

    t = v = []
    for tb in tbs
        b = subset(a, :entity => ByRow(==(tb)))
        
        block_start = return_element(b, b.parameter_name .== "block_start", :value)
        reso = return_element(b, b.parameter_name .== "resolution", :value)
        block_end = return_element(b, b.parameter_name .== "block_end", :value)
        if !isnothing(block_end) block_end = block_end - reso end

        if isnothing(block_start) || isnothing(block_end) || isnothing(reso) return nothing end

        t1 = collect(block_start:reso:block_end)
      
        t = vcat(t,t1)
        v = vcat(v, ones(length(t1)) *  b[findfirst(b.parameter_name .== "weight"), :value])
    end
    return TimeSeries(t, v, false, false)
end

function return_element(a::DataFrame, bitvector1, valcol)

    i = findfirst(bitvector1)
    if isnothing(i) 
        return nothing 
    else
        return a[i, valcol]
    end
end
