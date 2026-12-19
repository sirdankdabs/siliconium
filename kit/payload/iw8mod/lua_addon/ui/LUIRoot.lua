-- Siliconium IW8-Mod In-Game Bot Manager (native LUI addon for ui/LUIRoot.lua)
-- Hooks LUI.UIRoot.init (after LUIStartup finishes all requires) and activates strictly in-game.
-- Talks to Bots.gsc + native IW8 engine dvars. All bindings are strictly local (_G is locked).

if not LUI or not LUI.UIRoot or not LUI.UIRoot.init then
	return
end

local MENU_NAME = "IW8BotManagerMenu"

local COUNTS = { 1, 2, 5, 8, 10, 12, 16, 20, 25, 30 }
local AUTOSPAWN_COUNTS = { 0, 4, 6, 8, 10, 12, 16, 20 }
local WZ_BOT_CAPS = { 6, 8, 10, 12, 16, 20, 0 }

local DIFFICULTIES = {
	{ label = "RECRUIT",  color = 0x5CC8FF },
	{ label = "REGULAR",  color = 0x5CE67A },
	{ label = "HARDENED", color = 0xFFB84D },
	{ label = "VETERAN",  color = 0xFF5A5A },
	{ label = "MIXED",    color = 0xC78CFF },
}

local TEAMS = {
	{ label = "AUTO-ASSIGN" },
	{ label = "ENEMIES" },
	{ label = "MY TEAM" },
	{ label = "ALLIES" },
	{ label = "AXIS" },
}

local COLORS = {
	backdrop      = 0x0B0E12,
	panelBg       = 0x11161C,
	panelBorder   = 0x2B3440,
	headerBg      = 0x161D26,
	accent        = 0xE6B84C,
	rowBg         = 0x19212B,
	rowFocusBg    = 0x273445,
	actionBg      = 0x1D3326,
	actionFocus   = 0x28543A,
	actionAccent  = 0x5CE67A,
	dangerBg      = 0x331B1D,
	dangerFocus   = 0x57262A,
	dangerAccent  = 0xFF5A5A,
	presetBg      = 0x1A222E,
	presetFocus   = 0x2B3A4F,
	textPrimary   = 0xF2F5F8,
	textSecondary = 0x9AA7B8,
	onBadge       = 0x5CE67A,
	offBadge      = 0x7A8798,
	statBarBg     = 0x0D1218,
}

local MODIFIERS = {
	{ dvar = "bot_DisableAllAI",        obf = "NKOLRNSOKM", bridge = "botmod_ai",        label = "Freeze All Bot AI",          desc = "Pause all bot thinking, aiming, and movement" },
	{ dvar = "bot_DisableAttack",       obf = "NSRQOLSQLT", bridge = "botmod_noattack",  label = "Pacifist Mode (No Firing)",  desc = "Bots move and navigate without shooting" },
	{ dvar = "bot_DisableMovement",     obf = "MORQPNORMS", bridge = "botmod_nomove",    label = "Stationary Bots (No Move)",  desc = "Keep bots standing in place as targets" },
	{ dvar = "bot_DisableGrenadeThrow", obf = "LRONSQQOOR", bridge = "botmod_nogrenade", label = "Disable Grenades",           desc = "Prevent bots from throwing lethals or tacticals" },
	{ dvar = "bot_DisableKillstreaks",  obf = "SRNSRQLQ",   bridge = "botmod_nostreaks", label = "Disable Killstreaks",        desc = "Prevent bots from calling killstreaks" },
	{ dvar = "bot_NoTarget",            obf = "MKQNRNNKQN", bridge = "botmod_notarget",  label = "Ignore Players (No Target)", desc = "Bots will not target or engage you" },
	{ dvar = "bot_GodMode",             obf = "NNNMPLPMSK", bridge = "botmod_god",       label = "Invulnerable Bots",          desc = "Bots cannot take lethal damage" },
	{ dvar = "bot_SkipKillcams",        obf = "NKKQNKLROO", bridge = "botmod_skipcam",   label = "Skip Bot Killcams",          desc = "Bots respawn faster without watching killcams" },
}

local PRESETS = {
	{ id = 1, label = "WARMUP",        summary = "6 Recruit - Smooth warmup",           diff = 0, mods = {} },
	{ id = 2, label = "ACTIVE MATCH",  summary = "10 WZ / 15 MP - Balanced Regular",    diff = 1, mods = {} },
	{ id = 3, label = "VETERAN CHAOS", summary = "12 WZ / 25 MP - High intensity",      diff = 3, mods = {} },
	{ id = 4, label = "AIM PRACTICE",  summary = "10 Recruit - Pacifist / No nades",    diff = 0, mods = { bot_DisableAttack = true, bot_DisableGrenadeThrow = true, bot_DisableKillstreaks = true } },
}

local state = {
	countIndex = 5, -- default 10 bots (fast serialized 1-by-1 spawn)
}

local hookedTypes = {}
local inlineInjectedRecently = false

local function getScale()
	return _1080p or 1
end

local function getFont(kind)
	if FONTS and FONTS.GetFont then
		if kind == "bold" and FONTS.MainBold and FONTS.MainBold.File then
			return FONTS.GetFont(FONTS.MainBold.File)
		end
		if kind == "body" and FONTS.BodyRegular and FONTS.BodyRegular.File then
			return FONTS.GetFont(FONTS.BodyRegular.File)
		end
		if FONTS.MainRegular and FONTS.MainRegular.File then
			return FONTS.GetFont(FONTS.MainRegular.File)
		end
	end
	return nil
end

local function execCmd(cmd)
	if not Engine then
		return false
	end
	if Engine.ExecNow then
		local ok = pcall(Engine.ExecNow, cmd)
		if ok then
			return true
		end
	end
	if Engine.Exec then
		local ok = pcall(Engine.Exec, cmd)
		if ok then
			return true
		end
	end
	return false
end

local function setDvarValue(name, value, archive)
	local verb = archive and "seta " or "set "
	return execCmd(verb .. name .. " " .. tostring(value))
end

local function getDvarIntSafe(name, fallback)
	if Dvar and Dvar.GetDvarInt then
		local ok, val = pcall(Dvar.GetDvarInt, name)
		if ok and type(val) == "number" then
			return math.floor(val)
		end
	end
	if Dvar and Dvar.GetDvarString then
		local ok, str = pcall(Dvar.GetDvarString, name)
		if ok and str then
			local n = tonumber(str)
			if n then
				return math.floor(n)
			end
		end
	end
	return fallback
end

local function getDvarBoolSafe(name, fallback)
	if Dvar and Dvar.GetDvarBool then
		local ok, val = pcall(Dvar.GetDvarBool, name)
		if ok and type(val) == "boolean" then
			return val
		end
	end
	local n = getDvarIntSafe(name, -1)
	if n >= 0 then
		return n ~= 0
	end
	return fallback
end

local function playUiSound(kind)
	if not Engine or not Engine.PlaySound then
		return
	end
	local sound = nil
	if SOUND_SETS then
		if kind == "gain" and SOUND_SETS.default and SOUND_SETS.default.gainFocus then
			sound = SOUND_SETS.default.gainFocus
		elseif kind == "action" and SOUND_SETS.default and SOUND_SETS.default.action then
			sound = SOUND_SETS.default.action
		elseif kind == "back" and SOUND_SETS.default and SOUND_SETS.default.back then
			sound = SOUND_SETS.default.back
		elseif kind == "select" and SOUND_SETS.default and SOUND_SETS.default.selectAlt then
			sound = SOUND_SETS.default.selectAlt
		elseif SOUND_SETS.mainMenu and SOUND_SETS.mainMenu.start then
			sound = SOUND_SETS.mainMenu.start
		end
	end
	if sound then
		pcall(Engine.PlaySound, sound)
	end
end

local function findIndexInList(list, target, defaultIdx)
	for i = 1, #list do
		if list[i] == target then
			return i
		end
	end
	return defaultIdx
end

local function resolveControllerIndex(menu, controller, self)
	local ctrl = nil
	if type(controller) == "table" then
		ctrl = controller.controllerIndex
	elseif type(controller) == "number" then
		ctrl = controller
	end
	if not ctrl and type(menu) == "table" then
		ctrl = menu.controllerIndex
	end
	if not ctrl and self and self.getRootController then
		local ok, rootCtrl = pcall(self.getRootController, self)
		if ok and type(rootCtrl) == "number" then
			ctrl = rootCtrl
		end
	end
	return ctrl or 0
end

local function makeRect(id, colorHex, alpha, l, r, t, b, la, ra, ta, ba)
	local img = LUI.UIImage.new()
	img.id = id
	img:SetRGBFromInt(colorHex, 0)
	img:SetAlpha(alpha or 1, 0)
	img:SetAnchorsAndPosition(la or 0, ra or 1, ta or 0, ba or 1, l or 0, r or 0, t or 0, b or 0)
	return img
end

local function makeText(id, text, fontKind, colorHex, align, l, r, t, b, la, ra, ta, ba)
	local elem = LUI.UIText.new()
	elem.id = id
	local f = getFont(fontKind)
	if f then
		elem:SetFont(f)
	end
	elem:SetRGBFromInt(colorHex or COLORS.textPrimary, 0)
	elem:SetAlignment(align or LUI.Alignment.Left)
	if elem.SetVerticalAlignment and LUI.Alignment.Center then
		pcall(elem.SetVerticalAlignment, elem, LUI.Alignment.Center)
	end
	if elem.SetWordWrap then
		pcall(elem.SetWordWrap, elem, false)
	end
	elem:SetAnchorsAndPosition(la or 0, ra or 1, ta or 0, ba or 1, l or 0, r or 0, t or 0, b or 0)
	elem:setText(text or "", 0)
	return elem
end

local function openBotManager(controllerIndex)
	if not LUI or not LUI.FlowManager then
		return
	end
	if LUI.FlowManager.IsInStack and LUI.FlowManager.IsInStack(MENU_NAME) then
		return
	end
	local ctrl = controllerIndex or 0
	playUiSound("action")
	if LUI.FlowManager.RequestPopupMenu then
		local ok = pcall(LUI.FlowManager.RequestPopupMenu, nil, MENU_NAME, true, ctrl, false, { controllerIndex = ctrl })
		if ok then
			return
		end
	end
	if LUI.FlowManager.RequestAddMenu then
		pcall(LUI.FlowManager.RequestAddMenu, MENU_NAME, true, ctrl, false, { controllerIndex = ctrl }, true)
	end
end

local function wireVerticalNavigation(buttons)
	local n = #buttons
	if n == 0 then
		return
	end
	for i = 1, n do
		local b = buttons[i]
		b.navigation = b.navigation or {}
		b.navigation.up = buttons[i > 1 and (i - 1) or n]
		b.navigation.down = buttons[i < n and (i + 1) or 1]
	end
end

local function linkColumns(leftButtons, rightButtons)
	local nl = #leftButtons
	local nr = #rightButtons
	if nl == 0 or nr == 0 then
		return
	end
	for i = 1, nl do
		local b = leftButtons[i]
		if not b._isSelector then
			local targetIdx = math.min(i, nr)
			b.navigation = b.navigation or {}
			b.navigation.right = rightButtons[targetIdx]
			b.navigation.left = rightButtons[targetIdx]
		end
	end
	for i = 1, nr do
		local b = rightButtons[i]
		if not b._isSelector then
			local targetIdx = math.min(i, nl)
			b.navigation = b.navigation or {}
			b.navigation.left = leftButtons[targetIdx]
			b.navigation.right = leftButtons[targetIdx]
		end
	end
end

local function focusElement(target, ctrl)
	if not target then
		return
	end
	pcall(function()
		target:processEvent({ name = "gain_focus", controller = ctrl })
	end)
end

local function unfocusElement(target, ctrl)
	if not target then
		return
	end
	pcall(function()
		target:processEvent({ name = "lose_focus", controller = ctrl })
	end)
end

-- ============================================================================
-- Native MW2019 Bot Manager Menu ("IW8BotManagerMenu")
-- ============================================================================
local function buildBotManagerMenu(menu, controller)
	local s = getScale()
	local self = LUI.UIElement.new()
	self.id = MENU_NAME
	self:SetAnchorsAndPosition(0, 0, 0, 0, 0, 0, 0, 0)

	local ctrl = resolveControllerIndex(menu, controller, self)
	self._controllerIndex = ctrl
	self._activeColumn = "left"
	self._lastFocusedLeft = nil
	self._lastFocusedRight = nil

	if MenuBuilder and MenuBuilder.IsTypeRegistered and MenuBuilder.IsTypeRegistered("InGameMenuBackground") then
		local ok, inGameBg = pcall(MenuBuilder.BuildRegisteredType, "InGameMenuBackground", { controllerIndex = ctrl })
		if ok and inGameBg then
			inGameBg.id = "BotManagerInGameBg"
			inGameBg:SetAnchorsAndPosition(0, 0, 0, 0, 0, 0, 0, 0)
			self:addElement(inGameBg)
		end
	end

	local scrim = makeRect("BotManagerScrim", COLORS.backdrop, 0.80, 0, 0, 0, 0, 0, 0, 0, 0)
	scrim:SetHandleMouse(true)
	self:addElement(scrim)

	-- Main centered container (1640 x 880 inside 1920 x 1080 safe zone)
	local panelW = 1640 * s
	local panelH = 880 * s
	local panel = LUI.UIElement.new()
	panel.id = "BotManagerPanel"
	panel:SetAnchorsAndPosition(0.5, 0.5, 0.5, 0.5, -panelW * 0.5, panelW * 0.5, -panelH * 0.5 - 12 * s, panelH * 0.5 - 12 * s)
	self:addElement(panel)

	panel:addElement(makeRect("PanelFill", COLORS.panelBg, 0.96, 0, 0, 0, 0, 0, 0, 0, 0))
	panel:addElement(makeRect("BorderTop",    COLORS.accent,      0.95, 0, 0, 0, 3 * s,  0, 0, 0, 1))
	panel:addElement(makeRect("BorderBottom", COLORS.panelBorder, 0.90, 0, 0, -2 * s, 0, 0, 0, 1, 0))
	panel:addElement(makeRect("BorderLeft",   COLORS.panelBorder, 0.90, 0, 2 * s, 0, 0,  0, 1, 0, 0))
	panel:addElement(makeRect("BorderRight",  COLORS.panelBorder, 0.90, -2 * s, 0, 0, 0, 1, 0, 0, 0))

	local headerH = 92 * s
	panel:addElement(makeRect("HeaderBg", COLORS.headerBg, 1.0, 2 * s, -2 * s, 3 * s, headerH, 0, 0, 0, 1))
	panel:addElement(makeRect("HeaderDivider", COLORS.panelBorder, 0.8, 2 * s, -2 * s, headerH, headerH + 1 * s, 0, 0, 0, 1))

	panel:addElement(makeText("TitleText", "BOT MANAGER", "bold", COLORS.textPrimary, LUI.Alignment.Left,
		32 * s, 560 * s, 14 * s, 54 * s, 0, 1, 0, 1))
	panel:addElement(makeText("SubtitleText", "IW8-MOD  -  IN-GAME CONTROLS (NO CONSOLE REQUIRED)", "body", COLORS.accent, LUI.Alignment.Left,
		34 * s, 720 * s, 56 * s, 78 * s, 0, 1, 0, 1))

	local statsBox = LUI.UIElement.new()
	statsBox.id = "StatsBox"
	statsBox:SetAnchorsAndPosition(1, 0, 0, 1, -670 * s, -28 * s, 16 * s, 76 * s)
	panel:addElement(statsBox)
	statsBox:addElement(makeRect("StatsBg", COLORS.statBarBg, 0.95, 0, 0, 0, 0, 0, 0, 0, 0))
	statsBox:addElement(makeRect("StatsAccent", COLORS.accent, 0.85, 0, 3 * s, 0, 0, 0, 1, 0, 0))

	local statsPrimaryText = makeText("StatsPrimary", "ACTIVE BOTS: 0   |   ALIVE: 0", "bold", COLORS.textPrimary, LUI.Alignment.Left,
		18 * s, -16 * s, 8 * s, 34 * s, 0, 0, 0, 1)
	statsBox:addElement(statsPrimaryText)

	local statsSecondaryText = makeText("StatsSecondary", "ENEMIES: 0   -   ALLIES: 0   -   LOBBY CAP: 150", "body", COLORS.textSecondary, LUI.Alignment.Left,
		18 * s, -16 * s, 34 * s, 54 * s, 0, 0, 0, 1)
	statsBox:addElement(statsSecondaryText)

	local footerH = 54 * s
	panel:addElement(makeRect("FooterBg", COLORS.statBarBg, 0.95, 2 * s, -2 * s, -footerH - 2 * s, -2 * s, 0, 0, 1, 0))
	panel:addElement(makeRect("FooterDivider", COLORS.panelBorder, 0.8, 2 * s, -2 * s, -footerH - 3 * s, -footerH - 2 * s, 0, 0, 1, 0))

	local descText = makeText("DescText", "Select an option. Use Left/Right or click arrows to adjust values.", "body", COLORS.textSecondary, LUI.Alignment.Left,
		32 * s, 1020 * s, -footerH + 10 * s, -14 * s, 0, 1, 1, 0)
	panel:addElement(descText)

	local toastText = makeText("ToastText", "", "bold", COLORS.accent, LUI.Alignment.Right,
		-620 * s, -32 * s, -footerH + 10 * s, -14 * s, 1, 0, 1, 0)
	panel:addElement(toastText)

	local function setDescription(msg)
		descText:setText(msg or "", 0)
	end

	local function showToast(msg, colorHex)
		toastText:SetRGBFromInt(colorHex or COLORS.accent, 0)
		toastText:setText(msg or "", 0)
	end

	local diffIndex = getDvarIntSafe("botdifficulty", 0)
	if diffIndex < 0 or diffIndex > 4 then
		diffIndex = 0
	end
	local teamIndex = getDvarIntSafe("botteam", 0)
	if teamIndex < 0 or teamIndex > 4 then
		teamIndex = 0
	end
	local autoSpawnVal = getDvarIntSafe("botautospawn", 0)
	local autoSpawnIdx = findIndexInList(AUTOSPAWN_COUNTS, autoSpawnVal, 1)
	local autoFillOn = getDvarIntSafe("botautofill", 0) > 0
	local wzCapVal = getDvarIntSafe("botmaxwz", 12)
	local wzCapIdx = findIndexInList(WZ_BOT_CAPS, wzCapVal, 4)

	local modifierState = {}
	for i = 1, #MODIFIERS do
		local m = MODIFIERS[i]
		modifierState[m.dvar] = (getDvarIntSafe(m.bridge, 0) > 0)
			or getDvarBoolSafe(m.obf, false)
			or getDvarBoolSafe(m.dvar, false)
	end

	local colW = 768 * s
	local leftX = 32 * s
	local rightX = leftX + colW + 40 * s
	local contentTop = headerH + 20 * s

	panel:addElement(makeRect("CenterDivider", COLORS.panelBorder, 0.55, leftX + colW + 19 * s, leftX + colW + 21 * s, contentTop, panelH - footerH - 18 * s, 0, 1, 0, 1))

	local leftButtons = {}
	local rightButtons = {}
	local refreshCallbacks = {}

	local function addSectionLabel(colX, y, title)
		panel:addElement(makeText("Sec_" .. title, title, "bold", COLORS.accent, LUI.Alignment.Left,
			colX, colX + colW, y, y + 22 * s, 0, 1, 0, 1))
		panel:addElement(makeRect("SecLine_" .. title, COLORS.panelBorder, 0.85, colX, colX + colW, y + 24 * s, y + 25 * s, 0, 1, 0, 1))
		return y + 34 * s
	end

	local function registerFocusTracking(btn, colName, desc)
		btn:addEventHandler("gain_focus", function()
			self._activeColumn = colName
			if colName == "left" then
				self._lastFocusedLeft = btn
			else
				self._lastFocusedRight = btn
			end
			setDescription(desc)
		end)
		btn:addEventHandler("button_over", function()
			self._activeColumn = colName
			if colName == "left" then
				self._lastFocusedLeft = btn
			else
				self._lastFocusedRight = btn
			end
			playUiSound("gain")
			setDescription(desc)
		end)
	end

	local function addSelectorRow(colName, colList, colX, y, id, label, desc, getDisplay, onStep)
		local rowH = 44 * s
		local btn = LUI.UIButton.new()
		btn.id = id
		btn._isSelector = true
		btn:SetAnchorsAndPosition(0, 1, 0, 1, colX, colX + colW, y, y + rowH)
		panel:addElement(btn)

		local bg = makeRect(id .. "_Bg", COLORS.rowBg, 0.92, 0, 0, 0, 0, 0, 0, 0, 0)
		local accent = makeRect(id .. "_Acc", COLORS.accent, 0, 0, 4 * s, 0, 0, 0, 1, 0, 0)
		local lbl = makeText(id .. "_Lbl", label, "regular", COLORS.textPrimary, LUI.Alignment.Left,
			16 * s, 400 * s, 8 * s, rowH - 8 * s, 0, 1, 0, 1)

		local valBoxW = 290 * s
		local valBg = makeRect(id .. "_ValBg", COLORS.statBarBg, 0.85, -valBoxW - 10 * s, -10 * s, 6 * s, rowH - 6 * s, 1, 0, 0, 1)
		local leftArrow = makeText(id .. "_Prev", "<", "bold", COLORS.textSecondary, LUI.Alignment.Center,
			-valBoxW - 10 * s, -valBoxW + 30 * s, 6 * s, rowH - 6 * s, 1, 0, 0, 1)
		local rightArrow = makeText(id .. "_Next", ">", "bold", COLORS.textSecondary, LUI.Alignment.Center,
			-50 * s, -10 * s, 6 * s, rowH - 6 * s, 1, 0, 0, 1)
		local valText = makeText(id .. "_Val", "", "bold", COLORS.textPrimary, LUI.Alignment.Center,
			-valBoxW + 30 * s, -50 * s, 6 * s, rowH - 6 * s, 1, 0, 0, 1)

		btn:addElement(bg)
		btn:addElement(accent)
		btn:addElement(lbl)
		btn:addElement(valBg)
		btn:addElement(leftArrow)
		btn:addElement(rightArrow)
		btn:addElement(valText)

		local function updateView()
			local txt, col = getDisplay()
			valText:setText(txt, 0)
			valText:SetRGBFromInt(col or COLORS.textPrimary, 0)
		end
		updateView()
		table.insert(refreshCallbacks, updateView)

		local skipActionOnce = false

		local prevHit = LUI.UIElement.new()
		prevHit.id = id .. "_PrevHit"
		prevHit:SetAnchorsAndPosition(1, 0, 0, 1, -valBoxW - 10 * s, -valBoxW + 34 * s, 4 * s, rowH - 4 * s)
		prevHit:SetHandleMouse(true)
		prevHit:addEventHandler("leftmouseup", function()
			skipActionOnce = true
			playUiSound("select")
			onStep(-1)
			updateView()
			return true
		end)
		btn:addElement(prevHit)

		local nextHit = LUI.UIElement.new()
		nextHit.id = id .. "_NextHit"
		nextHit:SetAnchorsAndPosition(1, 0, 0, 1, -54 * s, -10 * s, 4 * s, rowH - 4 * s)
		nextHit:SetHandleMouse(true)
		nextHit:addEventHandler("leftmouseup", function()
			skipActionOnce = true
			playUiSound("select")
			onStep(1)
			updateView()
			return true
		end)
		btn:addElement(nextHit)

		local function styleFocus()
			bg:SetRGBFromInt(COLORS.rowFocusBg, 0)
			accent:SetAlpha(1, 0)
			leftArrow:SetRGBFromInt(COLORS.accent, 0)
			rightArrow:SetRGBFromInt(COLORS.accent, 0)
		end
		local function styleBlur()
			bg:SetRGBFromInt(COLORS.rowBg, 0)
			accent:SetAlpha(0, 0)
			leftArrow:SetRGBFromInt(COLORS.textSecondary, 0)
			rightArrow:SetRGBFromInt(COLORS.textSecondary, 0)
		end
		btn:addEventHandler("button_over", styleFocus)
		btn:addEventHandler("gain_focus", styleFocus)
		btn:addEventHandler("button_up", styleBlur)
		btn:addEventHandler("lose_focus", styleBlur)
		btn:addEventHandler("button_action", function()
			if skipActionOnce then
				skipActionOnce = false
				return true
			end
			playUiSound("select")
			onStep(1)
			updateView()
			return true
		end)
		btn:addEventHandler("gamepad_button", function(_, ev)
			if not ev or not ev.down then
				return false
			end
			if ev.button == "left" then
				playUiSound("select")
				onStep(-1)
				updateView()
				return true
			elseif ev.button == "right" then
				playUiSound("select")
				onStep(1)
				updateView()
				return true
			end
			return false
		end)

		registerFocusTracking(btn, colName, desc)
		table.insert(colList, btn)
		return btn, y + rowH + 8 * s
	end

	local function addActionRow(colName, colList, colX, y, id, getLabel, subLabel, desc, style, onClick)
		local rowH = subLabel and (46 * s) or (42 * s)
		local btn = LUI.UIButton.new()
		btn.id = id
		btn:SetAnchorsAndPosition(0, 1, 0, 1, colX, colX + colW, y, y + rowH)
		panel:addElement(btn)

		local baseBg = COLORS.rowBg
		local focusBg = COLORS.rowFocusBg
		local accentCol = COLORS.accent
		if style == "primary" then
			baseBg = COLORS.actionBg
			focusBg = COLORS.actionFocus
			accentCol = COLORS.actionAccent
		elseif style == "danger" then
			baseBg = COLORS.dangerBg
			focusBg = COLORS.dangerFocus
			accentCol = COLORS.dangerAccent
		elseif style == "preset" then
			baseBg = COLORS.presetBg
			focusBg = COLORS.presetFocus
			accentCol = COLORS.accent
		end

		local bg = makeRect(id .. "_Bg", baseBg, 0.95, 0, 0, 0, 0, 0, 0, 0, 0)
		local accent = makeRect(id .. "_Acc", accentCol, style == "primary" and 0.9 or 0.45, 0, 4 * s, 0, 0, 0, 1, 0, 0)
		local lbl = makeText(id .. "_Lbl", type(getLabel) == "function" and getLabel() or getLabel, "bold", COLORS.textPrimary, LUI.Alignment.Left,
			16 * s, subLabel and 360 * s or (colW - 20 * s), 8 * s, rowH - 8 * s, 0, 1, 0, 1)

		btn:addElement(bg)
		btn:addElement(accent)
		btn:addElement(lbl)

		if subLabel then
			local sub = makeText(id .. "_Sub", subLabel, "body", COLORS.textSecondary, LUI.Alignment.Right,
				-400 * s, -16 * s, 8 * s, rowH - 8 * s, 1, 0, 0, 1)
			btn:addElement(sub)
		end

		if type(getLabel) == "function" then
			table.insert(refreshCallbacks, function()
				lbl:setText(getLabel(), 0)
			end)
		end

		local function styleFocus()
			bg:SetRGBFromInt(focusBg, 0)
			accent:SetAlpha(1, 0)
		end
		local function styleBlur()
			bg:SetRGBFromInt(baseBg, 0)
			accent:SetAlpha(style == "primary" and 0.9 or 0.45, 0)
		end
		btn:addEventHandler("button_over", styleFocus)
		btn:addEventHandler("gain_focus", styleFocus)
		btn:addEventHandler("button_up", styleBlur)
		btn:addEventHandler("lose_focus", styleBlur)
		btn:addEventHandler("button_action", function()
			playUiSound("action")
			onClick()
			return true
		end)

		registerFocusTracking(btn, colName, desc)
		table.insert(colList, btn)
		return btn, y + rowH + 8 * s
	end

	local function addToggleRow(colName, colList, colX, y, id, label, desc, getVal, onToggle)
		local rowH = 38 * s
		local btn = LUI.UIButton.new()
		btn.id = id
		btn:SetAnchorsAndPosition(0, 1, 0, 1, colX, colX + colW, y, y + rowH)
		panel:addElement(btn)

		local bg = makeRect(id .. "_Bg", COLORS.rowBg, 0.92, 0, 0, 0, 0, 0, 0, 0, 0)
		local accent = makeRect(id .. "_Acc", COLORS.accent, 0, 0, 4 * s, 0, 0, 0, 1, 0, 0)
		local lbl = makeText(id .. "_Lbl", label, "regular", COLORS.textPrimary, LUI.Alignment.Left,
			16 * s, 560 * s, 6 * s, rowH - 6 * s, 0, 1, 0, 1)

		local pillBg = makeRect(id .. "_PillBg", COLORS.statBarBg, 0.95, -124 * s, -12 * s, 6 * s, rowH - 6 * s, 1, 0, 0, 1)
		local pillBar = makeRect(id .. "_PillBar", COLORS.offBadge, 0.9, -124 * s, -118 * s, 6 * s, rowH - 6 * s, 1, 0, 0, 1)
		local pillTxt = makeText(id .. "_PillTxt", "OFF", "bold", COLORS.offBadge, LUI.Alignment.Center,
			-116 * s, -14 * s, 6 * s, rowH - 6 * s, 1, 0, 0, 1)

		btn:addElement(bg)
		btn:addElement(accent)
		btn:addElement(lbl)
		btn:addElement(pillBg)
		btn:addElement(pillBar)
		btn:addElement(pillTxt)

		local function updateView()
			local enabled = getVal()
			pillTxt:setText(enabled and "ON" or "OFF", 0)
			pillTxt:SetRGBFromInt(enabled and COLORS.onBadge or COLORS.offBadge, 0)
			pillBar:SetRGBFromInt(enabled and COLORS.onBadge or COLORS.offBadge, 0)
		end
		updateView()
		table.insert(refreshCallbacks, updateView)

		local function styleFocus()
			bg:SetRGBFromInt(COLORS.rowFocusBg, 0)
			accent:SetAlpha(1, 0)
		end
		local function styleBlur()
			bg:SetRGBFromInt(COLORS.rowBg, 0)
			accent:SetAlpha(0, 0)
		end
		btn:addEventHandler("button_over", styleFocus)
		btn:addEventHandler("gain_focus", styleFocus)
		btn:addEventHandler("button_up", styleBlur)
		btn:addEventHandler("lose_focus", styleBlur)
		btn:addEventHandler("button_action", function()
			playUiSound("select")
			onToggle()
			updateView()
			return true
		end)

		registerFocusTracking(btn, colName, desc)
		table.insert(colList, btn)
		return btn, y + rowH + 6 * s
	end

	local function refreshAllWidgets()
		for i = 1, #refreshCallbacks do
			pcall(refreshCallbacks[i])
		end
	end

	local function refreshStats()
		local total   = getDvarIntSafe("bots_stat_total", 0)
		local alive   = getDvarIntSafe("bots_stat_alive", 0)
		local enemies = getDvarIntSafe("bots_stat_enemies", 0)
		local allies  = getDvarIntSafe("bots_stat_allies", 0)
		local maxCap  = getDvarIntSafe("bots_stat_max", 12)
		local pending = getDvarIntSafe("bots_stat_pending", 0)
		local isWz    = getDvarIntSafe("bots_stat_is_wz", 0) > 0
		if pending > 0 then
			statsPrimaryText:setText(string.format("ACTIVE BOTS: %d (+%d QUEUED)   |   ALIVE: %d", total, pending, alive), 0)
		else
			statsPrimaryText:setText(string.format("ACTIVE BOTS: %d   |   ALIVE: %d", total, alive), 0)
		end
		local capLabel = isWz and "WZ CAP" or "LOBBY CAP"
		statsSecondaryText:setText(string.format("ENEMIES: %d   -   ALLIES: %d   -   %s: %d", enemies, allies, capLabel, maxCap), 0)
	end

	-- LEFT COLUMN
	local ly = contentTop
	ly = addSectionLabel(leftX, ly, "SPAWN & MANAGE BOTS")

	local _, nextLy = addSelectorRow("left", leftButtons, leftX, ly, "BotCountRow", "Bot Count",
		"Bots spawn one at a time in a safe queue to prevent Warzone plane freezes and lag spikes.",
		function()
			return tostring(COUNTS[state.countIndex]), COLORS.accent
		end,
		function(delta)
			state.countIndex = state.countIndex + delta
			if state.countIndex < 1 then state.countIndex = #COUNTS end
			if state.countIndex > #COUNTS then state.countIndex = 1 end
			refreshAllWidgets()
		end)
	ly = nextLy

	_, ly = addSelectorRow("left", leftButtons, leftX, ly, "BotDifficultyRow", "Difficulty",
		"Skill level for newly spawned bots (Mixed distributes across all 4 tiers).",
		function()
			local d = DIFFICULTIES[diffIndex + 1] or DIFFICULTIES[1]
			return d.label, d.color
		end,
		function(delta)
			diffIndex = (diffIndex + delta) % #DIFFICULTIES
			setDvarValue("botdifficulty", diffIndex, true)
			refreshAllWidgets()
		end)

	_, ly = addSelectorRow("left", leftButtons, leftX, ly, "BotTeamRow", "Target Team",
		"Team for adding or removing bots. Use Auto-Assign for Warzone Solos.",
		function()
			local t = TEAMS[teamIndex + 1] or TEAMS[1]
			return t.label, COLORS.textPrimary
		end,
		function(delta)
			teamIndex = (teamIndex + delta) % #TEAMS
			setDvarValue("botteam", teamIndex, false)
			refreshAllWidgets()
		end)

	ly = ly + 4 * s

	_, ly = addActionRow("left", leftButtons, leftX, ly, "AddBotsBtn",
		function()
			local count = COUNTS[state.countIndex]
			local d = DIFFICULTIES[diffIndex + 1] or DIFFICULTIES[1]
			return string.format("+ ADD %d %s %s", count, d.label, count == 1 and "BOT" or "BOTS")
		end,
		nil,
		"Spawn the selected number of bots immediately into the current match.",
		"primary",
		function()
			local count = COUNTS[state.countIndex]
			local d = DIFFICULTIES[diffIndex + 1] or DIFFICULTIES[1]
			setDvarValue("botdifficulty", diffIndex, true)
			setDvarValue("botteam", teamIndex, false)
			setDvarValue("addbot", count, false)
			showToast(string.format("Adding %d %s %s...", count, d.label, count == 1 and "bot" or "bots"), d.color)
		end)

	_, ly = addActionRow("left", leftButtons, leftX, ly, "RemoveBotsBtn",
		function()
			local count = COUNTS[state.countIndex]
			local t = TEAMS[teamIndex + 1] or TEAMS[1]
			if teamIndex == 0 then
				return string.format("- REMOVE %d %s", count, count == 1 and "BOT" or "BOTS")
			end
			return string.format("- REMOVE %d (%s)", count, t.label)
		end,
		nil,
		"Kick up to the selected number of bots (filtered by Target Team when set).",
		"normal",
		function()
			local count = COUNTS[state.countIndex]
			setDvarValue("botteam", teamIndex, false)
			setDvarValue("removebot", count, false)
			showToast(string.format("Removing up to %d %s...", count, count == 1 and "bot" or "bots"), COLORS.accent)
		end)

	_, ly = addActionRow("left", leftButtons, leftX, ly, "ApplyDiffBtn",
		function()
			local d = DIFFICULTIES[diffIndex + 1] or DIFFICULTIES[1]
			return "APPLY " .. d.label .. " TO CURRENT BOTS"
		end,
		nil,
		"Update the difficulty of all bots already in the match without kicking them.",
		"normal",
		function()
			local d = DIFFICULTIES[diffIndex + 1] or DIFFICULTIES[1]
			setDvarValue("botdifficulty", diffIndex, true)
			setDvarValue("applybotdifficulty", 1, false)
			showToast("Updating active bots to " .. d.label .. "...", d.color)
		end)

	_, ly = addActionRow("left", leftButtons, leftX, ly, "RemoveAllBtn",
		"REMOVE ALL BOTS",
		nil,
		"Remove every bot from the match and turn off Auto-Refill.",
		"danger",
		function()
			autoFillOn = false
			setDvarValue("botautofill", 0, false)
			setDvarValue("removeallbots", 1, false)
			refreshAllWidgets()
			showToast("Removing all bots...", COLORS.dangerAccent)
		end)

	ly = ly + 10 * s
	ly = addSectionLabel(leftX, ly, "ONE-CLICK PRESETS (REPLACES CURRENT BOTS)")

	for i = 1, #PRESETS do
		local p = PRESETS[i]
		_, ly = addActionRow("left", leftButtons, leftX, ly, "PresetBtn_" .. tostring(p.id),
			p.label, p.summary,
			"Replaces active bots and sets behavior modifiers for: " .. p.summary .. ".",
			"preset",
			function()
				diffIndex = p.diff
				teamIndex = 0
				autoFillOn = false
				for m = 1, #MODIFIERS do
					local mod = MODIFIERS[m]
					local enable = p.mods[mod.dvar] == true
					modifierState[mod.dvar] = enable
					setDvarValue(mod.bridge, enable and 1 or 0, false)
				end
				setDvarValue("botmod_apply", 1, false)
				setDvarValue("botdifficulty", diffIndex, true)
				setDvarValue("botteam", 0, false)
				setDvarValue("botautofill", 0, false)
				setDvarValue("botpreset", p.id, false)
				refreshAllWidgets()
				showToast("Applied preset: " .. p.label, COLORS.accent)
			end)
	end

	-- RIGHT COLUMN
	local ry = contentTop
	ry = addSectionLabel(rightX, ry, "MATCH AUTOMATION")

	_, ry = addSelectorRow("right", rightButtons, rightX, ry, "AutoSpawnRow", "Auto-Spawn on Match Start",
		"Automatically spawns this many bots 4 seconds after a new match starts (saved).",
		function()
			local v = AUTOSPAWN_COUNTS[autoSpawnIdx]
			if v == 0 then
				return "OFF", COLORS.offBadge
			end
			return tostring(v) .. " BOTS", COLORS.onBadge
		end,
		function(delta)
			autoSpawnIdx = autoSpawnIdx + delta
			if autoSpawnIdx < 1 then autoSpawnIdx = #AUTOSPAWN_COUNTS end
			if autoSpawnIdx > #AUTOSPAWN_COUNTS then autoSpawnIdx = 1 end
			local v = AUTOSPAWN_COUNTS[autoSpawnIdx]
			setDvarValue("botautospawn", v, true)
			showToast(v == 0 and "Auto-Spawn disabled" or ("Auto-Spawn set to " .. tostring(v) .. " bots"), v == 0 and COLORS.textSecondary or COLORS.onBadge)
		end)

	_, ry = addToggleRow("right", rightButtons, rightX, ry, "AutoFillToggle", "Auto-Refill Dropped Bots",
		"Periodically tops up bots if count drops below target (best for MP practice; keep OFF in BR).",
		function() return autoFillOn end,
		function()
			autoFillOn = not autoFillOn
			setDvarValue("botautofill", autoFillOn and 1 or 0, false)
			showToast("Auto-Refill: " .. (autoFillOn and "ON" or "OFF"), autoFillOn and COLORS.onBadge or COLORS.textSecondary)
		end)

	_, ry = addSelectorRow("right", rightButtons, rightX, ry, "WzBotCapRow", "Warzone Safety Cap",
		"Caps active Warzone bots so the local 20 Hz server stays responsive (10-12 recommended on 16 GB Macs).",
		function()
			local v = WZ_BOT_CAPS[wzCapIdx]
			if v == 0 then
				return "UNLIMITED", COLORS.dangerAccent
			end
			return tostring(v) .. " MAX", v <= 12 and COLORS.onBadge or COLORS.accent
		end,
		function(delta)
			wzCapIdx = wzCapIdx + delta
			if wzCapIdx < 1 then wzCapIdx = #WZ_BOT_CAPS end
			if wzCapIdx > #WZ_BOT_CAPS then wzCapIdx = 1 end
			local v = WZ_BOT_CAPS[wzCapIdx]
			setDvarValue("botmaxwz", v, true)
			showToast(v == 0 and "Warzone bot cap: UNLIMITED (high RAM)" or ("Warzone bot cap set to " .. tostring(v)), v == 0 and COLORS.dangerAccent or COLORS.onBadge)
		end)

	ry = ry + 6 * s
	ry = addSectionLabel(rightX, ry, "BOT BEHAVIOR MODIFIERS")

	for i = 1, #MODIFIERS do
		local mod = MODIFIERS[i]
		_, ry = addToggleRow("right", rightButtons, rightX, ry, "ModToggle_" .. mod.dvar,
			mod.label, mod.desc,
			function() return modifierState[mod.dvar] == true end,
			function()
				local nextVal = not (modifierState[mod.dvar] == true)
				modifierState[mod.dvar] = nextVal
				setDvarValue(mod.bridge, nextVal and 1 or 0, false)
				setDvarValue("botmod_apply", 1, false)
				showToast(mod.label .. ": " .. (nextVal and "ON" or "OFF"), nextVal and COLORS.onBadge or COLORS.textSecondary)
			end)
	end

	ry = ry + 6 * s
	_, ry = addActionRow("right", rightButtons, rightX, ry, "ResetModsBtn",
		"RESET ALL BEHAVIOR MODIFIERS",
		nil,
		"Restore normal bot AI, combat, movement, grenades, killstreaks, and targeting.",
		"normal",
		function()
			for i = 1, #MODIFIERS do
				local mod = MODIFIERS[i]
				modifierState[mod.dvar] = false
				setDvarValue(mod.bridge, 0, false)
			end
			setDvarValue("botresetmodifiers", 1, false)
			refreshAllWidgets()
			showToast("All bot modifiers reset to default", COLORS.onBadge)
		end)

	wireVerticalNavigation(leftButtons)
	wireVerticalNavigation(rightButtons)
	linkColumns(leftButtons, rightButtons)

	if MenuBuilder and MenuBuilder.IsTypeRegistered and MenuBuilder.IsTypeRegistered("ButtonHelperBar") then
		local ok, helperBar = pcall(MenuBuilder.BuildRegisteredType, "ButtonHelperBar", { controllerIndex = ctrl })
		if ok and helperBar then
			helperBar.id = "HelperBar"
			helperBar:SetAnchorsAndPosition(0, 0, 1, 0, 0, 0, -85 * s, 0)
			helperBar:setPriority(10)
			self:addElement(helperBar)
			self.HelperBar = helperBar
			if helperBar.ButtonHelperText and helperBar.ButtonHelperText.PushButtonPrompt then
				pcall(helperBar.ButtonHelperText.PushButtonPrompt, helperBar.ButtonHelperText, {
					side = "left",
					button_ref = "button_secondary",
					priority = 1,
					helper_text = "Back"
				})
				pcall(helperBar.ButtonHelperText.PushButtonPrompt, helperBar.ButtonHelperText, {
					side = "left",
					button_ref = "button_primary",
					priority = 2,
					helper_text = "Select / Toggle"
				})
				pcall(helperBar.ButtonHelperText.PushButtonPrompt, helperBar.ButtonHelperText, {
					side = "right",
					button_ref = "button_shoulderl",
					priority = 3,
					helper_text = "Switch Column (LB / RB)"
				})
			end
		end
	end

	local bindButton = LUI.UIBindButton.new()
	bindButton.id = "BotManagerBindButton"
	self:addElement(bindButton)
	self.bindButton = bindButton

	local function closeMenu()
		playUiSound("back")
		if LUI.FlowManager and LUI.FlowManager.RequestLeaveMenu then
			pcall(LUI.FlowManager.RequestLeaveMenu, self, true, true)
		elseif ACTIONS and ACTIONS.LeaveMenu then
			pcall(ACTIONS.LeaveMenu, self)
		end
	end

	local function switchColumn(targetCol)
		local targetBtn = nil
		local prevBtn = nil
		if targetCol == "right" then
			prevBtn = self._lastFocusedLeft or leftButtons[1]
			targetBtn = self._lastFocusedRight or rightButtons[1]
		else
			prevBtn = self._lastFocusedRight or rightButtons[1]
			targetBtn = self._lastFocusedLeft or leftButtons[1]
		end
		if targetBtn then
			unfocusElement(prevBtn, ctrl)
			focusElement(targetBtn, ctrl)
			playUiSound("gain")
		end
	end

	bindButton:addEventHandler("button_secondary", function()
		closeMenu()
		return true
	end)

	bindButton:addEventHandler("gamepad_button", function(_, ev)
		if not ev or not ev.down then
			return false
		end
		if ev.button == "shoulderl" then
			switchColumn("left")
			return true
		elseif ev.button == "shoulderr" then
			switchColumn("right")
			return true
		elseif ev.button == "f6" or ev.button == "F6" then
			closeMenu()
			return true
		end
		return false
	end)

	refreshStats()
	local statsTimer = nil
	if LUI.UITimer and LUI.UITimer.new then
		local ok, timer = pcall(LUI.UITimer.new, {
			interval = 500,
			event = "bot_manager_refresh_stats"
		})
		if ok and timer then
			timer.id = "BotManagerStatsTimer"
			self:addElement(timer)
			statsTimer = timer
		end
	end
	self:addEventHandler("bot_manager_refresh_stats", function()
		refreshStats()
	end)
	self:addEventHandler("menu_close", function()
		if statsTimer and statsTimer.closeTree then
			pcall(statsTimer.closeTree, statsTimer)
			statsTimer = nil
		end
	end)

	self:addEventHandler("menu_create", function()
		refreshStats()
		if leftButtons[1] then
			focusElement(leftButtons[1], ctrl)
		end
	end)
	self:addEventHandler("menu_opened", function()
		refreshStats()
		if leftButtons[1] and not self._lastFocusedLeft and not self._lastFocusedRight then
			focusElement(leftButtons[1], ctrl)
		end
	end)

	return self
end

-- ============================================================================
-- Pause Menu Integration (works across Verdansk 1.44, Caldera 1.64, MP 1.67)
-- ============================================================================
local function buildPauseListButton(ctrl, referenceButton)
	local s = getScale()
	local btn = nil

	if MenuBuilder and MenuBuilder.IsTypeRegistered and MenuBuilder.IsTypeRegistered("GenericButton") then
		local ok, nativeBtn = pcall(MenuBuilder.BuildRegisteredType, "GenericButton", { controllerIndex = ctrl })
		if ok and nativeBtn and nativeBtn.Text and nativeBtn.Text.setText then
			btn = nativeBtn
			btn.id = "IW8BotManagerPauseButton"
			btn.Text:setText("Bot Manager", 0)
			if referenceButton and referenceButton.GetCurrentAnchorsAndPositions then
				local okPos, pos = pcall(referenceButton.GetCurrentAnchorsAndPositions, referenceButton)
				if okPos and pos then
					btn:SetAnchorsAndPosition(0, 1, 0, 1, pos.left, pos.right, 0, math.abs(pos.bottom - pos.top))
				else
					btn:SetAnchorsAndPosition(0, 1, 0, 1, 0, 420 * s, 0, 38 * s)
				end
			else
				btn:SetAnchorsAndPosition(0, 1, 0, 1, 0, 420 * s, 0, 38 * s)
			end
		end
	end

	if not btn then
		btn = LUI.UIButton.new()
		btn.id = "IW8BotManagerPauseButton"
		btn:SetAnchorsAndPosition(0, 1, 0, 1, 0, 420 * s, 0, 40 * s)

		local bg = makeRect("BotPauseBtnBg", COLORS.rowBg, 0.90, 0, 0, 0, 0, 0, 0, 0, 0)
		local accent = makeRect("BotPauseBtnAcc", COLORS.accent, 0.45, 0, 4 * s, 0, 0, 0, 1, 0, 0)
		local txt = makeText("BotPauseBtnTxt", "Bot Manager", "regular", COLORS.textPrimary, LUI.Alignment.Left,
			18 * s, 400 * s, 6 * s, 34 * s, 0, 1, 0, 1)

		btn:addElement(bg)
		btn:addElement(accent)
		btn:addElement(txt)

		local function onFocus()
			bg:SetRGBFromInt(COLORS.rowFocusBg, 0)
			accent:SetAlpha(1, 0)
			txt:SetRGBFromInt(COLORS.accent, 0)
			playUiSound("gain")
		end
		local function onBlur()
			bg:SetRGBFromInt(COLORS.rowBg, 0)
			accent:SetAlpha(0.45, 0)
			txt:SetRGBFromInt(COLORS.textPrimary, 0)
		end
		btn:addEventHandler("button_over", onFocus)
		btn:addEventHandler("gain_focus", onFocus)
		btn:addEventHandler("button_up", onBlur)
		btn:addEventHandler("lose_focus", onBlur)
	end

	if btn.SetFocusable then
		pcall(btn.SetFocusable, btn, true)
	end
	btn:addEventHandler("button_action", function(_, ev)
		local c = (ev and ev.controller) or ctrl
		openBotManager(c)
		return true
	end)

	return btn
end

local function isFocusablePauseButton(child, botBtn)
	if not child then
		return false
	end
	if child == botBtn then
		return true
	end
	if type(child.IsDisabled) == "function" then
		local okDis, dis = pcall(child.IsDisabled, child)
		if okDis and dis then
			return false
		end
	end
	if type(child.isFocusable) == "function" then
		local okF, focusable = pcall(child.isFocusable, child)
		if okF then
			return focusable == true
		end
	end
	if child.m_focusable == false then
		return false
	end
	return child.m_focusable == true
		or child.navigation ~= nil
		or child.handleMouseButton == true
		or (child.Text ~= nil and child.id ~= nil)
end

local function rewirePauseButtonNavigation(list)
	if not list or not list.getFirstChild then
		return
	end
	local botBtn = list.IW8BotManagerPauseButton
	if botBtn and botBtn.SetFocusable then
		pcall(botBtn.SetFocusable, botBtn, true)
	end
	local focusables = {}
	local child = list:getFirstChild()
	while child do
		if isFocusablePauseButton(child, botBtn) then
			table.insert(focusables, child)
		end
		child = child:getNextSibling()
	end
	local n = #focusables
	if n < 2 then
		return
	end
	for i = 1, n do
		local cur = focusables[i]
		cur.navigation = cur.navigation or {}
		cur.navigation.up = focusables[i > 1 and (i - 1) or n]
		cur.navigation.down = focusables[i < n and (i + 1) or 1]
	end
end

local function injectIntoPauseButtonList(self, ctrl)
	if not self or self.IW8BotManagerPauseButton then
		rewirePauseButtonNavigation(self)
		return
	end
	local anchor = self.LeaveGameButton
		or self.QuitDesktopButton
		or self.EndGameButton
		or self.ReturnButton
		or self.OptionsButton
	local ref = self.OptionsButton or self.ReturnButton or self.ResumeGameButton or anchor
	local btn = buildPauseListButton(ctrl, ref)
	self.IW8BotManagerPauseButton = btn

	local inserted = false
	if anchor and btn.addElementBefore then
		inserted = pcall(btn.addElementBefore, btn, anchor)
	end
	if not inserted then
		pcall(self.addElement, self, btn)
	end

	rewirePauseButtonNavigation(self)
	self:addEventHandler("menu_create", function()
		rewirePauseButtonNavigation(self)
	end)
	self:addEventHandler("gain_focus", function()
		rewirePauseButtonNavigation(self)
	end)

	inlineInjectedRecently = true
end

local function attachPauseShellEntry(self, ctrl)
	if not self or self._iw8BotManagerAttached then
		return
	end
	self._iw8BotManagerAttached = true

	-- Use RB / R1 on Pause Menu HelperBar so it never conflicts with Y (Social) or X (Scoreboard)
	if self.HelperBar and self.HelperBar.ButtonHelperText and self.HelperBar.ButtonHelperText.PushButtonPrompt then
		pcall(self.HelperBar.ButtonHelperText.PushButtonPrompt, self.HelperBar.ButtonHelperText, {
			side = "left",
			button_ref = "button_shoulderr",
			priority = 6,
			helper_text = "Bot Manager"
		})
	end

	local bind = self.bindButton
	if not bind then
		bind = LUI.UIBindButton.new()
		bind.id = "IW8BotManagerPauseBind"
		self:addElement(bind)
	end
	bind:addEventHandler("button_shoulderr", function(_, ev)
		openBotManager((ev and ev.controller) or ctrl)
		return true
	end)
	bind:addEventHandler("gamepad_button", function(_, ev)
		if ev and ev.down and (ev.button == "shoulderr" or ev.button == "f6" or ev.button == "F6") then
			openBotManager(ev.controller or ctrl)
			return true
		end
		return false
	end)

	-- Try injecting directly into a PauseMenuButtons child if not already injected
	local hasChildButton = inlineInjectedRecently
	inlineInjectedRecently = false
	if not hasChildButton then
		local btnContainer = self.PauseMenuButtons or self.MenuButtons or self.BRPauseMenuButtons or self.Buttons
		if btnContainer then
			if btnContainer.IW8BotManagerPauseButton then
				hasChildButton = true
			else
				local ok = pcall(injectIntoPauseButtonList, btnContainer, ctrl)
				if ok and btnContainer.IW8BotManagerPauseButton then
					inlineInjectedRecently = false
					hasChildButton = true
				end
			end
		end
	end

	-- Re-push HelperBar prompt and refresh button navigation on menu_create
	self:addEventHandler("menu_create", function()
		if self.HelperBar and self.HelperBar.ButtonHelperText and self.HelperBar.ButtonHelperText.PushButtonPrompt then
			pcall(self.HelperBar.ButtonHelperText.PushButtonPrompt, self.HelperBar.ButtonHelperText, {
				side = "left",
				button_ref = "button_shoulderr",
				priority = 6,
				helper_text = "Bot Manager"
			})
		end
		local btnContainer = self.PauseMenuButtons or self.MenuButtons or self.BRPauseMenuButtons or self.Buttons
		if btnContainer then
			pcall(rewirePauseButtonNavigation, btnContainer)
		end
	end)

	if not hasChildButton then
		local s = getScale()
		local floatBtn = LUI.UIButton.new()
		floatBtn.id = "IW8BotManagerFloatButton"
		floatBtn:SetAnchorsAndPosition(1, 0, 0, 1, -360 * s, -96 * s, 54 * s, 98 * s)
		floatBtn:setPriority(20)

		local bg = makeRect("FloatBotBg", COLORS.panelBg, 0.92, 0, 0, 0, 0, 0, 0, 0, 0)
		local accent = makeRect("FloatBotAcc", COLORS.accent, 0.95, 0, 4 * s, 0, 0, 0, 1, 0, 0)
		local txt = makeText("FloatBotTxt", "BOT MANAGER  [RB / F6]", "bold", COLORS.textPrimary, LUI.Alignment.Center,
			8 * s, -8 * s, 6 * s, 38 * s, 0, 0, 0, 1)

		floatBtn:addElement(bg)
		floatBtn:addElement(accent)
		floatBtn:addElement(txt)

		floatBtn:addEventHandler("button_over", function()
			bg:SetRGBFromInt(COLORS.rowFocusBg, 0)
			txt:SetRGBFromInt(COLORS.accent, 0)
			playUiSound("gain")
		end)
		floatBtn:addEventHandler("button_up", function()
			bg:SetRGBFromInt(COLORS.panelBg, 0)
			txt:SetRGBFromInt(COLORS.textPrimary, 0)
		end)
		floatBtn:addEventHandler("button_action", function(_, ev)
			openBotManager((ev and ev.controller) or ctrl)
			return true
		end)
		self:addElement(floatBtn)
	end
end

local function isPauseButtonsType(lowerName)
	if string.find(lowerName, "_original", 1, true) then
		return false
	end
	return lowerName == "pausemenubuttons"
		or lowerName == "brpausemenubuttons"
		or lowerName == "mppausemenubuttons"
		or lowerName == "cppausemenubuttons"
		or lowerName == "ingamemenubuttons"
		or lowerName == "bringamemenubuttons"
		or lowerName == "brmenubuttons"
		or lowerName == "brgamemenubuttons"
		or string.sub(lowerName, -16) == "pausemenubuttons"
end

local function isPauseShellType(lowerName)
	if string.find(lowerName, "_original", 1, true) then
		return false
	end
	return lowerName == "pausemenu"
		or lowerName == "brpausemenu"
		or lowerName == "mppausemenu"
		or lowerName == "cppausemenu"
		or string.sub(lowerName, -9) == "pausemenu"
end

local function hookTypeByName(typeName)
	if type(typeName) ~= "string" then
		return
	end
	local lower = string.lower(typeName)
	if hookedTypes[lower] then
		return
	end
	if not MenuBuilder or not MenuBuilder.IsTypeRegistered or not MenuBuilder.IsTypeRegistered(typeName) then
		return
	end

	if isPauseButtonsType(lower) then
		hookedTypes[lower] = true
		pcall(MenuBuilder.registerTypeOverride, typeName, function(buildOriginal)
			return function(menu, controller)
				local self = buildOriginal(menu, controller)
				pcall(function()
					if self and (not CONDITIONS or not CONDITIONS.InGame or CONDITIONS.InGame()) then
						local ctrl = resolveControllerIndex(menu, controller, self)
						injectIntoPauseButtonList(self, ctrl)
					end
				end)
				return self
			end
		end)
	elseif isPauseShellType(lower) then
		hookedTypes[lower] = true
		pcall(MenuBuilder.registerTypeOverride, typeName, function(buildOriginal)
			return function(menu, controller)
				local self = buildOriginal(menu, controller)
				pcall(function()
					if self and (not CONDITIONS or not CONDITIONS.InGame or CONDITIONS.InGame()) then
						local ctrl = resolveControllerIndex(menu, controller, self)
						attachPauseShellEntry(self, ctrl)
					end
				end)
				return self
			end
		end)
	end
end

local registerTypeWrapped = false
local frontendStabilityApplied = false

local FRONTEND_STABILITY_DVARS = {
	{ "LTNRTMMPKQ", 0 },  -- stream_http
	{ "stream_http", 0 },
	{ "OPPPMPTPL", 0 },   -- stream_httpDownloadEnabled
	{ "stream_httpDownloadEnabled", 0 },
	{ "PRQSKSQT", 0 },    -- stream_dlog_analytics_enabled
	{ "stream_dlog_analytics_enabled", 0 },
	{ "NKLQKPPOMR", 0 },  -- dlog_enabled
	{ "dlog_enabled", 0 },
	{ "NQLOTSRTQR", -1 }, -- dlog_env (-1 = disabled)
	{ "dlog_env", -1 },
	{ "OLMOMNKNNN", 0 },  -- telemetry_active
	{ "telemetry_active", 0 },
	{ "NPNRORTPOS", 0 },  -- telemetry_directActive
	{ "telemetry_directActive", 0 },
}

local function applyFrontendStabilityGuards()
	if frontendStabilityApplied then
		return
	end
	if not Engine or (not Engine.ExecNow and not Engine.Exec) then
		return
	end

	-- Disable on-demand HTTP texture streaming and DLog/telemetry at frontend
	-- boot (non-archived so user config.cfg on disk stays untouched). Latch
	-- only after all commands succeed so early require-time failures retry at
	-- LUI.UIRoot.init.
	local allOk = true
	for i = 1, #FRONTEND_STABILITY_DVARS do
		local entry = FRONTEND_STABILITY_DVARS[i]
		if not setDvarValue(entry[1], entry[2], false) then
			allOk = false
		end
	end
	if allOk then
		frontendStabilityApplied = true
	end
end

local function installBotManagerInGame()
	if not Engine then
		return
	end
	pcall(applyFrontendStabilityGuards)
	if not MenuBuilder or not Dvar then
		return
	end
	if Engine.InFrontend and Engine.InFrontend() then
		return
	end

	if not MenuBuilder.IsTypeRegistered or not MenuBuilder.IsTypeRegistered(MENU_NAME) then
		pcall(MenuBuilder.registerType, MENU_NAME, buildBotManagerMenu)
	end

	local knownPauseTypes = {
		"PauseMenuButtons",
		"BRPauseMenuButtons",
		"MPPauseMenuButtons",
		"CPPauseMenuButtons",
		"InGameMenuButtons",
		"BRInGameMenuButtons",
		"BRMenuButtons",
		"BRGameMenuButtons",
		"PauseMenu",
		"BRPauseMenu",
		"MPPauseMenu",
		"CPPauseMenu",
	}
	for i = 1, #knownPauseTypes do
		hookTypeByName(knownPauseTypes[i])
	end

	if type(MenuBuilder.m_types) == "table" then
		local discovered = {}
		for k, _ in pairs(MenuBuilder.m_types) do
			if type(k) == "string" then
				local lowerK = string.lower(k)
				if isPauseButtonsType(lowerK) or isPauseShellType(lowerK) then
					table.insert(discovered, k)
				end
			end
		end
		for i = 1, #discovered do
			hookTypeByName(discovered[i])
		end
	end

	if not registerTypeWrapped and type(MenuBuilder.registerType) == "function" then
		registerTypeWrapped = true
		local origRegisterType = MenuBuilder.registerType
		MenuBuilder.registerType = function(typeName, buildFunc)
			if type(typeName) == "string" and type(buildFunc) == "function" then
				local lower = string.lower(typeName)
				if not hookedTypes[lower] and isPauseButtonsType(lower) then
					hookedTypes[lower] = true
					local wrapped = function(menu, controller)
						local self = buildFunc(menu, controller)
						pcall(function()
							if self and (not CONDITIONS or not CONDITIONS.InGame or CONDITIONS.InGame()) then
								local ctrl = resolveControllerIndex(menu, controller, self)
								injectIntoPauseButtonList(self, ctrl)
							end
						end)
						return self
					end
					return origRegisterType(typeName, wrapped)
				elseif not hookedTypes[lower] and isPauseShellType(lower) then
					hookedTypes[lower] = true
					local wrapped = function(menu, controller)
						local self = buildFunc(menu, controller)
						pcall(function()
							if self and (not CONDITIONS or not CONDITIONS.InGame or CONDITIONS.InGame()) then
								local ctrl = resolveControllerIndex(menu, controller, self)
								attachPauseShellEntry(self, ctrl)
							end
						end)
						return self
					end
					return origRegisterType(typeName, wrapped)
				end
			end
			return origRegisterType(typeName, buildFunc)
		end
	end
end

-- Install immediately if MenuBuilder is already loaded, and re-scan at LUI.UIRoot.init
-- after LUIStartup finishes requiring all in-game menus.
pcall(installBotManagerInGame)

local origUIRootInit = LUI.UIRoot.init
LUI.UIRoot.init = function(a1, a2, a3)
	pcall(installBotManagerInGame)
	return origUIRootInit(a1, a2, a3)
end
