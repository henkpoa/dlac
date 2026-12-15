-- Presentation for server-specific equipment bonuses, independent of current job.
return {
    combatskilluppoints = { key = 'CombatSkillupPoints', label = 'Combat skill-up chance (points)', section = 'Misc' },
    magicskilluppoints = { key = 'MagicSkillupPoints', label = 'Magic skill-up chance (points)', section = 'Misc' },
    fishingskilluppoints = { key = 'FishingSkillupPoints', label = 'Fishing skill-up chance (points)', section = 'Misc' },
    diggingskilluppoints = { key = 'DiggingSkillupPoints', label = 'Digging skill-up chance (points)', section = 'Misc' },
    refreshreceivedseconds = { key = 'RefreshReceivedSeconds', label = 'Refresh received (seconds)', section = 'Misc' },
    ice_mab = { key = 'ICE_MAB', label = 'Ice magic damage', section = 'Magic', percent = true },
    bstshinychance = { key = 'BSTShinyChance', label = 'Shiny Chance Bonus', section = 'Pet', percent = true },
    bstreadytpkept = { key = 'BSTReadyTPKept', label = 'Ready TP Retained', section = 'Pet', percent = true },
    -- Saotome Domaru and Kabuto (sam_af_relic.sql), named as the item text names them.
    samchaintpbonus = { key = 'SAMChainTPBonus', label = 'Skill Chain TP Bonus', section = 'Ability' },
    samseigancountertp = { key = 'SAMSeiganCounterTP', label = 'TP Counter', section = 'Ability' },
    thirdeyecounterdamage = { key = 'ThirdEyeCounterDamage', label = 'Third Eye Counter Dmg.', section = 'Ability', percent = true },
};
