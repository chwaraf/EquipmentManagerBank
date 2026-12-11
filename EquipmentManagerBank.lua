--[[
    EquipmentManagerBank (WoW Forever / Camelot / Modern Addon)
    Adds Outfitter-style bank options (Deposit/Withdraw) to the default Equipment Manager on right click.
--]]

EquipmentManagerBank = EquipmentManagerBank or {}
local EMB = EquipmentManagerBank

EMB.Title = "Equipment Manager Bank"
EMB.Version = "1.1.1"

-- Outfitter-style string definitions
EMB.Strings = {
    EquipSet = "Equip",
    Deposit = "Deposit",
    Withdraw = "Withdraw",
    DepositUnique = "Deposit Unique",
    WithdrawUnique = "Withdraw Unique",
    DepositOther = "Deposit Other",
    WithdrawOther = "Withdraw Other",
    DepositAll = "Deposit All",
    TooltipEquip = "Left-click: Equip this set.",
    TooltipManagerRightClick = "Right-click: Open set and bank options.",
    TooltipBankRequired = "Bank actions are available only while a bank is open.",
    TooltipActionBarRightClick = "At the bank, right-click: Withdraw this set if banked; otherwise deposit unique items from bags.",
    TooltipActionBarModifiedRightClick = "At the bank, Ctrl+Shift+right-click: Transfer other-set items (withdraw if banked; otherwise deposit from bags).",
    WithdrawAll = "Withdraw All",
    DepositFullError = "Can't deposit %s because all bank bags are full",
    WithdrawFullError = "Can't withdraw %s because all bags are full",
    MustBeAtBank = "You must have your bank open to use bank options",
    NoItemsToDeposit = "No items in set '%s' to deposit.",
    NoUniqueItems = "No unique items in set '%s' to deposit.",
    NoUniqueBagItems = "No unique items in the bags for set '%s' to deposit.",
    NoItemsToWithdraw = "No items in set '%s' found in the bank.",
    NoUniqueItemsToWithdraw = "No unique items in set '%s' found in the bank.",
    NoOtherSetItems = "No items for other sets found in the bank or your bags.",
    Depositing = "Depositing %d %s for '%s' to bank...",
    Withdrawing = "Withdrawing %d %s for '%s' from bank...",
    DepositingOtherSets = "Depositing %d items for other sets to bank...",
    WithdrawingOtherSets = "Withdrawing %d items for other sets from bank...",
    TransferInterruptedBankClosed = "Bank was closed. Item transfers stopped.",
    TransferInterruptedCombat = "Entered combat. Item transfers stopped.",
}

-- Logging helper
local function PrintMessage(msg)
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cff00ccff[EquipmentBank]|r " .. tostring(msg))
    end
end

-------------------------------------------------------------------------------
-- Compatibility Layer: Container APIs & Locations
-------------------------------------------------------------------------------

local Container = {}
do
    local c = C_Container
    Container.GetNumSlots = function(bag)
        if c and c.GetContainerNumSlots then return c.GetContainerNumSlots(bag) end
        if GetContainerNumSlots then return GetContainerNumSlots(bag) end
        return 0
    end
    Container.GetItemID = function(bag, slot)
        if c and c.GetContainerItemID then return c.GetContainerItemID(bag, slot) end
        if GetContainerItemID then return GetContainerItemID(bag, slot) end
        return nil
    end
    Container.GetItemLink = function(bag, slot)
        if c and c.GetContainerItemLink then return c.GetContainerItemLink(bag, slot) end
        if GetContainerItemLink then return GetContainerItemLink(bag, slot) end
        return nil
    end
    Container.GetItemInfo = function(bag, slot)
        if c and c.GetContainerItemInfo then return c.GetContainerItemInfo(bag, slot) end
        if GetContainerItemInfo then
            local icon, count, locked, quality, readable, lootable, link = GetContainerItemInfo(bag, slot)
            if icon then
                return { iconFileID = icon, stackCount = count, isLocked = locked, quality = quality, hyperlink = link }
            end
        end
        return nil
    end
    Container.PickupItem = function(bag, slot)
        if c and c.PickupContainerItem then return c.PickupContainerItem(bag, slot) end
        if PickupContainerItem then return PickupContainerItem(bag, slot) end
    end
    Container.GetNumFreeSlots = function(bag)
        if c and c.GetContainerNumFreeSlots then return c.GetContainerNumFreeSlots(bag) end
        if GetContainerNumFreeSlots then return GetContainerNumFreeSlots(bag) end
        return 0, 0
    end
end
EMB.Container = Container

-- Unpack packed item location from C_EquipmentSet.GetItemLocations()
local function UnpackLocation(location)
    if not location or location <= 1 then
        return false, false, false, 0, 0, 0
    end

    if EquipmentManager_GetLocationData then
        local data = EquipmentManager_GetLocationData(location)
        if data and not TableIsEmpty(data) then
            local bankBag = data.isBags and data.bag or (BANK_CONTAINER or -1)
            return data.isPlayer or false, data.isBank or false, data.isBags or false, data.slot or 0, data.bag or 0, bankBag
        end
    end

    if EquipmentManager_UnpackLocation then
        local player, bank, bags, _, slot, bag = EquipmentManager_UnpackLocation(location)
        local bankBag = bags and bag or (BANK_CONTAINER or -1)
        return player or false, bank or false, bags or false, slot or 0, bag or 0, bankBag
    end

    -- Bitwise mask fallback (standard WoW retail/mainline bitmask)
    local isPlayer = bit.band(location, 0x00010000) ~= 0
    local isBank = bit.band(location, 0x00020000) ~= 0
    local isBags = bit.band(location, 0x00040000) ~= 0

    local slot = location
    if isPlayer then slot = slot - 0x00010000
    elseif isBank then slot = slot - 0x00020000 end

    local bag = 0
    if isBags then
        slot = slot - 0x00040000
        bag = bit.rshift(slot, 8)
        slot = slot - bit.lshift(bag, 8)
        if isBank then
            bag = bag + (ITEM_INVENTORY_BANK_BAG_OFFSET or 5)
        end
    end

    local bankBag = isBags and bag or (BANK_CONTAINER or -1)
    return isPlayer, isBank, isBags, slot, bag, bankBag
end
EMB.UnpackLocation = UnpackLocation

-------------------------------------------------------------------------------
-- Item Identity: random-enchant variants & per-set variant memory
-------------------------------------------------------------------------------
-- Random-enchant items ("Ivory Wand of the Eagle" vs "Ivory Wand of the
-- Elder") share one base item ID, so matching on itemID alone mixes them
-- up. The equipment set API only exposes base IDs, so variant identity is
-- derived from item links (ID + display name) and remembered per set.

-- Base item ID from an item link, or nil. Returns a number so it can be
-- compared directly with the numeric IDs the set APIs return.
local function GetItemIDFromLink(link)
    if type(link) ~= "string" then return nil end
    local id = string.match(link, "|Hitem:(%d+)")
    return id and tonumber(id) or nil
end

-- Variant identity for an item link: base item ID plus the display name
-- (which includes the random-enchant suffix). Names are read straight from
-- the link, so no item-info cache lookups are needed. Returns nil when the
-- link is missing or unreadable; callers then fall back to the item ID.
-- Variant identity: prefer the random-property/suffix field from the item
-- string. Suffix is field 7 of the full itemstring, i.e. field 6 after the
-- item ID (modern/classic format: enchant, gem1..gem4, suffix, unique, ...);
-- vanilla-era links (enchant, suffix, unique) use field 2. Unlike the
-- display name it survives clients with broken or empty link names and is
-- stable across languages. Falls back to the name, then to ID-only.
local function GetItemVariantKey(link)
    if type(link) ~= "string" or link == "" then return nil end
    local itemID, args = string.match(link, "|Hitem:(%d+):([^|]*)")
    if not itemID then return nil end
    local suffix = nil
    if args and args ~= "" then
        -- Split preserving empty fields (empty gem slots are positional).
        local fields = {}
        local pos = 1
        while pos <= #args + 1 do
            local sep = string.find(args, ":", pos, true) or (#args + 1)
            fields[#fields + 1] = string.sub(args, pos, sep - 1)
            pos = sep + 1
        end
        if #fields >= 6 then
            suffix = tonumber(fields[6]) or fields[6]
        elseif #fields >= 2 then
            suffix = tonumber(fields[2]) or fields[2]
        end
    end
    local name = string.match(link, "|h%[(.+)%]|h")
    if suffix ~= nil then
        return itemID .. "|s" .. tostring(suffix) .. (name and ("|" .. name) or "")
    end
    if name and name ~= "" then
        return itemID .. "|" .. name
    end
    return nil
end

-- Does a bag/bank slot hold the expected item? The variant is verified when
-- known; without one any copy of the same item ID counts.
local function SlotHoldsItem(bag, slot, itemID, variantKey)
    if not bag or not slot or Container.GetItemID(bag, slot) ~= itemID then return false end
    if variantKey then
        return GetItemVariantKey(Container.GetItemLink(bag, slot)) == variantKey
    end
    return true
end

-- Does an equipped inventory slot hold the expected item?
local function InventorySlotHoldsItem(invSlot, itemID, variantKey)
    if not invSlot or GetInventoryItemID("player", invSlot) ~= itemID then return false end
    if variantKey then
        return GetItemVariantKey(GetInventoryItemLink("player", invSlot)) == variantKey
    end
    return true
end

-- Per-set variant memory, stored in SavedVariables. Keyed by player and set
-- ID because both are only unique per character. Learned from the set's own
-- bank transfers and equip swaps; closes the gap left by C_EquipmentSet,
-- which never reveals which variant a set was saved with.
local function GetVariantMemory()
    if type(EquipmentManagerBankDB) ~= "table" then return nil end
    local playerKey = ((UnitName and UnitName("player")) or "?") .. "-" .. ((GetRealmName and GetRealmName()) or "?")
    local byPlayer = EquipmentManagerBankDB.VariantMemory
    if type(byPlayer) ~= "table" then
        byPlayer = {}
        EquipmentManagerBankDB.VariantMemory = byPlayer
    end
    local bySet = byPlayer[playerKey]
    if type(bySet) ~= "table" then
        bySet = {}
        byPlayer[playerKey] = bySet
    end
    return bySet
end

local function RecordSetVariant(setID, invSlot, variantKey)
    if not setID or not invSlot or not variantKey then return end
    local bySet = GetVariantMemory()
    if bySet then
        bySet[setID] = bySet[setID] or {}
        bySet[setID][invSlot] = variantKey
    end
end

local function GetSetVariant(setID, invSlot)
    if not setID or not invSlot then return nil end
    local bySet = GetVariantMemory()
    local perSet = bySet and bySet[setID]
    return perSet and perSet[invSlot] or nil
end

-- Drop remembered variants for sets that no longer exist (IDs can be reused
-- when sets are recreated).
local function PruneVariantMemory()
    local bySet = GetVariantMemory()
    if not bySet or not (C_EquipmentSet and C_EquipmentSet.GetEquipmentSetIDs) then return end
    local valid = {}
    for _, setID in ipairs(C_EquipmentSet.GetEquipmentSetIDs() or {}) do
        valid[setID] = true
    end
    for setID in pairs(bySet) do
        if not valid[setID] then
            bySet[setID] = nil
        end
    end
end

-- Remember which variant each equipped slot holds for a set right after it
-- was equipped (the equipment manager resolves variants when swapping).
local function SnapshotEquippedVariants(setID)
    if not setID or not (C_EquipmentSet and C_EquipmentSet.GetItemIDs) then return end
    local ok, itemIDs = pcall(C_EquipmentSet.GetItemIDs, setID)
    if not ok or not itemIDs then return end
    for invSlot = 1, 19 do
        local itemID = itemIDs[invSlot]
        if itemID and itemID > 1 and GetInventoryItemID("player", invSlot) == itemID then
            local variantKey = GetItemVariantKey(GetInventoryItemLink("player", invSlot))
            if variantKey then
                RecordSetVariant(setID, invSlot, variantKey)
            end
        end
    end
end

-- Equip attribution: the addon remembers which set it last triggered an
-- equip for, so the EQUIPMENT_SWAP_FINISHED snapshot lands on that set.
local lastEquipSetID = nil
local lastEquipSetAt = 0
local equipIntentAt = {} -- [setID] = time of last equip intent

local function NoteSetEquipIntent(setID)
    lastEquipSetID = setID
    lastEquipSetAt = (GetTime and GetTime()) or 0
    if setID then
        equipIntentAt[setID] = lastEquipSetAt
    end
end

-- Who owns the copy currently sitting in an equipped slot when two sets want
-- the same item ID there and no stronger signal (variant memory, worn flag,
-- recorded location) settles it? Pure function of global state so every set
-- resolves to a DIFFERENT copy: the equipped copy can only satisfy one set,
-- container copies the rest. Order of authority:
--   1. worn flags (isEquipped),
--   2. equip intent (which set this addon/UI equipped most recently),
--   3. deterministic fallback: the lower set ID keeps container copies.
local function DecideEquippedOwner(setID, invSlot, itemID)
    if not (C_EquipmentSet and C_EquipmentSet.GetEquipmentSetIDs and C_EquipmentSet.GetItemIDs) then
        return nil
    end
    local contender = nil
    for _, otherID in ipairs(C_EquipmentSet.GetEquipmentSetIDs() or {}) do
        if otherID ~= setID then
            local okO, otherIDs = pcall(C_EquipmentSet.GetItemIDs, otherID)
            if okO and otherIDs and otherIDs[invSlot] == itemID then
                contender = contender or otherID
            end
        end
    end
    if not contender then return nil end

    local okM, _, _, _, meWorn = pcall(C_EquipmentSet.GetEquipmentSetInfo, setID)
    if okM and meWorn then return "me" end
    local okC, _, _, _, contenderWorn = pcall(C_EquipmentSet.GetEquipmentSetInfo, contender)
    if okC and contenderWorn then return "other" end

    local meIntent, contenderIntent = equipIntentAt[setID], equipIntentAt[contender]
    if meIntent and contenderIntent then
        if meIntent > contenderIntent then return "me" end
        return "other"
    elseif meIntent then
        return "me"
    elseif contenderIntent then
        return "other"
    end

    if setID < contender then return "other" end
    return "me"
end

-- Variant claims from other sets: variants that another set is known to use
-- (from its own remembered transfers/equips), plus variants currently
-- sitting where another set recorded an item in a bag or bank slot.
-- Equipped-slot pointers of other sets are ignored on purpose: equipment
-- sets only record "equipped when saved", which says nothing about which
-- variant is equipped now.
local function GetOtherSetClaimedVariants(setID)
    local claims = {}
    if C_EquipmentSet and C_EquipmentSet.GetEquipmentSetIDs
        and C_EquipmentSet.GetItemIDs and C_EquipmentSet.GetItemLocations then
        for _, otherID in ipairs(C_EquipmentSet.GetEquipmentSetIDs() or {}) do
            if otherID ~= setID then
                local ok, itemIDs, locations = pcall(function()
                    return C_EquipmentSet.GetItemIDs(otherID), C_EquipmentSet.GetItemLocations(otherID)
                end)
                if ok and itemIDs and locations then
                    for invSlot = 1, 19 do
                        local itemID = itemIDs[invSlot]
                        if itemID and itemID > 1 then
                            local loc = locations[invSlot]
                            if loc and loc > 1 then
                                local isPlayer, isBank, isBags, slot, bag, bankBag = UnpackLocation(loc)
                                if not isPlayer and slot then
                                    local link = nil
                                    if isBank then
                                        link = Container.GetItemLink(bankBag or bag, slot)
                                    elseif isBags then
                                        link = Container.GetItemLink(bag, slot)
                                    end
                                    if link and GetItemIDFromLink(link) == itemID then
                                        local variantKey = GetItemVariantKey(link)
                                        if variantKey then
                                            claims[variantKey] = true
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    local bySet = GetVariantMemory()
    if bySet then
        for otherID, perSet in pairs(bySet) do
            if otherID ~= setID then
                for _, variantKey in pairs(perSet) do
                    claims[variantKey] = true
                end
            end
        end
    end
    return claims
end

-------------------------------------------------------------------------------
-- Bank State Tracking & Bag Enumeration
-------------------------------------------------------------------------------

local isBankFrameOpen = false

local function IsBankOpen()
    if BankFrame and BankFrame:IsShown() then return true end
    if AccountBankPanel and AccountBankPanel:IsShown() then return true end
    return isBankFrameOpen
end
EMB.IsBankOpen = IsBankOpen

local function GetPlayerBags()
    local bags = { 0 }
    local maxBag = NUM_BAG_SLOTS or 4
    for b = 1, maxBag do
        local slots = Container.GetNumSlots(b)
        if slots and slots > 0 then
            table.insert(bags, b)
        end
    end
    return bags
end
EMB.GetPlayerBags = GetPlayerBags

local function GetBankBags()
    local bankBags = {}
    local seen = {}

    -- 1. Query C_Bank purchased tabs (Forever / Camelot Character tabs 6..14)
    if C_Bank and C_Bank.FetchPurchasedBankTabData and Enum and Enum.BankType and Enum.BankType.Character then
        local ok, tabs = pcall(C_Bank.FetchPurchasedBankTabData, Enum.BankType.Character)
        if ok and tabs then
            for _, tabData in ipairs(tabs) do
                local bagID = tabData.ID or tabData.bagID or (type(tabData) == "number" and tabData)
                if type(bagID) == "number" and not seen[bagID] then
                    local slots = Container.GetNumSlots(bagID)
                    if slots and slots > 0 then
                        seen[bagID] = true
                        table.insert(bankBags, bagID)
                    end
                end
            end
        end
    end

    -- 2. Classic/Wrath main bank container (-1 / BANK_CONTAINER)
    local mainBank = BANK_CONTAINER or (Enum and Enum.BagIndex and Enum.BagIndex.Bank) or -1
    local numSlots = Container.GetNumSlots(mainBank)
    if numSlots and numSlots > 0 and not seen[mainBank] then
        seen[mainBank] = true
        table.insert(bankBags, mainBank)
    end

    -- 3. Camelot / Modern CharacterBankTab IDs (bag IDs 6..14)
    for b = 6, 14 do
        if not seen[b] then
            local slots = Container.GetNumSlots(b)
            if slots and slots > 0 then
                seen[b] = true
                table.insert(bankBags, b)
            end
        end
    end

    -- 4. Classic equipped bank bags (usually bags 5..11)
    local startBag = (NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4) + 1
    local endBag = startBag + (NUM_BANKBAGSLOTS or 7)
    for b = startBag, endBag do
        if not seen[b] then
            local slots = Container.GetNumSlots(b)
            if slots and slots > 0 then
                seen[b] = true
                table.insert(bankBags, b)
            end
        end
    end

    return bankBags
end
EMB.GetBankBags = GetBankBags

-- Finds all available empty slots in the bank (general inventory bags only)
local function GetEmptyBankSlots()
    local emptySlots = {}
    local bankBags = GetBankBags()
    for _, bagID in ipairs(bankBags) do
        local numSlots = Container.GetNumSlots(bagID)
        if numSlots and numSlots > 0 then
            local _, bagType = Container.GetNumFreeSlots(bagID)
            -- Only use general bags (bagType 0 or nil), not profession/specialty bags
            if not bagType or bagType == 0 then
                for slot = 1, numSlots do
                    local itemID = Container.GetItemID(bagID, slot)
                    if not itemID then
                        local info = Container.GetItemInfo(bagID, slot)
                        if not (info and info.isLocked) then
                            table.insert(emptySlots, { bag = bagID, slot = slot })
                        end
                    end
                end
            end
        end
    end
    return emptySlots
end
EMB.GetEmptyBankSlots = GetEmptyBankSlots

-- Finds all available empty slots in player bags (general inventory only)
local function GetEmptyPlayerBagSlots()
    local emptySlots = {}
    local playerBags = GetPlayerBags()
    for _, bagID in ipairs(playerBags) do
        local numSlots = Container.GetNumSlots(bagID)
        if numSlots and numSlots > 0 then
            local _, bagType = Container.GetNumFreeSlots(bagID)
            if not bagType or bagType == 0 then
                for slot = 1, numSlots do
                    local itemID = Container.GetItemID(bagID, slot)
                    if not itemID then
                        local info = Container.GetItemInfo(bagID, slot)
                        if not (info and info.isLocked) then
                            table.insert(emptySlots, { bag = bagID, slot = slot })
                        end
                    end
                end
            end
        end
    end
    return emptySlots
end
EMB.GetEmptyPlayerBagSlots = GetEmptyPlayerBagSlots

-------------------------------------------------------------------------------
-- Equipment Set Discovery
-------------------------------------------------------------------------------

-- Equipped-slot claims: for every other set that is currently equipped
-- (isEquipped) and wants the same item ID in one of our set's slots, the
-- equipped copy belongs to that set. Map: invSlot -> variantKey.
local function GetOtherSetEquippedClaims(setID)
    local claims = {}
    if not (C_EquipmentSet and C_EquipmentSet.GetEquipmentSetIDs and C_EquipmentSet.GetItemIDs) then
        return claims
    end
    local ok, myIDs = pcall(C_EquipmentSet.GetItemIDs, setID)
    if not ok or not myIDs then return claims end
    for _, otherID in ipairs(C_EquipmentSet.GetEquipmentSetIDs() or {}) do
        if otherID ~= setID then
            local okInfo, _, _, _, otherEquipped = pcall(C_EquipmentSet.GetEquipmentSetInfo, otherID)
            if okInfo and otherEquipped then
                local okOther, otherIDs = pcall(C_EquipmentSet.GetItemIDs, otherID)
                if okOther and otherIDs then
                    for invSlot = 1, 19 do
                        local itemID = myIDs[invSlot]
                        if itemID and itemID > 1 and otherIDs[invSlot] == itemID
                            and GetInventoryItemID("player", invSlot) == itemID then
                            local variantKey = GetItemVariantKey(GetInventoryItemLink("player", invSlot))
                            if variantKey then
                                claims[invSlot] = variantKey
                            end
                        end
                    end
                end
            end
        end
    end
    return claims
end

local function GetSetItems(setID)
    local items = {}
    if not (C_EquipmentSet and C_EquipmentSet.GetItemIDs) then
        return items
    end

    local okIDs, itemIDs = pcall(C_EquipmentSet.GetItemIDs, setID)
    if not okIDs or not itemIDs then return items end
    local locations = nil
    if C_EquipmentSet.GetItemLocations then
        local okLocs, locs = pcall(C_EquipmentSet.GetItemLocations, setID)
        if okLocs then locations = locs end
    end

    local usedBagSlots = {} -- prevent double-matching identical items to same physical slot
    local claims = nil -- lazy: variants claimed by other sets
    local equippedClaims = nil -- lazy: equipped copies owned by other equipped sets
    local myIsEquipped = false
    if C_EquipmentSet.GetEquipmentSetInfo then
        local okInfo, _, _, _, isEq = pcall(C_EquipmentSet.GetEquipmentSetInfo, setID)
        if okInfo then
            myIsEquipped = isEq and true or false
        end
    end

    for invSlot = 1, 19 do
        local itemID = itemIDs[invSlot]
        if itemID and itemID > 1 then
            local expectedVariant = GetSetVariant(setID, invSlot)
            local candidates = {}

            -- 1. The bag/bank slot (or equipped slot) where the set recorded
            --    this item. Only counts while it still holds a matching item.
            local loc = locations and locations[invSlot]
            if loc and loc > 1 then
                local isPlayer, isBank, isBags, slot, bag, bankBag = UnpackLocation(loc)
                if isPlayer then
                    if GetInventoryItemID("player", invSlot) == itemID then
                        local link = GetInventoryItemLink("player", invSlot)
                        table.insert(candidates, {
                            locationType = "player",
                            slot = invSlot,
                            link = link,
                            variantKey = GetItemVariantKey(link),
                            -- Only certain while this set is actually worn;
                            -- saved "equipped" pointers go stale when another
                            -- outfit (with a different wand variant) is worn.
                            confident = myIsEquipped,
                        })
                    end
                elseif isBank then
                    local targetBag = bankBag
                    if targetBag and slot and Container.GetItemID(targetBag, slot) == itemID then
                        local link = Container.GetItemLink(targetBag, slot)
                        table.insert(candidates, {
                            locationType = "bank",
                            bag = targetBag,
                            slot = slot,
                            link = link,
                            variantKey = GetItemVariantKey(link),
                            confident = true,
                        })
                    end
                elseif isBags then
                    if bag and slot and Container.GetItemID(bag, slot) == itemID then
                        local link = Container.GetItemLink(bag, slot)
                        table.insert(candidates, {
                            locationType = "bag",
                            bag = bag,
                            slot = slot,
                            link = link,
                            variantKey = GetItemVariantKey(link),
                            confident = true,
                        })
                    end
                end
            end

            -- 2. Fallback: equipped slot directly.
            local hasRecordedPlayer = false
            for _, cand in ipairs(candidates) do
                if cand.locationType == "player" then
                    hasRecordedPlayer = true
                    break
                end
            end
            if not hasRecordedPlayer and GetInventoryItemID("player", invSlot) == itemID then
                local link = GetInventoryItemLink("player", invSlot)
                table.insert(candidates, {
                    locationType = "player",
                    slot = invSlot,
                    link = link,
                    variantKey = GetItemVariantKey(link),
                    confident = myIsEquipped,
                })
            end

            -- 3. Fallback: collect bank copies (bank must be open).
            if IsBankOpen() then
                for _, b in ipairs(GetBankBags()) do
                    local nSlots = Container.GetNumSlots(b)
                    for s = 1, nSlots do
                        local key = b .. ":" .. s
                        if not usedBagSlots[key] and Container.GetItemID(b, s) == itemID then
                            local link = Container.GetItemLink(b, s)
                            table.insert(candidates, {
                                locationType = "bank",
                                bag = b,
                                slot = s,
                                link = link,
                                variantKey = GetItemVariantKey(link),
                            })
                        end
                    end
                end
            end

            -- 4. Fallback: collect player bag copies.
            for _, b in ipairs(GetPlayerBags()) do
                local nSlots = Container.GetNumSlots(b)
                for s = 1, nSlots do
                    local key = b .. ":" .. s
                    if not usedBagSlots[key] and Container.GetItemID(b, s) == itemID then
                        local link = Container.GetItemLink(b, s)
                        table.insert(candidates, {
                            locationType = "bag",
                            bag = b,
                            slot = s,
                            link = link,
                            variantKey = GetItemVariantKey(link),
                        })
                    end
                end
            end

            -- Pick the candidate that actually belongs to this set. Candidates
            -- are gathered in priority order (recorded location, equipped,
            -- bank, bags), so the first survivor wins.
            local chosen = nil
            local confident = false
            if expectedVariant then
                -- The remembered variant (learned from this set's own
                -- transfers and equip swaps) is the strongest signal.
                for _, cand in ipairs(candidates) do
                    if cand.variantKey == expectedVariant then
                        chosen = cand
                        confident = true
                        break
                    end
                end
            end
            if not chosen and myIsEquipped then
                -- This set is currently worn: the equipped copy is its own.
                for _, cand in ipairs(candidates) do
                    if cand.locationType == "player" then
                        chosen = cand
                        confident = true
                        break
                    end
                end
            end
            if not chosen and #candidates > 0 then
                -- Separate container copies from the equipped copy. A set that
                -- is not worn must not claim the wand the player is wearing:
                -- that copy almost always belongs to whichever outfit IS worn.
                local containerPool = {}
                local equippedPool = {}
                for _, cand in ipairs(candidates) do
                    if cand.locationType == "player" then
                        equippedClaims = equippedClaims or GetOtherSetEquippedClaims(setID)
                        if equippedClaims[invSlot] and equippedClaims[invSlot] == cand.variantKey then
                            -- Owned by another currently-worn set; skip it.
                        else
                            table.insert(equippedPool, cand)
                        end
                    else
                        table.insert(containerPool, cand)
                    end
                end

                -- Exclusive cross-set assignment: when another set also wants
                -- this item ID in this slot and no worn flag settles it, the
                -- equipped copy belongs to exactly one of the two sets.
                if #equippedPool > 0 then
                    local owner = DecideEquippedOwner(setID, invSlot, itemID)
                    if owner == "other" then
                        equippedPool = {}
                    elseif owner == "me" then
                        chosen = equippedPool[1]
                        confident = true
                    end
                end

                if not chosen then
                    local pool = {}
                    if myIsEquipped then
                        -- Worn set: its own equipped copies come first.
                        for _, cand in ipairs(equippedPool) do
                            table.insert(pool, cand)
                        end
                    end
                    for _, cand in ipairs(containerPool) do
                        table.insert(pool, cand)
                    end
                    if not myIsEquipped then
                        -- Not worn: equipped copy only as a last resort.
                        for _, cand in ipairs(equippedPool) do
                            table.insert(pool, cand)
                        end
                    end

                    if #pool == 1 then
                        chosen = pool[1]
                        -- Only one possible copy left: unambiguous.
                        confident = true
                    elseif #pool > 1 then
                        -- Several copies of the same item ID exist (e.g. two
                        -- wand variants). Prefer copies no other set uses.
                        claims = claims or GetOtherSetClaimedVariants(setID)
                        local preferred = {}
                        for _, cand in ipairs(pool) do
                            if not (cand.variantKey and claims[cand.variantKey]) then
                                table.insert(preferred, cand)
                            end
                        end
                        if #preferred > 0 and #preferred < #pool then
                            chosen = preferred[1]
                            confident = true
                        else
                            chosen = pool[1]
                        end
                    end
                end
            end

            if chosen and chosen.confident then
                -- Recorded locations are Blizzard's own per-set item pointers;
                -- a pick backed by one (or by being worn) is certain.
                confident = true
            end

            if chosen then
                if chosen.locationType ~= "player" then
                    usedBagSlots[chosen.bag .. ":" .. chosen.slot] = true
                end
                table.insert(items, {
                    invSlot = invSlot,
                    itemID = itemID,
                    variantKey = chosen.variantKey,
                    variantConfident = confident and chosen.variantKey ~= nil,
                    locationType = chosen.locationType,
                    bag = chosen.bag,
                    slot = chosen.slot,
                    link = chosen.link,
                })
            else
                table.insert(items, {
                    invSlot = invSlot,
                    itemID = itemID,
                    locationType = "missing",
                })
            end
        end
    end

    return items
end
EMB.GetSetItems = GetSetItems

-------------------------------------------------------------------------------
-- Async Throttled Transfer Queue Engine
-------------------------------------------------------------------------------

local transferQueue = {}
local isTransferring = false
local transferTicker = nil

local function CancelTransfers(reason)
    if #transferQueue > 0 or isTransferring then
        transferQueue = {}
        isTransferring = false
        if transferTicker then
            transferTicker:Cancel()
            transferTicker = nil
        end
        ClearCursor()
        if reason then
            PrintMessage(reason)
        end
    end
end
EMB.CancelTransfers = CancelTransfers

local function ProcessNextTransfer()
    if #transferQueue == 0 then
        isTransferring = false
        if transferTicker then
            transferTicker:Cancel()
            transferTicker = nil
        end
        ClearCursor()
        return
    end

    if not IsBankOpen() then
        CancelTransfers(EMB.Strings.TransferInterruptedBankClosed)
        return
    end

    if UnitAffectingCombat("player") then
        CancelTransfers(EMB.Strings.TransferInterruptedCombat)
        return
    end

    local action = table.remove(transferQueue, 1)
    if not action then return end

    -- Verify the source still holds the expected item before moving it. This
    -- guards against moving the wrong random-enchant variant when items have
    -- shifted around between queueing and execution.
    local sourceHoldsExpected = false
    if action.actionType == "BAG_TO_BANK" or action.actionType == "BANK_TO_BAG" then
        sourceHoldsExpected = SlotHoldsItem(action.fromBag, action.fromSlot, action.itemID, action.variantKey)
    elseif action.actionType == "EQUIP_TO_BANK" then
        sourceHoldsExpected = InventorySlotHoldsItem(action.invSlot, action.itemID, action.variantKey)
    end

    ClearCursor()

    if sourceHoldsExpected then
        if action.actionType == "BAG_TO_BANK" or action.actionType == "BANK_TO_BAG" then
            Container.PickupItem(action.fromBag, action.fromSlot)
            if CursorHasItem() then
                Container.PickupItem(action.toBag, action.toSlot)
                ClearCursor()
                if action.variantConfident then
                    RecordSetVariant(action.setID, action.invSlot, action.variantKey)
                end
            end
        elseif action.actionType == "EQUIP_TO_BANK" then
            PickupInventoryItem(action.invSlot)
            if CursorHasItem() then
                Container.PickupItem(action.toBag, action.toSlot)
                ClearCursor()
                if action.variantConfident then
                    RecordSetVariant(action.setID, action.invSlot, action.variantKey)
                end
            end
        end
    end
end

local function StartTransfers(actions, summaryMessage)
    if not actions or #actions == 0 then return end

    for _, act in ipairs(actions) do
        table.insert(transferQueue, act)
    end

    if summaryMessage then
        PrintMessage(summaryMessage)
    end

    if not isTransferring then
        isTransferring = true
        if C_Timer and C_Timer.NewTicker then
            transferTicker = C_Timer.NewTicker(0.08, ProcessNextTransfer)
        else
            -- Fallback loop using C_Timer.After
            local function RunNext()
                if isTransferring then
                    ProcessNextTransfer()
                    if isTransferring and #transferQueue > 0 then
                        C_Timer.After(0.08, RunNext)
                    end
                end
            end
            RunNext()
        end
    end
end

-------------------------------------------------------------------------------
-- Bank Operations (Outfitter parity)
-------------------------------------------------------------------------------

-- Matchable identities for a set's items. Random-enchant variants are
-- distinguished by variant key when one is known; otherwise the bare item
-- ID is used, meaning any variant of that item may satisfy the set.
local function GetSetItemKeys(setID)
    local keys = {}
    for _, item in ipairs(GetSetItems(setID)) do
        if item.variantKey then
            keys[item.variantKey] = true
        else
            keys[tostring(item.itemID)] = true
        end
    end
    return keys
end

-- True when an item (item ID + optional variant key) is referenced by a key
-- map. Items with an unknown variant match the bare ID entries.
local function KeyMapHasItem(keys, itemID, variantKey)
    if variantKey and keys[variantKey] then return true end
    return keys[tostring(itemID)] == true
end

-- Union of the matchable identities used by every set except setID.
local function GetOtherSetKeys(setID)
    local keys = {}
    if not (C_EquipmentSet and C_EquipmentSet.GetEquipmentSetIDs) then
        return keys
    end
    for _, otherID in ipairs(C_EquipmentSet.GetEquipmentSetIDs() or {}) do
        if otherID ~= setID then
            local otherKeys = GetSetItemKeys(otherID)
            for key in pairs(otherKeys) do
                keys[key] = true
            end
        end
    end
    return keys
end

-- Identities used by other sets but not by the given set. A set slot whose
-- variant is unknown conservatively claims every variant of that item ID;
-- a known variant only claims its exact variant, so two sets using
-- different random-enchant variants of one item stay independent.
local function GetOtherSetOnlyKeys(setID)
    local keys = GetOtherSetKeys(setID)
    for _, item in ipairs(GetSetItems(setID)) do
        if item.variantKey then
            keys[item.variantKey] = nil
        else
            local bareID = tostring(item.itemID)
            keys[bareID] = nil
            for key in pairs(keys) do
                if string.match(key, "^(%d+)") == bareID then
                    keys[key] = nil
                end
            end
        end
    end
    return keys
end

-- Union of the matchable identities used by every equipment set.
local function GetAllSetKeys()
    local keys = {}
    if not (C_EquipmentSet and C_EquipmentSet.GetEquipmentSetIDs) then
        return keys
    end
    for _, setID in ipairs(C_EquipmentSet.GetEquipmentSetIDs() or {}) do
        local setKeys = GetSetItemKeys(setID)
        for key in pairs(setKeys) do
            keys[key] = true
        end
    end
    return keys
end

-- Deposit this set's items from equipped slots and player bags.
function EMB.DepositSet(setID, uniqueOnly)
    if not IsBankOpen() then
        PrintMessage(EMB.Strings.MustBeAtBank)
        return
    end

    local setName = (C_EquipmentSet.GetEquipmentSetInfo and C_EquipmentSet.GetEquipmentSetInfo(setID)) or "Set"
    local items = GetSetItems(setID)
    local otherSetKeys = uniqueOnly and GetOtherSetKeys(setID) or {}

    local toDeposit = {}
    for _, item in ipairs(items) do
        local isUnique = not KeyMapHasItem(otherSetKeys, item.itemID, item.variantKey)
        if not uniqueOnly or isUnique then
            if item.locationType == "player"
                and InventorySlotHoldsItem(item.slot, item.itemID, item.variantKey) then
                table.insert(toDeposit, {
                    actionType = "EQUIP_TO_BANK",
                    setID = setID,
                    invSlot = item.slot,
                    itemID = item.itemID,
                    variantKey = item.variantKey,
                    variantConfident = item.variantConfident,
                    itemLink = item.link,
                })
            elseif item.locationType == "bag"
                and SlotHoldsItem(item.bag, item.slot, item.itemID, item.variantKey) then
                local info = Container.GetItemInfo(item.bag, item.slot)
                if not (info and info.isLocked) then
                    table.insert(toDeposit, {
                        actionType = "BAG_TO_BANK",
                        setID = setID,
                        invSlot = item.invSlot,
                        fromBag = item.bag,
                        fromSlot = item.slot,
                        itemID = item.itemID,
                        variantKey = item.variantKey,
                        variantConfident = item.variantConfident,
                        itemLink = item.link,
                    })
                end
            end
        end
    end

    if #toDeposit == 0 then
        if uniqueOnly then
            PrintMessage(string.format(EMB.Strings.NoUniqueItems, setName))
        else
            PrintMessage(string.format(EMB.Strings.NoItemsToDeposit, setName))
        end
        return
    end

    local emptyBankSlots = GetEmptyBankSlots()
    if #emptyBankSlots < #toDeposit then
        PrintMessage(string.format("Can't deposit all items: only %d bank slots free, %d needed.", #emptyBankSlots, #toDeposit))
        while #toDeposit > #emptyBankSlots do
            table.remove(toDeposit)
        end
        if #toDeposit == 0 then return end
    end

    local actions = {}
    for i, item in ipairs(toDeposit) do
        local targetSlot = emptyBankSlots[i]
        item.toBag = targetSlot.bag
        item.toSlot = targetSlot.slot
        table.insert(actions, item)
    end

    local desc = uniqueOnly and "unique items" or "items"
    StartTransfers(actions, string.format(EMB.Strings.Depositing, #actions, desc, setName))
end

-- Action-bar smart banking deposits unique bagged items when the set has no banked pieces.
function EMB.DepositUniqueBagItems(setID)
    if not IsBankOpen() then
        PrintMessage(EMB.Strings.MustBeAtBank)
        return
    end

    local setName = (C_EquipmentSet.GetEquipmentSetInfo and C_EquipmentSet.GetEquipmentSetInfo(setID)) or "Set"
    local items = GetSetItems(setID)
    local toDeposit = {}

    for _, item in ipairs(items) do
        -- Deposit every bag copy the resolution attributed to this set.
        -- Ownership (which variant/copy belongs here vs. another set) is
        -- already decided exclusively inside GetSetItems, so no further
        -- "is it shared?" filtering happens here: items the set wears or
        -- that belong to another worn set resolve to "missing"/other copies
        -- and never enter this queue.
        if item.locationType == "bag"
            and SlotHoldsItem(item.bag, item.slot, item.itemID, item.variantKey) then
            local info = Container.GetItemInfo(item.bag, item.slot)
            if not (info and info.isLocked) then
                table.insert(toDeposit, {
                    actionType = "BAG_TO_BANK",
                    setID = setID,
                    invSlot = item.invSlot,
                    fromBag = item.bag,
                    fromSlot = item.slot,
                    itemID = item.itemID,
                    variantKey = item.variantKey,
                    variantConfident = item.variantConfident,
                    itemLink = item.link,
                })
            end
        end
    end

    if #toDeposit == 0 then
        PrintMessage(string.format(EMB.Strings.NoUniqueBagItems, setName))
        return
    end

    local emptyBankSlots = GetEmptyBankSlots()
    if #emptyBankSlots < #toDeposit then
        PrintMessage(string.format("Can't deposit all items: only %d bank slots free, %d needed.", #emptyBankSlots, #toDeposit))
        while #toDeposit > #emptyBankSlots do
            table.remove(toDeposit)
        end
        if #toDeposit == 0 then return end
    end

    local actions = {}
    for i, item in ipairs(toDeposit) do
        local targetSlot = emptyBankSlots[i]
        item.toBag = targetSlot.bag
        item.toSlot = targetSlot.slot
        table.insert(actions, item)
    end

    StartTransfers(actions, string.format(EMB.Strings.Depositing, #actions, "unique items", setName))
end

-- Withdraw items for this set from the bank. With uniqueOnly, leave shared items alone.
function EMB.WithdrawSet(setID, uniqueOnly)
    if not IsBankOpen() then
        PrintMessage(EMB.Strings.MustBeAtBank)
        return
    end

    local setName = (C_EquipmentSet.GetEquipmentSetInfo and C_EquipmentSet.GetEquipmentSetInfo(setID)) or "Set"
    local items = GetSetItems(setID)
    local otherSetKeys = uniqueOnly and GetOtherSetKeys(setID) or {}

    local toWithdraw = {}
    for _, item in ipairs(items) do
        if item.locationType == "bank" and (not uniqueOnly or not KeyMapHasItem(otherSetKeys, item.itemID, item.variantKey)) then
            if SlotHoldsItem(item.bag, item.slot, item.itemID, item.variantKey) then
                table.insert(toWithdraw, {
                    actionType = "BANK_TO_BAG",
                    setID = setID,
                    invSlot = item.invSlot,
                    fromBag = item.bag,
                    fromSlot = item.slot,
                    itemID = item.itemID,
                    variantKey = item.variantKey,
                    variantConfident = item.variantConfident,
                    itemLink = item.link,
                })
            end
        end
    end

    if #toWithdraw == 0 then
        local message = uniqueOnly and EMB.Strings.NoUniqueItemsToWithdraw or EMB.Strings.NoItemsToWithdraw
        PrintMessage(string.format(message, setName))
        return
    end

    local emptyPlayerSlots = GetEmptyPlayerBagSlots()
    if #emptyPlayerSlots < #toWithdraw then
        PrintMessage(string.format("Can't withdraw all items: only %d bag slots free, %d needed.", #emptyPlayerSlots, #toWithdraw))
        while #toWithdraw > #emptyPlayerSlots do
            table.remove(toWithdraw)
        end
        if #toWithdraw == 0 then return end
    end

    local actions = {}
    for i, item in ipairs(toWithdraw) do
        local targetSlot = emptyPlayerSlots[i]
        item.toBag = targetSlot.bag
        item.toSlot = targetSlot.slot
        table.insert(actions, item)
    end

    local desc = uniqueOnly and "unique items" or "items"
    StartTransfers(actions, string.format(EMB.Strings.Withdrawing, #actions, desc, setName))
end

-- Deposit every equipped or bagged copy of items referenced by any equipment set.
function EMB.DepositAllSets()
    if not IsBankOpen() then
        PrintMessage(EMB.Strings.MustBeAtBank)
        return
    end

    local setName = "all equipment sets"
    local setKeys = GetAllSetKeys()
    local toDeposit = {}

    for invSlot = 1, 19 do
        local itemID = GetInventoryItemID("player", invSlot)
        if itemID then
            local link = GetInventoryItemLink("player", invSlot)
            if KeyMapHasItem(setKeys, itemID, GetItemVariantKey(link)) then
                table.insert(toDeposit, {
                    actionType = "EQUIP_TO_BANK",
                    invSlot = invSlot,
                    itemID = itemID,
                    variantKey = GetItemVariantKey(link),
                    itemLink = link,
                })
            end
        end
    end

    for _, bagID in ipairs(GetPlayerBags()) do
        local numSlots = Container.GetNumSlots(bagID)
        for slot = 1, numSlots do
            local itemID = Container.GetItemID(bagID, slot)
            if itemID then
                local link = Container.GetItemLink(bagID, slot)
                if KeyMapHasItem(setKeys, itemID, GetItemVariantKey(link)) then
                    local info = Container.GetItemInfo(bagID, slot)
                    if not (info and info.isLocked) then
                        table.insert(toDeposit, {
                            actionType = "BAG_TO_BANK",
                            fromBag = bagID,
                            fromSlot = slot,
                            itemID = itemID,
                            variantKey = GetItemVariantKey(link),
                            itemLink = link,
                        })
                    end
                end
            end
        end
    end

    if #toDeposit == 0 then
        PrintMessage(string.format(EMB.Strings.NoItemsToDeposit, setName))
        return
    end

    local emptyBankSlots = GetEmptyBankSlots()
    if #emptyBankSlots < #toDeposit then
        PrintMessage(string.format("Can't deposit all items: only %d bank slots free, %d needed.", #emptyBankSlots, #toDeposit))
        while #toDeposit > #emptyBankSlots do
            table.remove(toDeposit)
        end
        if #toDeposit == 0 then return end
    end

    local actions = {}
    for i, item in ipairs(toDeposit) do
        local targetSlot = emptyBankSlots[i]
        item.toBag = targetSlot.bag
        item.toSlot = targetSlot.slot
        table.insert(actions, item)
    end

    StartTransfers(actions, string.format(EMB.Strings.Depositing, #actions, "items", setName))
end

-- Withdraw every bank copy matching an item referenced by any equipment set.
function EMB.WithdrawAllSets()
    if not IsBankOpen() then
        PrintMessage(EMB.Strings.MustBeAtBank)
        return
    end

    local setName = "all equipment sets"
    local setKeys = GetAllSetKeys()
    local toWithdraw = {}

    for _, bagID in ipairs(GetBankBags()) do
        local numSlots = Container.GetNumSlots(bagID)
        for slot = 1, numSlots do
            local itemID = Container.GetItemID(bagID, slot)
            if itemID then
                local link = Container.GetItemLink(bagID, slot)
                if KeyMapHasItem(setKeys, itemID, GetItemVariantKey(link)) then
                    local info = Container.GetItemInfo(bagID, slot)
                    if not (info and info.isLocked) then
                        table.insert(toWithdraw, {
                            actionType = "BANK_TO_BAG",
                            fromBag = bagID,
                            fromSlot = slot,
                            itemID = itemID,
                            variantKey = GetItemVariantKey(link),
                            itemLink = link,
                        })
                    end
                end
            end
        end
    end

    if #toWithdraw == 0 then
        PrintMessage(string.format(EMB.Strings.NoItemsToWithdraw, setName))
        return
    end

    local emptyPlayerSlots = GetEmptyPlayerBagSlots()
    if #emptyPlayerSlots < #toWithdraw then
        PrintMessage(string.format("Can't withdraw all items: only %d bag slots free, %d needed.", #emptyPlayerSlots, #toWithdraw))
        while #toWithdraw > #emptyPlayerSlots do
            table.remove(toWithdraw)
        end
        if #toWithdraw == 0 then return end
    end

    local actions = {}
    for i, item in ipairs(toWithdraw) do
        local targetSlot = emptyPlayerSlots[i]
        item.toBag = targetSlot.bag
        item.toSlot = targetSlot.slot
        table.insert(actions, item)
    end

    StartTransfers(actions, string.format(EMB.Strings.Withdrawing, #actions, "items", setName))
end

-- Collect container transfers for every item matching the given key map
-- (variant-aware membership via KeyMapHasItem).
local function GetSetItemTransfers(bagIDs, keys, actionType)
    local transfers = {}
    for _, bagID in ipairs(bagIDs) do
        local numSlots = Container.GetNumSlots(bagID)
        for slot = 1, numSlots do
            local itemID = Container.GetItemID(bagID, slot)
            if itemID then
                local link = Container.GetItemLink(bagID, slot)
                if KeyMapHasItem(keys, itemID, GetItemVariantKey(link)) then
                    local info = Container.GetItemInfo(bagID, slot)
                    if not (info and info.isLocked) then
                        table.insert(transfers, {
                            actionType = actionType,
                            fromBag = bagID,
                            fromSlot = slot,
                            itemID = itemID,
                            variantKey = GetItemVariantKey(link),
                            itemLink = link,
                        })
                    end
                end
            end
        end
    end
    return transfers
end

function EMB.WithdrawOtherSets(setID)
    if not IsBankOpen() then
        PrintMessage(EMB.Strings.MustBeAtBank)
        return
    end

    local otherSetKeys = GetOtherSetOnlyKeys(setID)
    local toWithdraw = GetSetItemTransfers(GetBankBags(), otherSetKeys, "BANK_TO_BAG")
    if #toWithdraw == 0 then
        PrintMessage(EMB.Strings.NoOtherSetItems)
        return
    end

    local emptyPlayerSlots = GetEmptyPlayerBagSlots()
    if #emptyPlayerSlots < #toWithdraw then
        PrintMessage(string.format("Can't withdraw all items: only %d bag slots free, %d needed.", #emptyPlayerSlots, #toWithdraw))
        while #toWithdraw > #emptyPlayerSlots do
            table.remove(toWithdraw)
        end
        if #toWithdraw == 0 then return end
    end

    local actions = {}
    for i, item in ipairs(toWithdraw) do
        local targetSlot = emptyPlayerSlots[i]
        item.toBag = targetSlot.bag
        item.toSlot = targetSlot.slot
        table.insert(actions, item)
    end
    StartTransfers(actions, string.format(EMB.Strings.WithdrawingOtherSets, #actions))
end

function EMB.DepositOtherSets(setID)
    if not IsBankOpen() then
        PrintMessage(EMB.Strings.MustBeAtBank)
        return
    end

    local otherSetKeys = GetOtherSetOnlyKeys(setID)
    local toDeposit = GetSetItemTransfers(GetPlayerBags(), otherSetKeys, "BAG_TO_BANK")
    if #toDeposit == 0 then
        PrintMessage(EMB.Strings.NoOtherSetItems)
        return
    end

    local emptyBankSlots = GetEmptyBankSlots()
    if #emptyBankSlots < #toDeposit then
        PrintMessage(string.format("Can't deposit all items: only %d bank slots free, %d needed.", #emptyBankSlots, #toDeposit))
        while #toDeposit > #emptyBankSlots do
            table.remove(toDeposit)
        end
        if #toDeposit == 0 then return end
    end

    local actions = {}
    for i, item in ipairs(toDeposit) do
        local targetSlot = emptyBankSlots[i]
        item.toBag = targetSlot.bag
        item.toSlot = targetSlot.slot
        table.insert(actions, item)
    end
    StartTransfers(actions, string.format(EMB.Strings.DepositingOtherSets, #actions))
end

-- Ctrl+Shift-right-click uses the selected set as the one to preserve. If other
-- set items are in the bank, withdraw them; otherwise deposit matching bag items.
function EMB.TransferOtherSetItems(setID)
    if not IsBankOpen() then
        PrintMessage(EMB.Strings.MustBeAtBank)
        return
    end

    local otherSetKeys = GetOtherSetOnlyKeys(setID)
    for _, bagID in ipairs(GetBankBags()) do
        local numSlots = Container.GetNumSlots(bagID)
        for slot = 1, numSlots do
            local itemID = Container.GetItemID(bagID, slot)
            if itemID and KeyMapHasItem(otherSetKeys, itemID, GetItemVariantKey(Container.GetItemLink(bagID, slot))) then
                EMB.WithdrawOtherSets(setID)
                return
            end
        end
    end

    EMB.DepositOtherSets(setID)
end

-------------------------------------------------------------------------------
-- Context Menu Generation
-------------------------------------------------------------------------------

local dropdownFrame = nil

local function OpenContextMenu(anchorButton, setID)
    if not setID then return end
    local setName = (C_EquipmentSet.GetEquipmentSetInfo and C_EquipmentSet.GetEquipmentSetInfo(setID)) or ("Set #" .. tostring(setID))
    local bankOpen = IsBankOpen()

    -- Modern MenuUtil API (Mainline / WoW Forever / 11.0+)
    if MenuUtil and MenuUtil.CreateContextMenu then
        MenuUtil.CreateContextMenu(anchorButton, function(owner, rootDescription)
            rootDescription:CreateTitle(setName)

            rootDescription:CreateButton(EMB.Strings.EquipSet, function()
                NoteSetEquipIntent(setID)
                if C_EquipmentSet and C_EquipmentSet.UseEquipmentSet then
                    C_EquipmentSet.UseEquipmentSet(setID)
                end
            end)

            local function AddBankOption(label, callback)
                local button = rootDescription:CreateButton(label, callback)
                if not bankOpen then
                    button:SetEnabled(false)
                end
            end

            AddBankOption(EMB.Strings.Deposit, function()
                EMB.DepositSet(setID, false)
            end)
            AddBankOption(EMB.Strings.Withdraw, function()
                EMB.WithdrawSet(setID, false)
            end)
            AddBankOption(EMB.Strings.DepositUnique, function()
                EMB.DepositSet(setID, true)
            end)
            AddBankOption(EMB.Strings.WithdrawUnique, function()
                EMB.WithdrawSet(setID, true)
            end)
            AddBankOption(EMB.Strings.DepositOther, function()
                EMB.DepositOtherSets(setID)
            end)
            AddBankOption(EMB.Strings.WithdrawOther, function()
                EMB.WithdrawOtherSets(setID)
            end)
            AddBankOption(EMB.Strings.DepositAll, function()
                EMB.DepositAllSets()
            end)
            AddBankOption(EMB.Strings.WithdrawAll, function()
                EMB.WithdrawAllSets()
            end)
        end)
        return
    end

    -- Classic / Fallback UIDropDownMenu API
    if not dropdownFrame then
        dropdownFrame = CreateFrame("Frame", "EquipmentManagerBankDropdown", UIParent, "UIDropDownMenuTemplate")
    end

    local menu = {
        { text = setName, isTitle = true, notCheckable = true },
        {
            text = EMB.Strings.EquipSet,
            notCheckable = true,
            func = function()
                NoteSetEquipIntent(setID)
                if C_EquipmentSet and C_EquipmentSet.UseEquipmentSet then
                    C_EquipmentSet.UseEquipmentSet(setID)
                end
            end
        },
        {
            text = EMB.Strings.Deposit,
            notCheckable = true,
            disabled = not bankOpen,
            func = function() EMB.DepositSet(setID, false) end
        },
        {
            text = EMB.Strings.Withdraw,
            notCheckable = true,
            disabled = not bankOpen,
            func = function() EMB.WithdrawSet(setID, false) end
        },
        {
            text = EMB.Strings.DepositUnique,
            notCheckable = true,
            disabled = not bankOpen,
            func = function() EMB.DepositSet(setID, true) end
        },
        {
            text = EMB.Strings.WithdrawUnique,
            notCheckable = true,
            disabled = not bankOpen,
            func = function() EMB.WithdrawSet(setID, true) end
        },
        {
            text = EMB.Strings.DepositOther,
            notCheckable = true,
            disabled = not bankOpen,
            func = function() EMB.DepositOtherSets(setID) end
        },
        {
            text = EMB.Strings.WithdrawOther,
            notCheckable = true,
            disabled = not bankOpen,
            func = function() EMB.WithdrawOtherSets(setID) end
        },
        {
            text = EMB.Strings.DepositAll,
            notCheckable = true,
            disabled = not bankOpen,
            func = function() EMB.DepositAllSets() end
        },
        {
            text = EMB.Strings.WithdrawAll,
            notCheckable = true,
            disabled = not bankOpen,
            func = function() EMB.WithdrawAllSets() end
        },
    }

    EasyMenu(menu, dropdownFrame, "cursor", 0, 0, "MENU")
end
EMB.OpenContextMenu = OpenContextMenu

-------------------------------------------------------------------------------
-- Action Bar Equipment Set Icons
-------------------------------------------------------------------------------

local actionButtonPrefixes = {
    "ActionButton",
    "MainMenuBarActionButton",
    "MultiBarBottomLeftButton",
    "MultiBarBottomRightButton",
    "MultiBarLeftButton",
    "MultiBarRightButton",
    "MultiBar5Button",
    "MultiBar6Button",
    "MultiBar7Button",
    "MultiBar8Button",
    "BonusActionButton",
    "OverrideActionBarButton",
}

local function TooltipHasLine(tooltip, text)
    if not tooltip or not tooltip.GetName or not tooltip.NumLines then return false end
    local name = tooltip:GetName()
    if not name then return false end

    for index = 1, tooltip:NumLines() do
        local fontString = _G[name .. "TextLeft" .. index]
        if fontString and fontString:GetText() == text then
            return true
        end
    end
    return false
end

local function AppendTooltipLines(tooltip, lines)
    if not tooltip or not tooltip.AddLine then return end

    local missingLines = {}
    for _, line in ipairs(lines) do
        if not TooltipHasLine(tooltip, line) then
            table.insert(missingLines, line)
        end
    end
    if #missingLines == 0 then return end

    tooltip:AddLine(" ")
    for _, line in ipairs(missingLines) do
        tooltip:AddLine(line, 1, 0.82, 0.1, true)
    end
    tooltip:Show()
end

local function AppendSetTooltipHelp(button, lines)
    if not GameTooltip then return end

    local ownedByButton = GameTooltip.IsOwned and GameTooltip:IsOwned(button)
    if not ownedByButton and GameTooltip.GetOwner then
        ownedByButton = GameTooltip:GetOwner() == button
    end
    if ownedByButton then
        AppendTooltipLines(GameTooltip, lines)
    end
end

local function NormalizeActionInfo(actionType, actionID)
    if type(actionType) == "table" then
        local actionInfo = actionType
        actionID = actionInfo.actionID or actionInfo.id or actionID
        actionType = actionInfo.actionType or actionInfo.type
    end
    if type(actionType) == "string" then
        actionType = string.lower(actionType)
    end
    return actionType, actionID
end

local function GetActionInfoForSlot(actionSlot)
    local actionType, actionID
    if GetActionInfo then
        actionType, actionID = GetActionInfo(actionSlot)
        actionType, actionID = NormalizeActionInfo(actionType, actionID)
    end
    if (not actionType or actionID == nil) and C_ActionBar and C_ActionBar.GetActionInfo then
        local apiActionType, apiActionID = C_ActionBar.GetActionInfo(actionSlot)
        apiActionType, apiActionID = NormalizeActionInfo(apiActionType, apiActionID)
        actionType = actionType or apiActionType
        if actionID == nil then
            actionID = apiActionID
        end
    end
    return actionType, actionID
end

local function GetActionSlotForButton(button)
    local actionSlot = button.action
    if not actionSlot and button.GetAttribute then
        actionSlot = button:GetAttribute("action")
    end
    if not actionSlot and button.CalculateAction then
        actionSlot = button:CalculateAction()
    end
    if not actionSlot and ActionButton_GetPagedID then
        actionSlot = ActionButton_GetPagedID(button)
    end
    return actionSlot
end

local function ResolveEquipmentSetID(actionID)
    if actionID == nil or not C_EquipmentSet then return nil end

    if type(actionID) == "string" then
        if C_EquipmentSet.GetEquipmentSetID then
            local setID = C_EquipmentSet.GetEquipmentSetID(actionID)
            if setID then return setID end
        end
        actionID = tonumber(actionID)
    end

    if type(actionID) ~= "number" then return nil end

    local setIDs = C_EquipmentSet.GetEquipmentSetIDs and C_EquipmentSet.GetEquipmentSetIDs()
    if setIDs then
        for _, setID in ipairs(setIDs) do
            if setID == actionID then
                return setID
            end
        end
    end

    if C_EquipmentSet.GetEquipmentSetInfo then
        local ok, _, _, setID = pcall(C_EquipmentSet.GetEquipmentSetInfo, actionID)
        if ok and setID then return setID end
    end

    -- Some clients expose the equipment-set action ID as a zero-based set index.
    if setIDs and actionID >= 0 and actionID % 1 == 0 then
        return setIDs[actionID + 1] or setIDs[actionID]
    end
    return nil
end

local function IsEquipmentSetActionButton(button)
    local actionSlot = GetActionSlotForButton(button)
    if actionSlot then
        local actionType = GetActionInfoForSlot(actionSlot)
        if actionType == "equipmentset" then return true end
    end

    if button and button.GetAttribute then
        return button:GetAttribute("type") == "equipmentset"
    end
    return false
end

local function GetEquipmentSetIDFromActionButton(button)
    local actionSlot = GetActionSlotForButton(button)
    if actionSlot then
        local actionType, actionID = GetActionInfoForSlot(actionSlot)
        if actionType == "equipmentset" then
            return ResolveEquipmentSetID(actionID)
        end
    end

    if button and button.GetAttribute and button:GetAttribute("type") == "equipmentset" then
        return ResolveEquipmentSetID(button:GetAttribute("equipmentset"))
    end
    return nil
end

local tooltipMethodHooks = {
    actionBarMixin = false,
    actionBarTooltip = false,
    equipmentManager = false,
}

local function HookTooltipRefreshers()
    if not tooltipMethodHooks.actionBarMixin and ActionBarActionButtonMixin and ActionBarActionButtonMixin.SetTooltip then
        local ok = pcall(hooksecurefunc, ActionBarActionButtonMixin, "SetTooltip", function(button)
            if IsEquipmentSetActionButton(button) then
                AppendTooltipLines(GameTooltip, {
                    EMB.Strings.TooltipEquip,
                    EMB.Strings.TooltipActionBarRightClick,
                    EMB.Strings.TooltipActionBarModifiedRightClick,
                })
            end
        end)
        tooltipMethodHooks.actionBarMixin = ok
    end

    if not tooltipMethodHooks.actionBarTooltip and GameTooltip and GameTooltip.SetAction then
        local ok = pcall(hooksecurefunc, GameTooltip, "SetAction", function(tooltip, actionSlot)
            local actionType = GetActionInfoForSlot(actionSlot)
            if actionType == "equipmentset" then
                AppendTooltipLines(tooltip, {
                    EMB.Strings.TooltipEquip,
                    EMB.Strings.TooltipActionBarRightClick,
                    EMB.Strings.TooltipActionBarModifiedRightClick,
                })
            end
        end)
        tooltipMethodHooks.actionBarTooltip = ok
    end

    if not tooltipMethodHooks.equipmentManager and GameTooltip and GameTooltip.SetEquipmentSet then
        local ok = pcall(hooksecurefunc, GameTooltip, "SetEquipmentSet", function(tooltip)
            AppendTooltipLines(tooltip, {
                EMB.Strings.TooltipEquip,
                EMB.Strings.TooltipManagerRightClick,
                EMB.Strings.TooltipBankRequired,
            })
        end)
        tooltipMethodHooks.equipmentManager = ok
    end
end

-- Only one action-bar set gets the green check at a time: the best fit.
-- A set is a candidate when it is fully equipped or within this many
-- missing pieces of fully equipped.
local EQUIPPED_CHECK_TOLERANCE = 4

-- Every action-bar button currently known to hold an equipment set.
-- Keyed by button so the best fit can be picked across all bars at once.
local equipmentSetButtons = {}

local function HideEquippedCheck(button)
    if button._embEquippedSetCheck then
        button._embEquippedSetCheck:Hide()
    end
    if button._embEquippedSetCheckOutline then
        button._embEquippedSetCheckOutline:Hide()
    end
end

local function EnsureEquippedCheckTextures(button)
    if not button.CreateTexture then return nil, nil end
    if not button._embEquippedSetCheckOutline then
        button._embEquippedSetCheckOutline = button:CreateTexture(nil, "OVERLAY")
        button._embEquippedSetCheckOutline:Hide()
    end
    if not button._embEquippedSetCheck then
        button._embEquippedSetCheck = button:CreateTexture(nil, "OVERLAY")
        button._embEquippedSetCheck:Hide()
    end

    local icon = button.icon or button.Icon or button
    local outline = button._embEquippedSetCheckOutline
    outline:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    outline:SetDrawLayer("OVERLAY", 6)
    outline:SetSize(36, 36)
    outline:SetVertexColor(0.22, 1.0, 0.08, 1.0)
    outline:ClearAllPoints()
    outline:SetPoint("CENTER", icon, "CENTER", 0, 0)

    local check = button._embEquippedSetCheck
    check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    check:SetDrawLayer("OVERLAY", 7)
    check:SetSize(28, 28)
    check:SetVertexColor(0.22, 1.0, 0.08, 1.0)
    check:ClearAllPoints()
    check:SetPoint("CENTER", icon, "CENTER", 0, 0)

    return outline, check
end

-- Fit info for one set, or nil when it is not a candidate.
local function GetSetFitInfo(setID)
    if not (C_EquipmentSet and C_EquipmentSet.GetEquipmentSetInfo) then return nil end
    local ok, _, _, _, isEquipped, numItems, numEquipped = pcall(C_EquipmentSet.GetEquipmentSetInfo, setID)
    if not ok then return nil end
    isEquipped = isEquipped and true or false
    if type(numItems) ~= "number" or type(numEquipped) ~= "number" or numItems <= 0 then
        -- No counts available: only an exact match can be a candidate.
        if not isEquipped then return nil end
        return { setID = setID, isEquipped = true, numItems = 0, numEquipped = 0, missing = 0, ratio = 1 }
    end
    if numEquipped > numItems then numEquipped = numItems end
    if numEquipped < 0 then numEquipped = 0 end
    local missing = numItems - numEquipped
    -- Treat up to four changed pieces as a close enough set match.
    local isCandidate = isEquipped or missing <= EQUIPPED_CHECK_TOLERANCE
    if not isCandidate then return nil end
    return {
        setID = setID,
        isEquipped = isEquipped,
        numItems = numItems,
        numEquipped = numEquipped,
        missing = missing,
        ratio = numEquipped / numItems,
    }
end

-- True when candidate is a better fit than currentBest.
-- Ranking: exact match first, then highest % equipped, then fewest
-- missing pieces, then most pieces equipped. This keeps one clear
-- winner even when several sets are within tolerance.
local function IsBetterFit(candidate, currentBest)
    if not currentBest then return true end
    if candidate.isEquipped ~= currentBest.isEquipped then
        return candidate.isEquipped
    end
    if candidate.ratio ~= currentBest.ratio then
        return candidate.ratio > currentBest.ratio
    end
    if candidate.missing ~= currentBest.missing then
        return candidate.missing < currentBest.missing
    end
    if candidate.numEquipped ~= currentBest.numEquipped then
        return candidate.numEquipped > currentBest.numEquipped
    end
    -- Exact tie: pick the lower set ID so the winner is stable.
    return candidate.setID < currentBest.setID
end

-- Best-fit set among the sets currently on the action bars, or nil.
local function FindBestFitSetID()
    local seen = {}
    local best = nil
    for button in pairs(equipmentSetButtons) do
        local ok, setID = pcall(GetEquipmentSetIDFromActionButton, button)
        if not ok then setID = nil end
        if setID and not seen[setID] then
            seen[setID] = true
            local fit = GetSetFitInfo(setID)
            if fit and IsBetterFit(fit, best) then
                best = fit
            end
        end
    end
    return best and best.setID or nil
end

-- Show the green check only on buttons for the single best-fit set.
local function RefreshAllEquippedChecks()
    if InCombatLockdown and InCombatLockdown() then return end
    local bestSetID = FindBestFitSetID()

    -- Snapshot keys: stale buttons are removed while iterating.
    local buttons = {}
    for button in pairs(equipmentSetButtons) do
        table.insert(buttons, button)
    end

    for _, button in ipairs(buttons) do
        local ok, setID = pcall(GetEquipmentSetIDFromActionButton, button)
        if not ok then setID = nil end
        if not setID or not (C_EquipmentSet and C_EquipmentSet.GetEquipmentSetInfo) then
            equipmentSetButtons[button] = nil
            HideEquippedCheck(button)
        else
            local outline, check = EnsureEquippedCheckTextures(button)
            if outline and check then
                local show = (setID == bestSetID)
                outline:SetShown(show)
                check:SetShown(show)
            end
        end
    end
end

local function UpdateActionButtonEquippedCheck(button)
    if not button then return end
    if InCombatLockdown and InCombatLockdown() then return end

    local ok, setID = pcall(GetEquipmentSetIDFromActionButton, button)
    if not ok then setID = nil end
    if not setID or not (C_EquipmentSet and C_EquipmentSet.GetEquipmentSetInfo) then
        local wasRegistered = equipmentSetButtons[button] ~= nil
        equipmentSetButtons[button] = nil
        HideEquippedCheck(button)
        -- Removing a button can change which set is best fit.
        if wasRegistered then
            RefreshAllEquippedChecks()
        end
        return
    end

    equipmentSetButtons[button] = true
    RefreshAllEquippedChecks()
end

local function UpdateActionButtonBankMode(button)
    if not button or not button.GetAttribute or not button.SetAttribute then return end
    if InCombatLockdown and InCombatLockdown() then return end

    local setID = GetEquipmentSetIDFromActionButton(button)
    if IsBankOpen() and setID then
        if not button._embBankRightClickOverride then
            button._embOriginalType2 = button:GetAttribute("type2")
            button._embBankRightClickOverride = true
        end
        if button:GetAttribute("type2") ~= "" then
            -- Let the addon handle right-click while preserving normal left-click equip.
            button:SetAttribute("type2", "")
        end
    elseif button._embBankRightClickOverride then
        button:SetAttribute("type2", button._embOriginalType2)
        button._embOriginalType2 = nil
        button._embBankRightClickOverride = nil
    end
end

local function HandleEquipmentSetBankClick(setID, otherSets)
    if not setID or not IsBankOpen() then return end

    if otherSets then
        EMB.TransferOtherSetItems(setID)
        return
    end

    local items = GetSetItems(setID)
    for _, item in ipairs(items) do
        if item.locationType == "bank" then
            -- If any piece is banked, move the set's banked pieces back first.
            EMB.WithdrawSet(setID, false)
            return
        end
    end

    -- Otherwise, deposit only unique pieces of the set that are in player bags.
    EMB.DepositUniqueBagItems(setID)
end

local function RegisterActionBarButton(button)
    if not button or not button.HookScript then return end
    if InCombatLockdown and InCombatLockdown() then return end

    if not button._embActionBarBankClickHooked then
        button._embActionBarBankClickHooked = true
        button:HookScript("OnClick", function(self, mouseButton, down)
            local setID = GetEquipmentSetIDFromActionButton(self)
            -- A left click equips the set: remember it so the following
            -- EQUIPMENT_SWAP_FINISHED snapshot records the set's variants.
            if setID and mouseButton == "LeftButton" then
                NoteSetEquipIntent(setID)
            end
            if mouseButton ~= "RightButton" or down or not IsBankOpen() then return end
            if setID then
                local ctrlShift = IsControlKeyDown and IsControlKeyDown()
                    and IsShiftKeyDown and IsShiftKeyDown()
                HandleEquipmentSetBankClick(setID, ctrlShift)
            end
        end)
    end

    if not button._embActionBarTooltipHooked then
        button._embActionBarTooltipHooked = true
        button:HookScript("OnEnter", function(self)
            if IsEquipmentSetActionButton(self) then
                AppendSetTooltipHelp(self, {
                    EMB.Strings.TooltipEquip,
                    EMB.Strings.TooltipActionBarRightClick,
                    EMB.Strings.TooltipActionBarModifiedRightClick,
                })
            end
        end)
    end

    UpdateActionButtonBankMode(button)
    UpdateActionButtonEquippedCheck(button)
end

local actionButtonUpdateHooks = {}
local actionButtonMixinUpdateHooks = {}

local function HookActionBarButtons()
    HookTooltipRefreshers()

    if ActionBarActionButtonMixin then
        for _, methodName in ipairs({ "UpdateAction", "Update" }) do
            if ActionBarActionButtonMixin[methodName] and not actionButtonMixinUpdateHooks[methodName] then
                local ok = pcall(hooksecurefunc, ActionBarActionButtonMixin, methodName, function(button)
                    RegisterActionBarButton(button)
                end)
                actionButtonMixinUpdateHooks[methodName] = ok
            end
        end
    end

    for _, functionName in ipairs({ "ActionButton_Update", "ActionButton_UpdateAction" }) do
        if _G[functionName] and not actionButtonUpdateHooks[functionName] then
            local ok = pcall(hooksecurefunc, functionName, function(button)
                RegisterActionBarButton(button)
            end)
            actionButtonUpdateHooks[functionName] = ok
        end
    end

    if ActionBarButtonEventsFrame and ActionBarButtonEventsFrame.ForEachFrame then
        pcall(ActionBarButtonEventsFrame.ForEachFrame, ActionBarButtonEventsFrame, RegisterActionBarButton)
    end

    for _, prefix in ipairs(actionButtonPrefixes) do
        for index = 1, 12 do
            local button = _G[prefix .. index]
            if button then
                RegisterActionBarButton(button)
            end
        end
    end
end

local bankFrameHooks = {}

local function HookBankFrameVisibility()
    for _, frameName in ipairs({ "BankFrame", "AccountBankPanel" }) do
        local frame = _G[frameName]
        if frame and frame.HookScript and not bankFrameHooks[frameName] then
            bankFrameHooks[frameName] = true
            frame:HookScript("OnShow", function()
                isBankFrameOpen = true
                HookActionBarButtons()
            end)
            frame:HookScript("OnHide", function()
                local mainBankOpen = BankFrame and BankFrame.IsShown and BankFrame:IsShown()
                local accountBankOpen = AccountBankPanel and AccountBankPanel.IsShown and AccountBankPanel:IsShown()
                isBankFrameOpen = mainBankOpen or accountBankOpen or false
                HookActionBarButtons()
            end)
        end
    end
end

-------------------------------------------------------------------------------
-- Hooking the Default Equipment Manager
-------------------------------------------------------------------------------

local function RegisterButtonForRightClick(button)
    if not button then return end
    if not button._embRegistered then
        button._embRegistered = true
        button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    end

    if button.HookScript and not button._embManagerClickHooked then
        button._embManagerClickHooked = true
        -- A left click on a manager button equips the set; remember it so the
        -- following EQUIPMENT_SWAP_FINISHED snapshot records its variants.
        button:HookScript("OnClick", function(self)
            local setID = self.setID
            if setID then
                NoteSetEquipIntent(setID)
            end
        end)
    end

    if button.HookScript and not button._embManagerTooltipHooked then
        button._embManagerTooltipHooked = true
        button:HookScript("OnEnter", function(self)
            AppendSetTooltipHelp(self, {
                EMB.Strings.TooltipEquip,
                EMB.Strings.TooltipManagerRightClick,
                EMB.Strings.TooltipBankRequired,
            })
        end)
    end
end

local function HookEquipmentManagerPane()
    HookTooltipRefreshers()
    local pane = (PaperDollFrame and PaperDollFrame.EquipmentManagerPane) or PaperDollEquipmentManagerPane

    -- Hook ScrollBox element initialization in modern UI
    if PaperDollEquipmentManagerPane_InitButton then
        hooksecurefunc("PaperDollEquipmentManagerPane_InitButton", function(button, elementData)
            if button then
                RegisterButtonForRightClick(button)
            end
        end)
    end

    -- Hook ScrollBox:ForEachFrame on update/show
    if pane and pane.ScrollBox and pane.ScrollBox.ForEachFrame then
        local function RefreshAllButtons()
            pane.ScrollBox:ForEachFrame(function(button)
                RegisterButtonForRightClick(button)
            end)
        end
        if PaperDollEquipmentManagerPane_Update then
            hooksecurefunc("PaperDollEquipmentManagerPane_Update", RefreshAllButtons)
        end
        if pane.HookScript then
            pane:HookScript("OnShow", RefreshAllButtons)
        end
        RefreshAllButtons()
    end

    -- Hook GearSetButton_OnClick for right click
    if GearSetButton_OnClick then
        hooksecurefunc("GearSetButton_OnClick", function(button, mouseButton)
            if mouseButton == "RightButton" and button then
                local setID = button.setID
                if not setID and button.name and C_EquipmentSet and C_EquipmentSet.GetEquipmentSetID then
                    setID = C_EquipmentSet.GetEquipmentSetID(button.name)
                end
                if setID then
                    OpenContextMenu(button, setID)
                end
            end
        end)
    end

    -- Support for ClassicUI / Wrath GearManagerDialog
    if GearManagerDialog then
        for i = 1, 10 do
            local btn = _G["GearSetButton" .. i]
            if btn then
                RegisterButtonForRightClick(btn)
                if not btn._embHooked then
                    btn._embHooked = true
                    btn:HookScript("OnClick", function(self, mouseButton)
                        if mouseButton == "RightButton" then
                            local sID = self.setID
                            if not sID and self.name and C_EquipmentSet and C_EquipmentSet.GetEquipmentSetID then
                                sID = C_EquipmentSet.GetEquipmentSetID(self.name)
                            end
                            if sID then
                                OpenContextMenu(self, sID)
                            end
                        end
                    end)
                end
            end
        end
    end
end

-------------------------------------------------------------------------------
-- Event Handler & Slash Commands
-------------------------------------------------------------------------------

local eventFrame = CreateFrame("Frame", "EquipmentManagerBankEventFrame")
eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:RegisterEvent("BANKFRAME_OPENED")
eventFrame:RegisterEvent("BANKFRAME_CLOSED")
eventFrame:RegisterEvent("PLAYER_REGEN_DISABLED")
eventFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
eventFrame:RegisterEvent("ACTIONBAR_SLOT_CHANGED")
eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
for _, eventName in ipairs({ "PLAYER_EQUIPMENT_CHANGED", "EQUIPMENT_SWAP_FINISHED", "EQUIPMENT_SETS_CHANGED" }) do
    pcall(eventFrame.RegisterEvent, eventFrame, eventName)
end

eventFrame:SetScript("OnEvent", function(self, event, arg1, ...)
    if event == "PLAYER_LOGIN" then
        HookEquipmentManagerPane()
        HookBankFrameVisibility()
        HookActionBarButtons()
    elseif event == "ADDON_LOADED" then
        if type(EquipmentManagerBankDB) ~= "table" then
            EquipmentManagerBankDB = {}
        end
        if arg1 == "Blizzard_UIPanels_Game" or arg1 == "Blizzard_EquipmentManager" then
            HookEquipmentManagerPane()
        end
        HookBankFrameVisibility()
        HookActionBarButtons()
    elseif event == "BANKFRAME_OPENED" then
        isBankFrameOpen = true
        HookActionBarButtons()
    elseif event == "BANKFRAME_CLOSED" then
        isBankFrameOpen = false
        CancelTransfers(EMB.Strings.TransferInterruptedBankClosed)
        HookActionBarButtons()
    elseif event == "ACTIONBAR_SLOT_CHANGED" or event == "PLAYER_REGEN_ENABLED" or event == "PLAYER_ENTERING_WORLD" then
        HookBankFrameVisibility()
        HookActionBarButtons()
    elseif event == "PLAYER_EQUIPMENT_CHANGED" or event == "EQUIPMENT_SWAP_FINISHED" or event == "EQUIPMENT_SETS_CHANGED" then
        if event == "EQUIPMENT_SWAP_FINISHED" then
            -- Snapshot the equipped variants for the set this addon just
            -- equipped, so future deposits/withdrawals pick exact variants.
            if arg1 ~= false and lastEquipSetID and (GetTime() - lastEquipSetAt) < 15 then
                pcall(SnapshotEquippedVariants, lastEquipSetID)
            end
            lastEquipSetID = nil
        elseif event == "EQUIPMENT_SETS_CHANGED" then
            pcall(PruneVariantMemory)
        end
        HookActionBarButtons()
    elseif event == "PLAYER_REGEN_DISABLED" then
        CancelTransfers(EMB.Strings.TransferInterruptedCombat)
    end
end)

-- Prints how the addon currently resolves every item of a set, including
-- variant keys and confidence. Diagnostic aid for suffix-item issues
-- (/eqbank debug <SetName>).
local function DebugPrintSetResolution(setID)
    if not (C_EquipmentSet and C_EquipmentSet.GetEquipmentSetInfo) then return end
    local okInfo, name, _, _, isEquipped, numItems, numEquipped = pcall(C_EquipmentSet.GetEquipmentSetInfo, setID)
    if okInfo then
        PrintMessage(string.format("Set '%s' (id %s) isEquipped=%s pieces=%s/%s",
            tostring(name), tostring(setID), tostring(isEquipped), tostring(numEquipped), tostring(numItems)))
    end
    PrintMessage("bank open: " .. tostring(IsBankOpen()))
    local items = GetSetItems(setID)
    if #items == 0 then
        PrintMessage("no items resolved")
    end
    for _, item in ipairs(items) do
        local where
        if item.locationType == "bag" then
            where = string.format("bag %s slot %s", tostring(item.bag), tostring(item.slot))
        elseif item.locationType == "bank" then
            where = string.format("bank bag %s slot %s", tostring(item.bag), tostring(item.slot))
        elseif item.locationType == "player" then
            where = "equipped"
        else
            where = tostring(item.locationType)
        end
        PrintMessage(string.format("slot %s: id %s @ %s | variant=%s | confident=%s | %s",
            tostring(item.invSlot), tostring(item.itemID), where,
            tostring(item.variantKey), tostring(item.variantConfident), tostring(item.link)))
    end
end

-- Slash Command Handler
SLASH_EQUIPMENTMANAGERBANK1 = "/eqbank"
SLASH_EQUIPMENTMANAGERBANK2 = "/embank"
SlashCmdList["EQUIPMENTMANAGERBANK"] = function(msg)
    local cmd, arg = strsplit(" ", msg or "", 2)
    cmd = string.lower(strtrim(cmd or ""))
    arg = strtrim(arg or "")

    if cmd == "debug" and arg ~= "" then
        local setID = C_EquipmentSet.GetEquipmentSetID(arg)
        if setID then
            DebugPrintSetResolution(setID)
        else
            PrintMessage("Equipment set '" .. arg .. "' not found.")
        end
    elseif cmd == "deposit" and arg ~= "" then
        local setID = C_EquipmentSet.GetEquipmentSetID(arg)
        if setID then
            EMB.DepositSet(setID, false)
        else
            PrintMessage("Equipment set '" .. arg .. "' not found.")
        end
    elseif cmd == "withdraw" and arg ~= "" then
        local setID = C_EquipmentSet.GetEquipmentSetID(arg)
        if setID then
            EMB.WithdrawSet(setID)
        else
            PrintMessage("Equipment set '" .. arg .. "' not found.")
        end
    elseif cmd == "help" then
        PrintMessage("Commands:")
        PrintMessage("  /eqbank - Toggle Character Frame Equipment Manager")
        PrintMessage("  /eqbank deposit <SetName> - Deposit items for a set into the bank")
        PrintMessage("  /eqbank debug <SetName> - Show how the addon resolves the set's items")
        PrintMessage("  /eqbank withdraw <SetName> - Withdraw set items from the bank")
        PrintMessage("  Right-click an equipment set for equip and bank options.")
        PrintMessage("  At the bank, right-click a set icon to withdraw it or deposit unique bag items.")
        PrintMessage("  Ctrl+Shift-right-click a set icon to transfer other-set items.")
    else
        -- Default: open Equipment Manager
        if PaperDollFrame_SetSidebar and CharacterFrame then
            if not CharacterFrame:IsShown() then
                ShowUIPanel(CharacterFrame)
            end
            PaperDollFrame_SetSidebar(PaperDollFrame, 3)
        elseif ToggleCharacter then
            ToggleCharacter("PaperDollFrame")
        end
    end
end
