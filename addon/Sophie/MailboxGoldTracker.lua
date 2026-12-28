local _, ns = ...

-- Splits SessionRecap.lua's single "gold this session" number into two: gold that actually came
-- from combat/vendoring/repairs/etc, and gold collected from the mailbox (almost always an Auction
-- House sale payout in practice). A mailbox AH payout landing mid-session can make the plain
-- GetMoney() delta look wrong ("why does it say I lost gold when I just sold stuff") -
-- GetMoney()'s raw delta is never actually wrong (it's a true net-worth change), but lumping an
-- AH payout in with everyday spending reads confusingly.
--
-- Deliberately tracks "gold gained while the mailbox UI was open" rather than trying to parse each
-- mail's sender string against a localized, undocumented "Auction House" label - GetInboxText's
-- sender field for AH mail isn't a stable documented value across clients (confirmed via
-- warcraft.wiki.gg research), so this reads real ground truth (GetMoney() before/after the mailbox
-- was open) instead of pattern-matching something that could silently miss a differently-worded
-- client. Any OTHER gold mailed to the player (a guildmate's gift, a COD trade) also lands in this
-- same bucket - an honest, slightly broader "mailbox" label rather than a falsely-precise "AH" one.
-- Only counts INCREASES while the mailbox is open; paying mail postage/COD (a decrease) stays in
-- the "everything else" bucket in SessionRecap.lua, same as any other ordinary expense.

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.mailboxGold = type(db.mailboxGold) == "table" and db.mailboxGold or {}
    local s = db.mailboxGold
    s.mailboxGoldThisSession = type(s.mailboxGoldThisSession) == "number" and s.mailboxGoldThisSession or 0
    return s
end

local mailboxGoldThisSession

-- Gated behind PLAYER_ENTERING_WORLD from the start (not bare file-load time) - see
-- CompanionReactions.lua/EnemyNemesis.lua/EnemyPlayerAlert.lua's own header comments: UnitName
-- ("player") isn't reliably ready any earlier.
local function resetSessionCounterIfFreshLogin()
    local s = store()
    if not s then return end
    if type(IsReloadingUi) == "function" and IsReloadingUi() then
        mailboxGoldThisSession = s.mailboxGoldThisSession
        return
    end
    mailboxGoldThisSession = 0
    s.mailboxGoldThisSession = 0
end

ns.MailboxGoldThisSession = function() return mailboxGoldThisSession or 0 end

local initFrame = CreateFrame("Frame")
initFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
initFrame:SetScript("OnEvent", function(self, event)
    if event ~= "PLAYER_ENTERING_WORLD" then return end
    resetSessionCounterIfFreshLogin()
    self:UnregisterEvent("PLAYER_ENTERING_WORLD")
end)

local moneyAtMailOpen

local mailFrame = CreateFrame("Frame")
mailFrame:RegisterEvent("MAIL_SHOW")
mailFrame:RegisterEvent("MAIL_CLOSED")
mailFrame:SetScript("OnEvent", function(self, event)
    if not ns.FeatureEnabled("sessionRecap") then moneyAtMailOpen = nil; return end
    if event == "MAIL_SHOW" then
        local ok, money = pcall(GetMoney)
        moneyAtMailOpen = (ok and type(money) == "number") and money or nil
    elseif event == "MAIL_CLOSED" then
        if type(moneyAtMailOpen) == "number" then
            local ok, money = pcall(GetMoney)
            if ok and type(money) == "number" then
                local delta = money - moneyAtMailOpen
                if delta > 0 then
                    mailboxGoldThisSession = (mailboxGoldThisSession or 0) + delta
                    local s = store()
                    if s then s.mailboxGoldThisSession = mailboxGoldThisSession end
                end
            end
        end
        moneyAtMailOpen = nil
    end
end)
