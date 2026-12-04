-- Pure migration helpers. No file writes or game actions.
local A = {}
local function finite(x) return type(x)=='number' and x==x and math.abs(x)<math.huge end
local function copy(t)
    local out={}
    for k,v in pairs(t or {}) do out[k]=type(v)=='table' and copy(v) or v end
    return out
end
function A.nested(data,id,version,defaults,mapping,validate)
    if type(data)~='table' or (data.ConfigId~=nil and data.ConfigId~=id) then return nil end
    local native=type(data.Aim)=='table' or type(data.ESP)=='table'
    local envelope=type(data.Values)=='table'
    if not native and not envelope then return nil end
    if envelope and data.Version~=nil and data.Version~=1 and data.Version~=2 then return nil end
    if native and data.Version~=nil and (not finite(data.Version) or data.Version<1 or data.Version>version) then return nil end
    local out=copy(defaults);out.Version=version;out.ConfigId=id
    out.Revision=finite(data.Revision) and data.Revision>=0 and math.min(math.floor(data.Revision),9007199254740990) or 0
    local count=0
    local function apply(section,field,value,definition,transform)
        local dst=section and out[section] or out
        if type(dst)~='table' or dst[field]==nil or value==nil then return end
        if transform=='hold' then
            if type(value)=='table' then value=value[1] end
            if value=='Hold RMB' then value=true elseif value=='Always On' then value=false else return end
        end
        local ok,result,valid=pcall(validate,value,dst[field],definition or {})
        if ok and valid then dst[field]=result;count=count+1 end
    end
    local definitions={}
    for _,m in ipairs(mapping) do definitions[(m.section or '')..'.'..m.field]=m.definition end
    if native then
        for _,section in ipairs({'Aim','ESP'}) do
            if type(data[section])=='table' then
                for field,value in pairs(data[section]) do apply(section,field,value,definitions[section..'.'..field]) end
            end
        end
        if type(data.AimMode)=='string' and #data.AimMode<=120 then out.AimMode=data.AimMode;count=count+1 end
        apply(nil,'AntiAFK',data.AntiAFK)
    else
        for _,m in ipairs(mapping) do apply(m.section,m.field,data.Values[m.key],m.definition,m.transform) end
    end
    if count==0 then return nil end
    return out
end
-- Flat script-owned saves: preserve known false values, fill missing fields,
-- reject foreign or unrecognised data rather than reporting a default load.
function A.flat(data,id,defaults,fields,validate,definitions)
    if type(data)~='table' or (data.ConfigId~=nil and data.ConfigId~=id) then return nil end
    local values=type(data.Values)=='table' and data.Values or data
    local out,count={},0
    for _,key in ipairs(fields) do
        local v,valid=validate(values[key],defaults[key],(definitions or {})[key] or {})
        out[key]=v
        if values[key]~=nil and valid then count=count+1 end
    end
    if count==0 then return nil end
    return out
end
-- Map a Lite GUI flag into its existing full UI profile key. Explicit mapping
-- only: no suffix guessing or accidental cross-game profile reads.
function A.lite(data,id,tabs)
    if type(data)~='table' or data.ConfigId~=id or type(data.Values)~='table' then return nil end
    local out={}
    for flag,tab in pairs(tabs) do
        local value=data.Values[tab..'.'..flag]
        if type(value)=='boolean' or type(value)=='string' or finite(value) then out[flag]=value end
    end
    return next(out) and out or nil
end
return A
