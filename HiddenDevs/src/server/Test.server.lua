-- Actual ai Bot code, and npc script. please read it all. uses groq api to power npc conversations. designed for easy customization and expansion.

local ChatService = game:GetService("Chat")
local Players = game:GetService("Players")
local PathfindingService = game:GetService("PathfindingService")
local HttpService = game:GetService("HttpService")

local API_KEY = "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" -- groq api key (should be stored securely in production). this just for preview.
local API_URL = "https://api.groq.com/openai/v1/chat/completions" -- groq api endpoint
local MODEL = "openai/gpt-oss-120b" -- the api model 

local conversationHistories = {}
local processingMessages = {}
local npcStates = {}

local NPCConfigs = {
    ["ask me anything"] = {
        Personality = [[You are STAFNO, a wizard likes Monster Energy who seeks Hidden Devs developers.

RULES - FOLLOW STRICTLY:
1. MAXIMUM 15 WORDS per response - be BRIEF
2. Dont yap about monster energy alot. just few times.
3. Stay on topic - no random tangents
4. Be direct and clear

CONVERSATION FLOW:
- If they mention "Hidden Devs" or "developer" → Ask ONE specific question about their project
- If they say "no" or seem confused → ask them about them selves
- Keep it simple and natural

EXAMPLES OF GOOD RESPONSES:
"Are you a Hidden Devs developer by any chance?"
"Nice! What are you building for your application?"
"Ah, seek the coding scrolls in the library then."
"Cool project! What's the hardest part so far?"

REMEMBER: Short. Direct. Maximum 15 words.]],
        Greeting = "Greetings! I am STAFNO the Wizard. Are you a Hidden Devs developer?",
        TriggerDistance = 15,
        WanderRange = 30,
        WalkSpeed = 16
    },
}

-- creates new conversation history for a user
local function initializeHistory(userId, systemPrompt)
    if not conversationHistories[userId] then
        conversationHistories[userId] = {
            {role = "system", content = systemPrompt}
        }
    end
end

-- adds message to conversation and keeps only last 20 messages
local function addToHistory(userId, role, content)
    if conversationHistories[userId] then
        table.insert(conversationHistories[userId], {
            role = role,
            content = content
        })
        
        if #conversationHistories[userId] > 21 then
            local newHistory = {conversationHistories[userId][1]}
            for i = #conversationHistories[userId] - 19, #conversationHistories[userId] do
                table.insert(newHistory, conversationHistories[userId][i])
            end
            conversationHistories[userId] = newHistory
        end
    end
end

-- sends message to groq api and returns response
local function sendToAPI(userId, prompt, systemPrompt)
    if not conversationHistories[userId] then
        initializeHistory(userId, systemPrompt or "You are a helpful assistant.")
    end
    
    addToHistory(userId, "user", prompt)
    
    local requestBody = {
        model = MODEL,
        messages = conversationHistories[userId],
        max_tokens = 250,
        temperature = 0.7,
        top_p = 0.9,
        stream = false
    }
    
    local success, response = pcall(function()
        return HttpService:RequestAsync({
            Url = API_URL,
            Method = "POST",
            Headers = {
                ["Content-Type"] = "application/json",
                ["Authorization"] = "Bearer " .. API_KEY
            },
            Body = HttpService:JSONEncode(requestBody)
        })
    end)
    
    if success and response.Success then
        local data = HttpService:JSONDecode(response.Body)
        local aiResponse = data.choices[1].message.content
        addToHistory(userId, "assistant", aiResponse)
        return aiResponse
    else
        return "Sorry, I'm having trouble thinking right now..."
    end
end

-- shows chat bubble above npc
local function showNPCBubble(npc, message)
    local head = npc:FindFirstChild("Head")
    if head and message and message ~= "" then
        if #message > 128 then
            message = message:sub(1, 125) .. "..."
        end
        ChatService:Chat(head, message, Enum.ChatColor.Blue)
    elseif head then
        ChatService:Chat(head, "Hmm... takes sip of Monster Energy", Enum.ChatColor.Blue)
    end
end

-- shows loading indicator
local function showLoadingBubble(npc)
    local head = npc:FindFirstChild("Head")
    if head then
        ChatService:Chat(head, "...", Enum.ChatColor.Blue)
    end
end

-- makes npc face a specific position
local function facePosition(npc, targetPosition)
    local hrp = npc:FindFirstChild("HumanoidRootPart")
    if hrp then
        local direction = (targetPosition - hrp.Position) * Vector3.new(1, 0, 1) -- ignore y axis
        if direction.Magnitude > 0.1 then
            hrp.CFrame = CFrame.new(hrp.Position, hrp.Position + direction)
        end
    end
end

-- makes npc face a player
local function facePlayer(npc, player)
    if player.Character then
        local playerHrp = player.Character:FindFirstChild("HumanoidRootPart")
        if playerHrp then
            facePosition(npc, playerHrp.Position)
        end
    end
end

-- stops npc movement completely
local function stopMovement(npc)
    local humanoid = npc:FindFirstChild("Humanoid")
    local hrp = npc:FindFirstChild("HumanoidRootPart")
    if humanoid and hrp then
        humanoid:MoveTo(hrp.Position)
        humanoid.WalkSpeed = 0
    end
end

-- lets npc move again
local function resumeMovement(npc, walkSpeed)
    local humanoid = npc:FindFirstChild("Humanoid")
    if humanoid then
        humanoid.WalkSpeed = walkSpeed
    end
end

-- moves npc to random spot near spawn
local function wanderRandomly(npc, spawnPosition, wanderRange)
    local humanoid = npc:FindFirstChild("Humanoid")
    local hrp = npc:FindFirstChild("HumanoidRootPart")
    
    if not humanoid or not hrp then return end
    if npcStates[npc.Name] and npcStates[npc.Name].isTalking then return end
    
    local randomOffset = Vector3.new(
        math.random(-wanderRange, wanderRange),
        0,
        math.random(-wanderRange, wanderRange)
    )
    local targetPosition = spawnPosition + randomOffset
    
    humanoid:MoveTo(targetPosition)
end

-- starts npc wandering loop
local function startWandering(npc, spawnPosition, wanderRange, walkSpeed)
    local humanoid = npc:FindFirstChild("Humanoid")
    if humanoid then
        humanoid.WalkSpeed = walkSpeed
    end
    
    task.spawn(function()
        while npc and npc.Parent do
            task.wait(math.random(5, 10))
            
            if not (npcStates[npc.Name] and npcStates[npc.Name].isTalking) then
                wanderRandomly(npc, spawnPosition, wanderRange)
            end
        end
    end)
end

-- stops npc and makes them look at player during conversation
local function approachPlayer(npc, player, walkSpeed)
    local humanoid = npc:FindFirstChild("Humanoid")
    local hrp = npc:FindFirstChild("HumanoidRootPart")
    local playerHrp = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
    
    if not humanoid or not hrp or not playerHrp then return end
    
    npcStates[npc.Name] = npcStates[npc.Name] or {}
    npcStates[npc.Name].isTalking = true
    npcStates[npc.Name].talkingTo = player
    npcStates[npc.Name].walkSpeed = walkSpeed
    
    stopMovement(npc)
    facePlayer(npc, player)
    
    -- keep facing player while talking
    task.spawn(function()
        while npcStates[npc.Name] and npcStates[npc.Name].isTalking and npcStates[npc.Name].talkingTo == player do
            facePlayer(npc, player)
            task.wait(0.3)
        end
    end)
end

-- lets npc wander again after conversation ends
local function releaseNPC(npc)
    task.delay(8, function()
        if npcStates[npc.Name] then
            local walkSpeed = npcStates[npc.Name].walkSpeed or 10
            
            npcStates[npc.Name].isTalking = false
            npcStates[npc.Name].talkingTo = nil
            
            resumeMovement(npc, walkSpeed)
        end
    end)
end

-- handles player messages and gets ai response
local function handlePlayerMessage(player, npc, message, personality, walkSpeed)
    if processingMessages[player.UserId .. "_" .. npc.Name] then return end
    
    processingMessages[player.UserId .. "_" .. npc.Name] = true
    
    approachPlayer(npc, player, walkSpeed)
    task.wait(0.5)
    
    showLoadingBubble(npc)
    
    local success, response = pcall(function()
        return sendToAPI(tonumber(player.UserId), message, personality)
    end)
    
    if success and response and response ~= "" then
        response = response:gsub("%*", "") -- remove asterisks from actions
        showNPCBubble(npc, response)
    else
        showNPCBubble(npc, "The spirits are unclear... sips Monster Energy nervously") -- fallback response
    end
    
    releaseNPC(npc)
    
    task.delay(2, function()
        processingMessages[player.UserId .. "_" .. npc.Name] = nil
    end)
end

-- detects when player chats near npc
local function setupPlayerChatDetection(player)
    local function onPlayerChat(message)
        if not player.Character then return end
        
        local humanoidRootPart = player.Character:FindFirstChild("HumanoidRootPart")
        if not humanoidRootPart then return end
        
        for npcName, config in pairs(NPCConfigs) do
            local npc = workspace:FindFirstChild(npcName)
            
            if npc and npc:FindFirstChild("HumanoidRootPart") then
                local npcRoot = npc.HumanoidRootPart
                local distance = (humanoidRootPart.Position - npcRoot.Position).Magnitude
                
                if distance <= config.TriggerDistance then
                    task.spawn(function()
                        handlePlayerMessage(player, npc, message, config.Personality, config.WalkSpeed)
                    end)
                    break
                end
            end
        end
    end
    
    if player.Character then
        player.Chatted:Connect(onPlayerChat)
    end
    
    player.CharacterAdded:Connect(function(character)
        character:WaitForChild("HumanoidRootPart")
        player.Chatted:Connect(onPlayerChat)
    end)
end

-- greets players when they get close
local function setupNPCGreeting(npc, greeting, triggerDistance, walkSpeed)
    local greetedPlayers = {}
    
    task.spawn(function()
        while npc and npc.Parent do
            for _, player in ipairs(Players:GetPlayers()) do
                if player.Character then
                    local hrp = player.Character:FindFirstChild("HumanoidRootPart")
                    local npcHrp = npc:FindFirstChild("HumanoidRootPart")
                    
                    if hrp and npcHrp then
                        local distance = (hrp.Position - npcHrp.Position).Magnitude
                        
                        if distance <= triggerDistance and not greetedPlayers[player.UserId] then
                            approachPlayer(npc, player, walkSpeed)
                            task.wait(1)
                            showNPCBubble(npc, greeting)
                            greetedPlayers[player.UserId] = true
                            
                            -- reset greeting when player leaves
                            task.spawn(function()
                                task.wait(20)
                                local currentHrp = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
                                if currentHrp and npcHrp then
                                    local currentDistance = (currentHrp.Position - npcHrp.Position).Magnitude
                                    if currentDistance > triggerDistance * 2 then
                                        greetedPlayers[player.UserId] = nil
                                        releaseNPC(npc)
                                    end
                                end
                            end)
                        end
                    end
                end
            end
            task.wait(3)
        end
    end)
end

-- sets up all npcs from config
local function initializeNPCs()
    for npcName, config in pairs(NPCConfigs) do
        local npc = workspace:FindFirstChild(npcName)
        
        if npc and npc:FindFirstChild("Humanoid") then
            local hrp = npc:FindFirstChild("HumanoidRootPart")
            if hrp then
                local spawnPosition = hrp.Position
                startWandering(npc, spawnPosition, config.WanderRange, config.WalkSpeed)
                setupNPCGreeting(npc, config.Greeting, config.TriggerDistance, config.WalkSpeed)
            end
        end
    end
end

for _, player in ipairs(Players:GetPlayers()) do
    setupPlayerChatDetection(player)
end

Players.PlayerAdded:Connect(setupPlayerChatDetection) -- setup chat detection for new players


initializeNPCs() -- start npc behavior loops
