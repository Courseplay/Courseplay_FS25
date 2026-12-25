---@class AIMessageErrorIsFull 
AIMessageErrorIsFull = CpObject(AIMessage, AIMessage.new)
AIMessageErrorIsFull.name = "CP_ERROR_FULL"
function AIMessageErrorIsFull:getI18NText()
	return g_i18n:getText("CP_ai_messageErrorIsFull")
end

---@class AIMessageCpError 
AIMessageCpError = CpObject(AIMessage, AIMessage.new)
AIMessageCpError.name = "CP_ERROR"
function AIMessageCpError:getI18NText()
	return g_i18n:getText("CP_ai_messageError")
end

---@class AIMessageCpErrorNoPathFound 
AIMessageCpErrorNoPathFound = CpObject(AIMessage, AIMessage.new)
AIMessageCpErrorNoPathFound.name = "CP_ERROR_NO_PATH_FOUND"
function AIMessageCpErrorNoPathFound:getI18NText()
	return g_i18n:getText("CP_ai_messageErrorNoPathFound")
end

---@class AIMessageErrorWrongBaleWrapType 
AIMessageErrorWrongBaleWrapType = CpObject(AIMessage, AIMessage.new)
AIMessageErrorWrongBaleWrapType.name = "CP_ERROR_WRONG_WRAP_TYPE"
function AIMessageErrorWrongBaleWrapType:getI18NText()
	return g_i18n:getText("CP_ai_messageErrorWrongBaleWrapType")
end

---@class AIMessageErrorGroundUnloadNotSupported 
AIMessageErrorGroundUnloadNotSupported = CpObject(AIMessage, AIMessage.new)
AIMessageErrorGroundUnloadNotSupported.name = "CP_ERROR_GROUND_UNLOAD_NOT_SUPPORTED"
function AIMessageErrorGroundUnloadNotSupported:getI18NText()
	return g_i18n:getText("CP_ai_messageErrorGroundUnloadNotSupported")
end

---@class AIMessageErrorCutterNotSupported 
AIMessageErrorCutterNotSupported = CpObject(AIMessage, AIMessage.new)
AIMessageErrorCutterNotSupported.name = "CP_ERROR_CUTTER_NOT_SUPPORTED"
function AIMessageErrorCutterNotSupported:getI18NText()
	return g_i18n:getText("CP_ai_messageErrorCutterNotSupported")
end

---@class AIMessageErrorAutomaticCutterAttachNotActive 
AIMessageErrorAutomaticCutterAttachNotActive = CpObject(AIMessage, AIMessage.new)
AIMessageErrorAutomaticCutterAttachNotActive.name = "CP_ERROR_AUTOMATIC_CUTTER_ATTACH_NOT_ACTIVE"
function AIMessageErrorAutomaticCutterAttachNotActive:getI18NText()
	return g_i18n:getText("CP_ai_messageErrorAutomaticCutterAttachNotActive")
end

---@class AIMessageErrorWrongMissionFruitType
AIMessageErrorWrongMissionFruitType = CpObject(AIMessage, AIMessage.new)
AIMessageErrorWrongMissionFruitType.name = "CP_ERROR_WRONG_MISSION_FRUIT_TYPE"
function AIMessageErrorWrongMissionFruitType:getI18NText()
	return g_i18n:getText("CP_ai_messageErrorWrongMissionFruitType")
end

---@class AIMessageErrorTooFarFromField
AIMessageErrorTooFarFromField = CpObject(AIMessage, AIMessage.new)
AIMessageErrorTooFarFromField.name = "CP_ERROR_TOO_FAR_FROM_FIELD"
function AIMessageErrorTooFarFromField:getI18NText()
	return g_i18n:getText("CP_ai_messageErrorTooFarFromField")
end

--- Rock picker: the hopper is full and no dump point on this field passes the checks (contract field, land not
--- owned, no room). Not AIMessageErrorIsFull: its onCpFull event makes AutoDrive take the picker away.
---@class AIMessageErrorRockPickerFull
AIMessageErrorRockPickerFull = CpObject(AIMessage, AIMessage.new)
AIMessageErrorRockPickerFull.name = "CP_ERROR_ROCK_PICKER_FULL"
function AIMessageErrorRockPickerFull:getI18NText()
	return g_i18n:getText("CP_ai_messageErrorRockPickerFull")
end

--- Rock picker: the map has no stones, stones are disabled or the field holds none.
---@class AIMessageErrorRockPickerNoStones
AIMessageErrorRockPickerNoStones = CpObject(AIMessage, AIMessage.new)
AIMessageErrorRockPickerNoStones.name = "CP_ERROR_ROCK_PICKER_NO_STONES"
function AIMessageErrorRockPickerNoStones:getI18NText()
	return g_i18n:getText("CP_ai_messageErrorRockPickerNoStones")
end

--- Rock picker: stones on the field, but none the job's farm may pick (sown ground, land not owned, no contract).
---@class AIMessageErrorRockPickerNoPickableStones
AIMessageErrorRockPickerNoPickableStones = CpObject(AIMessage, AIMessage.new)
AIMessageErrorRockPickerNoPickableStones.name = "CP_ERROR_ROCK_PICKER_NO_PICKABLE_STONES"
function AIMessageErrorRockPickerNoPickableStones:getI18NText()
	return g_i18n:getText("CP_ai_messageErrorRockPickerNoPickableStones")
end

--- Rock picker: the field boundary detection gave no boundary (start position off the field) or never ended.
---@class AIMessageErrorRockPickerNoFieldBoundary
AIMessageErrorRockPickerNoFieldBoundary = CpObject(AIMessage, AIMessage.new)
AIMessageErrorRockPickerNoFieldBoundary.name = "CP_ERROR_ROCK_PICKER_NO_FIELD_BOUNDARY"
function AIMessageErrorRockPickerNoFieldBoundary:getI18NText()
	return g_i18n:getText("CP_ai_messageErrorRockPickerNoFieldBoundary")
end

--- Rock picker: the picker did not report raised, so the rig can not reverse.
---@class AIMessageErrorRockPickerNotRaised
AIMessageErrorRockPickerNotRaised = CpObject(AIMessage, AIMessage.new)
AIMessageErrorRockPickerNotRaised.name = "CP_ERROR_ROCK_PICKER_NOT_RAISED"
function AIMessageErrorRockPickerNotRaised:getI18NText()
	return g_i18n:getText("CP_ai_messageErrorRockPickerNotRaised")
end

CpAIMessages = {}
function CpAIMessages.register()
	local function register(messageClass)
		g_currentMission.aiMessageManager:registerMessage(messageClass.name, messageClass)
	end
	register(AIMessageErrorIsFull)
	register(AIMessageCpError)
	register(AIMessageCpErrorNoPathFound)
	register(AIMessageErrorWrongBaleWrapType)
	register(AIMessageErrorGroundUnloadNotSupported)
	register(AIMessageErrorCutterNotSupported)
	register(AIMessageErrorAutomaticCutterAttachNotActive)
	register(AIMessageErrorWrongMissionFruitType)
	register(AIMessageErrorTooFarFromField)
	register(AIMessageErrorRockPickerFull)
	register(AIMessageErrorRockPickerNoStones)
	register(AIMessageErrorRockPickerNoPickableStones)
	register(AIMessageErrorRockPickerNoFieldBoundary)
	register(AIMessageErrorRockPickerNotRaised)
end

--- Another ugly hack, as the giants code to get the message index in mp isn't working ..
local function getMessageIndex(aiMessageManager, superFunc, messageObject, ...)
	local ix = superFunc(aiMessageManager, messageObject, ...)
	if ix == nil then 
		return aiMessageManager.nameToIndex[messageObject.name]
	end
	return ix
end
AIMessageManager.getMessageIndex = Utils.overwrittenFunction(AIMessageManager.getMessageIndex, getMessageIndex)
