unit app.registry;

interface

implementation

uses
    core.ds.hashmap,
    core.strings,
    core.util,
    driver.storage.fs.registry,
    driver.storage.types,
    driver.storage.vfs,
    driver.video,
    driver.video.lvgl,
    driver.video.windows,
    memory.heap,
    proc.mgr,
    proc.types,
    proc.virtual;

const
    MAX_VALUE = 8192;
    HEX = '0123456789ABCDEF';
    FILE_ICON = #$EF#$85#$9B;
    DIRECTORY_ICON = #$EF#$81#$BB;
    NEW_TYPES = 'Raw bytes'#10'UInt32'#10'UInt8'#10'UInt16'#10'UInt64'#10+
                'Int8'#10'Int16'#10'Int32'#10'Int64'#10'Float32'#10'Float64'#10+
                'Text'#10'Boolean';

type
    PNode = ^TNode;
    TNode = record
        Parent, Next, Children : PNode;
        Name, Path : PChar;
        Directory, Expanded : Boolean;
    end;

var
    executable : TVirtualExecutable;
    windowID, owner : uint32;
    root, selected : PNode;
    content, tree, editor, heading, hint, valueBox, saveButton, nameBox, typeBox, notice : Plv_obj;
    creating, creatingDirectory, editing, refreshing, dirty : Boolean;
    original : PChar;

function JoinPath(parent, name : PChar) : PChar;
var
    prefix : PChar;
begin
    prefix := stringConcat(parent, '/');
    JoinPath := stringConcat(prefix, name);
    kfree(void(prefix));
end;

procedure FreeNodes(node : PNode);
var
    next : PNode;
begin
    while node <> nil do begin
        next := node^.Next;
        FreeNodes(node^.Children);
        kfree(void(node^.Name));
        kfree(void(node^.Path));
        kfree(void(node));
        node := next;
    end;
end;

procedure CollectChild(key : PChar; data : void; context : void);
var
    parent, node : PNode;
    link : ^PNode;
    entry : PVFSObject;
    directory : Boolean;
begin
    if stringEquals(key, '.') or stringEquals(key, '..') then exit;
    parent := PNode(context);
    entry := PVFSObject(data);
    if entry = nil then exit;
    directory := entry^.ObjectType in [otDIRECTORY, otVDIRECTORY, otMOUNT];
    link := @parent^.Children;
    while link^ <> nil do begin
        node := link^;
        if stringEquals(node^.Name, key) then exit;
        if (directory and not node^.Directory) or
           ((directory = node^.Directory) and (stringCompare(key, node^.Name) < 0)) then break;
        link := @node^.Next;
    end;
    node := PNode(kalloc(SizeOf(TNode)));
    if node = nil then exit;
    node^.Name := stringCopy(key);
    node^.Path := JoinPath(parent^.Path, key);
    if (node^.Name = nil) or (node^.Path = nil) then begin
        FreeNodes(node);
        exit;
    end;
    node^.Parent := parent;
    node^.Directory := directory;
    node^.Next := link^;
    link^ := node;
end;

procedure LoadChildren(node : PNode);
var
    entries : PHashMap;
begin
    entries := GetDirectoryListingFrom(node^.Path, '/');
    if entries <> nil then begin
        core.ds.hashmap.forEach(entries, @CollectChild, void(node));
        FreeDirectoryListing(entries);
    end;
end;

procedure RefreshBranches(node : PNode);
begin
    while node <> nil do begin
        if node^.Expanded then begin
            LoadChildren(node);
            RefreshBranches(node^.Children);
        end;
        node := node^.Next;
    end;
end;

function ValueKind(path : PChar) : uint8;
var
    kind : uint8;
begin
    for kind := REGISTRY_UINT32 to REGISTRY_BOOLEAN do
        if stringEndsWith(path, TypeSuffix(kind)) then exit(kind);
    ValueKind := REGISTRY_BYTES;
end;

function ScalarWidth(kind : uint8) : uint32;
begin
    case kind of
        REGISTRY_UINT8, REGISTRY_INT8, REGISTRY_BOOLEAN: ScalarWidth := 1;
        REGISTRY_UINT16, REGISTRY_INT16: ScalarWidth := 2;
        REGISTRY_UINT32, REGISTRY_INT32, REGISTRY_FLOAT32: ScalarWidth := 4;
        REGISTRY_UINT64, REGISTRY_INT64, REGISTRY_FLOAT64: ScalarWidth := 8;
        else ScalarWidth := 0;
    end;
end;

function UnsignedText(value : QWord; negative : Boolean) : PChar;
var
    digits : array[0..21] of Char;
    index : uint32;
begin
    index := High(digits);
    digits[index] := #0;
    repeat
        Dec(index);
        digits[index] := Char(Ord('0') + value mod 10);
        value := value div 10;
    until value = 0;
    if negative then begin
        Dec(index);
        digits[index] := '-';
    end;
    UnsignedText := stringCopy(@digits[index]);
end;

function HexText(bytes : PChar; length : uint32) : PChar;
var
    output : PChar;
    i, value : uint32;
begin
    output := stringNew(length * 2);
    if output <> nil then
        for i := 1 to length do begin
            value := Ord(bytes[i - 1]);
            output[(i - 1) * 2] := HEX[(value shr 4) + 1];
            output[(i - 1) * 2 + 1] := HEX[(value and 15) + 1];
        end;
    HexText := output;
end;

function ReadDisplayValue(path : PChar; kind : uint8) : PChar;
var
    handle : TFileHandle;
    bytes : PChar;
    length, i : uint32;
    value, mask : QWord;
    negative : Boolean;
begin
    ReadDisplayValue := nil;
    handle := OpenFile(path, omRead, nil);
    if handle = 0 then exit;
    length := FileSizeFromHandle(handle);
    bytes := nil;
    if length <= MAX_VALUE then bytes := stringNew(length);
    if bytes <> nil then
        if (length <> 0) and (ReadFile(handle, 0, PUInt8(bytes), length) <> length) then begin
            kfree(void(bytes));
            bytes := nil;
        end;
    CloseFile(handle);
    if bytes = nil then exit;
    if kind = REGISTRY_TEXT then begin
        if stringSize(bytes) = length then exit(bytes);
    end else if kind in [REGISTRY_BYTES, REGISTRY_FLOAT32, REGISTRY_FLOAT64] then
        ReadDisplayValue := HexText(bytes, length)
    else if (kind = REGISTRY_BOOLEAN) and (length = 1) then begin
        if bytes^ = #0 then ReadDisplayValue := stringCopy('false')
        else ReadDisplayValue := stringCopy('true');
    end else if (length = ScalarWidth(kind)) and (length <> 0) then begin
        value := 0;
        for i := 1 to length do
            value := value or (QWord(Ord(bytes[i - 1])) shl ((i - 1) * 8));
        negative := (kind in [REGISTRY_INT8..REGISTRY_INT64]) and
                    ((Ord(bytes[length - 1]) and $80) <> 0);
        if negative then begin
            mask := High(QWord) shr (64 - length * 8);
            value := ((not value) and mask) + 1;
        end;
        ReadDisplayValue := UnsignedText(value, negative);
    end;
    kfree(void(bytes));
end;

function HexDigit(c : Char) : sint32;
begin
    c := charToUpper(c);
    if c in ['0'..'9'] then exit(Ord(c) - Ord('0'));
    if c in ['A'..'F'] then exit(Ord(c) - Ord('A') + 10);
    HexDigit := -1;
end;

function EncodeValue(text : PChar; kind : uint8; var length : uint32) : PChar;
var
    output : PChar;
    size, i, digit : uint32;
    hi, lo : sint32;
    value, limit : QWord;
    negative, signed : Boolean;
begin
    EncodeValue := nil;
    size := stringSize(text);
    length := ScalarWidth(kind);
    if kind = REGISTRY_TEXT then begin
        length := size;
        if length <= MAX_VALUE then EncodeValue := stringCopy(text);
        exit;
    end;
    if kind in [REGISTRY_BYTES, REGISTRY_FLOAT32, REGISTRY_FLOAT64] then begin
        if (size mod 2 <> 0) or (size div 2 > MAX_VALUE) then exit;
        if (kind <> REGISTRY_BYTES) and (size <> length * 2) then exit;
        length := size div 2;
        for i := 1 to size do
            if HexDigit(text[i - 1]) < 0 then exit;
        output := stringNew(length);
        if output <> nil then
            for i := 1 to length do begin
                hi := HexDigit(text[(i - 1) * 2]);
                lo := HexDigit(text[(i - 1) * 2 + 1]);
                output[i - 1] := Char(hi * 16 + lo);
            end;
        exit(output);
    end;
    if kind = REGISTRY_BOOLEAN then begin
        if not stringEqualsCI(text, 'true') and not stringEqualsCI(text, 'false') then exit;
        output := stringNew(1);
        if output <> nil then output^ := Char(Ord(stringEqualsCI(text, 'true')));
        exit(output);
    end;
    signed := kind in [REGISTRY_INT8..REGISTRY_INT64];
    negative := text^ = '-';
    if negative then begin
        if not signed then exit;
        Inc(text);
    end;
    if text^ = #0 then exit;
    limit := High(QWord) shr (64 - length * 8);
    if signed then begin
        limit := limit shr 1;
        if negative then Inc(limit);
    end;
    value := 0;
    while text^ <> #0 do begin
        if not (text^ in ['0'..'9']) then exit;
        digit := Ord(text^) - Ord('0');
        if value > (limit - digit) div 10 then exit;
        value := value * 10 + digit;
        Inc(text);
    end;
    if negative and (value <> 0) then value := (not value) + 1;
    output := stringNew(length);
    if output <> nil then
        for i := 1 to length do begin
            output[i - 1] := Char(value and $FF);
            value := value shr 8;
        end;
    EncodeValue := output;
end;

function CreationKind : uint8;
var
    index : uint16;
begin
    if creatingDirectory then exit(0);
    index := lv_dropdown_get_selected(typeBox);
    if index = 0 then exit(REGISTRY_BYTES);
    CreationKind := index;
end;

procedure SetEditorText(text : PChar);
begin
    refreshing := true;
    if text = nil then lv_textarea_set_text(valueBox, '')
    else lv_textarea_set_text(valueBox, text);
    refreshing := false;
    dirty := false;
end;

procedure ConfigureValue(kind : uint8);
begin
    lv_obj_remove_flag(valueBox, LV_OBJ_FLAG_HIDDEN);
    case kind of
        REGISTRY_BYTES: lv_label_set_text(hint, 'Hex bytes (two digits per byte)');
        REGISTRY_FLOAT32, REGISTRY_FLOAT64: lv_label_set_text(hint, 'IEEE 754 bytes (little-endian hex)');
        REGISTRY_BOOLEAN: lv_label_set_text(hint, 'true or false');
        REGISTRY_TEXT: lv_label_set_text(hint, 'UTF-8 text');
        0: begin
            lv_label_set_text(hint, '');
            lv_obj_add_flag(valueBox, LV_OBJ_FLAG_HIDDEN);
        end;
        else lv_label_set_text(hint, 'Decimal integer');
    end;
end;

procedure ShowSelection;
var
    kind : uint8;
    displayPath : PChar;
begin
    creating := false;
    kfree(void(original));
    original := nil;
    lv_obj_add_flag(nameBox, LV_OBJ_FLAG_HIDDEN);
    lv_obj_add_flag(typeBox, LV_OBJ_FLAG_HIDDEN);
    lv_label_set_text(heading, selected^.Path);
    lv_label_set_text(notice, '');
    if selected^.Directory then begin
        ConfigureValue(0);
        SetEditorText(nil);
        lv_obj_add_flag(saveButton, LV_OBJ_FLAG_HIDDEN);
        exit;
    end;
    kind := ValueKind(selected^.Name);
    displayPath := stringSub(selected^.Path, 0,
        stringSize(selected^.Path) - stringSize(TypeSuffix(kind)));
    lv_label_set_text(heading, displayPath);
    kfree(void(displayPath));
    ConfigureValue(kind);
    original := ReadDisplayValue(selected^.Path, kind);
    SetEditorText(original);
    lv_obj_remove_flag(saveButton, LV_OBJ_FLAG_HIDDEN);
    lv_obj_remove_state(saveButton, LV_STATE_DISABLED);
    lv_obj_remove_state(valueBox, LV_STATE_DISABLED);
    if original = nil then begin
        lv_obj_add_state(saveButton, LV_STATE_DISABLED);
        lv_obj_add_state(valueBox, LV_STATE_DISABLED);
        lv_label_set_text(notice, 'Value is unreadable or exceeds the 8 KiB editor limit.');
    end;
end;

procedure DrawTree; forward;
procedure BeginCreate(event : Plv_event); cdecl; forward;
function Button(parent : Plv_obj; caption : PChar; action : lv_event_cb_t) : Plv_obj; forward;

procedure SelectNode(event : Plv_event); cdecl;
var
    node : PNode;
begin
    node := PNode(lv_event_get_user_data(event));
    if dirty then begin
        lv_label_set_text(notice, 'Save or cancel the current edit first.');
        exit;
    end;
    if node^.Directory then begin
        node^.Expanded := not node^.Expanded;
        if node^.Expanded then LoadChildren(node);
    end;
    selected := node;
    editing := not node^.Directory;
    ShowSelection;
    DrawTree;
    if editing then begin
        lv_group_focus_obj(valueBox);
        lv_obj_scroll_to_view_recursive(editor, LV_ANIM_OFF);
    end;
end;

function KeyType(kind : uint8) : PChar;
begin
    case kind of
        REGISTRY_BYTES: KeyType := 'Bytes';
        REGISTRY_TEXT: KeyType := 'Text';
        REGISTRY_BOOLEAN: KeyType := 'Boolean';
        else KeyType := PChar(uint32(TypeSuffix(kind)) + 1);
    end;
end;

function TableRow(parent : Plv_obj; background : uint32) : Plv_obj;
var
    row : Plv_obj;
begin
    row := lv_obj_create(parent);
    lv_obj_remove_style_all(row);
    lv_obj_remove_flag(row, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_size(row, lv_pct(100), 36);
    lv_obj_set_flex_flow(row, LV_FLEX_FLOW_ROW);
    lv_obj_set_flex_align(row, LV_FLEX_ALIGN_START, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
    lv_obj_set_style_pad_all(row, 6, 0);
    lv_obj_set_style_pad_column(row, 8, 0);
    lv_obj_set_style_bg_color(row, lv_color_hex(background), 0);
    lv_obj_set_style_bg_opa(row, LV_OPA_COVER, 0);
    lv_obj_set_style_border_color(row, lv_color_hex($344054), 0);
    lv_obj_set_style_border_width(row, 1, 0);
    lv_obj_set_style_border_side(row, LV_BORDER_SIDE_BOTTOM, 0);
    TableRow := row;
end;

function Cell(row : Plv_obj; text : PChar; width : sint32; color : uint32) : Plv_obj;
var
    labelObject : Plv_obj;
begin
    labelObject := lv_label_create(row);
    lv_obj_set_width(labelObject, width);
    if width = 0 then lv_obj_set_flex_grow(labelObject, 1);
    lv_label_set_long_mode(labelObject, LV_LABEL_LONG_DOT);
    lv_obj_set_style_text_color(labelObject, lv_color_hex(color), 0);
    lv_label_set_text(labelObject, text);
    Cell := labelObject;
end;

procedure AddCreateButton(row : Plv_obj; node : PNode; icon : PChar; directory : Boolean);
var
    action : Plv_obj;
begin
    action := lv_button_create(row);
    lv_obj_set_size(action, 34, 24);
    lv_obj_set_user_data(action, Pointer(Ord(directory)));
    lv_obj_center(Cell(action, icon, LV_SIZE_CONTENT, $FFFFFF));
    lv_obj_add_event_cb(action, @BeginCreate, LV_EVENT_CLICKED, node);
    lv_group_add_obj(lvgl_get_kb_group, action);
end;

procedure DrawNodes(node : PNode; depth : uint32);
var
    row, key : Plv_obj;
    caption, value : PChar;
    kind : uint8;
    indent, background : uint32;
begin
    while node <> nil do begin
        kind := REGISTRY_BYTES;
        background := $252B38;
        if editing and (selected = node) then background := $344663;
        row := TableRow(tree, background);
        lv_obj_add_flag(row, LV_OBJ_FLAG_CLICKABLE);
        lv_obj_add_event_cb(row, @SelectNode, LV_EVENT_CLICKED, node);
        lv_group_add_obj(lvgl_get_kb_group, row);
        if node^.Directory then begin
            if node^.Expanded then caption := stringConcat('-  ', node^.Name)
            else caption := stringConcat('+  ', node^.Name);
        end else begin
            kind := ValueKind(node^.Name);
            caption := stringConcat('   ', node^.Name);
            if caption <> nil then
                caption[stringSize(caption) - stringSize(TypeSuffix(kind))] := #0;
        end;
        key := Cell(row, caption, lv_pct(38), $E9EDF7);
        indent := depth * 12;
        if indent > 72 then indent := 72;
        lv_obj_set_style_pad_left(key, indent, 0);
        kfree(void(caption));
        if node^.Directory then begin
            Cell(row, 'Path', 68, $B9C7DE);
            Cell(row, '', 0, $E9EDF7);
            AddCreateButton(row, node, FILE_ICON, false);
            AddCreateButton(row, node, DIRECTORY_ICON, true);
        end else begin
            Cell(row, KeyType(kind), 68, $B9C7DE);
            value := ReadDisplayValue(node^.Path, kind);
            if value = nil then Cell(row, 'Unavailable', 0, $B9C7DE)
            else begin
                if value^ = #0 then Cell(row, '(empty)', 0, $B9C7DE)
                else Cell(row, value, 0, $E9EDF7);
                kfree(void(value));
            end;
            Cell(row, '', 76, $E9EDF7);
        end;
        if editing and (selected = node) then begin
            lv_obj_set_parent(editor, tree);
            lv_obj_remove_flag(editor, LV_OBJ_FLAG_HIDDEN);
        end;
        if node^.Expanded then DrawNodes(node^.Children, depth + 1);
        node := node^.Next;
    end;
end;

procedure DrawTree;
var
    offset : sint32;
begin
    offset := lv_obj_get_scroll_y(tree);
    lv_obj_set_parent(editor, content);
    lv_obj_add_flag(editor, LV_OBJ_FLAG_HIDDEN);
    lv_obj_clean(tree);
    DrawNodes(root, 0);
    lv_obj_scroll_to_y(tree, offset, LV_ANIM_OFF);
end;

function ParentDirectory : PNode;
begin
    if selected^.Directory then exit(selected);
    ParentDirectory := selected^.Parent;
end;

procedure ValueChanged(event : Plv_event); cdecl;
begin
    if not refreshing then dirty := true;
end;

procedure TypeChanged(event : Plv_event); cdecl;
begin
    ConfigureValue(CreationKind);
    dirty := true;
end;

procedure BeginCreate(event : Plv_event); cdecl;
begin
    if dirty then begin
        lv_label_set_text(notice, 'Save or reload the current edit first.');
        exit;
    end;
    selected := PNode(lv_event_get_user_data(event));
    editing := true;
    creating := true;
    creatingDirectory := lv_obj_get_user_data(lv_event_get_target_obj(event)) <> nil;
    lv_label_set_text(heading, ParentDirectory^.Path);
    lv_obj_remove_flag(nameBox, LV_OBJ_FLAG_HIDDEN);
    if creatingDirectory then begin
        lv_obj_add_flag(typeBox, LV_OBJ_FLAG_HIDDEN);
        lv_textarea_set_placeholder_text(nameBox, 'New child directory name');
    end else begin
        lv_obj_remove_flag(typeBox, LV_OBJ_FLAG_HIDDEN);
        lv_textarea_set_placeholder_text(nameBox, 'Value name (type selected below)');
    end;
    lv_obj_remove_flag(saveButton, LV_OBJ_FLAG_HIDDEN);
    lv_obj_remove_state(saveButton, LV_STATE_DISABLED);
    lv_obj_remove_state(valueBox, LV_STATE_DISABLED);
    lv_textarea_set_text(nameBox, '');
    lv_dropdown_set_selected(typeBox, 0);
    ConfigureValue(CreationKind);
    SetEditorText(nil);
    lv_label_set_text(notice, '');
    DrawTree;
    lv_group_focus_obj(nameBox);
    lv_obj_scroll_to_view_recursive(editor, LV_ANIM_OFF);
end;

procedure ReloadClicked(event : Plv_event); cdecl;
begin
    RefreshBranches(root);
    editing := false;
    ShowSelection;
    DrawTree;
end;

function NewPath(parent : PNode; kind : uint8) : PChar;
var
    name, path : PChar;
    i : uint32;
begin
    NewPath := nil;
    name := lv_textarea_get_text(nameBox);
    if (name^ = #0) or stringEquals(name, '.') or stringEquals(name, '..') then exit;
    for i := 1 to stringSize(name) do
        if (name[i - 1] in ['/', '\', #127]) or (Ord(name[i - 1]) < 32) then exit;
    if (kind = REGISTRY_BYTES) and (ValueKind(name) <> REGISTRY_BYTES) then exit;
    path := JoinPath(parent^.Path, name);
    if (path = nil) or (kind in [0, REGISTRY_BYTES]) then exit(path);
    NewPath := stringConcat(path, TypeSuffix(kind));
    kfree(void(path));
end;

procedure SaveClicked(event : Plv_event); cdecl;
var
    parent, node : PNode;
    kind : uint8;
    bytes, path, current : PChar;
    length : uint32;
    handle : TFileHandle;
    change : TRegistryFileChange;
    saved : Boolean;
begin
    parent := ParentDirectory;
    if creating then begin
        kind := CreationKind;
        path := NewPath(parent, kind);
        if path = nil then begin
            lv_label_set_text(notice, 'Enter a valid key or directory name.');
            exit;
        end;
        if PathValid(path) <> pvInvalid then begin
            lv_label_set_text(notice, 'That path already exists.');
            kfree(void(path));
            exit;
        end;
    end else begin
        kind := ValueKind(selected^.Name);
        current := ReadDisplayValue(selected^.Path, kind);
        saved := (current <> nil) and stringEquals(current, original);
        kfree(void(current));
        if not saved then begin
            lv_label_set_text(notice, 'The value changed elsewhere. Reload before saving.');
            exit;
        end;
        path := selected^.Path;
    end;

    saved := false;
    if kind = 0 then saved := CreateDirectory(path, nil) = eNone
    else begin
        bytes := EncodeValue(lv_textarea_get_text(valueBox), kind, length);
        if bytes <> nil then begin
            if creating then begin
                handle := OpenFile(path, omCreate, nil);
                if handle <> 0 then begin
                    saved := WriteFile(handle, 0, PUInt8(bytes), length) = length;
                    CloseFile(handle);
                    if saved and (length = 0) then saved := PathValid(path) = pvFile;
                end;
            end else begin
                change.Next := nil;
                change.Path := path;
                change.Bytes := PUInt8(bytes);
                change.Length := length;
                saved := ApplyFileChanges(@change);
            end;
            kfree(void(bytes));
        end;
    end;
    if saved then begin
        if creating then begin
            parent^.Expanded := true;
            LoadChildren(parent);
            node := parent^.Children;
            while (node <> nil) and not stringEquals(node^.Path, path) do node := node^.Next;
            if node <> nil then selected := node;
            kfree(void(path));
        end;
        editing := false;
        ShowSelection;
        DrawTree;
    end else begin
        if creating then kfree(void(path));
        lv_label_set_text(notice, 'Could not save. Check the name, type, and value.');
    end;
end;

function Button(parent : Plv_obj; caption : PChar; action : lv_event_cb_t) : Plv_obj;
var
    widget, labelObject : Plv_obj;
begin
    widget := lv_button_create(parent);
    labelObject := lv_label_create(widget);
    lv_label_set_text(labelObject, caption);
    lv_obj_center(labelObject);
    lv_obj_add_event_cb(widget, action, LV_EVENT_CLICKED, nil);
    lv_group_add_obj(lvgl_get_kb_group, widget);
    Button := widget;
end;

procedure CloseRegistry(id : uint32);
begin
    windowID := 0;
    destroyWindow(id);
    FreeNodes(root);
    root := nil;
    kfree(void(original));
    original := nil;
end;

procedure BuildWindow(registryAvailable : Boolean);
var
    header, actions : Plv_obj;
begin
    content := getWindowContent(windowID);
    lv_obj_set_flex_flow(content, LV_FLEX_FLOW_COLUMN);
    lv_obj_set_style_pad_all(content, 12, 0);
    lv_obj_set_style_pad_row(content, 0, 0);
    lv_obj_remove_flag(content, LV_OBJ_FLAG_SCROLLABLE);
    if not registryAvailable then begin
        Cell(content, 'The registry is unavailable.', lv_pct(100), $E9EDF7);
        exit;
    end;
    header := TableRow(content, $384761);
    Cell(header, 'Key', lv_pct(38), $FFFFFF);
    Cell(header, 'Type', 68, $FFFFFF);
    Cell(header, 'Value', 0, $FFFFFF);
    Cell(header, '', 76, $FFFFFF);
    tree := lv_obj_create(content);
    lv_obj_remove_style_all(tree);
    lv_obj_set_size(tree, lv_pct(100), 0);
    lv_obj_set_flex_grow(tree, 1);
    lv_obj_set_flex_flow(tree, LV_FLEX_FLOW_COLUMN);
    lv_obj_set_scroll_dir(tree, LV_DIR_VER);
    lv_obj_add_flag(tree, LV_OBJ_FLAG_SCROLLABLE);
    editor := lv_obj_create(content);
    lv_obj_remove_style_all(editor);
    lv_obj_set_size(editor, lv_pct(100), LV_SIZE_CONTENT);
    lv_obj_set_flex_flow(editor, LV_FLEX_FLOW_COLUMN);
    lv_obj_remove_flag(editor, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_style_pad_all(editor, 10, 0);
    lv_obj_set_style_pad_row(editor, 8, 0);
    lv_obj_set_style_bg_color(editor, lv_color_hex($2D394F), 0);
    lv_obj_set_style_bg_opa(editor, LV_OPA_COVER, 0);
    heading := lv_label_create(editor);
    lv_obj_set_style_text_color(heading, lv_color_hex($E9EDF7), 0);
    lv_obj_set_width(heading, lv_pct(100));
    lv_label_set_long_mode(heading, LV_LABEL_LONG_WRAP);
    nameBox := lv_textarea_create(editor);
    lv_textarea_set_one_line(nameBox, true);
    lv_textarea_set_placeholder_text(nameBox, 'Name');
    lv_obj_set_width(nameBox, lv_pct(100));
    lv_obj_add_event_cb(nameBox, @ValueChanged, LV_EVENT_VALUE_CHANGED, nil);
    lv_group_add_obj(lvgl_get_kb_group, nameBox);
    typeBox := lv_dropdown_create(editor);
    lv_dropdown_set_options(typeBox, NEW_TYPES);
    lv_obj_add_event_cb(typeBox, @TypeChanged, LV_EVENT_VALUE_CHANGED, nil);
    lv_group_add_obj(lvgl_get_kb_group, typeBox);
    hint := lv_label_create(editor);
    lv_obj_set_style_text_color(hint, lv_color_hex($B9C7DE), 0);
    valueBox := lv_textarea_create(editor);
    lv_textarea_set_max_length(valueBox, MAX_VALUE * 2);
    lv_obj_set_width(valueBox, lv_pct(100));
    lv_obj_set_height(valueBox, 72);
    lv_obj_add_event_cb(valueBox, @ValueChanged, LV_EVENT_VALUE_CHANGED, nil);
    lv_group_add_obj(lvgl_get_kb_group, valueBox);
    actions := lv_obj_create(editor);
    lv_obj_remove_style_all(actions);
    lv_obj_set_size(actions, lv_pct(100), LV_SIZE_CONTENT);
    lv_obj_set_flex_flow(actions, LV_FLEX_FLOW_ROW);
    lv_obj_set_style_pad_column(actions, 8, 0);
    saveButton := Button(actions, 'Save', @SaveClicked);
    Button(actions, 'Cancel', @ReloadClicked);
    notice := lv_label_create(editor);
    lv_obj_set_style_text_color(notice, lv_color_hex($FFD5A0), 0);
    lv_obj_set_width(notice, lv_pct(100));
    lv_label_set_long_mode(notice, LV_LABEL_LONG_WRAP);
    editing := false;
    ShowSelection;
    DrawTree;
end;

procedure Main(context : PProcessContext);
var
    watch : TFileHandle;
    revision : uint64;
    width, height : sint32;
    status : TError;
begin
    owner := context^.ProcessID;
    watch := OpenDirectory('/cfg', nil);
    revision := 0;
    if watch <> 0 then begin
        GetChangeRevision(watch, csSubtree, revision);
        root := PNode(kalloc(SizeOf(TNode)));
        if root <> nil then begin
            root^.Name := stringCopy('Root');
            root^.Path := stringCopy('/cfg');
            root^.Directory := true;
            root^.Expanded := true;
            LoadChildren(root);
            selected := root;
        end;
    end;
    lvgl_lock;
    width := driver.video.frontBufferWidth - 24;
    height := driver.video.frontBufferHeight - 72;
    if width > 840 then width := 840;
    if height > 560 then height := 560;
    if (width >= 300) and (height >= 220) then
        windowID := createWindow('Registry', 12, 36, width, height, @CloseRegistry, nil);
    if windowID <> 0 then begin
        setWindowOwner(windowID, owner);
        BuildWindow(root <> nil);
    end else begin
        FreeNodes(root);
        root := nil;
    end;
    lvgl_unlock;
    while windowID <> 0 do begin
        if (watch = 0) or (root = nil) then begin
            proc_sleep_ms(250);
            continue;
        end;
        status := AwaitChange(watch, csSubtree, revision, ChangeDeadlineAfter(250));
        if status = eIOTimeout then continue;
        if status <> eNone then begin
            CloseFile(watch);
            watch := 0;
            continue;
        end;
        lvgl_lock;
        if windowID <> 0 then begin
            RefreshBranches(root);
            if not dirty and not creating then ShowSelection;
            DrawTree;
        end;
        lvgl_unlock;
    end;
    if watch <> 0 then CloseFile(watch);
    owner := 0;
end;

initialization
    executable.Path := '/bin/app/registrydbg';
    executable.DisplayName := 'Registry';
    executable.EntryPoint := @Main;
    executable.DefaultPriority := 1;
    executable.RequiresSingleInstance := true;
    proc.virtual.RegisterExecutable(executable);

end.
