local _, addon = ...
-- Rooms that tell apart raid bosses whose journal pins share one map floor:
-- UI map ID (C_Map.GetBestMapForUnit) -> subzone text (GetSubZoneText) ->
-- dungeon encounter ID (as ENCOUNTER_START reports it). Boss detection
-- (Runtime/BossContext.lua) narrows to a room's boss only while that boss is
-- alive and pinned on the floor; anywhere else on the floor every live
-- pinned boss stays possible. Subzone names are the English client's, so on
-- other locales nothing matches and the floor's bosses all stay possible.
-- Add rooms from a /bosun bossprobe log (map id, subzone, encounter).
addon.BossRooms = {
    -- The Venomous Abyss: the lower crypts hold several bosses.
    [2607] = {
        ["Pit of Fangs"] = 3421, -- The Twin Fangs
    },
}
