-- PuckUI configuration recovery core. Pure Lua; no game or executor dependencies.
local R = {}
local function finite(v)
    return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge
end
local function scalar(v)
    return type(v) == 'boolean' or type(v) == 'string' or finite(v)
end
function R.copy(values)
    local out = {}
    if type(values) == 'table' then
        for k,v in pairs(values) do
            if type(k) == 'string' then
                if type(v)=='table' and #v==1 and scalar(v[1]) then v=v[1] end
                if scalar(v) then out[k] = v end
            end
        end
    end
    return out
end
function R.name(v, fallback)
    if type(v) ~= 'string' then return fallback or 'default' end
    local n = v:gsub('[^%w%-%._ ]','_'):gsub('^%s+',''):gsub('%s+$',''):gsub('%s+','_'):gsub('_+','_'):sub(1,80)
    if n == '' or n == '.' or n == '..' or n:lower() == '_meta' or n:lower() == '_ui_layout' then return fallback or 'default' end
    return n
end
function R.profile(data, id, aliases)
    if type(data) ~= 'table' or type(data.Values) ~= 'table' then return nil end
    if data.Version ~= nil and data.Version ~= 1 and data.Version ~= 2 then return nil end
    if data.ConfigId ~= nil and data.ConfigId ~= id then
        if not (type(aliases) == 'table' and aliases[data.ConfigId] == true) then return nil end
    end
    local out = {Version=2,ConfigId=id,Values=R.copy(data.Values),Revision=0}
    if finite(data.Revision) and data.Revision >= 0 and data.Revision <= 9007199254740990 then out.Revision=math.floor(data.Revision) end
    if type(data.Profile)=='string' then out.Profile=data.Profile end
    return out
end
function R.meta(data)
    if type(data) ~= 'table' then return nil end
    if data.Version ~= nil and data.Version ~= 1 and data.Version ~= 2 then return nil end
    if type(data.Selected)~='string' and type(data.AutoSave)~='boolean' and type(data.AutoLoad)~='boolean' and type(data.Profiles)~='table' then return nil end
    local out={Version=2,Profiles={},Revision=0}
    if type(data.Selected)=='string' then out.Selected=R.name(data.Selected) end
    if type(data.AutoSave)=='boolean' then out.AutoSave=data.AutoSave end
    if type(data.AutoLoad)=='boolean' then out.AutoLoad=data.AutoLoad end
    if finite(data.Revision) and data.Revision>=0 and data.Revision<=9007199254740990 then out.Revision=math.floor(data.Revision) end
    if type(data.Profiles)=='table' then
        local seen={}
        for _,v in ipairs(data.Profiles) do
            if type(v)=='string' then local n=R.name(v);if not seen[n] then seen[n]=true;out.Profiles[#out.Profiles+1]=n end end
        end
    end
    return out
end
function R.validate(value, default, definition)
    definition=definition or {}
    if type(definition.Options)=='table' then
        if type(value)=='table' then value=value[1] end
        for _,v in ipairs(definition.Options) do if scalar(v) and value==v then return v,true end end
        return default,false
    end
    if type(default)=='boolean' then
        if type(value)=='boolean' then return value,true end
        if value=='true' then return true,true end
        if value=='false' then return false,true end
    elseif type(default)=='number' then
        local n=tonumber(value)
        if finite(n) then
            local lo=tonumber(definition.Range and definition.Range[1] or definition.Min)
            local hi=tonumber(definition.Range and definition.Range[2] or definition.Max)
            local inc=tonumber(definition.Increment)
            if finite(lo) then n=math.max(lo,n) end
            if finite(hi) then n=math.min(hi,n) end
            if finite(inc) and inc>0 then n=math.floor(n/inc+0.5)*inc end
            if finite(lo) then n=math.max(lo,n) end
            if finite(hi) then n=math.min(hi,n) end
            return n,true
        end
    elseif type(default)=='string' and type(value)=='string' then
        return value,true
    elseif default==nil and scalar(value) then
        return value,true
    end
    return default,false
end
-- Migrate only when both the old key and current key are unambiguous.
function R.resolve(values, key, currentKeys, aliases)
    if values[key]~=nil then return values[key],key end
    local match=nil
    for _,alias in ipairs(aliases or {}) do
        if values[alias]~=nil then
            if match and match~=alias then return nil end
            match=alias
        end
    end
    if match then return values[match],match end
    local suffix=key:match('^[^.]+%.(.+)$')
    if not suffix then return nil end
    local count=0
    for k in pairs(currentKeys) do
        if k:match('^[^.]+%.(.+)$')==suffix then count=count+1 end
    end
    if count~=1 then return nil end
    for k in pairs(values) do
        if k:match('^[^.]+%.(.+)$')==suffix then
            if match then return nil end
            match=k
        end
    end
    if match then return values[match],match end
end
function R.merge(oldValues,newValues)
    local out=R.copy(oldValues)
    for k,v in pairs(R.copy(newValues)) do out[k]=v end
    return out
end
-- Read primary and flat independently. A newer verified revision wins; ties
-- prefer primary, then flat. Backups only win if no valid primary exists.
function R.read(read,decode,paths,validate)
    local best,source,raw,bestRank
    local damaged={}
    for _,path in ipairs(paths) do
        local ok,body=pcall(read,path)
        if ok and type(body)=='string' then
            local parsedOk,data=pcall(decode,body)
            local validOK,valid=false,nil
            if parsedOk then validOK,valid=pcall(validate,data) end
            if validOK and type(valid)=='table' then
                if not finite(valid.Revision) or valid.Revision<0 then valid.Revision=0 end
                local rank=path:sub(-4)=='.bak' and 0 or 1
                if not best or rank>bestRank or (rank==bestRank and valid.Revision>best.Revision) then
                    best,source,raw,bestRank=valid,path,body,rank
                end
            else damaged[#damaged+1]=path end
        end
    end
    return best,source,raw,damaged
end
-- Never replace an existing target unless its original bytes are preserved.
-- All writes are read back; a failed backup prevents the destructive write.
function R.write(read,write,path,body,decode,validate,exists,preserveOriginal)
    local decoded,newData=pcall(decode,body)
    local newOK,newValid=false,nil
    if decoded then newOK,newValid=pcall(validate,newData) end
    if not newOK or type(newValid)~='table' then return false,'Invalid new payload' end
    local function verified(target,text)
        local ok,result=pcall(write,target,text)
        if not ok or result==false then return false end
        local readOK,actual=pcall(read,target)
        return readOK and actual==text
    end
    local ok,old=pcall(read,path)
    if not ok or type(old)~='string' then
        if exists then
            local checked,present=pcall(exists,path)
            if not checked or present then return false,'Existing file could not be read safely' end
        end
    elseif old~=body then
        local parsed,data=pcall(decode,old)
        local checked,good=false,nil
        if parsed then checked,good=pcall(validate,data) end
        if not checked or type(good)~='table' then good=nil end
        local backup=path..(good and '.bak' or '.legacy')
        local found,prior=pcall(read,backup)
        if not good and found and type(prior)=='string' and prior~=old then
            return false,'Original damaged file already preserved; explicit recovery needed'
        end
        if good and preserveOriginal then
            local legacyOK,legacy=pcall(read,path..'.legacy')
            if not legacyOK or type(legacy)~='string' then
                if not verified(path..'.legacy',old) then return false,'Could not preserve legacy original' end
            end
        end
        local keepBackup=false
        if good and found and type(prior)=='string' then
            local priorOK,priorData=pcall(decode,prior)
            local validated,previous=false,nil
            if priorOK then validated,previous=pcall(validate,priorData) end
            keepBackup=validated and type(previous)=='table' and (tonumber(previous.Revision) or 0)>(tonumber(good.Revision) or 0)
        end
        if not keepBackup and prior~=old and not verified(backup,old) then return false,'Could not preserve original' end
    end
    if not verified(path,body) then return false,'Write verification failed' end
    return true
end
return R
