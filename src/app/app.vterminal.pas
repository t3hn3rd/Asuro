unit app.vterminal;

interface

implementation

uses
    driver.video.lvgl,
    driver.video,
    driver.video.windows,
    driver.hid.mouse,
    core.ds.circ,
    core.ds.types,
    core.strings,
    core.util,
    memory.heap,
    driver.storage.vfs,
    driver.storage.types,
    driver.storage.fs.clipboard,
    proc.client,
    proc.types,
    proc.mgr,
    proc.virtual;

const
    TERM_W = 640;
    TERM_H = 400;
    MAX_TEXT = 8192;
    INPUT_CAPACITY = 4096;
    MAX_INPUT_CAPACITY = CLIPBOARD_CAPACITY + INPUT_CAPACITY + 12;
    NO_SELECTION = $FFFF;
    SETTINGS_ROOT = '/cfg/asuro';
    APP_SETTINGS = '/cfg/asuro/app';
    TERMINAL_SETTINGS = '/cfg/asuro/app/terminal';
    SHELL_SETTING = '/cfg/asuro/app/terminal/default-shell.txt';
    DEFAULT_SHELL = '/bin/app/lesh';

type
    PVTermState = ^TVTermState;
    TVTermState = record
        WindowID        : uint32;
        OwnerPID        : uint32;
        Content         : Plv_obj;
        TextLabel       : Plv_obj;
        Caret           : Plv_obj;
        Focused         : Boolean;
        CloseRequested  : Boolean;
        Shell           : TChildProcess;
        ShellEnded      : Boolean;
        Input           : PCircularQueue;
        Text            : array[0..MAX_TEXT - 1] of char;
        TextLength      : uint32;
        Cursor          : uint32;
        EscapeState     : uint8;
        CSIParam        : uint32;
        CSIPrivate      : Boolean;
        BracketedPaste  : Boolean;
        ResetScroll     : Boolean;
        Selecting       : Boolean;
        SelectionAnchor : uint32;
        SelectionFirst  : uint32;
        SelectionLast   : uint32;
        CopyBuffer      : PChar;
        CopyLength      : uint32;
        PasteRequested  : Boolean;
    end;

var
    executable : TVirtualExecutable;

function CharacterIndex(state : PVTermState; offset : uint32) : uint32;
var
    index : uint32;

begin
    CharacterIndex := 0;
    index := 0;
    while (index < offset) and (index < state^.TextLength) do begin
        if (Ord(state^.Text[index]) and $C0) <> $80 then inc(CharacterIndex);
        inc(index);
    end;
end;

function ByteOffset(state : PVTermState; character : uint32) : uint32;
begin
    ByteOffset := 0;
    while ByteOffset < state^.TextLength do begin
        if (Ord(state^.Text[ByteOffset]) and $C0) <> $80 then begin
            if character = 0 then exit;
            dec(character);
        end;
        inc(ByteOffset);
    end;
end;

procedure UpdateSelection(state : PVTermState);
begin
    if state^.SelectionFirst = state^.SelectionLast then begin
        lv_label_set_text_selection_start(state^.TextLabel, NO_SELECTION);
        lv_label_set_text_selection_end(state^.TextLabel, NO_SELECTION);
    end else begin
        lv_label_set_text_selection_start(state^.TextLabel, CharacterIndex(state, state^.SelectionFirst));
        lv_label_set_text_selection_end(state^.TextLabel, CharacterIndex(state, state^.SelectionLast));
    end;
end;

procedure EndSelectionDrag(state : PVTermState);
begin
    if not state^.Selecting then exit;
    state^.Selecting := false;
    lv_obj_add_flag(state^.Content, LV_OBJ_FLAG_SCROLLABLE);
end;

procedure ClearSelection(state : PVTermState);
begin
    EndSelectionDrag(state);
    state^.SelectionFirst := 0;
    state^.SelectionLast := 0;
    state^.SelectionAnchor := 0;
    UpdateSelection(state);
end;

procedure RefreshCaret(state : PVTermState);
var
    position : lv_point_t;

begin
    if state^.Focused and not state^.ShellEnded then begin
        lv_label_get_letter_pos(state^.TextLabel, CharacterIndex(state, state^.Cursor), @position);
        lv_obj_set_pos(state^.Caret, position.x, position.y);
        lv_obj_remove_flag(state^.Caret, LV_OBJ_FLAG_HIDDEN);
    end else lv_obj_add_flag(state^.Caret, LV_OBJ_FLAG_HIDDEN);
end;

procedure Refresh(state : PVTermState);
var
    bottom : sint32;

begin
    lv_label_set_text(state^.TextLabel, @state^.Text[0]);
    UpdateSelection(state);
    lv_obj_update_layout(lv_screen_active);
    RefreshCaret(state);
    lv_obj_update_layout(lv_screen_active);
    if state^.ResetScroll then begin
        lv_obj_scroll_to(state^.Content, 0, 0, LV_ANIM_OFF);
        state^.ResetScroll := false;
    end else if not state^.Selecting and (state^.SelectionFirst = state^.SelectionLast) then begin
        bottom := lv_obj_get_scroll_y(state^.Content) + lv_obj_get_scroll_bottom(state^.Content);
        if bottom < 0 then bottom := 0;
        lv_obj_scroll_to_y(state^.Content, bottom, LV_ANIM_OFF);
    end;
end;

procedure PutChar(state : PVTermState; value : char);
var
    discard  : uint32;
    boundary : uint32;

begin
    if state^.Cursor >= MAX_TEXT - 1 then begin
        discard := MAX_TEXT div 2;
        boundary := discard;
        while (boundary > 0) and (state^.Text[boundary - 1] <> #10) do dec(boundary);
        if boundary > 0 then discard := boundary;
        while (discard < state^.TextLength) and ((Ord(state^.Text[discard]) and $C0) = $80) do inc(discard);
        memcpy(uint32(@state^.Text[discard]), uint32(@state^.Text[0]), state^.TextLength - discard);
        dec(state^.TextLength, discard);
        dec(state^.Cursor, discard);
        ClearSelection(state);
    end;
    if (state^.Cursor >= state^.SelectionFirst) and (state^.Cursor < state^.SelectionLast) then ClearSelection(state);
    state^.Text[state^.Cursor] := value;
    inc(state^.Cursor);
    if state^.Cursor > state^.TextLength then state^.TextLength := state^.Cursor;
    state^.Text[state^.TextLength] := #0;
end;

function LineStart(state : PVTermState) : uint32;
begin
    LineStart := state^.Cursor;
    while (LineStart > 0) and (state^.Text[LineStart - 1] <> #10) do dec(LineStart);
end;

function LineEnd(state : PVTermState) : uint32;
begin
    LineEnd := state^.Cursor;
    while (LineEnd < state^.TextLength) and (state^.Text[LineEnd] <> #10) do inc(LineEnd);
end;

procedure EraseLine(state : PVTermState; entire : Boolean);
var
    start  : uint32;
    finish : uint32;

begin
    start := state^.Cursor;
    if entire then start := LineStart(state);
    finish := LineEnd(state);
    if (start < state^.SelectionLast) and (finish > state^.SelectionFirst) then ClearSelection(state);
    if finish = state^.TextLength then begin
        state^.TextLength := start;
        state^.Cursor := start;
        state^.Text[start] := #0;
    end else if finish > start then memset(uint32(@state^.Text[start]), Ord(' '), finish - start);
end;

procedure CSICommand(state : PVTermState; command : char);
var
    count : uint32;
    bound : uint32;

begin
    count := state^.CSIParam;
    if state^.CSIPrivate then begin
        if count = 2004 then begin
            if command = 'h' then state^.BracketedPaste := true
            else if command = 'l' then state^.BracketedPaste := false;
        end;
        exit;
    end;
    case command of
        'J': if count = 2 then begin
            state^.TextLength := 0;
            state^.Cursor := 0;
            state^.Text[0] := #0;
            ClearSelection(state);
            state^.ResetScroll := true;
        end;
        'K': if count in [0, 2] then EraseLine(state, count = 2);
        'H': state^.Cursor := 0;
        'D': begin
            if count = 0 then count := 1;
            bound := LineStart(state);
            if count > state^.Cursor - bound then count := state^.Cursor - bound;
            dec(state^.Cursor, count);
        end;
        'C': begin
            if count = 0 then count := 1;
            bound := LineEnd(state);
            if count > bound - state^.Cursor then count := bound - state^.Cursor;
            inc(state^.Cursor, count);
        end;
    end;
end;

procedure RenderByte(state : PVTermState; value : char);
var
    spaces : uint32;

begin
    if state^.EscapeState = 1 then begin
        state^.EscapeState := 0;
        if value = '[' then begin
            state^.EscapeState := 2;
            state^.CSIParam := 0;
            state^.CSIPrivate := false;
        end;
        exit;
    end;
    if state^.EscapeState = 2 then begin
        if value = '?' then state^.CSIPrivate := true
        else if (Ord(value) >= 48) and (Ord(value) <= 57) then begin
            if state^.CSIParam < 10000 then state^.CSIParam := state^.CSIParam * 10 + Ord(value) - Ord('0');
        end else if (Ord(value) >= 64) and (Ord(value) <= 126) then begin
            CSICommand(state, value);
            state^.EscapeState := 0;
        end;
        exit;
    end;
    if value = #27 then state^.EscapeState := 1
    else if value = #13 then state^.Cursor := LineStart(state)
    else if value = #8 then begin
        if state^.Cursor > LineStart(state) then dec(state^.Cursor);
    end else if value = #10 then begin
        state^.Cursor := LineEnd(state);
        if state^.Cursor < state^.TextLength then inc(state^.Cursor)
        else PutChar(state, #10);
    end else if value = #9 then begin
        spaces := 8 - ((state^.Cursor - LineStart(state)) mod 8);
        while spaces > 0 do begin
            PutChar(state, ' ');
            dec(spaces);
        end;
    end else if (Ord(value) >= 32) and (value <> #127) then PutChar(state, value);
end;

procedure RenderText(state : PVTermState; text : PChar);
begin
    if text = nil then exit;
    while text^ <> #0 do begin
        RenderByte(state, text^);
        inc(text);
    end;
end;

procedure QueueInput(state : PVTermState; text : PChar; length : uint32);
begin
    if state^.CloseRequested or state^.ShellEnded then exit;
    if length <= state^.Input^.Capacity - circ_Size(state^.Input) then
        circ_EnqueueMany(state^.Input, void(text), length);
end;

function ReserveInput(state : PVTermState; length : uint32) : Boolean;
var
    replacement : PCircularQueue;
    bytes       : array[0..255] of byte;
    count       : uint32;
    capacity    : uint32;

begin
    if length <= state^.Input^.Capacity - circ_Size(state^.Input) then exit(true);
    capacity := length + circ_Size(state^.Input);
    if capacity > MAX_INPUT_CAPACITY then exit(false);
    replacement := circ_New(MAX_INPUT_CAPACITY, 1);
    if replacement = nil then exit(false);
    repeat
        count := circ_DequeueMany(state^.Input, void(@bytes[0]), SizeOf(bytes));
        if count > 0 then circ_EnqueueMany(replacement, void(@bytes[0]), count);
    until count = 0;
    circ_Free(state^.Input);
    state^.Input := replacement;
    ReserveInput := true;
end;

procedure FocusInput(state : PVTermState);
begin
    if (state = nil) or state^.Focused then exit;
    state^.Focused := true;
    lv_group_add_obj(lvgl_get_kb_group, state^.Content);
    lv_group_focus_obj(state^.Content);
    RefreshCaret(state);
end;

function MouseOffset(state : PVTermState) : uint32;
var
    area     : lv_area_t;
    position : lv_point_t;
    letter   : uint32;
    next     : lv_point_t;

begin
    lv_obj_get_content_coords(state^.TextLabel, @area);
    position.x := driver.hid.mouse.getMouseX - area.x1;
    position.y := driver.hid.mouse.getMouseY - area.y1;
    if position.y < 0 then exit(0);
    if position.y > area.y2 - area.y1 then exit(state^.TextLength);
    if position.x < 0 then position.x := 0;
    letter := lv_label_get_letter_on(state^.TextLabel, @position, false);
    if letter < CharacterIndex(state, state^.TextLength) then begin
        lv_label_get_letter_pos(state^.TextLabel, letter + 1, @next);
        if (next.y <= position.y) and (next.x <= position.x) then inc(letter);
    end;
    MouseOffset := ByteOffset(state, letter);
end;

procedure ContentSelection(e : Plv_event); cdecl;
var
    state  : PVTermState;
    offset : uint32;
    indev  : Plv_indev;

begin
    { LVGL also sends press and release events for keyboard Enter. }
    indev := lv_indev_active;
    if indev = nil then exit;
    if lv_indev_get_type(indev) <> Ord(LV_INDEV_TYPE_POINTER) then exit;
    state := PVTermState(lv_event_get_user_data(e));
    case lv_event_get_code(e) of
        LV_EVENT_PRESSED: begin
            FocusInput(state);
            ClearSelection(state);
            state^.SelectionAnchor := MouseOffset(state);
            state^.Selecting := true;
            lv_obj_remove_flag(state^.Content, LV_OBJ_FLAG_SCROLLABLE);
        end;
        LV_EVENT_PRESSING, LV_EVENT_RELEASED: if state^.Selecting then begin
            offset := MouseOffset(state);
            if offset < state^.SelectionAnchor then begin
                state^.SelectionFirst := offset;
                state^.SelectionLast := state^.SelectionAnchor;
            end else begin
                state^.SelectionFirst := state^.SelectionAnchor;
                state^.SelectionLast := offset;
            end;
            UpdateSelection(state);
            if lv_event_get_code(e) = LV_EVENT_RELEASED then EndSelectionDrag(state);
        end;
        LV_EVENT_PRESS_LOST: EndSelectionDrag(state);
    end;
end;

procedure ContentRightClick(e : Plv_event); cdecl;
var
    state : PVTermState;

begin
    state := PVTermState(lv_event_get_user_data(e));
    if state^.CloseRequested or (state^.CopyBuffer <> nil) or state^.PasteRequested then exit;
    driver.video.windows.focusWindow(state^.WindowID);
    FocusInput(state);
    if state^.SelectionLast > state^.SelectionFirst then begin
        state^.CopyLength := state^.SelectionLast - state^.SelectionFirst;
        state^.CopyBuffer := PChar(kalloc(state^.CopyLength));
        if state^.CopyBuffer = nil then exit;
        memcpy(uint32(@state^.Text[state^.SelectionFirst]), uint32(state^.CopyBuffer), state^.CopyLength);
        ClearSelection(state);
    end else if not state^.ShellEnded then state^.PasteRequested := true;
end;

procedure ContentKey(e : Plv_event); cdecl;
var
    state : PVTermState;
    key   : uint32;
    value : char;

begin
    if lv_event_get_code(e) <> LV_EVENT_KEY then exit;
    state := PVTermState(lv_event_get_user_data(e));
    if state = nil then exit;
    key := lv_event_get_key(e);
    if not state^.ShellEnded and (key <> LV_KEY_ESC) then
        if state^.Selecting or (state^.SelectionFirst <> state^.SelectionLast) then ClearSelection(state);
    case key of
        LV_KEY_UP: QueueInput(state, #27'[A', 3);
        LV_KEY_DOWN: QueueInput(state, #27'[B', 3);
        LV_KEY_RIGHT: QueueInput(state, #27'[C', 3);
        LV_KEY_LEFT: QueueInput(state, #27'[D', 3);
        LV_KEY_HOME: QueueInput(state, #27'[H', 3);
        LV_KEY_END: QueueInput(state, #27'[F', 3);
        LV_KEY_DEL: QueueInput(state, #27'[3~', 4);
        LV_KEY_CTRLC: QueueInput(state, #3, 1);
        LV_KEY_CTRLD: QueueInput(state, #4, 1);
        LV_KEY_TAB: QueueInput(state, #9, 1);
        LV_KEY_SHIFT_TAB: QueueInput(state, #27'[Z', 3);
        LV_KEY_ENTER, LV_KEY_BACKSPACE, LV_KEY_ESC, LV_KEY_NEXT: begin
            value := char(key);
            QueueInput(state, @value, 1);
        end;
        32..126: begin
            value := char(key);
            QueueInput(state, @value, 1);
        end;
    end;
end;

procedure ContentDefocus(e : Plv_event); cdecl;
var
    state : PVTermState;

begin
    if lv_event_get_code(e) <> LV_EVENT_DEFOCUSED then exit;
    state := PVTermState(lv_event_get_user_data(e));
    if state <> nil then begin
        EndSelectionDrag(state);
        state^.Focused := false;
        RefreshCaret(state);
    end;
end;

procedure FreeWindow(state : PVTermState);
begin
    if state^.Content <> nil then lv_group_remove_obj(state^.Content);
    driver.video.windows.destroyWindow(state^.WindowID);
    circ_Free(state^.Input);
    if state^.CopyBuffer <> nil then kfree(void(state^.CopyBuffer));
    kfree(void(state));
end;

procedure OnClose(wid : uint32);
var
    content : Plv_obj;
    state   : PVTermState;
    owner   : PProcessContext;
    flags   : uint32;
    alive   : Boolean;

begin
    content := driver.video.windows.getWindowContent(wid);
    if content = nil then exit;
    state := PVTermState(lv_obj_get_user_data(content));
    if state = nil then begin
        driver.video.windows.destroyWindow(wid);
        exit;
    end;
    asm pushfd; cli; pop flags end;
    owner := findByID(state^.OwnerPID);
    alive := (owner <> nil) and not (owner^.State in [psFinished, psError]);
    state^.CloseRequested := true;
    asm push flags; popfd end;
    { The owner closes its own VFS handles. An orphaned window has no live owner. }
    if not alive then FreeWindow(state);
end;

procedure OnResize(wid : uint32; newWidth, newHeight : sint32);
var
    content  : Plv_obj;
    state    : PVTermState;
    atBottom : Boolean;
    bottom   : sint32;

begin
    content := driver.video.windows.getWindowContent(wid);
    if content = nil then exit;
    state := PVTermState(lv_obj_get_user_data(content));
    if (state = nil) or state^.CloseRequested then exit;
    atBottom := (lv_obj_get_scroll_bottom(content) <= 0) and not state^.Selecting and
        (state^.SelectionFirst = state^.SelectionLast);
    lv_obj_update_layout(lv_screen_active);
    RefreshCaret(state);
    lv_obj_update_layout(lv_screen_active);
    if atBottom then begin
        bottom := lv_obj_get_scroll_y(content) + lv_obj_get_scroll_bottom(content);
        if bottom < 0 then bottom := 0;
        lv_obj_scroll_to_y(content, bottom, LV_ANIM_OFF);
    end;
end;

function OpenWindow(ctx : PProcessContext) : PVTermState;
var
    state : PVTermState;
    wx    : sint32;
    wy    : sint32;

begin
    OpenWindow := nil;
    state := PVTermState(kalloc(SizeOf(TVTermState)));
    if state = nil then exit;
    memset(uint32(state), 0, SizeOf(TVTermState));
    state^.Input := circ_New(INPUT_CAPACITY, 1);
    if state^.Input = nil then begin
        kfree(void(state));
        exit;
    end;
    wx := (sint32(driver.video.frontBufferWidth) - TERM_W) div 2;
    wy := (sint32(driver.video.frontBufferHeight) - TERM_H) div 2 - 30;
    state^.WindowID := driver.video.windows.createWindow('Terminal', wx, wy, TERM_W, TERM_H, @OnClose, nil);
    if state^.WindowID = 0 then begin
        FreeWindow(state);
        exit;
    end;
    state^.Content := driver.video.windows.getWindowContent(state^.WindowID);
    if state^.Content = nil then begin
        FreeWindow(state);
        exit;
    end;
    lv_obj_set_user_data(state^.Content, state);
    lv_obj_set_style_bg_color(state^.Content, lv_color_make(0, 0, 0), 0);
    lv_obj_set_style_bg_opa(state^.Content, LV_OPA_COVER, 0);
    lv_obj_set_style_pad_left(state^.Content, 8, 0);
    lv_obj_set_style_pad_right(state^.Content, 8, 0);
    lv_obj_set_style_pad_top(state^.Content, 6, 0);
    lv_obj_set_style_pad_bottom(state^.Content, 6, 0);
    lv_obj_add_flag(state^.Content, LV_OBJ_FLAG_CLICKABLE);
    lv_obj_add_flag(state^.Content, LV_OBJ_FLAG_CONSOLE_INPUT);
    lv_obj_add_flag(state^.Content, LV_OBJ_FLAG_RIGHT_CLICK);
    lv_obj_remove_flag(state^.Content, LV_OBJ_FLAG_SCROLL_WITH_ARROW);
    lv_obj_set_scroll_dir(state^.Content, LV_DIR_VER);
    state^.TextLabel := lv_label_create(state^.Content);
    lv_obj_set_width(state^.TextLabel, lv_pct(100));
    lv_obj_set_style_text_color(state^.TextLabel, lv_color_make(200, 255, 200), 0);
    lv_obj_set_style_text_font(state^.TextLabel, @hack_14, 0);
    lv_label_set_long_mode(state^.TextLabel, LV_LABEL_LONG_WRAP);
    lv_label_set_text(state^.TextLabel, '');
    lv_obj_add_flag(state^.TextLabel, LV_OBJ_FLAG_OVERFLOW_VISIBLE);
    lv_obj_set_style_bg_color(state^.TextLabel, lv_color_make(79, 104, 145), LV_PART_SELECTED);
    lv_obj_set_style_text_color(state^.TextLabel, lv_color_make(255, 255, 255), LV_PART_SELECTED);
    state^.Caret := lv_obj_create(state^.TextLabel);
    lv_obj_set_size(state^.Caret, 2, 14);
    lv_obj_set_style_pad_all(state^.Caret, 0, 0);
    lv_obj_set_style_border_width(state^.Caret, 0, 0);
    lv_obj_set_style_radius(state^.Caret, 0, 0);
    lv_obj_set_style_bg_color(state^.Caret, lv_color_make(200, 255, 200), 0);
    lv_obj_set_style_bg_opa(state^.Caret, LV_OPA_COVER, 0);
    lv_obj_remove_flag(state^.Caret, LV_OBJ_FLAG_CLICKABLE or LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_add_flag(state^.Caret, LV_OBJ_FLAG_IGNORE_LAYOUT or LV_OBJ_FLAG_HIDDEN);
    lv_obj_add_event_cb(state^.Content, @ContentSelection, LV_EVENT_PRESSED, state);
    lv_obj_add_event_cb(state^.Content, @ContentSelection, LV_EVENT_PRESSING, state);
    lv_obj_add_event_cb(state^.Content, @ContentSelection, LV_EVENT_RELEASED, state);
    lv_obj_add_event_cb(state^.Content, @ContentSelection, LV_EVENT_PRESS_LOST, state);
    lv_obj_add_event_cb(state^.Content, @ContentRightClick, lvgl_right_click_event, state);
    lv_obj_add_event_cb(state^.Content, @ContentKey, LV_EVENT_KEY, state);
    lv_obj_add_event_cb(state^.Content, @ContentDefocus, LV_EVENT_DEFOCUSED, state);
    state^.OwnerPID := ctx^.ProcessID;
    driver.video.windows.setWindowOwner(state^.WindowID, ctx^.ProcessID);
    driver.video.windows.setWindowResizeCallback(state^.WindowID, @OnResize);
    FocusInput(state);
    OpenWindow := state;
end;

function ConfiguredShell : PChar;
var
    handle : TFileHandle;
    length : uint32;
    path   : PChar;

begin
    handle := OpenFile(SHELL_SETTING, omRead, nil);
    if (handle = 0) and (PathValid(SETTINGS_ROOT) = pvDirectory) then begin
        if PathValid(APP_SETTINGS) <> pvDirectory then CreateDirectory(APP_SETTINGS, nil);
        if PathValid(TERMINAL_SETTINGS) <> pvDirectory then CreateDirectory(TERMINAL_SETTINGS, nil);
        handle := OpenFile(SHELL_SETTING, omRead, nil);
        if handle = 0 then begin
            handle := OpenFile(SHELL_SETTING, omCreate, nil);
            if handle <> 0 then begin
                if FileSizeFromHandle(handle) = 0 then WriteFile(handle, 0, PUInt8(PChar(DEFAULT_SHELL)), stringSize(DEFAULT_SHELL));
                CloseFile(handle);
                handle := OpenFile(SHELL_SETTING, omRead, nil);
            end;
        end;
    end;
    if handle = 0 then exit(stringCopy(DEFAULT_SHELL));
    length := FileSizeFromHandle(handle);
    path := nil;
    if (length > 0) and (length < High(uint32)) then begin
        path := PChar(kalloc(length + 1));
        if path <> nil then begin
            path[length] := #0;
            if (ReadFile(handle, 0, PUInt8(path), length) <> length) or (path^ <> '/') or (stringSize(path) <> length) then begin
                kfree(void(path));
                path := nil;
            end;
        end;
    end;
    CloseFile(handle);
    ConfiguredShell := path;
end;

procedure DisplayMessage(ctx : PProcessContext; state : PVTermState; message : PChar);
begin
    ctx^.DeferKill := true;
    lvgl_lock;
    RenderText(state, message);
    Refresh(state);
    lvgl_unlock;
    ctx^.DeferKill := false;
end;

function DrainStream(ctx : PProcessContext; state : PVTermState; handle : TFileHandle) : uint32;
var
    bytes : array[0..511] of char;
    count : uint32;
    index : uint32;

begin
    DrainStream := 0;
    if handle = 0 then exit;
    count := ReadFile(handle, 0, PUInt8(@bytes[0]), SizeOf(bytes));
    if count = 0 then exit;
    ctx^.DeferKill := true;
    lvgl_lock;
    for index := 0 to count - 1 do RenderByte(state, bytes[index]);
    Refresh(state);
    lvgl_unlock;
    ctx^.DeferKill := false;
    DrainStream := count;
end;

procedure ProcessClipboard(ctx : PProcessContext; state : PVTermState);
var
    handle   : TFileHandle;
    copy     : PChar;
    length   : uint32;
    paste    : Boolean;
    buffer   : PChar;
    index    : uint32;
    used     : uint32;
    value    : char;
    previous : char;

begin
    if (state^.CopyBuffer = nil) and not state^.PasteRequested then exit;
    ctx^.DeferKill := true;
    lvgl_lock;
    copy := state^.CopyBuffer;
    length := state^.CopyLength;
    state^.CopyBuffer := nil;
    paste := state^.PasteRequested;
    state^.PasteRequested := false;
    lvgl_unlock;
    if copy <> nil then begin
        handle := OpenFile('/dev/clipboard', omWrite, nil);
        if handle <> 0 then begin
            WriteFile(handle, 0, PUInt8(copy), length);
            CloseFile(handle);
        end;
        kfree(void(copy));
    end;
    if paste and not state^.ShellEnded then begin
        buffer := PChar(kalloc(CLIPBOARD_CAPACITY));
        if buffer <> nil then begin
            handle := OpenFile('/dev/clipboard', omRead, nil);
            length := 0;
            if handle <> 0 then begin
                length := ReadFile(handle, 0, PUInt8(buffer), CLIPBOARD_CAPACITY);
                CloseFile(handle);
            end;
            index := 0;
            used := 0;
            previous := #0;
            while index < length do begin
                value := buffer[index];
                if value = #13 then begin
                    buffer[used] := #10;
                    inc(used);
                end else if ((value = #10) and (previous <> #13)) or (value = #9) or ((Ord(value) >= 32) and (value <> #127)) then begin
                    buffer[used] := value;
                    inc(used);
                end;
                previous := value;
                inc(index);
            end;
            lvgl_lock;
            if (used > 0) and ReserveInput(state, used + 12) then begin
                if state^.BracketedPaste then QueueInput(state, #27'[200~', 6);
                QueueInput(state, buffer, used);
                if state^.BracketedPaste then QueueInput(state, #27'[201~', 6);
            end;
            lvgl_unlock;
            kfree(void(buffer));
        end;
    end;
    ctx^.DeferKill := false;
end;

procedure PumpConsole(ctx : PProcessContext; state : PVTermState);
var
    pending : array[0..255] of byte;
    count   : uint32;
    offset  : uint32;
    sent    : uint32;
    output  : uint32;
    errors  : uint32;
    code    : uint32;
    ended   : Boolean;

begin
    count := 0;
    offset := 0;
    ended := false;
    while not state^.CloseRequested and not (ctx^.PendingMsg in [smTerminate, smKill]) do begin
        ProcessClipboard(ctx, state);
        if not state^.ShellEnded then begin
            output := DrainStream(ctx, state, state^.Shell.StdOut);
            errors := DrainStream(ctx, state, state^.Shell.StdErr);
            if ended and (output = 0) and (errors = 0) then begin
                ReleaseChild(state^.Shell);
                state^.ShellEnded := true;
                DisplayMessage(ctx, state, #10'[Shell exited]'#10);
            end else if ChildExited(state^.Shell, code) then ended := true;
            if not ended then begin
                if offset = count then begin
                    ctx^.DeferKill := true;
                    lvgl_lock;
                    count := circ_DequeueMany(state^.Input, void(@pending[0]), SizeOf(pending));
                    offset := 0;
                    lvgl_unlock;
                    ctx^.DeferKill := false;
                end;
                if offset < count then begin
                    sent := WriteFile(state^.Shell.StdIn, 0, @pending[offset], count - offset);
                    inc(offset, sent);
                end;
            end;
        end;
        proc.mgr.proc_sleep_ms(10);
    end;
end;

procedure Main(ctx : PProcessContext);
var
    state : PVTermState;
    path  : PChar;

begin
    ctx^.DeferKill := true;
    lvgl_lock;
    state := OpenWindow(ctx);
    lvgl_unlock;
    ctx^.DeferKill := false;
    if state = nil then exit;
    path := ConfiguredShell;
    if (path <> nil) and PrepareChild(path, nil, state^.Shell) and SendControl(state^.Shell, 'merge-stderr') and SendControl(state^.Shell, 'resume') then begin
        CloseFile(state^.Shell.StdErr);
        state^.Shell.StdErr := 0;
        PumpConsole(ctx, state);
    end
    else begin
        CancelChild(state^.Shell);
        state^.ShellEnded := true;
        DisplayMessage(ctx, state, 'Could not launch the configured shell.'#10);
        PumpConsole(ctx, state);
    end;
    if path <> nil then kfree(void(path));
    CancelChild(state^.Shell);
    ctx^.DeferKill := true;
    lvgl_lock;
    FreeWindow(state);
    lvgl_unlock;
    ctx^.DeferKill := false;
end;

initialization
    executable.Path := '/bin/app/terminal';
    executable.DisplayName := 'Terminal';
    executable.EntryPoint := @Main;
    executable.DefaultPriority := 1;
    proc.virtual.RegisterExecutable(executable);

end.
