-- AI-powered NPC system for Roblox using Groq API. Features conversation memory, 
-- proximity-based chat detection, NPC wandering behavior, and dynamic greetings. 
-- Easily customizable through NPCConfigs table.
-- STAFN0

-- these are the core roblox services we need:
-- Chat handles the speech bubbles above npc heads
-- Players lets us access all connected players and listen for new ones joining
-- PathfindingService is imported here for potential future use with smarter navigation
-- HttpService is what actually lets us reach the external groq api (needs to be enabled in game settings)
local ChatService = game:GetService("Chat")
local Players = game:GetService("Players")
local PathfindingService = game:GetService("PathfindingService")
local HttpService = game:GetService("HttpService")

-- API_KEY is pulled from roblox secrets instead of being hardcoded so it never leaks in the script
-- API_URL points to groq's openai-compatible endpoint, meaning we can use the same request format as openai
-- MODEL defines which language model handles the responses - swapping this string changes the entire AI behavior
local API_KEY = HttpService:GetSecret("API_KEY") -- Secert Api Key
local API_URL = "https://api.groq.com/openai/v1/chat/completions" -- Groq Api EndPoint
local MODEL = "openai/gpt-oss-120b" -- The Api Model

-- conversationHistories stores the full message history per player userId so the AI remembers context across messages
-- processingMessages acts as a lock - if the AI is already thinking for a player+npc pair, we ignore new messages until its done
-- npcStates tracks whether each NPC is currently mid-conversation, who theyre talking to, and their normal walk speed so we can restore it later
-- releaseTimers holds active task.delay handles so we can cancel and restart them if the player messages again before the timer fires
local conversationHistories = {} -- stores chat history for each player (keeps context between messages)
local processingMessages = {} -- prevents duplicate responses while AI is thinking
local npcStates = {} -- tracks if NPC is talking, who they're talking to, and their walk speed
local releaseTimers = {} -- stores active timers for releasing NPCs after conversations end


-- NPCConfigs is the main configuration table - each key is the exact name of the NPC model in workspace
-- adding a new NPC to the game just means adding a new entry here, no other code needs to change
-- Personality is the system prompt that shapes how the AI responds - it sets rules, tone, and conversation goals
-- Greeting is shown once when a player first enters range, before any real conversation starts
-- TriggerDistance controls how close a player needs to be for chat to register and for the greeting to trigger
-- WanderRange is the radius (in studs) the NPC roams from its spawn point when not in conversation
-- WalkSpeed sets the humanoid speed - stored here so we can pause it during conversations and restore it after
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

-- we only initialize a history entry when one doesnt already exist for that userId
-- the first message is always the system prompt - this is what groq reads to understand the NPCs personality
-- its added once and then stays at index [1] throughout the whole conversation so the AI never forgets its role
local function initializeHistory(userId, systemPrompt)
	if not conversationHistories[userId] then
		conversationHistories[userId] = {
			{role = "system", content = systemPrompt}
		}
	end
end

-- every message (user or assistant) gets appended to the history so the AI has full context for each reply
-- we cap the history at 21 entries (1 system prompt + 20 messages) to avoid hitting api token limits
-- when trimming, we always keep index [1] (the system prompt) and slice the most recent 19 messages after it
-- this means older parts of the conversation are forgotten naturally, like short-term memory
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

-- this is the core function that talks to groq - it builds the request, sends it, and returns the AI text
-- we initialize history here too as a fallback in case something calls this before initializeHistory runs
-- the players message is added to history before the request so its included in the context the AI receives
-- temperature (0.7) and top_p (0.9) control how creative vs predictable the responses are - these values give natural but consistent replies
-- stream is false because we want the full response at once, not chunks - roblox cant easily handle streaming anyway
-- pcall wraps the http request so a failed api call doesnt crash the entire script, it just returns a fallback string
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

	-- response.Success checks the http status code, not just whether the pcall worked
	-- data.choices[1].message.content is the standard openai response format groq follows
	-- the assistant reply gets added to history here so future messages have the full back-and-forth context
	if success and response.Success then
		local data = HttpService:JSONDecode(response.Body)
		local aiResponse = data.choices[1].message.content
		addToHistory(userId, "assistant", aiResponse)
		return aiResponse
	else
		return "Sorry, I'm having trouble thinking right now..."
	end
end

-- ChatService:Chat() is what creates the speech bubble above the NPCs head in-game
-- we cap messages at 128 characters because roblox chat bubbles clip or break with very long strings
-- if the message is empty for some reason we show a default line instead of showing nothing at all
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

-- shows "..." while we wait for the API to respond so the player knows the NPC registered their message
-- its a simple UX trick to avoid the awkward silence while the http request is processing
local function showLoadingBubble(npc)
	local head = npc:FindFirstChild("Head")
	if head then
		ChatService:Chat(head, "...", Enum.ChatColor.Blue)
	end
end

-- we multiply the direction by Vector3.new(1, 0, 1) to zero out the Y axis
-- this prevents the NPC from tilting up or down to face players on different elevations, keeping rotation flat on the ground
-- CFrame.new(position, lookAt) is how you make a part face a world position in roblox
local function facePosition(npc, targetPosition)
	local hrp = npc:FindFirstChild("HumanoidRootPart")
	if hrp then
		local direction = (targetPosition - hrp.Position) * Vector3.new(1, 0, 1) -- ignore y axis
		if direction.Magnitude > 0.1 then
			hrp.CFrame = CFrame.new(hrp.Position, hrp.Position + direction)
		end
	end
end

-- wrapper around facePosition that takes a player object instead of a raw position
-- we target the HumanoidRootPart because thats the center of the characters body, gives the most natural look direction
local function facePlayer(npc, player)
	if player.Character then
		local playerHrp = player.Character:FindFirstChild("HumanoidRootPart")
		if playerHrp then
			facePosition(npc, playerHrp.Position)
		end
	end
end

-- setting WalkSpeed to 0 alone isnt enough - the humanoid will still try to finish its current MoveTo path
-- so we also call MoveTo on the NPCs own position to cancel the active movement goal before zeroing the speed
local function stopMovement(npc)
	local humanoid = npc:FindFirstChild("Humanoid")
	local hrp = npc:FindFirstChild("HumanoidRootPart")
	if humanoid and hrp then
		humanoid:MoveTo(hrp.Position)
		humanoid.WalkSpeed = 0
	end
end

-- restores the walk speed that was configured in NPCConfigs so the NPC goes back to normal after a conversation
local function resumeMovement(npc, walkSpeed)
	local humanoid = npc:FindFirstChild("Humanoid")
	if humanoid then
		humanoid.WalkSpeed = walkSpeed
	end
end

-- picks a random point within wanderRange studs from the spawn position and moves the NPC there
-- we skip this if the NPC is currently in a conversation so wandering never interrupts an active interaction
-- the Y offset is always 0 because we only want horizontal movement, not vertical displacement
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

-- runs in its own thread via task.spawn so it doesnt block any other code
-- the loop picks a new wander target every 5-10 seconds (random so it feels less robotic)
-- the while loop condition checks npc.Parent so wandering automatically stops if the NPC gets removed from the game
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

-- when a player messages the NPC, we stop it from wandering and make it focus on them
-- npcStates is updated here with isTalking = true, which is what prevents wanderRandomly from firing during a conversation
-- we also store who theyre talking to (talkingTo) so the facing loop knows to keep looking at that specific player
-- the facing loop in task.spawn runs every 0.3 seconds - this keeps the NPC looking at the player even if they move around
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

-- we cancel any existing release timer before starting a new one
-- this is important because if a player sends another message while the NPC is about to be released,
-- the old timer would fire and release the NPC mid-conversation - cancelling it resets the 8 second window
-- after 8 seconds of no messages the NPC sets isTalking to false, clears talkingTo, and resumes wandering
-- the timer handle is cleared from the table after it fires so we dont hold stale references
local function releaseNPC(npc)
	-- Cancel any existing timer
	if releaseTimers[npc.Name] then
		task.cancel(releaseTimers[npc.Name])
	end

	-- Start new timer
	releaseTimers[npc.Name] = task.delay(8, function()
		if npcStates[npc.Name] then
			local walkSpeed = npcStates[npc.Name].walkSpeed or 10

			npcStates[npc.Name].isTalking = false
			npcStates[npc.Name].talkingTo = nil

			resumeMovement(npc, walkSpeed)
		end
		releaseTimers[npc.Name] = nil
	end)
end

-- the key name is userId + npc name combined so two different players can talk to different NPCs at the same time
-- if that key already exists in processingMessages we return early - this prevents the same player spamming the NPC and getting double responses
-- approachPlayer is called first so the NPC immediately stops and faces the player before we even get the API response
-- task.wait(0.5) gives the stop + face animations a moment to settle before the loading bubble appears
-- we strip asterisks from the response because groq sometimes adds *action text* like *nods* that looks bad in chat bubbles
-- releaseNPC is called after the response is shown - the 8 second timer starts here
-- the processingMessages lock is cleared after 2 seconds (not immediately) to give a small cooldown between messages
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

-- player.Chatted fires every time this player sends a message in chat
-- we check distance inside the handler so it only triggers if the player is actually close to an NPC
-- we loop through all NPCConfigs and check against each NPC in workspace - this scales automatically as more NPCs are added
-- break stops the loop after the first matching NPC so a single message doesnt accidentally trigger multiple NPCs
-- task.spawn keeps each message handler in its own thread so one slow API call doesnt block chat for other players
-- CharacterAdded re-connects the Chatted event after respawn because the character reference changes and old connections may not carry over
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

-- greetedPlayers is a local table per NPC so each NPC independently tracks who it has already greeted
-- the loop runs every 3 seconds checking all online players - frequent enough to feel responsive, not so frequent it kills performance
-- when a player enters range and hasnt been greeted yet, we make the NPC face them, wait 1 second, then show the greeting bubble
-- after greeting, a separate task waits 20 seconds then checks if the player left the area (2x trigger distance)
-- if they did leave, we clear their greeted flag so they get greeted again next time they come back, and release the NPC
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

-- loops through NPCConfigs and finds each NPC by name in workspace
-- we store the spawn position from HumanoidRootPart.Position at startup so wandering always stays relative to where the NPC began
-- startWandering and setupNPCGreeting both run their own internal loops via task.spawn so they run in parallel without blocking each other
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

-- handle players who were already in the server when this script loaded (loop handles existing players)
-- PlayerAdded handles anyone who joins after the script starts - both are needed to cover all cases
for _, player in ipairs(Players:GetPlayers()) do
	setupPlayerChatDetection(player)
end

Players.PlayerAdded:Connect(setupPlayerChatDetection) -- setup chat detection for new players


initializeNPCs() -- start npc behavior loops
