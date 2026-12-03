script_name('joystick_comp_ui')
script_author('SUPERSEX44')
script_description('Usa el mando en dialogos y textdraws de SA-MP')

-- Requisitos: MoonLoader + SAMPFUNCS. Lee el mando por XInput.

local ffi = require 'ffi'
local bit = require 'bit'

ffi.cdef[[
typedef struct {
    uint16_t buttons;
    uint8_t  leftTrigger, rightTrigger;
    int16_t  lx, ly, rx, ry;
} MandoPad;
typedef struct { uint32_t packet; MandoPad pad; } MandoState;
typedef struct { long x, y; } MandoPoint;

uint32_t __stdcall XInputGetState(uint32_t index, MandoState* state);
int      __stdcall GetCursorPos(MandoPoint* p);
int      __stdcall SetCursorPos(int x, int y);
void     __stdcall keybd_event(uint8_t vk, uint8_t scan, uint32_t flags, uintptr_t extra);
void     __stdcall mouse_event(uint32_t flags, uint32_t dx, uint32_t dy, uint32_t data, uintptr_t extra);
void*    __stdcall GetForegroundWindow(void);
uint32_t __stdcall GetWindowThreadProcessId(void* hwnd, uint32_t* pid);
uint32_t __stdcall GetCurrentProcessId(void);
]]

-- Ajustes
local CURSOR_SPEED  = 900    -- pixeles por segundo con el stick a fondo
local SLOW_FACTOR   = 0.35   -- velocidad al mantener RB
local DEADZONE      = 7849   -- zona muerta del stick izquierdo
local REPEAT_DELAY  = 0.35   -- espera antes de repetir la cruceta
local REPEAT_RATE   = 0.08   -- intervalo de repeticion

-- Botones XInput
local BTN = {
    UP = 0x0001, DOWN = 0x0002, LEFT = 0x0004, RIGHT = 0x0008,
    RB = 0x0200, A = 0x1000, B = 0x2000, X = 0x4000,
}

-- Teclas virtuales de Windows
local ARROWS = {
    { BTN.UP, 0x26 }, { BTN.DOWN, 0x28 }, { BTN.LEFT, 0x25 }, { BTN.RIGHT, 0x27 },
}
local VK_ESCAPE = 0x1B

local stateBuf = ffi.new('MandoState')
local pointBuf = ffi.new('MandoPoint')
local pidBuf   = ffi.new('uint32_t[1]')

local previous   = 0
local nextRepeat = {}
local clicking   = false
local restX, restY = 0, 0

local function loadXInput()
    for _, name in ipairs({ 'xinput1_4', 'xinput1_3', 'xinput9_1_0' }) do
        local ok, lib = pcall(ffi.load, name)
        if ok then return lib end
    end
end

local function readPad(xinput)
    for i = 0, 3 do
        if xinput.XInputGetState(i, stateBuf) == 0 then return stateBuf.pad end
    end
end

local function gameFocused()
    ffi.C.GetWindowThreadProcessId(ffi.C.GetForegroundWindow(), pidBuf)
    return pidBuf[0] == ffi.C.GetCurrentProcessId()
end

local function has(mask, button)
    return bit.band(mask, button) ~= 0
end

local function tapKey(vk, extended)
    local flag = extended and 1 or 0
    ffi.C.keybd_event(vk, 0, flag, 0)
    ffi.C.keybd_event(vk, 0, flag + 2, 0) -- 2 = soltar tecla
end

local function setClick(down)
    if down == clicking then return end
    ffi.C.mouse_event(down and 0x0002 or 0x0004, 0, 0, 0, 0)
    clicking = down
end

local function repeating(button, held, now)
    if not held then
        nextRepeat[button] = nil
        return false
    end
    if not nextRepeat[button] then
        nextRepeat[button] = now + REPEAT_DELAY
        return true
    end
    if now >= nextRepeat[button] then
        nextRepeat[button] = now + REPEAT_RATE
        return true
    end
    return false
end

local function axis(value)
    local size = math.abs(value)
    if size < DEADZONE then return 0 end
    local n = math.min((size - DEADZONE) / (32767 - DEADZONE), 1)
    n = n * n
    return value < 0 and -n or n
end

local function moveCursor(pad, dt)
    local speed = CURSOR_SPEED * (has(pad.buttons, BTN.RB) and SLOW_FACTOR or 1)
    restX = restX + axis(pad.lx) * speed * dt
    restY = restY - axis(pad.ly) * speed * dt
    local dx = restX >= 0 and math.floor(restX) or math.ceil(restX)
    local dy = restY >= 0 and math.floor(restY) or math.ceil(restY)
    if dx == 0 and dy == 0 then return end
    restX, restY = restX - dx, restY - dy
    ffi.C.GetCursorPos(pointBuf)
    ffi.C.SetCursorPos(pointBuf.x + dx, pointBuf.y + dy)
end

--congelar al usuario para que no pueda mover el personaje mientras usa el mando en el UI
local frozen = false
local function setFrozen(state)
    if state == frozen then return end
    setPlayerControl(PLAYER_HANDLE, not state)
    frozen = state
end

local function uiActive()
    if isPauseMenuActive() or sampIsChatInputActive() or isSampfuncsConsoleActive() then
        return false
    end
    return sampIsDialogActive() or sampIsCursorActive()
end

function main()
    if not isSampLoaded() or not isSampfuncsLoaded() then return end
    while not isSampAvailable() do wait(100) end

    local xinput = loadXInput()
    if not xinput then
        sampAddChatMessage('[Mando UI] No se pudo cargar XInput', 0xFF5555)
        return
    end
    sampAddChatMessage('[Mando UI] Activo', 0x55FF55)

    local last = os.clock()
    while true do
        wait(0)
        local now = os.clock()
        local dt = math.min(now - last, 0.05)
        last = now

        local pad = readPad(xinput)
        local buttons = pad and pad.buttons or 0
        local pressed = bit.band(buttons, bit.bnot(previous)) -- solo recien pulsados
        previous = buttons

        local ui = pad ~= nil and uiActive()
        setFrozen(ui)

        if ui and gameFocused() and uiActive() then
            moveCursor(pad, dt)

            for _, a in ipairs(ARROWS) do
                if repeating(a[1], has(buttons, a[1]), now) then tapKey(a[2], true) end
            end

            if sampIsDialogActive() then
                -- Dialogo: X = clic, A = boton izquierdo, B = boton derecho
                if has(pressed, BTN.X) then setClick(true) end
                if not has(buttons, BTN.X) then setClick(false) end
                if has(pressed, BTN.A) then
                    setClick(false)
                    sampCloseCurrentDialogWithButton(1)
                elseif has(pressed, BTN.B) then
                    setClick(false)
                    sampCloseCurrentDialogWithButton(0)
                end
            else
                -- Textdraws: A = clic, B = Escape
                if has(pressed, BTN.A) then setClick(true) end
                if not has(buttons, BTN.A) then setClick(false) end
                if has(pressed, BTN.B) then tapKey(VK_ESCAPE, false) end
            end
        else
            setClick(false)
            nextRepeat = {}
        end
    end
end

function onScriptTerminate(scr)
    if scr == thisScript() then
        setClick(false)
        setFrozen(false)
    end
end
