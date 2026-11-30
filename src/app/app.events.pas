unit app.events;

interface

implementation

uses
    arch.x86.bda,
    arch.x86.isr.tmr0,
    core.strings,
    core.util,
    driver.timer.rtc,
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
    ENDPOINT = '/dev/event/app.events';
    HISTORY_SIZE = 96;
    CHART_SIZE = 24;
    BATCH_SIZE = 32;

type
    TObservation = record
        LastSeen : TDateTime;
        SortTime : QWord;
        Name : array[0..127] of Char;
    end;
    PHistory = ^THistory;
    THistory = array[0..HISTORY_SIZE - 1] of TObservation;

var
    executable : TVirtualExecutable;
    windowID, owner, head, retained, total, chartSecond : uint32;
    history : PHistory;
    bars : array[0..CHART_SIZE - 1] of Plv_obj;
    rates : array[0..CHART_SIZE - 1] of uint32;
    publisherFilter, topicFilter, feed, summary, notice : Plv_obj;

function UptimeSeconds : uint32;
begin
    UptimeSeconds := uint32(Counters.c64 * PIT_DIVISOR div PIT_INPUT_HZ);
end;

procedure Append(var output : PChar; suffix : PChar);
var
    joined : PChar;
begin
    joined := stringConcat(output, suffix);
    kfree(void(output));
    output := joined;
end;

procedure WriteDigits(var output : array of Char; position, digits, value : uint32);
begin
    while digits <> 0 do begin
        Dec(digits);
        output[position + digits] := Char(Ord('0') + value mod 10);
        value := value div 10;
    end;
end;

procedure AddCell(row : Plv_obj; text : PChar; width : sint32);
var
    labelObject : Plv_obj;
begin
    labelObject := lv_label_create(row);
    lv_obj_set_width(labelObject, width);
    if width = 0 then lv_obj_set_flex_grow(labelObject, 1);
    lv_label_set_long_mode(labelObject, LV_LABEL_LONG_DOT);
    lv_label_set_text(labelObject, text);
    lv_obj_set_style_text_color(labelObject, lv_color_hex($E9EDF7), 0);
end;

procedure AddEventRow(parent : Plv_obj; seen, name, count : PChar; color : uint32);
var
    row : Plv_obj;
begin
    row := lv_obj_create(parent);
    lv_obj_remove_style_all(row);
    lv_obj_remove_flag(row, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_size(row, lv_pct(100), 30);
    lv_obj_set_flex_flow(row, LV_FLEX_FLOW_ROW);
    lv_obj_set_flex_align(row, LV_FLEX_ALIGN_START, LV_FLEX_ALIGN_CENTER, LV_FLEX_ALIGN_CENTER);
    lv_obj_set_style_pad_all(row, 6, 0);
    lv_obj_set_style_pad_column(row, 8, 0);
    lv_obj_set_style_bg_color(row, lv_color_hex(color), 0);
    lv_obj_set_style_bg_opa(row, LV_OPA_COVER, 0);
    AddCell(row, seen, 166);
    AddCell(row, name, 0);
    AddCell(row, count, 50);
end;

procedure RefreshFeed;
var
    item : ^TObservation;
    i, j, index, count, position, scan, used : uint32;
    order : array[0..HISTORY_SIZE - 1] of uint32;
    number, publisher, topic : PChar;
    publisherQuery, topicQuery : PChar;
    timestamp : array[0..19] of Char;
    dt : TDateTime;
    newer : Boolean;
begin
    publisherQuery := lv_textarea_get_text(publisherFilter);
    topicQuery := lv_textarea_get_text(topicFilter);
    lv_obj_clean(feed);
    used := 0;
    for i := 1 to retained do begin
        index := (head + HISTORY_SIZE - i) mod HISTORY_SIZE;
        position := used;
        while position > 0 do begin
            scan := (head + HISTORY_SIZE - order[position - 1]) mod HISTORY_SIZE;
            if history^[scan].SortTime >= history^[index].SortTime then break;
            order[position] := order[position - 1];
            Dec(position);
        end;
        order[position] := i;
        Inc(used);
    end;
    for position := 1 to used do begin
        i := order[position - 1];
        index := (head + HISTORY_SIZE - i) mod HISTORY_SIZE;
        item := @history^[index];
        publisher := @item^.Name[0];
        topic := publisher;
        while (topic^ <> ':') and (topic^ <> #0) do Inc(topic);
        if topic^ = #0 then continue;
        topic^ := #0;
        if not stringContainsCI(publisher, publisherQuery) or
           not stringContainsCI(PChar(uint32(topic) + 1), topicQuery) then begin
            topic^ := ':';
            continue;
        end;
        topic^ := ':';
        count := 0;
        newer := false;
        for j := 1 to retained do begin
            if not stringEquals(publisher, @history^[(head + HISTORY_SIZE - j) mod HISTORY_SIZE].Name[0]) then
                continue;
            if j < i then begin
                newer := true;
                break;
            end;
            Inc(count);
        end;
        if newer then continue;
        dt := item^.LastSeen;
        WriteDigits(timestamp, 0, 4, uint32(dt.Century) * 100 + dt.Year);
        timestamp[4] := '-';
        WriteDigits(timestamp, 5, 2, dt.Month);
        timestamp[7] := '-';
        WriteDigits(timestamp, 8, 2, dt.Day);
        timestamp[10] := 'T';
        WriteDigits(timestamp, 11, 2, dt.Hours);
        timestamp[13] := ':';
        WriteDigits(timestamp, 14, 2, dt.Minutes);
        timestamp[16] := ':';
        WriteDigits(timestamp, 17, 2, dt.Seconds);
        timestamp[19] := #0;
        number := intToString(count);
        AddEventRow(feed, @timestamp[0], publisher, number, $283243);
        kfree(void(number));
    end;
end;

procedure FilterChanged(event : Plv_event); cdecl;
begin
    RefreshFeed;
end;

procedure AdvanceChart(second : uint32);
begin
    if second - chartSecond >= CHART_SIZE then begin
        memset(uint32(@rates[0]), 0, SizeOf(rates));
        chartSecond := second;
    end;
    while chartSecond <> second do begin
        Inc(chartSecond);
        rates[chartSecond mod CHART_SIZE] := 0;
    end;
end;

procedure DrawChart;
var
    i, peak, value, scale : uint32;
    caption, number : PChar;
begin
    peak := 0;
    for i := 0 to CHART_SIZE - 1 do
        if rates[i] > peak then peak := rates[i];
    scale := peak;
    if scale = 0 then scale := 1;
    for i := 0 to CHART_SIZE - 1 do begin
        value := rates[(chartSecond + 1 + i) mod CHART_SIZE];
        lv_obj_set_height(bars[i], lv_pct(value * 100 div scale));
    end;
    caption := intToString(total);
    Append(caption, ' observed | Peak ');
    number := intToString(peak);
    Append(caption, number);
    kfree(void(number));
    lv_label_set_text(summary, caption);
    kfree(void(caption));
end;

procedure CloseEvents(id : uint32);
begin
    windowID := 0;
    destroyWindow(id);
end;

function AddFilter(parent : Plv_obj; hint : PChar) : Plv_obj;
var
    filter : Plv_obj;
begin
    filter := lv_textarea_create(parent);
    lv_textarea_set_one_line(filter, true);
    lv_textarea_set_placeholder_text(filter, hint);
    lv_obj_set_flex_grow(filter, 1);
    lv_group_add_obj(lvgl_get_kb_group, filter);
    lv_obj_add_event_cb(filter, @FilterChanged, LV_EVENT_VALUE_CHANGED, nil);
    AddFilter := filter;
end;

procedure BuildWindow;
var
    content, filters, panel, chart, title, table : Plv_obj;
    i : uint32;
begin
    content := getWindowContent(windowID);
    lv_obj_set_flex_flow(content, LV_FLEX_FLOW_COLUMN);
    lv_obj_set_style_pad_all(content, 12, 0);
    lv_obj_set_style_pad_row(content, 8, 0);
    lv_obj_remove_flag(content, LV_OBJ_FLAG_SCROLLABLE);
    panel := lv_obj_create(content);
    lv_obj_set_size(panel, lv_pct(100), LV_SIZE_CONTENT);
    lv_obj_remove_flag(panel, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_flex_flow(panel, LV_FLEX_FLOW_COLUMN);
    lv_obj_set_style_pad_all(panel, 10, 0);
    lv_obj_set_style_pad_row(panel, 6, 0);
    lv_obj_set_style_bg_color(panel, lv_color_hex($252F42), 0);
    lv_obj_set_style_bg_opa(panel, LV_OPA_COVER, 0);
    lv_obj_set_style_border_color(panel, lv_color_hex($415371), 0);
    lv_obj_set_style_border_width(panel, 1, 0);
    lv_obj_set_style_radius(panel, 6, 0);
    title := lv_label_create(panel);
    lv_label_set_text(title, 'Events per second | Last 24 seconds');
    lv_obj_set_style_text_color(title, lv_color_hex($E9EDF7), 0);
    summary := lv_label_create(panel);
    lv_obj_set_style_text_color(summary, lv_color_hex($B9C7DE), 0);
    chart := lv_obj_create(panel);
    lv_obj_remove_style_all(chart);
    lv_obj_remove_flag(chart, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_size(chart, lv_pct(100), 56);
    lv_obj_set_flex_flow(chart, LV_FLEX_FLOW_ROW);
    lv_obj_set_flex_align(chart, LV_FLEX_ALIGN_START, LV_FLEX_ALIGN_END, LV_FLEX_ALIGN_END);
    lv_obj_set_style_pad_column(chart, 3, 0);
    lv_obj_set_style_bg_color(chart, lv_color_hex($1B2434), 0);
    lv_obj_set_style_bg_opa(chart, LV_OPA_COVER, 0);
    for i := 0 to CHART_SIZE - 1 do begin
        bars[i] := lv_obj_create(chart);
        lv_obj_remove_style_all(bars[i]);
        lv_obj_set_size(bars[i], 0, 0);
        lv_obj_set_flex_grow(bars[i], 1);
        lv_obj_set_style_bg_opa(bars[i], LV_OPA_COVER, 0);
        lv_obj_set_style_bg_color(bars[i], lv_color_hex($69A8F5), 0);
    end;
    filters := lv_obj_create(content);
    lv_obj_remove_style_all(filters);
    lv_obj_set_size(filters, lv_pct(100), LV_SIZE_CONTENT);
    lv_obj_set_flex_flow(filters, LV_FLEX_FLOW_ROW);
    lv_obj_set_style_pad_column(filters, 8, 0);
    publisherFilter := AddFilter(filters, 'Filter publisher');
    topicFilter := AddFilter(filters, 'Filter topic');
    notice := lv_label_create(content);
    lv_obj_set_width(notice, lv_pct(100));
    lv_obj_set_style_text_color(notice, lv_color_hex($CBD5E7), 0);
    lv_obj_add_flag(notice, LV_OBJ_FLAG_HIDDEN);
    table := lv_obj_create(content);
    lv_obj_remove_style_all(table);
    lv_obj_remove_flag(table, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_size(table, lv_pct(100), 0);
    lv_obj_set_flex_grow(table, 1);
    lv_obj_set_flex_flow(table, LV_FLEX_FLOW_COLUMN);
    AddEventRow(table, 'Last Seen', 'Event Name', 'Count', $384761);
    feed := lv_obj_create(table);
    lv_obj_remove_style_all(feed);
    lv_obj_add_flag(feed, LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_set_size(feed, lv_pct(100), 0);
    lv_obj_set_flex_grow(feed, 1);
    lv_obj_set_flex_flow(feed, LV_FLEX_FLOW_COLUMN);
    lv_obj_set_scroll_dir(feed, LV_DIR_VER);
    DrawChart;
end;

procedure ShowNotice(message : PChar);
begin
    lv_label_set_text(notice, message);
    lv_obj_remove_flag(notice, LV_OBJ_FLAG_HIDDEN);
end;

procedure Observe(queue : TFileHandle);
var
    observation : TObservation;
    count, i, second : uint32;
    revision, nextDraw : uint64;
    status : TError;
    overflowed, changed : Boolean;
    dt : TDateTime;
begin
    revision := 0;
    overflowed := false;
    changed := false;
    nextDraw := ChangeDeadlineAfter(250);
    while windowID <> 0 do begin
        status := AwaitChange(queue, csObject, revision, nextDraw);
        if (status <> eNone) and (status <> eIOTimeout) then begin
            lvgl_lock;
            if windowID <> 0 then ShowNotice('Event stream disconnected.');
            lvgl_unlock;
            exit;
        end;
        for i := 1 to BATCH_SIZE do begin
            count := ReadFile(queue, 0, PUInt8(@observation.Name[0]), SizeOf(observation.Name) - 1);
            if count = 0 then break;
            observation.Name[count] := #0;
            dt := getDateTime;
            observation.LastSeen := dt;
            observation.SortTime := (QWord(dt.Century) shl 48) or
                                    (QWord(dt.Year) shl 40) or
                                    (QWord(dt.Month) shl 32) or
                                    (QWord(dt.Day) shl 24) or
                                    (QWord(dt.Hours) shl 16) or
                                    (QWord(dt.Minutes) shl 8) or dt.Seconds;
            second := UptimeSeconds;
            lvgl_lock;
            if windowID <> 0 then begin
                AdvanceChart(second);
                Inc(rates[chartSecond mod CHART_SIZE]);
                history^[head] := observation;
                head := (head + 1) mod HISTORY_SIZE;
                if retained < HISTORY_SIZE then Inc(retained);
                Inc(total);
                changed := true;
            end;
            lvgl_unlock;
        end;
        if Counters.c64 < nextDraw then continue;
        nextDraw := ChangeDeadlineAfter(250);
        if not overflowed then overflowed := PathValid(ENDPOINT + '/overflow') = pvFile;
        second := UptimeSeconds;
        lvgl_lock;
        if windowID <> 0 then begin
            if changed then RefreshFeed;
            if changed or (second <> chartSecond) then begin
                AdvanceChart(second);
                DrawChart;
            end;
            if overflowed then
                ShowNotice('Inbox overflowed. Some events were lost.');
        end;
        lvgl_unlock;
        changed := false;
    end;
end;

procedure Main(context : PProcessContext);
var
    queue, subscription : TFileHandle;
    width, height : sint32;
begin
    owner := context^.ProcessID;
    history := PHistory(kalloc(SizeOf(THistory)));
    if history = nil then begin
        owner := 0;
        exit;
    end;
    head := 0;
    retained := 0;
    total := 0;
    chartSecond := UptimeSeconds;
    memset(uint32(@rates[0]), 0, SizeOf(rates));
    queue := 0;
    if CreateDirectory(ENDPOINT, nil) = eNone then begin
        subscription := OpenFile(ENDPOINT + '/sub/*:*', omCreate, nil);
        if subscription <> 0 then begin
            CloseFile(subscription);
            queue := OpenFile(ENDPOINT + '/queue', omRead, nil);
        end;
    end;
    lvgl_lock;
    width := driver.video.frontBufferWidth - 24;
    height := driver.video.frontBufferHeight - 72;
    if width > 720 then width := 720;
    if height > 480 then height := 480;
    if (width >= 300) and (height >= 220) then
        windowID := createWindow('Events', 12, 36, width, height, @CloseEvents, nil);
    if windowID <> 0 then begin
        setWindowOwner(windowID, owner);
        BuildWindow;
        if queue = 0 then ShowNotice('Could not subscribe to the event bus.');
    end;
    lvgl_unlock;
    if queue <> 0 then begin
        Observe(queue);
        CloseFile(queue);
    end;
    while windowID <> 0 do proc_sleep_ms(250);
    DeleteDirectory(ENDPOINT, nil);
    kfree(void(history));
    history := nil;
    owner := 0;
end;

initialization
    executable.Path := '/bin/app/eventdbg';
    executable.DisplayName := 'Events';
    executable.EntryPoint := @Main;
    executable.DefaultPriority := 1;
    executable.RequiresSingleInstance := true;
    proc.virtual.RegisterExecutable(executable);

end.
