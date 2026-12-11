require "TimedActions/ISBaseTimedAction"
require "ISUI/ISWorldObjectContextMenu"

MagazineBag_ContinueReload = ISBaseTimedAction:derive("MagazineBag_ContinueReload")

local SYNC_WAIT_MS = 1000

function MagazineBag_ContinueReload:isValid()
    return true
end

function MagazineBag_ContinueReload:waitToStart()
    if not self.synced then return false end

    self.waitStartMs = self.waitStartMs or getTimestampMs()
    local synced, detail = self.synced()
    if synced then return false end
    if getTimestampMs() - self.waitStartMs < SYNC_WAIT_MS then return true end

    print("[TienMagazineBag] " .. self.Type .. " went on after " .. SYNC_WAIT_MS .. " ms without the server's result. " .. tostring(detail))
    return false
end

function MagazineBag_ContinueReload:perform()
    ISBaseTimedAction.perform(self)

    MagazineBag_Core.ReloadMagazines(self.character, self.pass, self.boxRun)
end

function MagazineBag_ContinueReload:new(character, pass, boxRun, synced)
    local o = ISBaseTimedAction.new(self, character)
    o.pass = pass
    o.boxRun = boxRun
    o.synced = synced
    o.maxTime = 1
    o.useProgressBar = false
    o.stopOnWalk = false
    o.stopOnRun = not MagazineBag_Core.HasRunningReload(character)
    return o
end

local pendingRestarts = {}

local function IsRunning(character)
    return character:isRunning() or character:isSprinting()
end

local function IsWalking(character)
    return character:isPlayerMoving() or character:pressedMovement(false)
end

local function CancelsReload(character)
    return IsRunning(character) and not MagazineBag_Core.HasRunningReload(character)
end

function MagazineBag_ContinueReload:forceCancel()
    if self.boxRun and IsWalking(self.character) and not CancelsReload(self.character)
            and not self.character:isAiming() then
        pendingRestarts[self.character:getPlayerNum()] = self
    end
end

function MagazineBag_ContinueReload:restart()
    self.boxRun.tried = {}
    self.boxRun.inserted = false
    MagazineBag_Core.ReloadMagazines(self.character, 1, self.boxRun)
end

local function CheckRestart(player)
    local playerNum = player:getPlayerNum()
    local step = pendingRestarts[playerNum]
    if not step then return end

    if step.character ~= player or player:isDead() or CancelsReload(player) or player:isAiming()
            or not player:getCharacterActions():isEmpty() then
        pendingRestarts[playerNum] = nil
        return
    end
    if IsWalking(player) then return end

    pendingRestarts[playerNum] = nil
    step:restart()
end

Events.OnPlayerUpdate.Add(CheckRestart)

local CLIMB_ACTIONS = {
    ISWalkToTimedAction = true, ISWalkToTimedActionF = true, ISClimbOverFence = true, ISClimbThroughWindow = true,
    ISClimbSheetRopeAction = true, ISClimbLadderAction = true,
}
local CLIMB_STATE_WAIT = 30
local climbResumes = {}
local climbStates = nil

local function IsClimbing(player)
    if not climbStates then
        climbStates = {}
        for _, state in ipairs({ ClimbOverFenceState, ClimbThroughWindowState, ClimbOverWallState, ClimbState, ClimbDownState }) do
            climbStates[state.instance()] = true
        end
    end
    local state = player:getCurrentState()
    return state ~= nil and climbStates[state] == true
end

local function QueuedRun(player)
    local queue = ISTimedActionQueue.queues and ISTimedActionQueue.queues[player]
    if not queue then return nil end
    for _, action in ipairs(queue.queue) do
        if action.magazineBagRun then return action.magazineBagRun end
    end
    return nil
end

local function OnlyClimbing(player)
    local queue = ISTimedActionQueue.queues and ISTimedActionQueue.queues[player]
    for _, action in ipairs(queue and queue.queue or {}) do
        if not CLIMB_ACTIONS[action.Type] then return false end
    end
    return true
end

local function ResumeAfterClimb(name, playerOf)
    local original = ISWorldObjectContextMenu[name]
    if not original then return end
    ISWorldObjectContextMenu[name] = function(...)
        local player = playerOf(...)
        local run = player and QueuedRun(player)
        if run then ISTimedActionQueue.clear(player) end
        local result = original(...)
        if run then
            local playerNum = player:getPlayerNum()
            pendingRestarts[playerNum] = nil
            climbResumes[playerNum] = { player = player, run = run, waited = 0, sawClimb = false }
        end
        return result
    end
end

local function SpecificPlayer(playerNum)
    return playerNum and getSpecificPlayer(playerNum) or nil
end

ResumeAfterClimb("onClimbOverFence", function(_, _, _, playerNum) return SpecificPlayer(playerNum) end)
ResumeAfterClimb("onClimbThroughWindow", function(_, _, playerNum) return SpecificPlayer(playerNum) end)
ResumeAfterClimb("onClimbSheetRope", function(_, _, _, playerNum) return SpecificPlayer(playerNum) end)
ResumeAfterClimb("onClimbLadder", function(_, _, playerObj) return playerObj end)

local function CheckClimbResume(player)
    local playerNum = player:getPlayerNum()
    local resume = climbResumes[playerNum]
    if not resume then return end

    if resume.player ~= player or player:isDead() or CancelsReload(player) or player:isAiming()
            or not OnlyClimbing(player) then
        climbResumes[playerNum] = nil
        return
    end
    if IsClimbing(player) then
        resume.sawClimb = true
        return
    end
    if not player:getCharacterActions():isEmpty() then return end
    if not resume.sawClimb and resume.waited < CLIMB_STATE_WAIT then
        resume.waited = resume.waited + 1
        return
    end

    climbResumes[playerNum] = nil
    resume.run.tried = {}
    resume.run.inserted = false
    MagazineBag_Core.ReloadMagazines(player, 1, resume.run)
end

Events.OnPlayerUpdate.Add(CheckClimbResume)
