local _, ns = ...

-- One /sophiedebug <name> dispatcher instead of a separate slash command per feature. Each
-- feature file still owns its own debug function (SlashCmdList.SOPHIEXDEBUG) - only the dedicated
-- SLASH_ registration is skipped, looked up through this table and called directly instead.
-- Ported from the original build's consolidation of 39 separate per-feature debug commands into
-- one. ns.DEBUG_NAMES starts empty, same discipline as Features.lua's ns.FEATURES - an entry is
-- only added here once the matching feature file (with its real SOPHIEXDEBUG handler) is ported,
-- never ahead of that.
ns.DEBUG_NAMES = {
    selfbuff = "SOPHIESELFBUFFDEBUG",
    watchlist = "SOPHIEWATCHLISTDEBUG",
    kills = "SOPHIEKILLSDEBUG",
    hit = "SOPHIEHITDEBUG",
    heal = "SOPHIEHEALDEBUG",
    itemlink = "SOPHIEITEMLINKDEBUG",
    closecall = "SOPHIECLOSECALLDEBUG",
    death = "SOPHIEDEATHDEBUG",
    fightrecap = "SOPHIEFIGHTRECAPDEBUG",
    pvpflag = "SOPHIEPVPFLAGDEBUG",
    lite = "SOPHIELITEDEBUG",
    zonemap = "SOPHIEZONEMAPDEBUG",
    train = "SOPHIETRAINDEBUG",
    npc = "SOPHIENPCDEBUG",
    node = "SOPHIENODEDEBUG",
    worldboss = "SOPHIEWORLDBOSSDEBUG",
    progress = "SOPHIEPROGRESSDEBUG",
    profcooldown = "SOPHIEPROFCOOLDOWNDEBUG",
    worldbuff = "SOPHIEWORLDBUFFDEBUG",
    lockouts = "SOPHIELOCKOUTSDEBUG",
    goal = "SOPHIEGOALDEBUG",
    holiday = "SOPHIEHOLIDAYDEBUG",
    fact = "SOPHIEFACTDEBUG",
    zone = "SOPHIEZONEDEBUG",
    zonehistory = "SOPHIEZONEHISTORYDEBUG",
    summary = "SOPHIESUMMARYDEBUG",
    creature = "SOPHIECREATUREDEBUG",
    chat = "SOPHIECHATDEBUG",
    nemy = "SOPHIENEMYDEBUG",
    pvpsummary = "SOPHIEPVPSUMMARYDEBUG",
    keybind = "SOPHIEKEYBINDDEBUG",
    run = "SOPHIERUNDEBUG",
    talentinfo = "SOPHIETALENTINFODEBUG",
    emote = "SOPHIEEMOTEDEBUG",
    bet = "SOPHIEBETDEBUG",
    auctiondeals = "SOPHIEAUCTIONDEALSDEBUG",
    pvpstats = "SOPHIEPVPSTATSDEBUG",
    facts = "SOPHIEFACTINDEXDEBUG",
    lootroll = "SOPHIELOOTROLLDEBUG",
    langcheck = "SOPHIELANGCHECKDEBUG",
    feedback = "SOPHIEFEEDBACKDEBUG",
    preferences = "SOPHIEPREFERENCESDEBUG",
    anomaly = "SOPHIEANOMALYDEBUG",
    vendor = "SOPHIEVENDORDEBUG",
    lore = "SOPHIELOREDEBUG",
    prep = "SOPHIEPREPDEBUG",
    cluster = "SOPHIECLUSTERDEBUG",
    guildbank = "SOPHIEGUILDBANKDEBUG",
    ui = "SOPHIEUIDEBUG",
    instance = "SOPHIEINSTANCEDEBUG",
    relay = "SOPHIERELAYDEBUG",
    ahwatch = "SOPHIEAUCTIONFRIENDWATCHDEBUG",
    boss = "SOPHIEBOSSDEBUG",
    dungeonquests = "SOPHIEDUNGEONQUESTSDEBUG",
    dungeonloot = "SOPHIEDUNGEONLOOTDEBUG",
    console = "SOPHIECONSOLEDEBUG",
    legacy = "SOPHIELEGACYDEBUG",
    auctionapi = "SOPHIEAUCTIONAPIDEBUG",
    slots = "SOPHIESLOTSDEBUG",
    timing = "SOPHIETIMINGDEBUG",
    spellinfo = "SOPHIESPELLINFODEBUG",
    itemeffect = "SOPHIEITEMEFFECTDEBUG",
    realm = "SOPHIEREALMDEBUG",
    milestone = "SOPHIEMILESTONEDEBUG",
    pvprank = "SOPHIEPVPRANKDEBUG",
    worldpvpzone = "SOPHIEWORLDPVPZONEDEBUG",
    npcwatch = "SOPHIENPCWATCHDEBUG",
    weapondrop = "SOPHIEWEAPONDROPDEBUG",
    motd = "SOPHIEMOTDDEBUG",
    lfg = "SOPHIELFGDEBUG",
    talents = "SOPHIETALENTSDEBUG",
    trade = "SOPHIETRADEDEBUG",
    tradecheck = "SOPHIETRADECHECKDEBUG",
    -- debugDispatcherRegistrationSweep.test.js exists specifically to catch the gap where a
    -- feature has a real, documented "/sophiedebug <name>" command (e.g. ErrorCapture.lua's own
    -- self-heal message, Features.lua's sophieConnections entry) but the handler itself was never
    -- actually registered here and so was unreachable.
    connections = "SOPHIECONNECTIONSDEBUG",
    errors = "SOPHIEERRORSDEBUG",
    threat = "SOPHIETHREATDEBUG",
    abflag = "SOPHIEABFLAGDEBUG",
}

local function sortedNames()
    local names = {}
    for key in pairs(ns.DEBUG_NAMES) do names[#names + 1] = key end
    table.sort(names)
    return names
end

SLASH_SOPHIEDEBUG1 = "/sophiedebug"
SlashCmdList.SOPHIEDEBUG = function(input)
    local name, rest = (input or ""):match("^%s*(%S*)%s*(.-)%s*$")
    name = (name or ""):lower()
    if name == "" then
        print("|cff66ccffSophie:|r usage: /sophiedebug <name> - one of: " .. table.concat(sortedNames(), ", "))
        return
    end
    local handlerKey = ns.DEBUG_NAMES[name]
    local handler = handlerKey and SlashCmdList[handlerKey]
    if type(handler) ~= "function" then
        print("|cff66ccffSophie:|r no debug check named \"" .. name .. "\" - run /sophiedebug with no name to list them.")
        return
    end
    -- Some debug output (profession cooldowns, talent probes, etc.) is long enough to get cut off
    -- in the narrow in-game chat frame. Rather than a new command, this temporarily wraps the
    -- global print() for the duration
    -- of the handler call, capturing every line it emits (print still reaches chat as normal too -
    -- this is purely additive), then pushes the full transcript into the Console's existing
    -- "history" tab (ns.AppendConsoleHistory, same mechanism every real Sophie reply already uses),
    -- which has a wider, scrollable pane. print() is always restored, even if the handler errors.
    local captured = {}
    local realPrint = print
    _G.print = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
        table.insert(captured, table.concat(parts, " "))
        realPrint(...)
    end
    local ok, err = pcall(handler, rest)
    _G.print = realPrint
    if #captured > 0 and type(ns.AppendConsoleHistory) == "function" then
        ns.AppendConsoleHistory("sophie", string.format("[debug:%s]\n%s", name, table.concat(captured, "\n")))
    end
    if not ok then error(err, 0) end
end
